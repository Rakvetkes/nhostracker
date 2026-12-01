if not package.path:find("/home/?.lua", 1, true) then
    package.path = "/home/?.lua;" .. package.path
end
local bus = require("system.bus")
local computer = require("computer")
local args = {...}
local peer = args[1]
local cwd = "/home"
local function usage()
    print("remote <peer>                 -- line-based shell")
    print('remote <peer> exec "command"  -- one command')
end
if not peer or peer == "--help" then usage(); return end
if not bus.isRunning() then io.stderr:write("Bus is not running\n"); return 1 end

local function request(method, data)
    return bus.call(peer, "remote." .. method, data, 15)
end
local function stream(id, name, size, target)
    local offset, chunks = 0, {}
    while offset < size do
        local page, err = request("read", {id = id, stream = name, offset = offset})
        if not page then return nil, err end
        if type(page.data) ~= "string" or #page.data == 0 or #page.data > size - offset then
            return nil, "Invalid output page"
        end
        chunks[#chunks + 1] = page.data
        offset = offset + #page.data
    end
    -- Reassemble before writing: a UTF-8 character can span wire pages.
    target:write(table.concat(chunks))
    target:flush()
    return true
end
local function run(command)
    local start, err = request("exec", {command = command, cwd = cwd})
    if not start then
        io.stderr:write(tostring(err), " (execution may have started; no automatic retry)\n")
        return 1
    end
    local deadline = computer.uptime() + 120
    local result
    repeat
        result, err = request("status", {id = start.id})
        if not result then io.stderr:write(tostring(err), "\n"); return 1 end
        if not result.done then
            if computer.uptime() >= deadline then
                io.stderr:write("Wait timed out; command may still be running\n")
                return 1
            end
            os.sleep(0.5)
        end
    until result.done
    cwd = result.cwd or cwd
    local ok
    ok, err = stream(start.id, "stdout", result.stdout, io.stdout)
    if not ok then io.stderr:write(tostring(err), "\n"); return 1 end
    ok, err = stream(start.id, "stderr", result.stderr, io.stderr)
    if not ok then io.stderr:write(tostring(err), "\n"); return 1 end
    if result.truncated then io.stderr:write("[remote output truncated]\n") end
    if result.error then io.stderr:write(result.error, "\n") end
    return result.code or 1
end

if args[2] == "exec" and #args == 3 then return run(args[3]) end
if #args ~= 1 then usage(); return 1 end
print("Remote shell: " .. peer .. " (no interactive TTY; exit to disconnect)")
while true do
    io.write(peer, ":", cwd, " # ")
    io.flush()
    local line = io.read()
    if line == nil then break end
    line = line:match("^%s*(.-)%s*$")
    if line == "exit" then break end
    if line ~= "" then
        local code = run(line)
        if code ~= 0 then print("[exit " .. tostring(code) .. "]") end
    end
end
