if not package.path:find("/home/?.lua", 1, true) then
    package.path = "/home/?.lua;" .. package.path
end

local p = require("system.profiler")
local args = {...}
local cmd = args[1] or "status"

if cmd == "start" then
    p.start()
    print("Profiler enabled")

elseif cmd == "stop" then
    p.stop()
    print("Profiler disabled")

elseif cmd == "reset" then
    p.reset()
    print("Statistics cleared")

elseif cmd == "status" then
    print("Profiler:",
        p.isEnabled() and "Enabled" or "Disabled")

elseif cmd == "report" then
    local data = p.snapshot()
    local names = {}

    for name in pairs(data) do
        names[#names + 1] = name
    end

    table.sort(names)

    for _, name in ipairs(names) do
        local s = data[name]

        local timed =
            name:match("%.wall$")
            or name:match("%.cpu$")

        local scale = timed and 1000 or 1
        local unit = timed and "ms" or ""

        print(name)

        print(string.format(
            "  n=%d avg=%.2f max=%.2f %s",
            s.count,
            s.avg * scale,
            s.max * scale,
            unit
        ))

        print(string.format(
            "  min=%.2f last=%.2f total=%.2f %s",
            s.min * scale,
            s.last * scale,
            s.total * scale,
            unit
        ))
    end

else
    print("profiler start|stop|reset|status|report")
end