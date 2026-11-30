
local ui = require("ocui")
local S = require("widgets.style")
local unicode = require("unicode")

local function checked(node)
    if node.props.checked ~= nil then
        return node.props.checked
    end
    return node.state.checked
end

local Checkbox = ui.define("Checkbox", {
    create = function(node)
        return {
            checked = node.props.defaultChecked == true,
        }
    end,

    measure = function(node)
        return unicode.wlen(node.props.text or "") + 4, 1
    end,

    paint = function(node, c, ctx)
        local bg, fg, border = S.resolve(node, ctx)
        local mark = checked(node) and "x" or " "

        c:fill(1, 1, c.width, c.height, " ", fg, bg)
        c:text(1, 1, "[" .. mark .. "]", border, bg)
        c:text(5, 1, node.props.text or "", fg, bg)
    end,

    onEvent = function(e, node)
        if node.props.disabled or e.target ~= node then
            return
        end

        local activate =
            (e.type == "touch" and e.button == 0)
            or
            (e.type == "key_down" and
                (e.code == 28 or e.code == 57))

        if not activate then return end

        local value = not checked(node)

        node.state.checked = value

        if node.props.onChange then
            node.props.onChange(value)
        end

        e:preventDefault()
        e:stopPropagation()
        node:focus()
        node:invalidate()
    end,
})

return function(props)
    local p = {}
    for k, v in pairs(props or {}) do p[k] = v end
    p.focusable = true
    return Checkbox(p)
end
