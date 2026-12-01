if not package.path:find("/home/?.lua", 1, true) then
    package.path = "/home/?.lua;" .. package.path
end
local agent = require("system.remote_agent")
function start()
    local ok, err = agent.start()
    if not ok then error(err or "Remote agent startup failed") end
    print("Remote agent started")
end
function stop()
    local ok, err = agent.stop()
    if not ok then error(err or "Remote agent stop failed") end
    print("Remote agent stopped")
end
function status()
    local s = agent.status()
    print("Remote agent: " .. (s.running and "running" or "stopped"))
    print("Bus: " .. tostring(s.bus) .. " | Busy: " .. tostring(s.busy))
end
