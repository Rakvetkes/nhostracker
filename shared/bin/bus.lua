if not package.path:find("/home/?.lua", 1, true) then
    package.path = "/home/?.lua;" .. package.path
end
local bus = require("system.bus")
local computer = require("computer")
local component = require("component")
local args = {...}
local cmd = args[1] or "status"
if cmd == "address" then
    for address in component.list("modem", true) do print(address) end
elseif cmd == "status" or cmd == "stats" or cmd == "peers" then
    local s = bus.status()
    print("System Bus: " .. (s.running and "running" or "stopped/unhealthy"))
    print("Node: " .. tostring(s.node) .. " | Port: " .. tostring(s.port))
    print("Modem: " .. tostring(s.modem))
    if cmd == "peers" then
        for name, address in pairs(s.peers) do print(name .. " " .. address) end
    else
        print("Queue: " .. s.queue .. " / " .. tostring(s.queueLimit))
        print("Pending: " .. s.pending)
        local keys = {}
        for k in pairs(s.stats) do keys[#keys + 1] = k end
        table.sort(keys)
        for _, k in ipairs(keys) do print(k .. ": " .. s.stats[k]) end
    end
elseif cmd == "ping" and args[2] then
    local start = computer.uptime()
    local result, err = bus.call(args[2], "bus.ping", {}, 5)
    if not result then print(err); return 1 end
    print(string.format("%s: %.0fms", result.node, (computer.uptime() - start) * 1000))
else
    print("bus address|status|stats|peers|ping <peer>")
end
