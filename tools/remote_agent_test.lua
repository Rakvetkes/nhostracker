-- Host Lua test with mocked OpenOS components; run from the repository root.
local originalLoad = loadfile
local now, cwd = 0, "/home"
local descriptors = {}
local services, workers = {}, {}
local config = {allowedPeers = {main = true}, maxOutput = 4096, resultTTL = 30}
loadfile = function(path, ...)
    if path == "/home/system/remote_config.lua" then return function() return config end end
    return originalLoad(path, ...)
end
package.preload["system.bus"] = function()
    return {
        register = function(n, fn) if services[n] then return nil, "Duplicate" end services[n] = fn; return true end,
        unregister = function(n) services[n] = nil end,
        isRunning = function() return true end,
    }
end
package.preload.computer = function() return {uptime = function() return now end} end
package.preload.filesystem = function()
    return {canonical = function(p) return p end,
        isDirectory = function(p) return p == "/home" or p == "/home/test" end}
end
package.preload.shell = function()
    return {prime = function() end, setWorkingDirectory = function(p) cwd = p; return true end,
        getWorkingDirectory = function() return cwd end}
end
package.preload.process = function() return {info = function() return {data = descriptors, env = _G} end} end
local exit = 0
package.preload.sh = function()
    return {getLastExitCode = function() return exit end, execute = function(_, cmd)
        assert(descriptors.io[0]:read() == nil)
        exit = 0
        if cmd == "large" then descriptors.io[1]:write(string.rep("x", 4500)); return true end
        if cmd == "cd test" then cwd = "/home/test"; return true end
        if cmd == "pwd" then descriptors.io[1]:write(cwd, "\n"); return true end
        if cmd == "fail" then descriptors.io[2]:write("oops"); exit = 7; return false end
        if cmd == "crash" then error("boom") end
        descriptors.io[1]:write("hello"); descriptors.io[2]:write("warning"); return true
    end}
end
os.setenv = function() end
os.sleep = function() coroutine.yield() end
package.preload.thread = function()
    return {create = function(fn)
        local co = coroutine.create(fn)
        assert(coroutine.resume(co))
        local t = {co = co}
        function t:detach() return self end
        function t:status() return self.killed and "dead" or coroutine.status(self.co) end
        function t:kill() self.killed = true end
        workers[#workers + 1] = t
        return t
    end}
end
local agent = assert(originalLoad("shared/home/system/remote_agent.lua"))()
assert(agent.start())
local function rpc(method, peer, args) return services["remote." .. method](peer, args) end
local function drain()
    for _, t in ipairs(workers) do if t:status() ~= "dead" then assert(coroutine.resume(t.co)) end end
end
local function start(cmd, dir)
    local v = assert(rpc("exec", "main", {command = cmd, cwd = dir or "/home"}))
    return v.id
end
local function status(id) return assert(rpc("status", "main", {id = id})) end
local function read(id, stream, offset) return assert(rpc("read", "main", {id = id, stream = stream, offset = offset})).data end
assert(not rpc("exec", "other", {command = "hello"}))
assert(not rpc("exec", "main", {command = "hello", cwd = "/missing"}))
local id = start("hello")
assert(not status(id).done)
assert(not rpc("exec", "main", {command = "hello"}))
assert(not agent.stop())
drain()
local s = status(id)
assert(s.done and s.code == 0 and s.stdout == 5 and s.stderr == 7)
assert(read(id, "stdout", 0) == "hello" and read(id, "stderr", 0) == "warning")
assert(not rpc("read", "other", {id = id, stream = "stdout", offset = 0}))
assert(not rpc("read", "main", {id = id, stream = "stdout", offset = -1}))
id = start("large"); drain(); s = status(id)
assert(s.truncated and s.stdout == 4096)
for i = 0, 3072, 1024 do assert(#read(id, "stdout", i) == 1024) end
assert(read(id, "stdout", 4096) == "")
id = start("cd test"); drain(); s = status(id); assert(s.cwd == "/home/test")
id = start("pwd", s.cwd); drain(); assert(read(id, "stdout", 0) == "/home/test\n")
id = start("fail"); drain(); assert(status(id).code == 7 and read(id, "stderr", 0) == "oops")
id = start("crash"); drain(); assert(status(id).code == 1 and status(id).error:find("boom", 1, true))
now = 31; assert(not rpc("status", "main", {id = id}))
id = start("hello"); workers[#workers]:kill(); assert(status(id).error == "Remote worker terminated")
assert(agent.stop()); assert(next(services) == nil); assert(agent.start()); assert(agent.stop())
print("remote_agent: all mock tests passed")
