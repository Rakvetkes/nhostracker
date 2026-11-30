
local ui = require("ocui")
local S = require("widgets.style")
local u = require("unicode")

local function expanded(node)
    if node.props.expanded ~= nil then
        return node.props.expanded
    end
    return node.state.expanded
end

local function toggle(node)
    local v = not expanded(node)

    node.state.expanded = v

    if node.props.onChange then
        node.props.onChange(v)
    end

    node:invalidate()
end

local Header = ui.define("CollapsibleHeader", {
    measure = function(node)
        return u.wlen(node.props.text or "") + 2, 1
    end,

    paint = function(node, c, ctx)
        local bg, fg, border = S.resolve(node, ctx)
        local arrow = node.props.expanded and "▼" or "▶"

        c:fill(1, 1, c.width, c.height, " ", fg, bg)
        c:text(1, 1, arrow, border, bg)
        c:text(3, 1, node.props.text or "", fg, bg)
    end,

    onEvent = function(e, node)
        if e.target ~= node then return end

        local activate =
            (e.type == "touch" and e.button == 0)
            or
            (e.type == "key_down" and
                (e.code == 28 or e.code == 57))

        if activate then
            node.props.onToggle()

            node:focus()
            e:preventDefault()
            e:stopPropagation()
        end
    end,
})

local Collapsible = ui.define("Collapsible", {
    create = function(node)
        return {
            expanded =
                node.props.defaultExpanded ~= false,
        }
    end,

    build = function(node)
        local p = node.props
        local open = expanded(node)

        return ui.column({}, {
            Header({
                key = "header",
                text = p.title or "",
                expanded = open,
                focusable = true,
                onToggle = function()
                    toggle(node)
                end,
            }),

            ui.column({
                key = "body",
                hidden = not open,
                layout = {
                    padding = {
                        left = p.indent or 2,
                    },
                    gap = p.gap or 0,
                },
            }, p.content),
        })
    end,
})

return function(props, children)
    local p = {}
    for k, v in pairs(props or {}) do p[k] = v end
    p.content = children or p.content
    return Collapsible(p)
end
