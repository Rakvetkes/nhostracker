local Item = require("auto-requestor.resource.item")

local Fluid = {}

local function escapeNBT(value)
    return value
        :gsub("\\", "\\\\")
        :gsub('"', '\\"')
end

local function toItem(resource)
    return {
        kind = "item",
        name = "ae2fc:fluid_drop",
        damage = 0,
        nbt = '{Fluid:"'
            .. escapeNBT(resource.name)
            .. '"}',
    }
end

local function labelOf(stack)
    local label = stack
        and stack.fluidDrop
        and stack.fluidDrop.label

    if type(label) == "string"
        and label:match("%S") then

        return label
    end

    return nil
end

function Fluid.key(resource)
    return Item.key(toItem(resource))
end

function Fluid.stock(me, resource)
    return Item.stock(
        me,
        toItem(resource),
        labelOf
    )
end

function Fluid.stepBinding(me, state)
    return Item.stepBinding(
        me,
        state,
        toItem(state.resource),
        labelOf
    )
end

return Fluid