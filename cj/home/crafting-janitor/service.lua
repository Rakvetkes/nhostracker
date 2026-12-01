
local component = require("component")
local computer = require("computer")
local thread = require("thread")
local log = require("system.remote_logger").get("CJ")
local profiler = require("system.profiler")

local Cleanup = require("crafting-janitor.cleanup")
local Service = {}

local CONFIG_PATH =
    "/home/crafting-janitor/config.lua"

local worker = nil
local starting = false
local config = nil
local stats = {}

local lastErrorLog = -math.huge
local ERROR_LOG_INTERVAL = 60
local hadErrors = false

local summary = {}
local summaryStartedAt = 0

local function resetStats()
    lastErrorLog = -math.huge
    hadErrors = false
    summary = {}
    summaryStartedAt = computer.uptime()
    stats = {
        startedAt = computer.uptime(),

        scans = 0,
        cancelled = 0,
        errors = 0,

        lastDuration = 0,
        lastScan = nil,
        lastError = nil,
        lastCancelled = nil,

        report = nil,
    }
end

local function loadConfig()
    local cfg = assert(loadfile(CONFIG_PATH))()

    assert(type(cfg) == "table")
    assert(type(cfg.dryRun) == "boolean")

    assert(
        type(cfg.interval) == "number"
            and cfg.interval >= 0.5
            and cfg.interval < math.huge,
        "Invalid scan interval"
    )

    assert(type(cfg.itemName) == "string")
    assert(type(cfg.tokens) == "table")
    assert(type(cfg.logging) == "table")

    local mode = cfg.logging.mode

    assert(
        mode == "full"
            or mode == "summary"
            or mode == "off",
        "Invalid logging mode"
    )

    local interval = cfg.logging.summaryInterval

    assert(
        type(interval) == "number"
            and interval > 0
            and interval < math.huge,
        "Invalid summary interval"
    )

    return cfg
end

local function getME(cfg)
    local address = cfg.meAddress

    if not address then
        local iterator =
            component.list("me_interface", true)

        address = iterator()

        if not address then
            error("No ME interface available")
        end

        if iterator() then
            error("Multiple ME interfaces; set meAddress")
        end
    end

    if component.type(address) ~= "me_interface" then
        error("Configured ME interface unavailable")
    end

    return component.proxy(address)
end

local function flushSummary(force)
    local now = computer.uptime()
    local elapsed = now - summaryStartedAt

    if not force
        and elapsed < config.logging.summaryInterval then
        return
    end

    local records = {}
    local total = 0

    for _, record in pairs(summary) do
        records[#records + 1] = record
        total = total + record.count
    end

    summary = {}
    summaryStartedAt = now

    if total == 0 then return end

    table.sort(records, function(a, b)
        if a.count == b.count then
            return a.label < b.label
        end

        return a.count > b.count
    end)

    log.info(string.format(
        "Cancelled %d job(s) in %.1fs",
        total, elapsed
    ))

    for _, record in ipairs(records) do
        log.info(string.format(
            "  %4dx %s",
            record.count,
            record.label
        ))
    end
end

local function logCancellations(report)
    local mode = config.logging.mode

    if mode == "full" then
        for _, message in ipairs(
            report.cancelledJobs or {}
        ) do
            log.info("Cancelled " .. message)
        end

    elseif mode == "summary" then
        for id, record in pairs(
            report.cancelledTokens or {}
        ) do
            if not summary[id] then
                summary[id] = {
                    label = record.label,
                    count = 0,
                }
            end

            summary[id].count =
                summary[id].count + record.count
        end

        flushSummary(false)
    end
end

local function scanOnce()
    local start = computer.uptime()

    local report = {
        cpus = 0,
        busy = 0,
        matched = 0,
        cancelled = 0,
        errors = 0,
        matches = {},
    }

    local e, w, c = profiler.begin()

    local ok, err = pcall(function()
        local me = getME(config)

        Cleanup.scan(me, config, report)
    end)

    profiler.finish("CJ.Scan", e, w, c)

    if not ok then
        report.errors = report.errors + 1
        report.lastError = tostring(err)
    end

    stats.scans = stats.scans + 1

    stats.cancelled =
        stats.cancelled + report.cancelled

    stats.errors =
        stats.errors + report.errors

    stats.lastDuration =
        computer.uptime() - start

    stats.lastScan = computer.uptime()
    stats.report = report

    if report.lastError then
        stats.lastError = report.lastError
    end

    if report.lastCancelled then
        stats.lastCancelled = report.lastCancelled
    end

    logCancellations(report)

    -- Rate-limit recurring scan errors.
    local now = computer.uptime()

    if report.errors > 0 then
        if now - lastErrorLog >= ERROR_LOG_INTERVAL then
            log.error(string.format(
                "Scan encountered %d error(s): %s",
                report.errors,
                report.lastError or "Unknown error"
            ))

            lastErrorLog = now
        end

        hadErrors = true

    elseif hadErrors then
        log.info("Scan recovered")
        hadErrors = false
        lastErrorLog = -math.huge
    end
end

function Service.isRunning()
    return worker ~= nil
        and worker:status() ~= "dead"
end

function Service.start()
    if starting or Service.isRunning() then
        return false, "Already running or starting"
    end

    starting = true

    local candidate
    local ready = false

    local ok, err = pcall(function()
        config = loadConfig()
        resetStats()

        candidate = thread.create(function()
            -- Wait until startup and detach complete.
            while not ready do
                os.sleep(0.05)
            end

            while true do
                scanOnce()
                os.sleep(config.interval)
            end
        end)

        assert(candidate:detach())

        worker = candidate
        ready = true
    end)

    starting = false

    if not ok then
        if candidate then
            pcall(function()
                candidate:kill()
            end)
        end

        worker = nil

        return nil, tostring(err)
    end

    log.info(
        "Service started (" ..
        (config.dryRun and "DRY RUN" or "LIVE") ..
        ")"
    )

    return true
end

function Service.stop()
    local wasRunning = Service.isRunning()
    if starting then
        return false, "Service is starting"
    end

    if Service.isRunning() then
        local ok, err = pcall(function()
            worker:kill()
        end)

        if not ok then
            return nil, tostring(err)
        end

        if Service.isRunning() then
            return nil, "Thread did not stop"
        end
    end

    worker = nil

    if wasRunning then
        if config.logging.mode == "summary" then
            flushSummary(true)
        end

        log.info("Service stopped")
    end

    return true
end

function Service.status()
    local result = {}

    for k, v in pairs(stats) do
        result[k] = v
    end

    result.running = Service.isRunning()
    result.starting = starting

    if config then
        result.dryRun = config.dryRun
        result.interval = config.interval
    end

    if stats.startedAt and result.running then
        result.uptime =
            computer.uptime() - stats.startedAt
    end

    return result
end

return Service
