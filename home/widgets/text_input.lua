
local ui = require("ocui")
local S = require("widgets.style")
local u = require("unicode")
local keyboard = require("keyboard")

local function value(node)
    if node.props.value ~= nil then
        return tostring(node.props.value)
    end
    return node.state.value
end

local function clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v))
end

local function sub(text, a, b)
    if b and b < a then return "" end
    if b then return u.sub(text, a, b) end
    return u.sub(text, a)
end

local function width(text)
    return u.wlen(text)
end

local function cursor(node, text)
    return clamp(node.state.cursor, 0, u.len(text))
end

-- Selection uses two insertion positions.
local function selection(node, text)
    local pos = cursor(node, text)
    local anchor = node.state.anchor

    if anchor == nil then return pos, pos end

    anchor = clamp(anchor, 0, u.len(text))

    return math.min(anchor, pos),
           math.max(anchor, pos)
end

local function window(text, pos, available)
    local first = 0

    while first < pos and
        width(sub(text, first + 1, pos)) >= available do

        first = first + 1
    end

    return first
end

local function move(node, pos, extend)
    local text = value(node)
    local old = cursor(node, text)

    if extend then
        if node.state.anchor == nil then
            node.state.anchor = old
        end
    else
        node.state.anchor = nil
    end

    node.state.cursor = clamp(pos, 0, u.len(text))
    node:invalidate()
end

local function change(node, text, pos)
    local p = node.props

    if p.numeric and not text:match("^%d*$") then
        return false
    end

    if p.maxLength and u.len(text) > p.maxLength then
        return false
    end

    if p.validate and not p.validate(text) then
        return false
    end

    node.state.value = text
    node.state.cursor = pos
    node.state.anchor = nil

    if p.onChange then
        p.onChange(text)
    end

    node:invalidate()
    return true
end

local function replaceSelection(node, replacement)
    local text = value(node)
    local a, b = selection(node, text)

    return change(node,
        sub(text, 1, a) ..
        replacement ..
        sub(text, b + 1),
        a + u.len(replacement)
    )
end

local function insert(node, text)
    text = text:gsub("[%z\1-\31\127]", "")

    if text == "" then return end

    replaceSelection(node, text)
end

local function erase(node, backwards)
    local text = value(node)
    local a, b = selection(node, text)

    if a ~= b then
        replaceSelection(node, "")
        return
    end

    local pos = cursor(node, text)

    if backwards and pos > 0 then
        change(node,
            sub(text, 1, pos - 1) ..
            sub(text, pos + 1),
            pos - 1
        )

    elseif not backwards and pos < u.len(text) then
        change(node,
            sub(text, 1, pos) ..
            sub(text, pos + 2),
            pos
        )
    end
end


local function clipboardFor(node)
    if node.props.clipboard ~= nil then
        return node.props.clipboard
    end

    local ok, service = pcall(
        require, "system.clipboard"
    )

    if ok then return service end
    return nil
end

local function copySelection(node, cut)
    local service = clipboardFor(node)
    if not service then return end

    local text = value(node)
    local a, b = selection(node, text)

    if a == b then return end

    local selected = sub(text, a + 1, b)

    if service.set(selected) and cut then
        replaceSelection(node, "")
    end
end

local function pasteSelection(node)
    local service = clipboardFor(node)
    if not service then return end

    local text = service.get()

    if text then
        insert(node, text)
    end
end


local TextInput = ui.define("TextInput", {

    create = function(node)
        local text = tostring(
            node.props.value or
            node.props.defaultValue or ""
        )

        return {
            value = text,
            cursor = u.len(text),
            anchor = nil,
        }
    end,

    update = function(node)
        -- Handle externally controlled value changes.
        if node.props.value == nil then return end

        local text = tostring(node.props.value)

        if text ~= node.state.value then
            node.state.value = text
            node.state.cursor = u.len(text)
            node.state.anchor = nil
        end
    end,

    measure = function()
        return 20, 3
    end,

    paint = function(node, c, ctx)
        local bg, fg, border = S.resolve(node, ctx)
        local w, h = c.width, c.height

        S.frame(c, w, h, border, bg)

        if w < 5 or h < 3 then return end

        local text = value(node)
        local pos = cursor(node, text)
        local available = w - 4
        local first = window(text, pos, available)
        local y = math.floor((h + 1) / 2)
        local focused = S.focused(node)

        local inner = c:clip({
            x = 3,
            y = 2,
            width = available,
            height = h - 2,
        })

        -- Placeholder.
        if text == "" and not focused then
            inner:text(
                3, y,
                node.props.placeholder or "",
                S.get(ctx, "muted"), bg
            )
            return
        end

        -- Normal text.
        inner:text(
            3, y,
            sub(text, first + 1),
            fg, bg
        )

        if not focused or node.props.disabled then
            return
        end

        local a, b = selection(node, text)

        -- Highlight the selected range.
        if a ~= b then
            local start = math.max(a, first)

            if b > start then
                local x = 3 + width(
                    sub(text, first + 1, start)
                )

                inner:text(
                    x, y,
                    sub(text, start + 1, b),
                    bg, S.get(ctx, "accent")
                )
            end
        end

        -- Block cursor when there is no selection.
        if a == b then
            local x = 3 + width(
                sub(text, first + 1, pos)
            )

            local ch = sub(text, pos + 1, pos + 1)

            if ch == "" or
               width(ch) > 3 + available - x then
                ch = " "
            end

            inner:text(x, y, ch, bg, fg)
        end
    end,

    onEvent = function(e, node)
        if node.props.disabled or e.target ~= node then
            return
        end

        local text = value(node)
        local pos = cursor(node, text)
        local len = u.len(text)

        if e.type == "touch" and e.button == 0 then
            local available = math.max(
                1, node.bounds.width - 4
            )

            local first = window(text, pos, available)
            local target = math.max(0, e.localX - 3)
            local p = first
            local cells = 0

            while p < len do
                local cw = width(sub(text, p + 1, p + 1))

                if cells + cw > target then break end

                cells = cells + cw
                p = p + 1
            end

            move(node, p, e.shift)
            node:focus()

            e:stopPropagation()
            return
        end

        -- Clipboard supplied by the Minecraft client.
        if e.type == "clipboard" then
            insert(node, e.text or "")
            e:stopPropagation()
            return
        end

        if e.type ~= "key_down" then return end

        local code = e.code
        local ctrl = keyboard.isControlDown()
        local shift = e.shift
        local a, b = selection(node, text)

        -- Clipboard shortcuts.
        if ctrl and code == 30 then       -- Ctrl+A
            node.state.anchor = 0
            node.state.cursor = len

        elseif ctrl and code == 210 then  -- Ctrl+Insert
            copySelection(node, false)

        elseif ctrl and code == 45 then   -- Ctrl+X
            copySelection(node, true)

        elseif ctrl and code == 47 then   -- Ctrl+V
            pasteSelection(node)

        elseif code == 203 then           -- Left
            if not shift and a ~= b then
                move(node, a, false)
            else
                move(node, pos - 1, shift)
            end

        elseif code == 205 then           -- Right
            if not shift and a ~= b then
                move(node, b, false)
            else
                move(node, pos + 1, shift)
            end

        elseif code == 199 then           -- Home
            move(node, 0, shift)

        elseif code == 207 then           -- End
            move(node, len, shift)

        elseif code == 14 then            -- Backspace
            erase(node, true)

        elseif code == 211 then           -- Delete
            erase(node, false)

        elseif code == 28 then            -- Enter
            if node.props.onSubmit then
                node.props.onSubmit(text)
            end

        elseif code == 15 then            -- Tab
            return

        elseif not ctrl and e.char and
               not keyboard.isControl(e.char) then

            insert(node, u.char(e.char))

        else
            return
        end

        e:preventDefault()
        e:stopPropagation()
        node:invalidate()
    end,
})

return function(props)
    local p = {}
    for k, v in pairs(props or {}) do p[k] = v end
    p.focusable = true
    return TextInput(p)
end
