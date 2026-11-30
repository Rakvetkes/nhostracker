local DisplayName = {}

local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

-- Read a direct child of an NBT compound.
-- Ignore commas and braces inside quoted strings
-- and nested compounds or lists.

local function field(compound, key)
    if type(compound) ~= "string" then
        return nil
    end

    local s = trim(compound)

    if s:sub(1, 1) ~= "{"
        or s:sub(-1) ~= "}" then
        return nil
    end

    local stack = {}
    local quoted = false
    local escaped = false
    local start = 2
    local result

    local function readEntry(finish)
        local entry = s:sub(start, finish)

        local value = entry:match(
            '^%s*"' .. key .. '"%s*:%s*(.-)%s*$'
        ) or entry:match(
            "^%s*" .. key .. "%s*:%s*(.-)%s*$"
        )

        if value ~= nil then
            result = value
        end
    end

    for i = 2, #s - 1 do
        local c = s:sub(i, i)

        if quoted then
            if escaped then
                escaped = false
            elseif c == "\\" then
                escaped = true
            elseif c == '"' then
                quoted = false
            end

        elseif c == '"' then
            quoted = true

        elseif c == "{" or c == "[" then
            stack[#stack + 1] = c

        elseif c == "}" or c == "]" then
            local expected =
                c == "}" and "{" or "["

            if stack[#stack] ~= expected then
                return nil
            end

            stack[#stack] = nil

        elseif c == "," and #stack == 0 then
            readEntry(i - 1)
            start = i + 1
        end
    end

    if quoted or #stack ~= 0 then
        return nil
    end

    readEntry(#s - 1)

    return result
end

local function decodeName(value)
    if not value then return nil end

    if value:sub(1, 1) ~= '"' then
        -- Conservative support for unquoted strings.
        if value:match("^[%a_][%w_ .%-]*$")
            and value:lower() ~= "true"
            and value:lower() ~= "false" then

            return value
        end

        return nil
    end

    if value:sub(-1) ~= '"' then
        return nil
    end

    local chars = {}
    local i = 2

    while i < #value do
        local c = value:sub(i, i)

        if c == "\\" then
            i = i + 1

            if i >= #value then return nil end

            c = value:sub(i, i)

            if c ~= "\\" and c ~= '"' then
                return nil
            end

        elseif c == '"' then
            return nil
        end

        chars[#chars + 1] = c
        i = i + 1
    end

    local name = table.concat(chars)

    return name ~= "" and name or nil
end

function DisplayName.fromNBT(nbt)
    local display = field(nbt, "display")
    local name = field(display, "Name")

    return decodeName(name)
end

return DisplayName