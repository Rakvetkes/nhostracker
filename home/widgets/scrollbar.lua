
local ui = require("ocui")
local S = require("widgets.style")
local M = {}

function M.clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v))
end

function M.metrics(total, visible, value, length)
    if length <= 0 then return 0, 0, 0 end

    local maximum = math.max(0, total - visible)

    if maximum == 0 then
        return 0, length, 0
    end

    local thumb = M.clamp(
        math.floor(length * visible / total + 0.5),
        1, length
    )

    local top = math.floor(
        (length - thumb) *
        M.clamp(value, 0, maximum) / maximum + 0.5
    )

    return top, thumb, maximum
end

function M.fromPosition(pos, grab, length,
                        total, visible)
    local _, thumb, maximum =
        M.metrics(total, visible, 0, length)

    local travel = length - thumb

    if travel <= 0 then return 0 end

    local fraction = M.clamp(
        (pos - grab) / travel, 0, 1
    )

    return math.floor(fraction * maximum + 0.5)
end

function M.paint(c, x, y, length,
                 total, visible, value, ctx, bg)
    if length <= 0 then return end

    local top, thumb, maximum =
        M.metrics(total, visible, value, length)

    local track = S.get(ctx, "border")
    local fg = S.get(ctx, "muted")

    c:fill(x, y, 1, length, "│", track, bg)

    if maximum > 0 then
        c:fill(x, y + top, 1, thumb, "█", fg, bg)
    end
end

local function move(node, position, grab)
    local p = node.props

    local value = M.fromPosition(
        position, grab, node.bounds.height,
        p.total or 0,
        p.visible or 0
    )

    if p.onChange then p.onChange(value) end
    node:invalidate()
end

M.Widget = ui.define("Scrollbar", {
    create = function()
        return { grab = nil }
    end,

    measure = function()
        return 1, 1
    end,

    paint = function(node, c, ctx)
        local p = node.props

        M.paint(c, 1, 1, c.height,
            p.total or 0,
            p.visible or 0,
            p.value or 0,
            ctx,
            S.get(ctx, "background")
        )
    end,

    onEvent = function(e, node)
        if e.target ~= node then return end

        local p = node.props
        local length = node.bounds.height

        local top, thumb, maximum = M.metrics(
            p.total or 0,
            p.visible or 0,
            p.value or 0,
            length
        )

        if maximum == 0 then return end

        if e.type == "touch" and e.button == 0 then
            local pos = math.floor(e.localY) - 1

            if pos >= top and pos < top + thumb then
                node.state.grab = pos - top
            else
                node.state.grab = math.floor(thumb / 2)
                move(node, pos, node.state.grab)
            end

            node.state.player = e.player

            e:capturePointer()
            e:preventDefault()
            e:stopPropagation()

        elseif e.type == "drag" and
               node.state.grab ~= nil and
               e.player == node.state.player then

            move(node, math.floor(e.localY) - 1,
                 node.state.grab)

            e:stopPropagation()

        elseif e.type == "drop" and
               node.state.grab ~= nil and
               e.player == node.state.player then

            node.state.grab = nil
            node.state.player = nil

            e:releasePointer()
            e:stopPropagation()
        end
    end,
})

return M
