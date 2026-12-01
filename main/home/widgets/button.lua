
local ui = require("ocui")
local S = require("widgets.style")
local unicode = require("unicode")

local Button = ui.define("Button", {

    measure = function(node, constraints, ctx)
        local text = node.props.text or ""
        return unicode.wlen(text) + 4, 3
    end,

    paint = function(node, canvas, ctx)
        local w = canvas.width
        local h = canvas.height

        local bg, fg, border = S.resolve(node, ctx)

        S.frame(canvas, w, h, border, bg)

        if w < 3 or h < 3 then return end

        local text = node.props.text or ""
        local tw = canvas:measureText(text)

        local x = math.max(2, math.floor((w-tw)/2)+1)
        local y = math.floor((h+1)/2)

        local inner = canvas:clip({
            x = 2,
            y = 2,
            width = w-2,
            height = h-2,
        })

        inner:text(x, y, text, fg, bg)
    end,

    onEvent = function(event, node, ctx)
        if node.props.disabled then return end
        if event.target ~= node then return end

        local activate =
            (event.type == "touch" and event.button == 0)
            or
            (event.type == "key_down" and
                (event.code == 28 or event.code == 57))

        if activate then
            if node.props.onClick then
                node.props.onClick()
            end

            event:stopPropagation()
            node:invalidate()
        end
    end,
})

return function(props)
    local p = {}

    for k, v in pairs(props or {}) do
        p[k] = v
    end

    p.focusable = true

    return Button(p)
end
