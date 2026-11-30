
local filesystem = require("filesystem")
local computer = require("computer")
local clock = require("system.clock")

local config = assert(
    loadfile("/home/system/config.lua")
)().logger

local LOG_DIR = config.file.directory
local LOG_PATH = LOG_DIR .. "/" .. config.file.name
local MAX_SIZE = config.file.maxSize

local fileEnabled = config.file.enabled
local lastFileError = nil

local function appendLog(line)
    if not filesystem.exists(LOG_DIR) then
        assert(filesystem.makeDirectory(LOG_DIR))
    end

    local size = filesystem.exists(LOG_PATH)
        and filesystem.size(LOG_PATH) or 0

    if size + #line + 1 > MAX_SIZE then
        local backup = LOG_PATH .. ".1"

        if filesystem.exists(backup) then
            assert(filesystem.remove(backup))
        end

        if filesystem.exists(LOG_PATH) then
            assert(filesystem.rename(
                LOG_PATH, backup
            ))
        end
    end

    local f = assert(io.open(LOG_PATH, "a"))

    local ok, err = f:write(line .. "\n")
    f:close()

    assert(ok, err)
end

local Logger = {}

local CAPACITY = config.capacity

local running = false
local consoleEnabled = config.console.enabled

local buffer = {}
local sequence = 0
local displayed = 0

local function notify()
    if running and consoleEnabled then
        computer.pushSignal("system_log")
    end
end

local function sanitise(value)
    return (tostring(value):gsub("%c", " "))
end

function Logger.start()
    if running then return false end

    running = true
    notify()

    return true
end

function Logger.stop()
    running = false
    return true
end

function Logger.isRunning()
    return running
end

function Logger.setConsole(enabled)
    consoleEnabled = not not enabled

    if consoleEnabled then notify() end
end

function Logger.isConsoleEnabled()
    return consoleEnabled
end

function Logger.write(level, source, message)
    if not running then return false end

    local timestamp = clock.now()

    sequence = sequence + 1

    local entry = {
        id = sequence,
        time = computer.uptime(),
        timestamp = timestamp,
        level = sanitise(level),
        source = sanitise(source),
        message = sanitise(message),
    }

    buffer[(sequence - 1) % CAPACITY + 1] = entry

    if fileEnabled then
        local ok, err = pcall(
            appendLog,
            Logger.format(entry, "file")
        )

        if not ok then
            lastFileError = tostring(err)
        end
    end

    notify()

    return true
end

function Logger.get(source)
    local log = {}

    for _, level in ipairs({
        "DEBUG", "INFO", "WARN", "ERROR"
    }) do
        local name = level

        log[string.lower(name)] = function(message)
            return Logger.write(
                name, source, message
            )
        end
    end

    return log
end

function Logger.format(entry, target)
    local format

    if target == "file" then
        format = config.file.timeFormat
    else
        format = config.console.timeFormat
    end

    local timestamp = clock.format(
        entry.timestamp,
        format
    )

    if not timestamp then
        timestamp = string.format(
            "%9.2f", entry.time
        )
    end

    return string.format(
        "[%s] %-5s %s: %s",
        timestamp,
        entry.level,
        entry.source,
        entry.message
    )
end

function Logger.read(after)
    after = after or 0

    local oldest = math.max(
        1, sequence - CAPACITY + 1
    )

    local first = math.max(
        oldest, after + 1
    )

    local lost = math.max(
        0, oldest - after - 1
    )

    local result = {}

    for id = first, sequence do
        local entry = buffer[
            (id - 1) % CAPACITY + 1
        ]

        result[#result + 1] = entry
    end

    return result, sequence, lost
end

function Logger.pending()
    if not running or not consoleEnabled then
        return {}, displayed, 0
    end

    return Logger.read(displayed)
end

function Logger.acknowledge(id)
    displayed = math.max(
        displayed,
        math.min(id, sequence)
    )
end

function Logger.status()
    return {
        running = running,
        console = consoleEnabled,
        stored = math.min(sequence, CAPACITY),
        total = sequence,
        pending = sequence - displayed,
        capacity = CAPACITY,
        file = fileEnabled,
        lastFileError = lastFileError,
    }
end

return Logger