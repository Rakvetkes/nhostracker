local computer = require("computer")

local Profiler = {}

local enabled = false
local generation = 0
local samples = {}

local function record(name, value)
    local s = samples[name]

    if not s then
        s = {
            count = 0,
            total = 0,
            min = math.huge,
            max = -math.huge,
            last = 0,
        }

        samples[name] = s
    end

    s.count = s.count + 1
    s.total = s.total + value
    s.min = math.min(s.min, value)
    s.max = math.max(s.max, value)
    s.last = value
end

function Profiler.start()
    if enabled then return false end

    generation = generation + 1
    enabled = true

    return true
end

function Profiler.stop()
    enabled = false
    generation = generation + 1
end

function Profiler.reset()
    generation = generation + 1
    samples = {}
end

function Profiler.isEnabled()
    return enabled
end

function Profiler.begin()
    if not enabled then return nil end

    return generation,
        computer.uptime(),
        os.clock()
end

function Profiler.finish(name, token, wall, cpu)
    if not enabled or token ~= generation then
        return
    end

    local wallElapsed = computer.uptime() - wall
    local cpuElapsed = os.clock() - cpu

    record(name .. ".wall", wallElapsed)
    record(name .. ".cpu", cpuElapsed)
end

function Profiler.observe(name, token, value)
    if enabled and token == generation then
        record(name, value)
    end
end

function Profiler.snapshot()
    local result = {}

    for name, s in pairs(samples) do
        result[name] = {
            count = s.count,
            total = s.total,
            min = s.min,
            max = s.max,
            last = s.last,
            avg = s.total / s.count,
        }
    end

    return result
end

return Profiler