local bus = require("system.bus")
local computer = require("computer")
local thread = require("thread")
local shell = require("shell")
local sh = require("sh")
local process = require("process")
local fs = require("filesystem")

local Agent = {}
local CONFIG = "/home/system/remote_config.lua"
local PAGE = 1024
local running, config = false, nil
local jobs, active, sequence = {}, nil, 0
local methods = {"remote.exec", "remote.status", "remote.read"}

local function authorised(peer)
    return running and config.allowedPeers[peer] == true
end

local function expire()
    local now = computer.uptime()
    for peer, job in pairs(jobs) do
        if job.finished and now - job.finished >= config.resultTTL then
            jobs[peer] = nil
        end
    end
end

local function finish(job, code, cwd, err)
    job.code, job.cwd, job.error = code, cwd, err
    job.stdout = table.concat(job.out)
    job.stderr = table.concat(job.err)
    job.out, job.err = nil, nil
    job.finished = computer.uptime()
    if active == job then active = nil end
end

-- File-like descriptors inherited by OpenOS child processes. No GPU, no TTY.
-- Keep the output bounded even if a command prints an enormous amount of data.
local function output(job, key)
    local f = {tty = false}
    function f:write(...)
        for i = 1, select("#", ...) do
            local s = tostring(select(i, ...))
            local left = config.maxOutput - job.bytes
            if #s > left then job.truncated = true end
            if left > 0 and #s > 0 then
                s = s:sub(1, left)
                local chunks = job[key]
                -- Coalesce tiny writes to keep table overhead bounded.
                local last = #chunks
                if last > 0 and #chunks[last] + #s <= PAGE then
                    chunks[last] = chunks[last] .. s
                else chunks[last + 1] = s end
                job.bytes = job.bytes + #s
            end
        end
        return self
    end
    function f:flush() return self end
    function f:close() return true end
    function f:setvbuf() return true end
    return f
end

local function emptyInput()
    local f = {tty = false}
    function f:read(mode) if mode == "*a" or mode == "a" then return "" end end
    function f:readLine() return nil end
    function f:lines() return function() return nil end end
    function f:close() return true end
    return f
end

local function execute(job)
    -- This is a dedicated OpenOS process (thread). shell.prime creates private
    -- vars/aliases; child commands inherit its descriptors and working directory.
    local ok, code, cwd = pcall(function()
        shell.prime()
        os.setenv("HOME", "/home")
        os.setenv("PWD", job.cwd)
        local data = process.info().data
        data.io = {[0] = emptyInput(), [1] = output(job, "out"), [2] = output(job, "err")}
        local valid, reason = shell.setWorkingDirectory(job.cwd)
        if not valid then error(reason or "Invalid working directory") end
        -- sh.execute runs the command using the same process pipeline as sh.lua,
        -- without launching the interactive shell or running a console profile.
        local result, why = sh.execute(process.info().env, job.command)
        local exitCode = sh.getLastExitCode()
        if result == true then exitCode = 0
        elseif type(result) == "number" then exitCode = result
        elseif exitCode == 0 then exitCode = 1 end
        if why and result ~= true then io.stderr:write(tostring(why), "\n") end
        return exitCode, shell.getWorkingDirectory()
    end)
    if ok then finish(job, code, cwd)
    else finish(job, 1, job.cwd, tostring(code):sub(1, 256)) end
end

local function reap()
    if active and active.worker and active.worker:status() == "dead" then
        finish(active, 1, active.cwd, "Remote worker terminated")
    end
end

local function exec(peer, args)
    if not authorised(peer) then return nil, "Remote administration denied" end
    reap()
    expire()
    if active then return nil, "Remote agent busy" end
    if type(args) ~= "table" or type(args.command) ~= "string"
        or #args.command == 0 or #args.command > 1024
        or args.command:find("[%z\r\n]") then return nil, "Invalid command" end
    local cwd = args.cwd or "/home"
    if type(cwd) ~= "string" or #cwd > 512 or cwd:sub(1, 1) ~= "/"
        or cwd:find("%c") then return nil, "Invalid working directory" end
    cwd = fs.canonical(cwd)
    if not fs.isDirectory(cwd) then return nil, "Working directory does not exist" end
    sequence = sequence + 1
    local job = {id = sequence, cwd = cwd, command = args.command,
        bytes = 0, out = {}, err = {}, truncated = false}
    jobs[peer], active = job, job
    local ready = false
    local worker
    local ok, failure = pcall(function()
        worker = thread.create(function()
            -- create() runs immediately; yield once before doing any work so
            -- the caller can detach the thread from the RPC worker's process.
            while not ready do os.sleep(0) end
            execute(job)
        end)
        assert(worker:detach())
        assert(worker:status() ~= "dead", "Remote worker died")
        ready = true
    end)
    if not ok then
        if worker then pcall(function() worker:kill() end) end
        jobs[peer], active = nil, nil
        return nil, tostring(failure):sub(1, 256)
    end
    job.worker = worker
    return {id = job.id}
end

local function lookup(peer, args)
    if not authorised(peer) then return nil, "Remote administration denied" end
    expire()
    local job = jobs[peer]
    if type(args) ~= "table" or not job or args.id ~= job.id then
        return nil, "Unknown or expired command result"
    end
    if not job.finished and job.worker and job.worker:status() == "dead" then
        finish(job, 1, job.cwd, "Remote worker terminated")
    end
    return job
end

local function status(peer, args)
    local job, err = lookup(peer, args)
    if not job then return nil, err end
    if not job.finished then return {done = false} end
    return {done = true, code = job.code, cwd = job.cwd,
        stdout = #job.stdout, stderr = #job.stderr,
        truncated = job.truncated, error = job.error}
end

local function read(peer, args)
    local job, err = lookup(peer, args)
    if not job then return nil, err end
    if not job.finished then return nil, "Command still running" end
    if args.stream ~= "stdout" and args.stream ~= "stderr" then return nil, "Invalid stream" end
    local offset = args.offset
    local s = job[args.stream]
    if type(offset) ~= "number" or offset ~= math.floor(offset)
        or offset < 0 or offset > #s then return nil, "Invalid offset" end
    return {data = s:sub(offset + 1, offset + PAGE)}
end

function Agent.start()
    if running then return nil, "Already running" end
    local ok, cfg = pcall(function()
        local c = assert(loadfile(CONFIG))()
        assert(type(c) == "table" and type(c.allowedPeers) == "table", "Invalid remote config")
        c.maxOutput = c.maxOutput or 32768
        c.resultTTL = c.resultTTL or 180
        assert(type(c.maxOutput) == "number" and c.maxOutput >= 1024
            and c.maxOutput <= 65536 and c.maxOutput == math.floor(c.maxOutput), "Invalid output limit")
        assert(type(c.resultTTL) == "number" and c.resultTTL >= 30 and c.resultTTL <= 600, "Invalid result TTL")
        return c
    end)
    if not ok then return nil, tostring(cfg) end
    config = cfg
    local handlers = {exec, status, read}
    local registered = {}
    for i, name in ipairs(methods) do
        local yes, err = bus.register(name, handlers[i])
        if not yes then
            for _, n in ipairs(registered) do bus.unregister(n) end
            return nil, err
        end
        registered[#registered + 1] = name
    end
    running = true
    return true
end

function Agent.stop()
    reap()
    if active then return nil, "Command running; wait for it to finish" end
    if running then for _, name in ipairs(methods) do bus.unregister(name) end end
    running, jobs = false, {}
    return true
end

function Agent.status()
    reap()
    if running then expire() end
    return {running = running, busy = active ~= nil, bus = bus.isRunning()}
end

return Agent
