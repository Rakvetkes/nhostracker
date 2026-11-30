local computer = require("computer")
local filesystem = require("filesystem")

local config = dofile("/home/system/config.lua").clock

local Clock = {}

local baseTime = nil
local baseUptime = nil
local lastAttempt = -math.huge
local syncing = false
local lastError = nil

local function readRealTime()
    local file = assert(io.open(config.syncPath, "w"))

    local ok, err = file:write("0")
    file:close()
    assert(ok, err)

    local ms = filesystem.lastModified(config.syncPath)

    assert(type(ms) == "number" and ms > 0,
        "Invalid filesystem timestamp")

    return ms / 1000
end

function Clock.sync()
    if syncing then return false end

    syncing = true
    lastAttempt = computer.uptime()

    local ok, result = pcall(readRealTime)

    if ok then
        baseTime = result
        baseUptime = computer.uptime()
        lastError = nil
    else
        lastError = tostring(result)
    end

    syncing = false

    return ok
end

function Clock.now()
    local uptime = computer.uptime()

    if uptime - lastAttempt >= config.syncInterval then
        Clock.sync()
    end

    if not baseTime then return nil end

    return baseTime + computer.uptime() - baseUptime
end

function Clock.format(timestamp, format)
    if not timestamp then return nil end

    return os.date(
        "!" .. format,
        math.floor(timestamp + config.utcOffset * 3600)
    )
end

function Clock.status()
    return {
        synchronised = baseTime ~= nil,
        syncing = syncing,
        lastSync = baseUptime,
        lastError = lastError,
    }
end

return Clock