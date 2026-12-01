-- Host-side CLI test with simulated Bus replies and local terminal.
local cwd = "/home"
local commands, output = {}, {}
local lines = {"cd test", "pwd", "exit"}
local n, active = 0, nil
local actualIO, actualPrint = io, print
io = {stdout = {}, stderr = {}}
function io.stdout:write(s) output[#output + 1] = s end
function io.stdout:flush() end
function io.stderr:write(...) local s = table.concat({...}); if s ~= "" then error(s) end end
function io.stderr:flush() end
function io.write(...) output[#output + 1] = table.concat({...}) end
function io.flush() end
function io.read() n = n + 1; return lines[n] end
print = function(...) output[#output + 1] = table.concat({...}, " ") end
package.preload.computer = function() return {uptime = function() return 0 end} end
os.sleep = function() end
package.preload["system.bus"] = function()
    return {isRunning = function() return true end, call = function(peer, method, args)
        assert(peer == "cj")
        if method == "remote.exec" then
            commands[#commands + 1] = args
            assert(args.cwd == cwd)
            if args.command == "cd test" then cwd = "/home/test"; active = ""
            else active = cwd .. "\n" end
            return {id = #commands}
        elseif method == "remote.status" then
            return {done = true, code = 0, cwd = cwd, stdout = #active, stderr = 0}
        elseif method == "remote.read" then
            return {data = active:sub(args.offset + 1, args.offset + 4)}
        end
    end}
end
assert(loadfile("shared/bin/remote.lua"))("cj")
assert(#commands == 2 and commands[2].cwd == "/home/test")
assert(table.concat(output):find("/home/test\n", 1, true))
io, print = actualIO, actualPrint
print("remote_client: mock shell and output test passed")
