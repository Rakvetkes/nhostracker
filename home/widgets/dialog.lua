
local ui = require("ocui")
local S = require("widgets.style")
local Button = require("widgets.button")
local u = require("unicode")

local function collect(node, out)
    if not node.alive or
       node.props.hidden or
       node.props.disabled then
        return
    end

    if node.props.focusable then
        out[#out + 1] = node
    end

    for _, child in ipairs(node.children) do
        collect(child, out)
    end
end

local function focusables(node)
    local result = {}

    for _, child in ipairs(node.children) do
        collect(child, result)
    end

    return result
end

local function close(node)
    if node.props.onClose then
        node.props.onClose()
    end
end

local Dialog = ui.define("Dialog", {
    mount = function(node)
        node:after(0, function()
            local list = focusables(node)

            for _, child in ipairs(list) do
                if child:focus() then return end
            end

            node:focus()
        end)
    end,

    build = function(node)
        local p = node.props

        return ui.column({
            key = "panel",

            layout = {
                width = p.width or 44,
                padding = {
                    top = 1,
                    bottom = 1,
                    left = 2,
                    right = 2,
                },
                gap = 1,
            },

            paint = function(_, c, ctx)
                S.frame(c, c.width, c.height,
                    S.get(ctx, "border.focus"),
                    S.get(ctx, "surface")
                )
            end,
        }, {
            ui.row({
                layout = {
                    align = "center",
                    gap = 1,
                },
            }, {
                ui.node({
                    layout = {
                        flexGrow = 1,
                        flexShrink = 1,
                    },

                    measure = function()
                        return u.wlen(p.title or ""), 1
                    end,

                    paint = function(_, c, ctx)
                        c:text(1, 1, p.title or "",
                            S.get(ctx, "foreground"),
                            S.get(ctx, "surface")
                        )
                    end,
                }),

                Button({
                    key = "close",
                    text = "X",
                    onClick = function()
                        close(node)
                    end,
                }),
            }),

            ui.column({
                key = "body",
                layout = { gap = 1 },
            }, p.content),
        })
    end,

    paint = function(node, c, ctx)
        -- Optional opaque backdrop.
        -- Canvas does not support transparency.
        if node.props.backdrop then
            c:fill(
                1, 1, c.width, c.height,
                " ",
                S.get(ctx, "foreground"),
                S.get(ctx, "background")
            )
        end
    end,

    onCapture = function(e, node)
        if e.type ~= "key_down" then return end

        if e.code == 1 then
            close(node)
            e:preventDefault()
            e:stopPropagation()
            return
        end

        if e.code ~= 15 then return end

        local list = focusables(node)
        local n = #list

        if n == 0 then
            node:focus()
        else
            local current = node.runtime.events:getFocus()
            local index = 0

            for i, child in ipairs(list) do
                if child == current then
                    index = i
                    break
                end
            end

            if e.shift then
                index = index == 0 and n or
                    ((index - 2) % n) + 1
            else
                index = (index % n) + 1
            end

            local step = e.shift and -1 or 1

            for _ = 1, n do
                if list[index]:focus() then break end
                index = ((index - 1 + step) % n) + 1
            end
        end

        e:preventDefault()
        e:stopPropagation()
    end,

    onEvent = function(e, node)
        if e.type == "touch" and e.target == node then
            if node.props.closeOnBackdrop then
                close(node)
            end

            e:preventDefault()
        end

        -- Do not bubble modal input into the application.
        if e.type == "touch" or
           e.type == "drag" or
           e.type == "drop" or
           e.type == "scroll" or
           e.type == "key_down" or
           e.type == "key_up" or
           e.type == "clipboard" then

            e:stopPropagation()
        end
    end,
})

return function(props, children)
    local p = {}
    for k, v in pairs(props or {}) do p[k] = v end

    if p.open == false then return false end

    p.content = children or p.content
    p.focusable = true
    p.layout = {
        direction = "stack",
        align = "center",
    }

    return Dialog(p)
end
