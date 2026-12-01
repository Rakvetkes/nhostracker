if not package.path:find("/home/?.lua", 1, true) then
    package.path = "/home/?.lua;" .. package.path
end
local bus = require("system.bus")
function start()
    local ok, err = bus.start()
    print(ok and "Bus started" or tostring(err))
end
function stop()
    bus.stop()
    print("Bus stopped")
end
function status()
    local s = bus.status()
    print("System Bus: " .. (s.running and "running" or "stopped/unhealthy"))
    print("Node: " .. tostring(s.node))
    print("Modem: " .. tostring(s.modem))
    print("Pending: " .. s.pending .. " | Queue: " .. s.queue)
end
