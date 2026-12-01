
local ui = require("ocui")
local S = require("widgets.style")

local function options(node)
    return node.props.options or {}
end

local function optionValue(item)
    if type(item) == "table" then
        return item.value
    end
    return item
end

local function optionLabel(item)
    if type(item) == "table" then
        return tostring(item.label or item.value)
    end
    return tostring(item)
end

local function getValue(node)
    if node.props.value ~= nil then
        return node.props.value
    end
    return node.state.value
end

local function getIndex(node)
    local v = getValue(node)

    for i, item in ipairs(options(node)) do
        if optionValue(item) == v then
            return i
        end
    end

    return 0
end

local function setOpen(node, open)
    node.state.open = open

    if open then
        node.state.cursor = math.max(1, getIndex(node))
    end

    node:invalidate()
end

local function choose(node, index)
    local item = options(node)[index]
    if item == nil then return end

    local v = optionValue(item)

    node.state.value = v
    node.state.open = false

    if node.props.onChange then
        node.props.onChange(v, item)
    end

    node:invalidate()
end

local function visibleCount(node, height)
    return math.max(0, math.min(
        node.props.maxVisible or 6,
        #options(node),
        height - 4
    ))
end

local function firstIndex(node, visible)
    local cursor = node.state.cursor

    return math.max(1, math.min(
        cursor - visible + 1,
        math.max(1, #options(node) - visible + 1)
    ))
end

local Select = ui.define("Select", {
    create = function(node)
        local p = node.props
        local v = p.value

        if v == nil then v = p.defaultValue end

        if v == nil and options(node)[1] then
            v = optionValue(options(node)[1])
        end

        return {
            value = v,
            open = false,
            cursor = 1,
        }
    end,

    measure = function(node)
        local height = 3

        if node.state.open then
            height = 4 + math.min(
                node.props.maxVisible or 6,
                #options(node)
            )
        end

        return 22, height
    end,

    paint = function(node, c, ctx)
        local w, h = c.width, c.height
        local bg, fg, border = S.resolve(node, ctx)

        S.frame(c, w, h, border, bg)

        if w < 6 or h < 3 then return end

        local list = options(node)
        local selected = list[getIndex(node)]

        local label = selected ~= nil and
            optionLabel(selected) or
            node.props.placeholder or "Select..."

        local header = c:clip({
            x = 3,
            y = 2,
            width = w - 5,
            height = 1,
        })

        header:text(3, 2, label, fg, bg)

        c:text(
            w - 2, 2,
            node.state.open and "▲" or "▼",
            border, bg
        )

        if not node.state.open or h < 5 then return end

        c:set(1, 3, "├", border, bg)
        c:set(w, 3, "┤", border, bg)
        c:fill(2, 3, w - 2, 1, "─", border, bg)

        local visible = visibleCount(node, h)
        local first = firstIndex(node, visible)

        for i = 1, visible do
            local index = first + i - 1
            local item = list[index]
            local y = i + 3

            if item == nil then break end

            local active = index == node.state.cursor
            local rowBg = active and
                S.get(ctx, "selected") or bg

            local row = c:clip({
                x = 2,
                y = y,
                width = w - 2,
                height = 1,
            })

            row:fill(2, y, w - 2, 1, " ", fg, rowBg)

            local mark =
                index == getIndex(node) and "x " or "  "

            row:text(
                2, y,
                mark .. optionLabel(item),
                fg, rowBg
            )
        end
    end,

    onEvent = function(e, node)
        if e.target ~= node then return end

        local s = node.state
        local list = options(node)

        if e.type == "blur" then
            if s.open then setOpen(node, false) end
            return
        end

        if e.type == "touch" and e.button == 0 then
            local y = math.floor(e.localY)

            if y <= 3 then
                if #list > 0 then
                    setOpen(node, not s.open)
                end

            elseif s.open then
                local visible = visibleCount(
                    node, node.bounds.height
                )

                if y >= 4 and y < 4 + visible then
                    choose(node,
                        firstIndex(node, visible) + y - 4
                    )
                end
            end

            node:focus()
            e:preventDefault()
            e:stopPropagation()
            return
        end

        if e.type == "scroll" and s.open then
            s.cursor = math.max(1, math.min(
                #list, s.cursor - e.direction
            ))
            node:invalidate()
            e:stopPropagation()
            return
        end

        if e.type ~= "key_down" then return end

        local code = e.code

        if code == 15 then             -- Tab
            setOpen(node, false)
            return

        elseif code == 1 then          -- Escape
            if not s.open then return end
            setOpen(node, false)

        elseif code == 28 or code == 57 then
            if s.open then
                choose(node, s.cursor)
            elseif #list > 0 then
                setOpen(node, true)
            end

        elseif code == 200 or code == 208 then
            if #list == 0 then return end

            if not s.open then
                setOpen(node, true)
            else
                local delta = code == 200 and -1 or 1

                s.cursor = math.max(1, math.min(
                    #list, s.cursor + delta
                ))

                node:invalidate()
            end

        else
            return
        end

        e:preventDefault()
        e:stopPropagation()
    end,
})

return function(props)
    local p = {}
    for k, v in pairs(props or {}) do p[k] = v end
    p.focusable = true
    return Select(p)
end
