
local ui = require("ocui")
local S = require("widgets.style")
local SB = require("widgets.scrollbar")

local function items(node)
    return node.props.items or {}
end

local function selected(node)
    local p = node.props

    if p.selected ~= nil then
        return p.selected
    end

    return node.state.selected
end

local function viewport(node)
    return math.max(0, node.bounds.height - 2)
end

local function offset(node)
    return SB.clamp(
        node.state.offset,
        0,
        math.max(0, #items(node) - viewport(node))
    )
end

local function scroll(node, value)
    node.state.offset = SB.clamp(
        math.floor(value),
        0,
        math.max(0, #items(node) - viewport(node))
    )

    node:invalidate()
end

local function selectItem(node, index)
    local list = items(node)

    if index < 1 or index > #list then return end

    node.state.selected = index

    local first = offset(node)
    local visible = viewport(node)

    if index <= first then
        scroll(node, index - 1)
    elseif index > first + visible then
        scroll(node, index - visible)
    end

    if node.props.onChange then
        node.props.onChange(index, list[index])
    end

    node:invalidate()
end

local function defaultLabel(item)
    if type(item) == "table" then
        return tostring(item.label or item.name or item)
    end
    return tostring(item)
end

local ListView = ui.define("ListView", {
    create = function(node)
        return {
            selected = node.props.defaultSelected or 0,
            offset = 0,
        }
    end,

    measure = function()
        return 24, 10
    end,

    paint = function(node, c, ctx)
        local w, h = c.width, c.height
        local bg, fg, border = S.resolve(node, ctx)

        S.frame(c, w, h, border, bg)

        if w < 5 or h < 3 then return end

        local list = items(node)
        local first = offset(node)
        local visible = h - 2
        local rowWidth = w - 3

        for i = 1, visible do
            local index = first + i
            local item = list[index]

            if item == nil then break end

            local active = index == selected(node)

            local rowBg = active and
                S.get(ctx, "selected") or bg

            local y = i + 1

            local row = c:clip({
                x = 2,
                y = y,
                width = rowWidth,
                height = 1,
            })

            row:fill(
                2, y, rowWidth, 1,
                " ", fg, rowBg
            )

            if node.props.renderRow then
                node.props.renderRow(
                    row, item,
                    2, y, rowWidth,
                    active, ctx
                )
            else
                local label = node.props.getLabel or
                    defaultLabel

                row:text(
                    2, y,
                    (active and "> " or "  ") ..
                    label(item),
                    fg, rowBg
                )
            end
        end

        SB.paint(
            c, w - 1, 2, visible,
            #list, visible, first, ctx, bg
        )
    end,

    onEvent = function(e, node)
        if e.target ~= node then return end

        local list = items(node)
        local first = offset(node)
        local visible = viewport(node)

        if e.type == "scroll" then
            scroll(node, first - e.direction * 3)
            e:stopPropagation()
            return
        end

        if e.type == "touch" and e.button == 0 then
            local y = math.floor(e.localY) - 2

            if y >= 0 and y < visible then
                if e.localX >= node.bounds.width - 1
                    and e.localX < node.bounds.width then

                    local _, thumb = SB.metrics(
                        #list, visible, first, visible
                    )

                    scroll(node, SB.fromPosition(
                        y, math.floor(thumb / 2),
                        visible, #list, visible
                    ))
                else
                    selectItem(node, first + y + 1)
                end
            end

            node:focus()
            e:stopPropagation()
            return
        end

        if e.type ~= "key_down" then return end

        local index = selected(node)
        local code = e.code

        if code == 200 then         -- Up
            index = math.max(1, index - 1)
        elseif code == 208 then     -- Down
            index = math.min(#list, index + 1)
        elseif code == 199 then     -- Home
            index = 1
        elseif code == 207 then     -- End
            index = #list
        elseif code == 201 then     -- Page Up
            index = math.max(1, index - visible)
        elseif code == 209 then     -- Page Down
            index = math.min(#list, index + visible)
        elseif code == 28 then      -- Enter
            if list[index] and node.props.onActivate then
                node.props.onActivate(list[index], index)
            end

            e:stopPropagation()
            return
        else
            return
        end

        selectItem(node, index)
        e:preventDefault()
        e:stopPropagation()
    end,
})

return function(props)
    local p = {}
    for k, v in pairs(props or {}) do p[k] = v end
    p.focusable = true
    return ListView(p)
end
