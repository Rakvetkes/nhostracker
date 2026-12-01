if not package.path:find("/home/?.lua", 1, true) then
    package.path = "/home/?.lua;" .. package.path
end
local receiver = require("system.log_receiver")
function start()
    local ok, err = receiver.start()
    print(ok and "Log receiver started" or tostring(err))
end
function stop()
    receiver.stop()
    print("Log receiver stopped")
end
function status()
    local s = receiver.status()
    print("Log receiver: " .. (s.running and "running" or "stopped"))
    print("Bus: " .. tostring(s.bus) .. " | Logger: " .. tostring(s.logger))
    print("Received: " .. s.received .. " | Rejected: " .. s.rejected)
end
