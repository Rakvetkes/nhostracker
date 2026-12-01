if not package.path:find("/home/?.lua", 1, true) then
    package.path = "/home/?.lua;" .. package.path
end
local logger = require("system.remote_logger")
local args = {...}
local ok, err = logger.get("Test").info(table.concat(args, " "))
print(ok and "Log submitted (not acknowledged)" or tostring(err))
