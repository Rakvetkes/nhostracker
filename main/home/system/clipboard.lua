
local Clipboard = {}

local running = false
local content = nil

function Clipboard.start()
    if running then
        return false
    end

    running = true
    return true
end

function Clipboard.stop()
    running = false
    content = nil
end

function Clipboard.isRunning()
    return running
end

function Clipboard.set(text)
    if not running then
        return nil, "Clipboard service unavailable"
    end

    if type(text) ~= "string" then
        return nil, "Expected a string"
    end

    content = text
    return true
end

function Clipboard.get()
    if not running then
        return nil, "Clipboard service unavailable"
    end

    return content
end

function Clipboard.clear()
    if not running then
        return nil, "Clipboard service unavailable"
    end

    content = nil
    return true
end

return Clipboard
