local tty = require("tty")
local unicode = require("unicode")
local logger = require("system.logger")

local Console = {}

local function available()
    return io.stdin.tty
        and io.stdout.tty
        and tty.isAvailable()
end

local function pendingText()
    local entries, last, lost = logger.pending()

    local lines = {}

    if lost > 0 then
        lines[#lines + 1] = string.format(
            "[SYSLOG] %d earlier messages lost",
            lost
        )
    end

    for _, entry in ipairs(entries) do
        lines[#lines + 1] = logger.format(entry)
    end

    if #lines == 0 then
        return nil
    end

    return table.concat(lines, "\n") .. "\n", last
end

-- Called before printing a new shell prompt.
function Console.flush()
    if not available() then return end

    local output, last = pendingText()

    if not output then return end

    if tty.getCursor() > 1 then
        io.write("\n")
    end

    io.write(output)
    io.stdout:flush()

    logger.acknowledge(last)
end

-- Called while the shell is editing a command.
function Console.redraw(cursor, prompt)
    if not available() then return false end

    if type(prompt) ~= "string"
        or type(cursor.data) ~= "string"
        or type(cursor.index) ~= "number" then

        return false
    end

    local data = cursor.data
    local index = cursor.index

    -- Strip ANSI colour sequences for width calculation.
    local plainPrompt = prompt:gsub(
        "\27%[[%d;]*m", ""
    )

    if plainPrompt:find("%c") or data:find("%c") then
        return false
    end

    local width, height = tty.getViewport()
    local x, y = tty.getCursor()

    if not width or not height then
        return false
    end

    local promptWidth = unicode.wlen(plainPrompt)

    -- First version: single-line input only.
    if promptWidth + unicode.wlen(data) >= width
        or cursor.nowrap
        or (cursor.sy or 0) ~= 0 then

        return false
    end

    local expectedX = promptWidth
        + unicode.wlen(unicode.sub(data, 1, index))
        + 1

    if x ~= expectedX or y < 1 or y > height then
        return false
    end

    local output, last = pendingText()

    if not output then return true end

    -- Clear the current prompt and command.
    tty.setCursor(1, y)
    cursor:echo("\27[2K")

    -- Print pending logs.
    cursor:echo(output)

    -- Restore the prompt and complete command.
    cursor.sy = 0
    cursor.tails = {}

    cursor:echo(prompt .. data)

    local _, newY = tty.getCursor()

    -- Restore the original editing position.
    tty.setCursor(expectedX, newY)

    logger.acknowledge(last)

    return true
end

return Console