
local Resource = {}

local function escapeNBT(value)
    return value
        :gsub("\\", "\\\\")
        :gsub('"', '\\"')
end

function Resource.toItem(resource)
    if resource.kind == "item" then
        return resource
    end

    assert(resource.kind == "fluid",
        "Invalid resource kind")

    return {
        kind = "item",
        name = "ae2fc:fluid_drop",
        damage = 0,
        nbt = '{Fluid:"'
            .. escapeNBT(resource.name)
            .. '"}',
    }
end

function Resource.key(resource)
    local item = Resource.toItem(resource)

    return #item.name .. ":" .. item.name
        .. ":" .. string.format("%d", item.damage)
        .. ":" .. (item.nbt or "")
end

function Resource.lookup(me, resource)
    local item = Resource.toItem(resource)
    local stack, err

    if item.nbt ~= nil then
        stack, err = me.getItemInNetwork(
            item.name,
            item.damage,
            item.nbt
        )
    else
        stack, err = me.getItemInNetwork(
            item.name,
            item.damage
        )
    end

    if not stack and err then
        error(err)
    end

    return stack
end

function Resource.label(resource, stack)
    if not stack then return nil end

    local label

    if resource.kind == "fluid" then
        label = stack.fluidDrop
            and stack.fluidDrop.label
    else
        label = stack.label
    end

    if type(label) == "string"
        and label:match("%S") then

        return label
    end

    return nil
end

function Resource.stock(me, resource)
    local stack = Resource.lookup(me, resource)

    if not stack then
        return 0, nil
    end

    assert(type(stack.size) == "number",
        "Invalid stock size")

    return stack.size,
        Resource.label(resource, stack)
end

function Resource.matches(a, b)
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

return Resource
