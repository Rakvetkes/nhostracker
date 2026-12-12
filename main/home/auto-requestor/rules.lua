local fs = require('filesystem')
local serialization = require('serialization')
local Rules = {}

local function integer(n, min)
    return type(n) == 'number'
        and n >= min
        and n < math.huge
        and n % 1 == 0
end

local function resource(r, itemOnly)
    assert(type(r) == 'table', 'Expected resource')

    assert(
        r.kind == "item"
        or (
            not itemOnly
            and (
                r.kind == "fluid"
                or r.kind == "essentia"
            )
        ),
        "Invalid resource kind"
    )

    assert(
        type(r.name) == 'string' and r.name:match('%S'),
        'Missing resource name'
    )

    if r.kind == "essentia" then
        assert(
            r.name:match("^[a-z0-9_]+$"),
            "Invalid aspect ID"
        )
    end

    local result = {
        kind = r.kind,
        name = r.name,
    }

    assert(
        r.label == nil
        or type(r.label) == "string",
        "Invalid resource label"
    )

    if r.label and r.label:match("%S") then
        result.label = r.label
    end

    if r.kind == 'item' then
        assert(
            integer(r.damage, 0)
            and r.damage <= 2147483647,
            'Invalid metadata'
        )

        assert(
            r.nbt == nil
            or (
                type(r.nbt) == 'string'
                and r.nbt:match('^%s*%{.*%}%s*$')
            ),
            'Invalid NBT compound'
        )

        result.damage = r.damage
        result.nbt = r.nbt
    end

    return result
end

function Rules.validateGroup(g)
    assert(type(g) == 'table', 'Expected group')

    assert(
        type(g.name) == 'string'
        and g.name:match('%S'),
        'Invalid group name'
    )

    assert(
        g.enabled == nil
        or type(g.enabled) == 'boolean',
        'Invalid enabled flag'
    )

    assert(
        g.order == nil or integer(g.order, 0),
        'Invalid group order'
    )

    assert(
        g.maxActive == nil
        or integer(g.maxActive, 0),
        'Invalid maxActive'
    )

    assert(
        g.sticky == nil
        or type(g.sticky) == 'boolean',
        'Invalid sticky flag'
    )

    return {
        name = g.name:match('^%s*(.-)%s*$'),
        enabled = g.enabled ~= false,
        order = g.order or 0,

        maxActive = g.maxActive or 0,
        sticky = g.sticky == true,
    }
end

function Rules.newState()
    return {
        schema = 2,

        nextId = 1,
        nextGroupId = 2,

        groups = {
            [1] = {
                name = 'Default',
                enabled = true,
                order = 0,

                maxActive = 0,
                sticky = false,
            },
        },

        rules = {},
    }
end

function Rules.validate(r)
    assert(type(r) == 'table', 'Expected rule')

    assert(
        r.enabled == nil or type(r.enabled) == 'boolean',
        'Invalid enabled flag'
    )

    assert(integer(r.amount, 1), 'Invalid request amount')

    assert(
        type(r.cooldown) == 'number'
        and r.cooldown > 0
        and r.cooldown < math.huge,
        'Invalid cooldown'
    )

    assert(type(r.condition) == 'table', 'Missing condition')

    local c = r.condition

    assert(
        c.kind == 'always'
        or c.kind == 'above'
        or c.kind == 'below',
        'Invalid condition'
    )

    local groupId = r.groupId or 1
    local order = r.order or 0
    local checkInterval = r.checkInterval or 10

    assert(
        integer(groupId, 1),
        'Invalid group ID'
    )

    assert(
        integer(order, 0),
        'Invalid rule order'
    )

    if c.kind == 'always' then
        checkInterval = 10
    else
        assert(
            type(checkInterval) == 'number'
            and checkInterval > 0
            and checkInterval < math.huge,
            'Invalid check interval'
        )
    end

    local result = {
        enabled = r.enabled ~= false,

        groupId = groupId,
        order = order,

        condition = {kind = c.kind},
        target = resource(r.target, false),

        amount = r.amount,
        checkInterval = checkInterval,
        cooldown = r.cooldown,
    }

    if c.kind ~= 'always' then
        assert(
            integer(c.threshold, 0),
            'Invalid threshold'
        )

        result.condition.resource =
            resource(c.resource, false)

        result.condition.threshold = c.threshold
    end

    return result
end

function Rules.copy(value)
    if type(value) ~= 'table' then
        return value
    end

    local result = {}

    for k, v in pairs(value) do
        result[k] = Rules.copy(v)
    end

    return result
end

local function read(path)
    local f = assert(io.open(path, 'r'))
    local data, err = f:read('*a')
    f:close()

    assert(data, err)

    local state, reason = serialization.unserialize(data)

    assert(
        type(state) == 'table',
        reason or 'Invalid rule file'
    )

    assert(
        (state.schema == 1 or state.schema == 2)
        and integer(state.nextId, 1),
        'Invalid rule schema'
    )

    assert(
        type(state.rules) == 'table',
        'Invalid rule list'
    )

    local result = Rules.newState()

    result.nextId = state.nextId

    -- Schema 1 uses the default group.
    -- Schema 2 contains explicit groups.

    if state.schema == 2 then
        assert(
            integer(state.nextGroupId, 2),
            'Invalid next group ID'
        )

        assert(
            type(state.groups) == 'table',
            'Invalid group list'
        )

        result.nextGroupId = state.nextGroupId
        result.groups = {}

        for id, group in pairs(state.groups) do
            assert(
                integer(id, 1)
                and id < result.nextGroupId,
                'Invalid group ID'
            )

            result.groups[id] =
                Rules.validateGroup(group)
        end

        assert(
            result.groups[1],
            'Missing default group'
        )
    end

    for id, rule in pairs(state.rules) do
        assert(
            integer(id, 1)
            and id < result.nextId,
            'Invalid rule ID'
        )

        local validated = Rules.validate(rule)

        assert(
            result.groups[validated.groupId],
            'Rule references unknown group'
        )

        result.rules[id] = validated
    end

    return result
end

function Rules.load(path)
    if fs.exists(path) then
        return read(path)
    end

    if fs.exists(path .. '.bak') then
        -- Recover from an interrupted rename.
        local state = read(path .. '.bak')

        assert(fs.rename(path .. '.bak', path))

        return state
    end

    return Rules.newState()
end

function Rules.save(path, state)
    local tmp = path .. '.tmp'
    local backup = path .. '.bak'

    local data = serialization.serialize(state)

    local f = assert(io.open(tmp, 'w'))

    local ok, err = f:write(data)
    local flushed, flushErr = f:flush()
    local closed, closeErr = f:close()

    assert(ok, err)
    assert(flushed, flushErr)

    assert(
        closed ~= false and not closeErr,
        closeErr or 'Close failed'
    )

    -- Validate before replacing committed data.
    read(tmp)

    if fs.exists(path) then
        if fs.exists(backup) then
            assert(fs.remove(backup))
        end

        assert(fs.rename(path, backup))
    end

    local renamed, reason = fs.rename(tmp, path)

    if not renamed then
        if fs.exists(backup)
            and not fs.exists(path) then

            fs.rename(backup, path)
        end

        error(reason or 'Commit failed')
    end
end

return Rules