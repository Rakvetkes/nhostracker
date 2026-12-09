
local computer = require("computer")
local component = require("component")

local Resource = require("auto-requestor.resource")
local Pool = require("auto-requestor.craftable_pool")
local profiler = require("system.profiler")

local Scheduler = {}
Scheduler.__index = Scheduler

function Scheduler.new(config)
    assert(
        type(config.operationInterval) == "number"
            and config.operationInterval >= 0,
        "Invalid operationInterval"
    )

    assert(
        type(config.requestInterval) == "number"
            and config.requestInterval >= 0,
        "Invalid requestInterval"
    )

    return setmetatable({
        config = config,

        me = nil,
        address = nil,
        pool = nil,

        state = nil,
        runtime = {},

        ids = {},
        cursor = 1,

        nextOperation = 0,
        nextRequest = 0,

        requestQueue = {},
        queued = {},
    }, Scheduler)
end

-- ME connection

function Scheduler:refreshME()
    local ok, me = pcall(function()
        if self.config.meAddress then
            return component.proxy(
                self.config.meAddress
            )
        end

        return component.me_interface
    end)

    if not ok then me = nil end

    local address = me and me.address

    if address == self.address then
        return false
    end

    self:clearRequests()

    if self.pool then
        self.pool:clear()
    end

    self.me = me
    self.address = address
    self.pool = me and Pool.new(me) or nil

    for _, rt in pairs(self.runtime) do
        rt.craftable = nil
        rt.bindAttempted = false
        rt.bindError = nil

        rt.stock = nil
        rt.conditionMet = nil
        rt.queryError = nil
        rt.nextCheck = 0

        rt.status = me
            and "unbound"
            or "no_interface"
    end

    return true
end

-- Rule lifecycle

function Scheduler:release(rt)
    if self.pool and rt.craftable then
        self.pool:release(rt.target)
    end

    rt.craftable = nil
end

function Scheduler:cleanupPending()
    if not self.pool then return end

    local needed = {}

    for _, rt in pairs(self.runtime) do
        if not rt.bindAttempted then
            needed[rt.key] = true
        end
    end

    for key in pairs(self.pool.pending) do
        if not needed[key] then
            self.pool.pending[key] = nil
        end
    end
end

function Scheduler:sync(state, changedId)
    self.state = state

    for id, rt in pairs(self.runtime) do
        if not state.rules[id] then
            self:dequeueRequest(id)
            self:release(rt)
            self.runtime[id] = nil
        end
    end

    self.ids = {}

    for id, rule in pairs(state.rules) do
        local key = Resource.key(rule.target)
        local rt = self.runtime[id]

        if not rt then
            rt = {
                target = rule.target,
                key = key,
                groupId = rule.groupId,

                reserved = false,
                skipReserve = false,

                status = "unbound",
                bindAttempted = false,

                nextCheck = 0,
                nextRequest = 0,

                operationCursor = 1,

                requestCount = 0,
                failureCount = 0,
                cancelledCount = 0,
                completedCount = 0,
                simulatedCount = 0,
            }

            self.runtime[id] = rt

        elseif rt.key ~= key then
            self:release(rt)
            rt.reserved = false

            if rt.job then
                rt.skipReserve = true
            end

            rt.target = rule.target
            rt.key = key

            rt.bindAttempted = false
            rt.bindError = nil
            rt.targetLabel = nil

            self:dequeueRequest(id)
            rt.status = "unbound"
        end

        if rt.groupId ~= rule.groupId then
            rt.groupId = rule.groupId
            rt.reserved = false

            self:dequeueRequest(id)
        end

        local condition = rule.condition
        local conditionKey

        if condition.kind ~= "always" then
            conditionKey = condition.resource.kind
                .. ":" .. Resource.key(condition.resource)
        end

        if rt.conditionKey ~= conditionKey then
            rt.conditionKey = conditionKey

            rt.stock = nil
            rt.conditionLabel = nil
            rt.conditionMet = nil
            rt.queryError = nil

            rt.nextCheck = 0
        end

        if id == changedId
            or (type(changedId) == "table"
                and changedId[id]) then

            self:dequeueRequest(id)
            rt.nextCheck = 0

            if condition.kind == "always" then
                rt.conditionMet = true

            elseif rt.stock ~= nil then
                if condition.kind == "above" then
                    rt.conditionMet =
                        rt.stock > condition.threshold
                else
                    rt.conditionMet =
                        rt.stock < condition.threshold
                end
            end
        end

        self.ids[#self.ids + 1] = id
    end

    table.sort(self.ids)

    if self.cursor > #self.ids then
        self.cursor = 1
    end

    self:cleanupPending()
end

function Scheduler:rebind(id)
    local rt = assert(
        self.runtime[id],
        "Rule not found"
    )

    local key = rt.key

    for otherId, other in pairs(self.runtime) do
        if other.key == key then
            self:dequeueRequest(otherId)
            self:release(other)

            other.bindAttempted = false
            other.bindError = nil
            other.nextCheck = 0
            other.status = "unbound"
        end
    end

    if self.pool then
        self.pool:discardPending(rt.target)
    end
end

-- Craftable binding

function Scheduler:stepBind(rt)
    local finished, craftable, err, label =
        self.pool:stepAcquire(rt.target)

    if not finished then
        rt.status = "binding"
        return
    end

    rt.bindAttempted = true
    rt.craftable = craftable
    rt.bindError = err

    if not craftable then
        rt.status = "bind_error"
        return
    end

    rt.targetLabel = label or rt.targetLabel
    rt.status = "ready"
end

-- Job monitoring

function Scheduler:finishJob(rt, result, reason)
    rt.reserved = not rt.skipReserve
        and (result == "completed"
            or result == "cancelled")

    rt.skipReserve = false

    rt.job = nil
    rt.jobTargetLabel = nil
    rt.jobPhase = nil
    rt.pollStage = nil
    rt.jobError = nil

    rt.lastResult = result
    rt.lastFinished = computer.uptime()
    rt.requestError = nil

    if result == "failed" then
        rt.failureCount = rt.failureCount + 1

        rt.requestError = reason
            or "Crafting request failed"

    elseif result == "cancelled" then
        rt.cancelledCount =
            rt.cancelledCount + 1

    elseif result == "completed" then
        rt.completedCount =
            rt.completedCount + 1
    end

    rt.nextCheck = 0
    rt.status = result
end

function Scheduler:pollError(rt, reason)
    -- Preserve the job reference.
    -- A failed API call does not prove that
    -- the crafting task has ended.

    rt.jobError = tostring(reason)
    rt.status = "job_error"
    rt.pollStage = "computing"
end

function Scheduler:stepPoll(rt)
    local job = rt.job
    local stage = rt.pollStage or "computing"

    if stage == "computing" then
        local ok, computing = pcall(function()
            return job.isComputing()
        end)

        if not ok then
            self:pollError(rt, computing)
            return
        end

        if computing then
            rt.jobError = nil
            rt.jobPhase = "computing"
            rt.pollStage = "computing"
        else
            rt.pollStage = "cancelled"
        end

    elseif stage == "cancelled" then
        local ok, cancelled, reason =
            pcall(function()
                return job.isCanceled()
            end)

        if not ok then
            self:pollError(rt, cancelled)
            return
        end

        if cancelled then
            if reason == "no link" then
                self:pollError(
                    rt, "Crafting link lost"
                )
            else
                self:finishJob(
                    rt,
                    reason and "failed" or "cancelled",
                    reason
                )
            end

            return
        end

        rt.pollStage = "done"

    elseif stage == "done" then
        local ok, done, reason =
            pcall(function()
                return job.isDone()
            end)

        if not ok then
            self:pollError(rt, done)
            return
        end

        if reason == "computing" then
            rt.jobPhase = "computing"
            rt.pollStage = "computing"
            return
        end

        if reason == "no link" then
            self:pollError(
                rt, "Crafting link lost"
            )
            return
        end

        if done then
            self:finishJob(rt, "completed")
            return
        end

        rt.jobError = nil
        rt.jobPhase = "crafting"

        -- Once computing has finished,
        -- subsequent polls only need to
        -- check cancellation and completion.

        rt.pollStage = "cancelled"

    else
        error("Invalid poll stage")
    end
end

-- Request queue

function Scheduler:enqueueRequest(id)
    if self.queued[id] then
        return
    end

    self.queued[id] = true
    self.requestQueue[#self.requestQueue + 1] = id

    local rt = self.runtime[id]

    if rt then
        rt.queuedSince = computer.uptime()
    end
end

function Scheduler:dequeueRequest(id)
    if not self.queued[id] then
        return
    end

    self.queued[id] = nil

    local rt = self.runtime[id]

    if rt then
        rt.queuedSince = nil
        rt.waitReason = nil
    end

    for i, queuedId in ipairs(self.requestQueue) do
        if queuedId == id then
            table.remove(self.requestQueue, i)
            return
        end
    end
end

function Scheduler:clearRequests()
    self.requestQueue = {}
    self.queued = {}

    for _, rt in pairs(self.runtime) do
        rt.queuedSince = nil
        rt.waitReason = nil
    end
end

-- Request selection

function Scheduler:countOccupied()
    local occupied = {}

    for id, rt in pairs(self.runtime) do
        if rt.job or rt.reserved then
            local rule = self.state.rules[id]
            local gid = rule.groupId

            occupied[gid] =
                (occupied[gid] or 0) + 1
        end
    end

    return occupied
end

function Scheduler:canDispatch(id, now, occupied)
    local rule = self.state.rules[id]
    local rt = self.runtime[id]

    if not rule or not rt then
        return false, false
    end

    local group = self.state.groups[rule.groupId]

    if not rule.enabled
        or not group.enabled
        or not rt.craftable
        or rt.job
        or rt.queryError
        or not rt.conditionMet
        or now < rt.nextRequest then

        return false, false
    end

    if rule.condition.kind ~= "always"
        and now >= rt.nextCheck then

        return false, false
    end

    -- Group capacity check.

    local gid = rule.groupId
    local limit = group.maxActive or 0
    local count = occupied[gid] or 0

    if rt.reserved then
        count = count - 1
    end

    if limit > 0 and count >= limit then
        -- A reserved rule can only fail this
        -- check when its group is over capacity.

        if rt.reserved then
            rt.reserved = false
            occupied[gid] = count

            return false, true
        end

        return false, false
    end

    return true, false
end

function Scheduler:dispatch(paused, canSubmit)
    if paused or not self.me then
        return false, false
    end

    local now = computer.uptime()

    if now < self.nextRequest
        or not canSubmit()
        or #self.requestQueue == 0 then

        return false, false
    end

    local occupied = self:countOccupied()

    local selected
    local changed = false

    for _, id in ipairs(self.requestQueue) do
        local eligible, updated =
            self:canDispatch(id, now, occupied)

        if updated then
            changed = true
        end

        if eligible then
            selected = id
            break
        end
    end

    if not selected then
        return false, changed
    end

    local rule = self.state.rules[selected]
    local rt = self.runtime[selected]

    self:dequeueRequest(selected)

    local e, w, c = profiler.begin()

    self:request(rule, rt)

    profiler.finish("AR.Request", e, w, c)

    return true, true
end

function Scheduler:request(rule, rt)
    local now = computer.uptime()

    rt.lastRequest = now

    if self.config.dryRun then
        rt.nextRequest = now + rule.cooldown

        self.nextRequest = now
            + self.config.requestInterval

        rt.simulatedCount =
            rt.simulatedCount + 1

        rt.status = "would_request"
        return
    end

    rt.requestCount = rt.requestCount + 1

    local ok, job, err = pcall(function()
        return rt.craftable.request(rule.amount)
    end)

    local finished = computer.uptime()

    rt.nextRequest = finished + rule.cooldown

    self.nextRequest = finished
        + self.config.requestInterval

    if not ok or not job then
        rt.reserved = false
        rt.skipReserve = false

        rt.failureCount = rt.failureCount + 1

        rt.requestError = tostring(
            ok and (err or "Request failed")
                or job
        )

        rt.lastResult = "failed"
        rt.lastFinished = finished
        rt.status = "failed"
        return
    end

    rt.job = job
    rt.skipReserve = false
    rt.jobTargetLabel = rt.targetLabel
    rt.jobPhase = "computing"
    rt.pollStage = "computing"

    rt.jobError = nil
    rt.requestError = nil
    rt.status = "computing"
end

-- Inventory checking

function Scheduler:check(rule, rt)
    local condition = rule.condition

    rt.lastCheck = computer.uptime()

    rt.checkDelay = rt.nextCheck > 0
        and math.max(0, rt.lastCheck - rt.nextCheck)
        or 0

    rt.nextCheck = rt.lastCheck
        + rule.checkInterval

    local ok, stock, label = pcall(
        Resource.stock,
        self.me,
        condition.resource
    )

    if not ok then
        rt.stock = nil
        rt.conditionMet = nil
        rt.queryError = tostring(stock)
        return
    end

    rt.stock = stock
    rt.conditionLabel = label or rt.conditionLabel
    rt.queryError = nil

    if condition.kind == "above" then
        rt.conditionMet =
            stock > condition.threshold
    else
        rt.conditionMet =
            stock < condition.threshold
    end
end

-- Reconciliation
-- Pure Lua: no component calls.

function Scheduler:reconcileReservation(id)
    local rule = self.state.rules[id]
    local rt = self.runtime[id]
    local group = self.state.groups[rule.groupId]

    if not rt.reserved then
        return false
    end

    if not rule.enabled
        or not group.enabled
        or not group.sticky
        or (group.maxActive or 0) == 0
        or (
            rule.condition.kind ~= "always"
            and rt.conditionMet == false
            and not rt.queryError
            and computer.uptime() < rt.nextCheck
        )
        or rt.bindError then

        rt.reserved = false
        return true
    end

    return false
end

function Scheduler:reconcileRequest(id, paused, now, occupied)
    local rule = self.state.rules[id]
    local rt = self.runtime[id]
    local group = self.state.groups[rule.groupId]

    local oldStatus = rt.status
    local oldReason = rt.waitReason
    local wasQueued = self.queued[id] == true

    if rule.condition.kind == "always" then
        rt.stock = nil
        rt.conditionMet = true
        rt.queryError = nil
    end

    local status
    local waitReason

    if not rule.enabled or not group.enabled then
        status = "disabled"

    elseif rt.job then
        status = rt.jobError
            and "job_error"
            or rt.jobPhase
            or "computing"

    elseif not self.me then
        status = "no_interface"

    elseif not rt.craftable then
        if rt.bindError then
            status = "bind_error"

        elseif self.pool
            and self.pool:progress(rt.target) then

            status = "binding"

        else
            status = "unbound"
        end

    elseif rt.queryError then
        status = "query_error"

    elseif rt.conditionMet == nil then
        status = "ready"

    elseif not rt.conditionMet then
        status = "waiting"

    elseif now < rt.nextRequest then
        status = "cooldown"

    else
        local fresh =
            rule.condition.kind == "always"
            or now < rt.nextCheck

        if fresh or self.queued[id] then
            self:enqueueRequest(id)

            status = paused
                and "paused"
                or "queued"

            if paused then
                waitReason = "paused"

            elseif not fresh then
                waitReason = "stale_condition"

            elseif (group.maxActive or 0) > 0
                and (
                    (occupied[rule.groupId] or 0)
                    - (rt.reserved and 1 or 0)
                ) >= group.maxActive then

                waitReason = "group_limit"

            elseif now < self.nextRequest then
                waitReason = "request_interval"

            else
                waitReason = "queue_wait"
            end

        else
            status = "ready"
            waitReason = "stale_condition"
        end
    end

    if status ~= "queued"
        and status ~= "paused" then

        self:dequeueRequest(id)
    end

    rt.status = status
    rt.waitReason = waitReason

    return oldStatus ~= status
        or oldReason ~= waitReason
        or wasQueued ~= (self.queued[id] == true)
end

function Scheduler:reconcileRequests(paused)
    local changed = false
    local now = computer.uptime()
    local occupied = {}

    -- Clean reservations and collect occupancy
    -- before evaluating request wait reasons.

    for _, id in ipairs(self.ids) do
        if self:reconcileReservation(id) then
            changed = true
        end

        local rt = self.runtime[id]

        if rt.job or rt.reserved then
            local gid =
                self.state.rules[id].groupId

            occupied[gid] =
                (occupied[gid] or 0) + 1
        end
    end

    -- Reconcile queue membership and status.

    for _, id in ipairs(self.ids) do
        if self:reconcileRequest(
            id, paused, now, occupied
        ) then

            changed = true
        end
    end

    return changed
end

-- Runtime snapshot comparison

local ignoredFields = {
    lastCheck = true,
    nextCheck = true,
    checkDelay = true,
    pollStage = true,
}

local function snapshotChanged(before, after)
    for key, value in pairs(before) do
        if not ignoredFields[key]
            and after[key] ~= value then
            return true
        end
    end

    for key, value in pairs(after) do
        if not ignoredFields[key]
            and before[key] ~= value then
            return true
        end
    end

    return false
end

-- Ordinary operation scheduling
--
-- Round-robin between rules.
-- Round-robin between operation types
-- within each rule.

local operations = {
    "bind",
    "check",
    "poll",
}

function Scheduler:stepRule(id)
    local rule = self.state.rules[id]
    local rt = self.runtime[id]
    local group = self.state.groups[rule.groupId]

    local enabled =
        self.me
        and rule.enabled
        and group.enabled

    local now = computer.uptime()

    for _ = 1, #operations do
        local index = rt.operationCursor
        local operation = operations[index]

        rt.operationCursor =
            index % #operations + 1

        local eligible =
            (operation == "bind"
                and enabled
                and not rt.bindAttempted)

            or (operation == "check"
                and enabled
                and rule.condition.kind ~= "always"
                and now >= rt.nextCheck)

            or (operation == "poll"
                and rt.job ~= nil)

        if eligible then
            local before = self:snapshot(id)
            local e, w, c = profiler.begin()

            if operation == "bind" then
                self:stepBind(rt)
                profiler.finish(
                    "AR.Bind", e, w, c
                )

            elseif operation == "check" then
                self:check(rule, rt)
                profiler.finish(
                    "AR.Check", e, w, c
                )

            elseif operation == "poll" then
                self:stepPoll(rt)
                profiler.finish(
                    "AR.Poll", e, w, c
                )
            end

            return true, snapshotChanged(
                before, self:snapshot(id)
            )
        end
    end

    return false, false
end

function Scheduler:stepRules()
    local count = #self.ids

    for _ = 1, count do
        local id = self.ids[self.cursor]

        self.cursor =
            self.cursor % count + 1

        local executed, changed =
            self:stepRule(id)

        if executed then
            return true, changed
        end
    end

    return false, false
end

-- Main scheduler step
--
-- At most one scheduled synchronous
-- component call per step.
--
-- Dispatch takes precedence over
-- ordinary operations.

function Scheduler:step(paused, canSubmit)
    local changed = self:refreshME()

    local e, w, c = profiler.begin()

    if self:reconcileRequests(paused) then
        changed = true
    end

    profiler.finish(
        "AR.Reconcile", e, w, c
    )

    local now = computer.uptime()

    if now < self.nextOperation then
        return changed
    end

    local executed = false

    local dispatched, dispatchChanged =
        self:dispatch(paused, canSubmit)

    if dispatchChanged then
        changed = true
    end

    if dispatched then
        executed = true
    else
        local ran, updated = self:stepRules()

        executed = ran
        changed = updated or changed
    end

    if executed then
        self.nextOperation =
            now + self.config.operationInterval
    end

    if executed or dispatchChanged then
        local re, rw, rc = profiler.begin()

        if self:reconcileRequests(paused) then
            changed = true
        end

        profiler.finish(
            "AR.Reconcile", re, rw, rc
        )
    end

    return changed
end

-- Read-only runtime snapshot
-- No userdata references are exported.

function Scheduler:snapshot(id)
    local rt = self.runtime[id]

    if not rt then
        return {status = "unbound"}
    end

    local binding

    if self.pool and not rt.bindAttempted then
        binding = self.pool:progress(rt.target)
    end

    return {
        status = rt.status,
        bound = rt.craftable ~= nil,
        active = rt.job ~= nil,
        reserved = rt.reserved == true,
        occupied = rt.job ~= nil
            or rt.reserved == true,

        stock = rt.stock,
        conditionMet = rt.conditionMet,

        conditionLabel = rt.conditionLabel,
        targetLabel = rt.targetLabel,
        jobTargetLabel = rt.jobTargetLabel,

        lastCheck = rt.lastCheck,
        lastRequest = rt.lastRequest,

        nextCheck = rt.nextCheck,
        nextRequest = rt.nextRequest,

        lastResult = rt.lastResult,
        lastFinished = rt.lastFinished,

        requestCount = rt.requestCount,
        failureCount = rt.failureCount,
        cancelledCount = rt.cancelledCount,
        completedCount = rt.completedCount,
        simulatedCount = rt.simulatedCount,

        bindStage = binding
            and binding.stage or nil,

        bindIndex = binding
            and binding.index or nil,

        bindCount = binding
            and binding.count or nil,

        jobPhase = rt.jobPhase,
        pollStage = rt.pollStage,

        queuedSince = rt.queuedSince,
        waitReason = rt.waitReason,

        checkDelay = rt.checkDelay,

        lastError = rt.jobError
            or rt.bindError
            or rt.queryError
            or rt.requestError,
    }
end

return Scheduler
