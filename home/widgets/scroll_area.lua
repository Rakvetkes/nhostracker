
local ui = require("ocui")
local SB = require("widgets.scrollbar")

local function getOffset(node)
    if node.props.offset ~= nil then
        return node.props.offset
    end
    return node.state.offset
end

local function setOffset(node, value)
    local height = node.bounds and
        node.bounds.height or node.state.viewport

    local maximum = math.max(
        0, node.props.contentHeight - height
    )

    local nextValue = SB.clamp(
        math.floor(value), 0, maximum
    )

    if nextValue == getOffset(node) then
        return false
    end

    node.state.offset = nextValue

    if node.props.onScroll then
        node.props.onScroll(nextValue)
    end

    node:invalidate()
    return true
end

local ScrollArea = ui.define("ScrollArea", {
    create = function(node)
        return {
            offset = node.props.defaultOffset or 0,
            viewport =
                (node.props.layout or {}).height or 1,
        }
    end,

    build = function(node)
        local p = node.props
        local total = p.contentHeight
        local visible = node.state.viewport

        local offset = SB.clamp(
            getOffset(node),
            0, math.max(0, total - visible)
        )

        return ui.row({
            layout = { gap = 1 },
        }, {
            ui.stack({
                key = "viewport",
                layout = {
                    flexGrow = 1,
                    flexShrink = 1,
                    align = "stretch",
                },
                pointerEvents = "children",
            }, {
                ui.column({
                    key = "content",
                    layout = {
                        height = total,
                        y = -offset,
                        gap = p.gap or 0,
                        align = "stretch",
                    },
                }, p.content),
            }),

            SB.Widget({
                key = "scrollbar",
                layout = { width = 1 },
                total = total,
                visible = visible,
                value = offset,
                onChange = function(v)
                    setOffset(node, v)
                end,
            }),
        })
    end,

    paint = function(node, c)
        -- Actual viewport size is available after layout.
        -- Synchronise it before the next frame.
        if node.state.viewport ~= c.height and
            not node.state.pending then

            node.state.pending = true

            node:after(0, function()
                node.state.pending = false

                if node.bounds then
                    node.state.viewport =
                        node.bounds.height

                    local maximum = math.max(
                        0,
                        node.props.contentHeight -
                        node.state.viewport
                    )

                    if getOffset(node) > maximum then
                        setOffset(node, maximum)
                    end
                end

                node:invalidate()
            end)
        end
    end,

    onEvent = function(e, node)
        if e.type ~= "scroll" then return end

        local step = node.props.scrollStep or 3

        local changed = setOffset(
            node,
            getOffset(node) - e.direction * step
        )

        if changed then
            e:stopPropagation()
        end
    end,
})

return function(props, children)
    local p = {}
    for k, v in pairs(props or {}) do p[k] = v end

    p.content = children or p.content

    assert(
        type(p.contentHeight) == "number" and
        p.contentHeight >= 0 and
        p.contentHeight % 1 == 0,
        "ScrollArea requires integer contentHeight"
    )

    return ScrollArea(p)
end
