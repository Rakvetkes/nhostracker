
local Cleanup = {}

local profiler = require("system.profiler")

local function measured(name, fn, ...)
    local e, w, c = profiler.begin()

    if not e then
        return fn(...)
    end

    local ok, a, b = pcall(fn, ...)

    profiler.finish(name, e, w, c)

    if not ok then
        error(a, 0)
    end

    return a, b
end

local function observeSize(name, items)
    if not profiler.isEnabled() then return end
    if type(items) ~= "table" then return end

    local e = profiler.begin()
    local count = 0

    for _ in pairs(items) do
        count = count + 1
    end

    profiler.observe(name, e, count)
end

local function isToken(item, config)
    return type(item) == "table"
        and item.name == config.itemName
        and config.tokens[item.damage] ~= nil
end

local function eligible(cpu, config)
    if not measured("CJ.IsBusy", cpu.isBusy) then
        return false
    end

    local pending, err = measured(
        "CJ.PendingItems", cpu.pendingItems
    )

    observeSize("CJ.PendingSize", pending)

    if type(pending) ~= "table" then
        error(err or "Invalid pendingItems result")
    end

    if next(pending) ~= nil then
        return false
    end

    local active, err = measured(
        "CJ.ActiveItems", cpu.activeItems
    )

    observeSize("CJ.ActiveSize", active)

    if type(active) ~= "table" then
        error(err or "Invalid activeItems result")
    end

    local token

    for _, item in pairs(active) do
        if not isToken(item, config)
            or type(item.size) ~= "number"
            or item.size <= 0 then
            return false
        end

        if token and item.damage ~= token.damage then
            return false
        end

        token = item
    end

    if not token then
        return false
    end

    return true, token
end

function Cleanup.scan(me, config, report)
    local cpus, err = measured(
        "CJ.GetCPUs", me.getCpus
    )

    if type(cpus) ~= "table" then
        error(err or "Failed to get CPUs")
    end

    report = report or {
        cpus = 0,
        busy = 0,
        matched = 0,
        cancelled = 0,
        errors = 0,
        matches = {},
    }

    for index, entry in ipairs(cpus) do
        report.cpus = report.cpus + 1

        if entry.busy then
            report.busy = report.busy + 1

            local name = entry.name

            if not name or name == "" then
                name = "CPU #" .. index
            end

            local cpu = entry.cpu

            local ok, failure = pcall(function()
                local ready, output, reason =
                    eligible(cpu, config)

                if reason and
                    reason ~= "Nothing is crafted" then
                    error(reason)
                end

                if not ready then return end

                report.matched = report.matched + 1

                local label = output.label
                    or config.tokens[output.damage]

                local message = name .. " | " .. label

                if #report.matches < 32 then
                    report.matches[
                        #report.matches + 1
                    ] = message
                end

                if config.dryRun then return end

                -- Verify again immediately before cancellation.
                local valid, current =
                    eligible(cpu, config)

                if not valid then return end

                if current.damage ~= output.damage
                    or current.name ~= output.name
                    or current.label ~= output.label then
                    return
                end

                local cancelled, err = measured(
                    "CJ.Cancel", cpu.cancel
                )

                if cancelled == true then
                    report.cancelled =
                        report.cancelled + 1
                    report.lastCancelled = message
                    report.cancelledJobs = report.cancelledJobs or {}
                    report.cancelledJobs[
                        #report.cancelledJobs + 1
                    ] = message
                    report.cancelledTokens =
                        report.cancelledTokens or {}

                    local id = output.damage

                    local record = report.cancelledTokens[id]

                    if not record then
                        record = {
                            label = label,
                            count = 0,
                        }

                        report.cancelledTokens[id] = record
                    end

                    record.count = record.count + 1

                elseif cancelled == nil then
                    error(err or "Cancellation failed")
                end
            end)

                if not ok then
                report.errors = report.errors + 1
                report.lastError =
                    name .. ": " .. tostring(failure)
            end
        end

        measured("CJ.Yield", os.sleep, 0)
    end

    return report
end

return Cleanup
