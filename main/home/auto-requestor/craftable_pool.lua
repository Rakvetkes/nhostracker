
local Resource = require("auto-requestor.resource")

local Pool = {}
Pool.__index = Pool

function Pool.new(me)
    return setmetatable({
        me = me,
        entries = {},
        pending = {},
    }, Pool)
end

-- Acquire an existing cached object.

function Pool:get(resource)
    local key = Resource.key(resource)
    local entry = self.entries[key]

    if not entry then
        return nil
    end

    entry.refs = entry.refs + 1

    return entry.craftable, entry.label
end

-- Execute at most one synchronous API call.

function Pool:stepBinding(state)
    if state.stage == "lookup" then
        local stack = Resource.lookup(
            self.me, state.resource
        )

        if not stack then
            return true, nil, "Resource not found"
        end

        if not stack.isCraftable then
            return true, nil, "Resource is not craftable"
        end

        if stack.hasTag
            and type(stack.tag) ~= "string" then

            return true, nil, "Exact NBT unavailable"
        end

        state.stack = stack
        state.stage = "search"

        return false

    elseif state.stage == "search" then
        local stack = state.stack

        state.candidates = self.me.getCraftables({
            name = stack.name,
            damage = stack.damage,
            label = stack.label,
        })

        if #state.candidates == 0 then
            return true, nil, "No exact craftable match"
        end

        state.stage = "match"
        state.index = 1

        return false

    elseif state.stage == "match" then
        local craftable =
            state.candidates[state.index]

        if not craftable then
            return true, nil, "No exact craftable match"
        end

        local output = craftable.getItemStack()

        if output
            and Resource.matches(state.stack, output) then

            return true, craftable, nil,
                Resource.label(state.resource, output)
        end

        state.index = state.index + 1

        if state.index > #state.candidates then
            return true, nil, "No exact craftable match"
        end

        return false
    end

    error("Invalid binding stage")
end

-- Advance a shared binding operation.

function Pool:stepAcquire(resource)
    local key = Resource.key(resource)

    local craftable, label = self:get(resource)

    if craftable then
        return true, craftable, nil, label
    end

    local state = self.pending[key]

    if not state then
        state = {
            resource = resource,
            stage = "lookup",
        }

        self.pending[key] = state
    end

    local ok, finished, result, err, name =
        pcall(self.stepBinding, self, state)

    if not ok then
        self.pending[key] = nil
        return true, nil, tostring(finished)
    end

    if not finished then
        return false
    end

    self.pending[key] = nil

    if not result then
        return true, nil, err
    end

    self.entries[key] = {
        craftable = result,
        label = name,
        refs = 1,
    }

    return true, result, nil, name
end

-- Inspect progress without component calls.

function Pool:progress(resource)
    local state =
        self.pending[Resource.key(resource)]

    if not state then
        return nil
    end

    return {
        stage = state.stage,
        index = state.index,
        count = state.candidates
            and #state.candidates or nil,
    }
end

function Pool:discardPending(resource)
    self.pending[Resource.key(resource)] = nil
end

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

function Pool:clear()
    self.entries = {}
    self.pending = {}
end

function Pool:stats()
    local objects = 0
    local references = 0
    local pending = 0

    for _, entry in pairs(self.entries) do
        objects = objects + 1
        references = references + entry.refs
    end

    for _ in pairs(self.pending) do
        pending = pending + 1
    end

    return {
        objects = objects,
        references = references,
        pending = pending,
    }
end

return Pool
