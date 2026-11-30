local Resource = require("auto-requestor.resource")

local Pool = {}
Pool.__index = Pool

function Pool.new(me)
    return setmetatable({
        me = me,
        entries = {},
    }, Pool)
end

-- Acquire a shared crafting object.

function Pool:acquire(resource)
    local key = Resource.key(resource)
    local entry = self.entries[key]

    if entry then
        entry.refs = entry.refs + 1

        return entry.craftable
    end

    local ok, craftable, err = pcall(
        Resource.findCraftable,
        self.me,
        resource
    )

    if not ok then
        return nil, tostring(craftable)
    end

    if not craftable then
        return nil, err
    end

    self.entries[key] = {
        craftable = craftable,
        refs = 1,
    }

    return craftable
end

-- Release a reference.

function Pool:release(resource)
    local key = Resource.key(resource)
    local entry = self.entries[key]

    if not entry then
        return false
    end

    entry.refs = entry.refs - 1

    if entry.refs <= 0 then
        self.entries[key] = nil
    end

    return true
end

-- Reset all bindings.

function Pool:clear()
    self.entries = {}
end

-- Return diagnostic information.

function Pool:stats()
    local objects = 0
    local references = 0

    for _, entry in pairs(self.entries) do
        objects = objects + 1
        references = references + entry.refs
    end

    return {
        objects = objects,
        references = references,
    }
end

return Pool