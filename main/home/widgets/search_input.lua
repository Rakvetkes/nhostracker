
local ui = require("ocui")
local TextInput = require("widgets.text_input")
local Button = require("widgets.button")

local function getValue(node)
    if node.props.value ~= nil then
        return tostring(node.props.value)
    end
    return node.state.value
end

local function submit(node, text)
    if node.state.timer then
        node.runtime:cancel(node.state.timer)
        node.state.timer = nil
    end

    if node.props.onSearch then
        node.props.onSearch(text)
    end
end

local function change(node, text)
    node.state.value = text

    if node.props.onChange then
        node.props.onChange(text)
    end

    if node.state.timer then
        node.runtime:cancel(node.state.timer)
    end

    node.state.timer = node:after(
        node.props.debounce or 0.2,
        function()
            node.state.timer = nil

            if node.props.onSearch then
                node.props.onSearch(text)
            end
        end
    )

    node:invalidate()
end

local SearchInput = ui.define("SearchInput", {
    create = function(node)
        return {
            value = node.props.defaultValue or "",
        }
    end,

    build = function(node)
        local text = getValue(node)

        return ui.row({
            layout = { gap = 1 },
        }, {
            TextInput({
                key = "input",
                value = text,
                placeholder =
                    node.props.placeholder or "Search...",
                layout = {
                    flexGrow = 1,
                    flexShrink = 1,
                    minWidth = 5,
                },
                onChange = function(v)
                    change(node, v)
                end,
                onSubmit = function(v)
                    submit(node, v)
                end,
            }),

            Button({
                key = "clear",
                text = "X",
                disabled = text == "",
                onClick = function()
                    change(node, "")
                    submit(node, "")
                end,
            }),
        })
    end,
})

return SearchInput
