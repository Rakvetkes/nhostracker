
if not package.path:find("/home/?.lua", 1, true) then
    package.path = "/home/?.lua;" .. package.path
end

local clipboard = require("system.clipboard")
local logger = require("system.logger")

function start()
    clipboard.start()
    logger.start()
end

function stop()
    clipboard.stop()
    logger.stop()
end

function status()
    local c = clipboard.isRunning()
    local s = logger.status()

    local state

    if c or s.running then
        state = "running"
    else
        state = "stopped"
    end

    print("System services: " .. state)

    print("  Clipboard: " ..
        (c and "active" or "inactive"))

    print("  Logger: " ..
        (s.running and "active" or "inactive"))

    print("    Console: " ..
        (s.console and "enabled" or "disabled"))

    print("    Buffer: " ..
        s.stored .. "/" .. s.capacity)
end
