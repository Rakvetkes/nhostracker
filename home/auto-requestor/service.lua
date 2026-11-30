local Scheduler = require("auto-requestor.scheduler")

local scheduler = nil
local schedulerConfig = nil

local computer = require('computer')
local thread = require('thread')
local log = require('system.logger').get('AR')
local Rules = require('auto-requestor.rules')

local Service = {}

local PATH = '/home/auto-requestor/rules.dat'

local worker = nil
local starting = false
local stopping = false

local state = Rules.newState()

local paused = true
local version = 0

local queue = {}
local results = {}
local nextCommand = 1
local lastError

local debugStats = {
    loops = 0,

    lastStep = 0,
    maxStep = 0,

    lastSleep = 0,
    maxSleep = 0,

    totalStep = 0,
    totalSleep = 0,
}

local function changed()
    version = version + 1
end

function Service.isRunning()
    return worker ~= nil
        and worker:status() ~= 'dead'
end

-- Command processing

local function apply(cmd)
    local action = cmd.action

    if action == 'pause'
        or action == 'resume' then

        local value = action == 'pause'

        if value ~= paused then
            paused = value
            changed()
        end

        return true
    end

    if action == "rebind" then
        scheduler:rebind(cmd.id)
        changed()

        return cmd.id
    end

    if action == "batchRebind" then
        for _, id in ipairs(cmd.ids) do
            assert(state.rules[id], "Rule not found")
        end

        for _, id in ipairs(cmd.ids) do
            scheduler:rebind(id)
        end

        changed()
        return #cmd.ids
    end

    local candidate = Rules.copy(state)
    local id = cmd.id
    local changedIds

    if action == "batchUpdate" then
        changedIds = {}

        for _, ruleId in ipairs(cmd.ids) do
            local rule = assert(
                candidate.rules[ruleId],
                "Rule not found: " .. ruleId
            )

            for key, value in pairs(cmd.patch) do
                rule[key] = value
            end

            rule = Rules.validate(rule)

            assert(
                candidate.groups[rule.groupId],
                "Group not found"
            )

            candidate.rules[ruleId] = rule
            changedIds[ruleId] = true
        end

        id = #cmd.ids

    elseif action == "batchRemove" then
        for _, ruleId in ipairs(cmd.ids) do
            assert(
                candidate.rules[ruleId],
                "Rule not found: " .. ruleId
            )

            assert(
                not scheduler:snapshot(ruleId).active,
                "Rule #" .. ruleId .. " has an active job"
            )

            candidate.rules[ruleId] = nil
        end

        id = #cmd.ids

    -- Group operations

    elseif action == 'addGroup' then
        id = candidate.nextGroupId

        candidate.nextGroupId = id + 1
        candidate.groups[id] = cmd.group

    elseif action == 'updateGroup' then
        assert(
            candidate.groups[id],
            'Group not found'
        )

        candidate.groups[id] = cmd.group

    elseif action == 'enableGroup' then
        assert(
            candidate.groups[id],
            'Group not found'
        )

        candidate.groups[id].enabled = cmd.enabled

    elseif action == 'removeGroup' then
        assert(
            candidate.groups[id],
            'Group not found'
        )

        assert(id ~= 1, 'Cannot remove default group')

        for _, rule in pairs(candidate.rules) do
            assert(
                rule.groupId ~= id,
                'Group is not empty'
            )
        end

        candidate.groups[id] = nil

    -- Rule operations

    elseif action == 'add' then
        assert(
            candidate.groups[cmd.rule.groupId],
            'Group not found'
        )

        id = candidate.nextId

        candidate.nextId = id + 1
        candidate.rules[id] = cmd.rule

    else
        assert(
            candidate.rules[id],
            'Rule not found'
        )

        if action == 'update' then
            assert(
                candidate.groups[cmd.rule.groupId],
                'Group not found'
            )

            candidate.rules[id] = cmd.rule

        elseif action == 'remove' then
            candidate.rules[id] = nil

        elseif action == 'enable' then
            candidate.rules[id].enabled = cmd.enabled

        else
            error('Unknown command')
        end
    end

    -- Commit before publishing.

    Rules.save(PATH, candidate)

    state = candidate

    local changedId = changedIds

    if action == "add"
        or action == "update"
        or action == "enable" then

        changedId = id
    end

    scheduler:sync(state, changedId)

    changed()

    return id
end

local function complete(cmd)
    local ok, result = pcall(apply, cmd)

    results[cmd.ticket] = {
        ok = ok,
        value = ok and result or nil,
        error = not ok and tostring(result) or nil,
    }

    -- Retain the latest 64 command results.
    results[cmd.ticket - 64] = nil

    if not ok then
        lastError = tostring(result)

        changed()

        log.error(
            'Command ' .. cmd.ticket .. ': ' .. lastError
        )
    end
end

-- Worker loop

local function run()
    while not stopping or #queue > 0 do
        if #queue > 0 then
            local cmd = table.remove(queue, 1)
            complete(cmd)
        end

        local t = computer.uptime()

        if not stopping and #queue == 0 then
            local updated = scheduler:step(
                paused,

                function()
                    return not stopping
                        and not paused
                        and #queue == 0
                end
            )

            if updated then
                changed()
            end
        end

        local step = computer.uptime() - t

        t = computer.uptime()

        os.sleep(schedulerConfig.loopInterval)

        local sleep = computer.uptime() - t

        debugStats.loops = debugStats.loops + 1

        debugStats.lastStep = step
        debugStats.lastSleep = sleep

        debugStats.maxStep =
            math.max(debugStats.maxStep, step)

        debugStats.maxSleep =
            math.max(debugStats.maxSleep, sleep)

        debugStats.totalStep =
            debugStats.totalStep + step

        debugStats.totalSleep =
            debugStats.totalSleep + sleep
    end
end

-- Service lifecycle

function Service.start()
    if starting or Service.isRunning() then
        return nil, 'Already running or starting'
    end

    starting = true

    local candidate = nil
    local ready = false

    local ok, err = pcall(function()
        state = Rules.load(PATH)
        schedulerConfig =
            dofile("/home/auto-requestor/config.lua").scheduler

        assert(schedulerConfig, "Missing scheduler config")

        scheduler = Scheduler.new(schedulerConfig)
        scheduler:sync(state)

        paused = schedulerConfig.startPaused ~= false
        stopping = false

        queue = {}
        results = {}
        lastError = nil

        candidate = thread.create(function()
            while not ready do
                os.sleep(0.05)
            end

            local success, reason = pcall(run)

            if not success then
                lastError = tostring(reason)

                log.error(
                    'Worker stopped: ' .. lastError
                )
            end

            stopping = false
            changed()
        end)

        assert(candidate:detach())

        worker = candidate
        ready = true
    end)

    starting = false
    changed()

    if not ok then
        if candidate then
            pcall(function()
                candidate:kill()
            end)
        end

        worker = nil
        lastError = tostring(err)

        return nil, lastError
    end

    log.info(
        "Service started ("
        .. (schedulerConfig.dryRun
            and "DRY RUN" or "LIVE")
        .. ")"
)

    return true
end

function Service.stop()
    if starting then
        return nil, 'Service is starting'
    end

    if not Service.isRunning() then
        return true
    end

    stopping = true
    changed()

    -- Do not kill the worker during persistence.
    local deadline = computer.uptime() + 10

    while Service.isRunning()
        and computer.uptime() < deadline do

        os.sleep(0.1)
    end

    if Service.isRunning() then
        return nil, 'Still stopping; check status later'
    end

    worker = nil
    changed()

    log.info('Service stopped')

    return true
end

-- Command submission

local function enqueue(cmd)
    if not Service.isRunning()
        or stopping
        or starting then

        return nil, 'Service unavailable'
    end

    if #queue >= 64 then
        return nil, 'Command queue full'
    end

    cmd.ticket = nextCommand
    nextCommand = nextCommand + 1

    queue[#queue + 1] = cmd

    return cmd.ticket
end

local batchFields = {
    groupId = true,
    enabled = true,
    order = true,
    amount = true,
    checkInterval = true,
    cooldown = true,
}

local function submitBatch(action, ids, patch)
    if type(ids) ~= "table" or #ids == 0 then
        return nil, "No rules selected"
    end

    local unique = {}
    local list = {}

    for _, id in ipairs(ids) do
        if type(id) ~= "number"
            or id < 1 or id % 1 ~= 0 then

            return nil, "Invalid rule ID"
        end

        if not unique[id] then
            unique[id] = true
            list[#list + 1] = id
        end
    end

    if action == "batchUpdate" then
        if type(patch) ~= "table"
            or not next(patch) then

            return nil, "No changes specified"
        end

        for key in pairs(patch) do
            if not batchFields[key] then
                return nil, "Invalid field: " .. key
            end
        end
    end

    return enqueue({
        action = action,
        ids = list,
        patch = Rules.copy(patch),
    })
end

function Service.batchUpdate(ids, patch)
    return submitBatch("batchUpdate", ids, patch)
end

function Service.batchRemove(ids)
    return submitBatch("batchRemove", ids)
end

function Service.batchRebind(ids)
    return submitBatch("batchRebind", ids)
end

local function submitRule(action, id, rule)
    local ok, value = pcall(Rules.validate, rule)

    if not ok then
        return nil, tostring(value)
    end

    return enqueue({
        action = action,
        id = id,
        rule = value,
    })
end

function Service.rebind(id)
    return enqueue({
        action = "rebind",
        id = id,
    })
end

function Service.addRule(rule)
    return submitRule('add', nil, rule)
end

function Service.updateRule(id, rule)
    return submitRule('update', id, rule)
end

function Service.removeRule(id)
    return enqueue({
        action = 'remove',
        id = id,
    })
end

function Service.setEnabled(id, enabled)
    if type(enabled) ~= 'boolean' then
        return nil, 'Expected boolean'
    end

    return enqueue({
        action = 'enable',
        id = id,
        enabled = enabled,
    })
end

local function submitGroup(action, id, group)
    local ok, value = pcall(
        Rules.validateGroup, group
    )

    if not ok then
        return nil, tostring(value)
    end

    return enqueue({
        action = action,
        id = id,
        group = value,
    })
end

function Service.addGroup(group)
    return submitGroup('addGroup', nil, group)
end

function Service.updateGroup(id, group)
    return submitGroup('updateGroup', id, group)
end

function Service.removeGroup(id)
    return enqueue({
        action = 'removeGroup',
        id = id,
    })
end

function Service.setGroupEnabled(id, enabled)
    if type(enabled) ~= 'boolean' then
        return nil, 'Expected boolean'
    end

    return enqueue({
        action = 'enableGroup',
        id = id,
        enabled = enabled,
    })
end

function Service.pause()
    return enqueue({action = 'pause'})
end

function Service.resume()
    return enqueue({action = 'resume'})
end

-- Read-only public interface

function Service.getCommand(ticket)
    return Rules.copy(results[ticket])
end

function Service.version()
    return version
end

function Service.getGroups()
    local list = {}

    for id, group in pairs(state.groups) do
        list[#list + 1] = {
            id = id,
            group = Rules.copy(group),
        }
    end

    table.sort(list, function(a, b)
        if a.group.order == b.group.order then
            return a.id < b.id
        end

        return a.group.order < b.group.order
    end)

    return list
end

function Service.getRules()
    local list = {}

    for id, rule in pairs(state.rules) do
        local group = state.groups[rule.groupId]

        local rt = scheduler
            and scheduler:snapshot(id)
            or {status = "unbound"}

        rt.effectiveEnabled =
            rule.enabled and group.enabled

        list[#list + 1] = {
            id = id,
            rule = Rules.copy(rule),
            runtime = rt,
        }
    end

    table.sort(list, function(a, b)
        local ga = state.groups[a.rule.groupId]
        local gb = state.groups[b.rule.groupId]

        if a.rule.groupId ~= b.rule.groupId then
            if ga.order == gb.order then
                return a.rule.groupId
                    < b.rule.groupId
            end

            return ga.order < gb.order
        end

        if a.rule.order == b.rule.order then
            return a.id < b.id
        end

        return a.rule.order < b.rule.order
    end)

    return list
end

function Service.status()
    local count = 0

    for _ in pairs(state.rules) do
        count = count + 1
    end

    return {
        running = Service.isRunning(),
        starting = starting,
        stopping = stopping,

        paused = paused,
        mode = not schedulerConfig and "SETUP"
            or schedulerConfig.dryRun and "DRY RUN"
            or "LIVE",

        version = version,
        rules = count,
        pending = #queue,

        lastError = lastError,
    }
end

function Service.debug()
    local result = Rules.copy(debugStats)

    local n = math.max(1, result.loops)

    result.avgStep = result.totalStep / n
    result.avgSleep = result.totalSleep / n

    return result
end

return Service