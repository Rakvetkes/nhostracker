local Resource = {}

local function escapeNBT(value)
    return value
        :gsub("\\", "\\\\")
        :gsub('"', '\\"')
end

-- Convert a resource into an AE item descriptor.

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

-- Generate a stable cache key.

function Resource.key(resource)
    local item = Resource.toItem(resource)

    return #item.name .. ":" .. item.name
        .. ":" .. string.format("%d", item.damage)
        .. ":" .. (item.nbt or "")
end

-- Exact point query.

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

-- Resolve the actual display name.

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

-- Return stock and display name.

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

-- Compare exact item identities.

local function matches(a, b)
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

-- Resolve an exact crafting target.

function Resource.findCraftable(me, resource)
    local stack = Resource.lookup(me, resource)

    if not stack then
        return nil, "Resource not found"
    end

    if not stack.isCraftable then
        return nil, "Resource is not craftable"
    end

    if stack.hasTag
        and type(stack.tag) ~= "string" then

        return nil, "Exact NBT unavailable"
    end

    local candidates = me.getCraftables({
        name = stack.name,
        damage = stack.damage,
        label = stack.label,
    })

    for _, craftable in ipairs(candidates) do
        local output = craftable.getItemStack()

        if output and matches(stack, output) then
            return craftable
        end
    end

    return nil, "No exact craftable match"
end

return Resource