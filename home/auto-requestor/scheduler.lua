
local computer = require("computer")
local component = require("component")

local Resource = require("auto-requestor.resource")
local Pool = require("auto-requestor.craftable_pool")

local Scheduler = {}
Scheduler.__index = Scheduler

function Scheduler.new(config)
    return setmetatable({
        config = config,

        me = nil,
        address = nil,
        pool = nil,

        state = nil,
        runtime = {},

        ids = {},
        cursor = 1,

        nextBind = 0,
        nextRequest = 0,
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

function Scheduler:sync(state, changedId)
    self.state = state

    for id, rt in pairs(self.runtime) do
        if not state.rules[id] then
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

                status = "unbound",
                bindAttempted = false,

                nextCheck = 0,
                nextRequest = 0,
                nextPoll = 0,

                requestCount = 0,
                failureCount = 0,
                cancelledCount = 0,
                completedCount = 0,
                simulatedCount = 0,
            }

            self.runtime[id] = rt

        elseif rt.key ~= key then
            self:release(rt)

            rt.target = rule.target
            rt.key = key

            rt.bindAttempted = false
            rt.bindError = nil
            rt.targetLabel = nil
            rt.status = "unbound"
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
end

function Scheduler:rebind(id)
    local rt = assert(
        self.runtime[id],
        "Rule not found"
    )

    self:release(rt)

    rt.bindAttempted = false
    rt.bindError = nil
    rt.nextCheck = 0
    rt.status = "unbound"
end

-- Craftable binding

function Scheduler:bind(rt)
    rt.bindAttempted = true

    local craftable, err =
        self.pool:acquire(rt.target)

    rt.craftable = craftable
    rt.bindError = err

    if not craftable then
        rt.status = "unbound"
        return
    end

    local ok, stack = pcall(function()
        return craftable.getItemStack()
    end)

    rt.targetLabel = Resource.label(
        rt.target,
        ok and stack or nil
    ) or rt.targetLabel

    rt.status = "ready"
end

-- Job monitoring

function Scheduler:pollJob(rt)
    local job = rt.job

    rt.nextPoll = computer.uptime()
        + self.config.jobPollInterval

    local ok, result, reason = pcall(function()
        if job.isComputing() then
            return "active"
        end

        local cancelled, err = job.isCanceled()

        if cancelled then
            if err == "no link" then
                return "unknown", "Crafting link lost"
            end

            return err and "failed"
                or "cancelled", err
        end

        if job.isDone() then
            return "completed"
        end

        return "active"
    end)

    if not ok then
        rt.jobError = tostring(result)

        -- Keep the job reference.
        -- Never assume an API error means
        -- the crafting job has ended.

        rt.status = "job_error"
        return true
    end

    if result == "unknown" then
        rt.jobError = reason
        rt.status = "job_error"
        return true
    end

    local recovered = rt.jobError ~= nil
    rt.jobError = nil

    if result == "active" then
        return recovered
    end

    rt.job = nil
    rt.jobTargetLabel = nil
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

    return true
end

-- Crafting request

function Scheduler:request(rule, rt)
    local now = computer.uptime()

    rt.lastRequest = now
    rt.nextRequest = now + rule.cooldown

    self.nextRequest = now
        + self.config.requestInterval

    if self.config.dryRun then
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
        rt.failureCount = rt.failureCount + 1

        rt.requestError = tostring(
            ok and (err or "Request failed")
                or job
        )

        rt.status = "failed"
        return
    end

    rt.job = job
    rt.jobTargetLabel = rt.targetLabel
    rt.nextPoll = 0

    rt.requestError = nil
    rt.status = "crafting"
end

-- Condition evaluation

function Scheduler:check(rule, rt, paused, canSubmit)
    local condition = rule.condition

    rt.lastCheck = computer.uptime()

    rt.checkDelay = math.max(
        0, rt.lastCheck - rt.nextCheck
    )

    rt.nextCheck = rt.lastCheck
        + rule.checkInterval

    if condition.kind == "always" then
        rt.stock = nil
        rt.conditionMet = true
        rt.queryError = nil

    else
        local ok, stock, label = pcall(
            Resource.stock,
            self.me,
            condition.resource
        )

        if not ok then
            rt.stock = nil
            rt.conditionMet = nil
            rt.queryError = tostring(stock)
            rt.status = "query_error"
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

    if rt.job then
        rt.status = rt.jobError
            and "job_error"
            or "crafting"
        return
    end

    if not rt.craftable then
        rt.status = "unbound"
        return
    end

    if paused then
        rt.status = "paused"
        return
    end

    if not rt.conditionMet then
        rt.status = "waiting"
        return
    end

    local now = computer.uptime()

    if now < rt.nextRequest then
        rt.status = "cooldown"
        return
    end

    if now < self.nextRequest
        or not canSubmit() then

        rt.status = "ready"
        return
    end

    self:request(rule, rt)
end

-- Round-robin scheduler

local ignoredFields = {
    lastCheck = true,
    nextCheck = true,
    checkDelay = true,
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

function Scheduler:step(paused, canSubmit)
    if self:refreshME() then
        return true
    end

    local count = #self.ids

    for _ = 1, count do
        local id = self.ids[self.cursor]

        self.cursor = self.cursor % count + 1

        local rule = self.state.rules[id]
        local rt = self.runtime[id]

        local group =
            self.state.groups[rule.groupId]

        local now = computer.uptime()

        if rt.job and now >= rt.nextPoll then
            local before = self:snapshot(id)

            self:pollJob(rt)

            return snapshotChanged(
                before, self:snapshot(id)
            )
        end

        if self.me
            and not rt.bindAttempted
            and now >= self.nextBind then

            self:bind(rt)

            self.nextBind = computer.uptime()
                + self.config.bindInterval

            return true
        end

        if not rule.enabled or not group.enabled then
            if rt.status ~= "disabled" then
                rt.status = "disabled"
                return true
            end

        elseif not self.me then
            if rt.status ~= "no_interface" then
                rt.status = "no_interface"
                return true
            end

        elseif now >= rt.nextCheck then
            local before = self:snapshot(id)

            self:check(
                rule, rt, paused, canSubmit
            )

            return snapshotChanged(
                before, self:snapshot(id)
            )
        end
    end

    return false
end

-- Public runtime snapshot
-- No userdata references are exported.

function Scheduler:snapshot(id)
    local rt = self.runtime[id]

    if not rt then
        return {status = "unbound"}
    end

    return {
        status = rt.status,
        bound = rt.craftable ~= nil,
        active = rt.job ~= nil,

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

        checkDelay = rt.checkDelay,
        lastError = rt.jobError
            or rt.bindError
            or rt.queryError
            or rt.requestError,
    }
end

return Scheduler
