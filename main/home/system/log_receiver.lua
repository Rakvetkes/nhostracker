local bus = require("system.bus")
local logger = require("system.logger")
local Receiver = {}
local subscription
local received, rejected = 0, 0
local levels = {DEBUG = true, INFO = true, WARN = true, ERROR = true}

function Receiver.start()
    if subscription then return nil, "Already running" end
    if not bus.isRunning() then return nil, "Bus not running" end
    if not logger.isRunning() then return nil, "Logger not running" end
    subscription = bus.on("log.write", function(peer, data)
        if type(data) ~= "table" or not levels[data.level]
            or type(data.source) ~= "string" or #data.source > 80
            or type(data.message) ~= "string" or #data.message > 2048 then
            rejected = rejected + 1
            return
        end
        -- The receiver's clock supplies the log timestamp.
        if logger.write(data.level, peer .. "/" .. data.source, data.message) then
            received = received + 1
        else rejected = rejected + 1 end
    end)
    return true
end
function Receiver.stop()
    if subscription then bus.off(subscription); subscription = nil end
    return true
end
function Receiver.status()
    return {running = subscription ~= nil, bus = bus.isRunning(),
        logger = logger.isRunning(), received = received, rejected = rejected}
end
return Receiver
