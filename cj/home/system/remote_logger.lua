local bus = require("system.bus")
local Logger = {}
local sent, failed = 0, 0

function Logger.get(source)
    local log = {}
    for _, level in ipairs({"DEBUG", "INFO", "WARN", "ERROR"}) do
        local name = level
        log[name:lower()] = function(message)
            -- Logging must never stop the janitor. No retry or acknowledgement in v1.
            local ok, result, err = pcall(bus.emit, "main", "log.write", {
                level = name, source = source, message = tostring(message):sub(1, 2048),
            })
            if ok and result then sent = sent + 1; return true end
            failed = failed + 1
            return nil, ok and err or tostring(result)
        end
    end
    return log
end
function Logger.status() return {sent = sent, failed = failed} end
return Logger
