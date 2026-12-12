local Item = {}

function Item.key(resource)
    return #resource.name .. ":" .. resource.name
        .. ":" .. string.format("%d", resource.damage)
        .. ":" .. (resource.nbt or "")
end

function Item.lookup(me, resource)
    local stack, err

    if resource.nbt ~= nil then
        stack, err = me.getItemInNetwork(
            resource.name,
            resource.damage,
            resource.nbt
        )
    else
        stack, err = me.getItemInNetwork(
            resource.name,
            resource.damage
        )
    end

    if not stack and err then
        error(err)
    end

    return stack
end

function Item.label(stack)
    if not stack then return nil end

    local label = stack.label

    if type(label) == "string"
        and label:match("%S") then

        return label
    end

    return nil
end

function Item.stock(me, resource, labelOf)
    local stack = Item.lookup(me, resource)

    if not stack then
        return 0, nil
    end

    assert(type(stack.size) == "number",
        "Invalid stock size")

    return stack.size,
        (labelOf or Item.label)(stack)
end

function Item.matches(a, b)
    if a.name ~= b.name
        or a.damage ~= b.damage then
        return false
    end

    if a.hasTag == false
        and b.hasTag == false then
        return true
    end

    if a.hasTag == true
        and b.hasTag == true then

        return type(a.tag) == "string"
            and type(b.tag) == "string"
            and a.tag == b.tag
    end

    return false
end

function Item.stepBinding(
    me, state, resource, labelOf
)
    resource = resource or state.resource
    labelOf = labelOf or Item.label

    if state.stage == "lookup" then
        local stack = Item.lookup(me, resource)

        if not stack then
            return true, nil, "Resource not found"
        end

        if not stack.isCraftable then
            return true, nil,
                "Resource is not craftable"
        end

        if stack.hasTag
            and type(stack.tag) ~= "string" then

            return true, nil,
                "Exact NBT unavailable"
        end

        state.stack = stack
        state.stage = "search"

        return false

    elseif state.stage == "search" then
        local stack = state.stack

        state.candidates = me.getCraftables({
            name = stack.name,
            damage = stack.damage,
            label = stack.label,
        })

        if #state.candidates == 0 then
            return true, nil,
                "No exact craftable match"
        end

        state.stage = "match"
        state.index = 1

        return false

    elseif state.stage == "match" then
        local craftable =
            state.candidates[state.index]

        if not craftable then
            return true, nil,
                "No exact craftable match"
        end

        local output = craftable.getItemStack()

        if output
            and Item.matches(state.stack, output) then

            return true, craftable, nil,
                labelOf(output)
        end

        state.index = state.index + 1

        if state.index > #state.candidates then
            return true, nil,
                "No exact craftable match"
        end

        return false
    end

    error("Invalid binding stage")
end

return Item