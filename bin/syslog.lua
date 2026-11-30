package.path = "/home/?.lua;" .. package.path

local logger = require("system.logger")
local args = {...}
local command = args[1]

if command == "on" then
    logger.setConsole(true)
    print("Console logging enabled")

elseif command == "off" then
    logger.setConsole(false)
    print("Console logging disabled")

elseif command == "status" then
    local s = logger.status()

    print("SystemLogger")
    print("--------------------------")
    print("Running:", s.running)
    print("Console:", s.console)
    print("Stored:", s.stored .. "/" .. s.capacity)
    print("Total:", s.total)
    print("Pending:", s.pending)

elseif command == "help" then
    print("syslog          Show all logs")
    print("syslog <name>   Filter by source")
    print("syslog on       Enable console")
    print("syslog off      Disable console")
    print("syslog status   Show status")

else
    local entries = logger.read()

    for _, entry in ipairs(entries) do
        if not command or
            entry.source:lower() == command:lower()
        then
            print(logger.format(entry))
        end
    end
end