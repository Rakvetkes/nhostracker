-- Dependency tracking is shared by signals, effects and runtime render observers.
local M = {}
local active, depth, draining = nil, 0, false
local queue, queued = {}, {}
local function drain()
  if depth > 0 or draining then return end
  draining = true
  local count = 0
  local ok, err = xpcall(function()
    while #queue > 0 do
      local job = table.remove(queue, 1)
      queued[job] = nil
      if not job.disposed then
        count = count + 1
        assert(count <= 10000, "reactive update cycle")
        if job.scheduler then job.scheduler(job) else job:run() end
      end
    end
  end, debug.traceback)
  draining = false
  if not ok then queue, queued = {}, {}; error(err, 0) end
end
local function schedule(job)
  if not job.disposed and not queued[job] then
    queued[job] = true
    if job.derived then
      local at=1
      while queue[at] and queue[at].derived do at=at+1 end
      table.insert(queue,at,job)
    else queue[#queue + 1] = job end
  end
end
function M.signal(value)
  local s = {value = value, observers = {}, listeners = {}}
  function s:get()
    if active then self.observers[active] = true; active.deps[self] = true end
    return self.value
  end
  function s:peek() return self.value end
  function s:set(nextValue)
    if self.value == nextValue then return false end
    local previous = self.value
    self.value = nextValue
    for job in pairs(self.observers) do schedule(job) end
    -- Subscription callbacks are queued too; batching coalesces to the final value.
    for job in pairs(self.listeners) do
      if not queued[job] then job.previous = previous end
      schedule(job)
    end
    drain()
    return true
  end
  function s:update(fn) return self:set(fn(self.value)) end
  function s:subscribe(fn)
    assert(type(fn) == "function", "subscriber must be a function")
    local job = {disposed = false}
    function job:run() fn(s.value, self.previous) end
    self.listeners[job] = true
    return function() job.disposed = true; self.listeners[job] = nil end
  end
  return s
end
function M.effect(fn, opts)
  opts = opts or {}
  local job = {deps = {}, disposed = false, scheduler = opts.scheduler, derived=opts.derived}
  function job:dispose()
    if self.disposed then return end
    self.disposed = true
    for s in pairs(self.deps) do s.observers[self] = nil end
    self.deps = {}
    if self.cleanup then local f = self.cleanup; self.cleanup = nil; M.untracked(f) end
  end
  function job:run()
    if self.disposed then return end
    assert(not self.running, "recursive effect")
    for s in pairs(self.deps) do s.observers[self] = nil end
    self.deps = {}
    if self.cleanup then local f = self.cleanup; self.cleanup = nil; M.untracked(f) end
    local parent = active
    active, self.running = self, true
    depth = depth + 1
    local ok, result = xpcall(fn, debug.traceback)
    active, self.running = parent, false
    depth = depth - 1
    if ok then self.cleanup = type(result) == "function" and result or nil end
    if not ok then error(result, 0) end
    drain()
    return result
  end
  if not opts.lazy then
    local ok, err = pcall(function() job:run() end)
    if not ok then job:dispose(); error(err, 0) end
  end
  return job
end
function M.batch(fn, ...)
  depth = depth + 1
  local result = table.pack(pcall(fn, ...))
  depth = depth - 1
  -- Even a failed batch has already changed signals; notify their observers.
  local ok, err = pcall(drain)
  if not result[1] then error(result[2], 0) end
  if not ok then error(err, 0) end
  return table.unpack(result, 2, result.n)
end
function M.untracked(fn, ...)
  local parent = active; active = nil
  local result = table.pack(pcall(fn, ...)); active = parent
  if not result[1] then error(result[2], 0) end
  return table.unpack(result, 2, result.n)
end
function M.computed(fn)
  local s = M.signal(nil)
  local effect = M.effect(function() s:set(fn()) end,{derived=true})
  return {get = function() return s:get() end,
    peek = function() return s:peek() end,
    subscribe = function(_, f) return s:subscribe(f) end,
    dispose = function() effect:dispose() end}
end
return M
