local Theme = require("ocui.theme")
local M = {}
local Node = {}; Node.__index = Node
local generic = {name = "node"}
local function copy(t)
  local result = {}; for k, v in pairs(t or {}) do result[k] = v end; return result
end
local function children(value)
  if value == nil or value == false then return {} end
  if value.type then return {value} end
  assert(type(value) == "table", "children must be nodes or an array")
  local result, last = {}, 0
  for k in pairs(value) do
    assert(type(k) == "number" and k >= 1 and k % 1 == 0, "invalid children index")
    last = math.max(last, k)
  end
  for i = 1, last do
    local v = value[i]
    if v ~= nil and v ~= false then
      assert(type(v) == "table" and v.type, "child must be a vnode")
      result[#result + 1] = v
    end
  end
  return result
end
function M.h(def, props, list)
  props = copy(props)
  list = children(list or props.children)
  props.children = nil
  assert(props.key == nil or type(props.key) == "string" or
    (type(props.key) == "number" and props.key == props.key), "key must be string or number")
  return {type = def or generic, key = props.key, props = props, children = list}
end
function M.node(props, list) return M.h(generic, props, list) end
function M.define(name, def)
  assert(type(name) == "string" and type(def) == "table", "define(name, definition)")
  def.name = name
  return function(props, list) return M.h(def, props, list) end
end
function M.row(props, list)
  props = copy(props); props.layout = copy(props.layout); props.layout.direction = "row"
  return M.node(props, list)
end
function M.column(props, list)
  props = copy(props); props.layout = copy(props.layout); props.layout.direction = "column"
  return M.node(props, list)
end
function M.stack(props, list)
  props = copy(props); props.layout = copy(props.layout); props.layout.direction = "stack"
  return M.node(props, list)
end
function Node:invalidate() if self.alive then self.runtime:invalidate() end end
function Node:focus() return self.runtime.events:focus(self) end
function Node:defer(cleanup)
  assert(self.alive,"cannot attach cleanup to an unmounted node")
  assert(type(cleanup) == "function", "cleanup must be a function")
  self.cleanups[#self.cleanups + 1] = cleanup
  return cleanup
end
function Node:after(delay, fn) return self.runtime:after(delay, fn, self) end
function Node:every(interval, fn) return self.runtime:every(interval, fn, self) end
function Node:effect(fn, opts)
  assert(self.alive,"cannot attach effect to an unmounted node")
  local e = require("ocui.state").effect(fn, opts)
  self:defer(function() e:dispose() end)
  return e
end
local function hook(node, name, ...)
  local fn = node.type[name]
  if fn then return fn(node, ...) end
end
local function context(node, parent, base)
  node.ctx = {runtime = node.runtime,
    theme = Theme.extend(parent and parent.ctx.theme or base.theme, node.props.theme)}
  node.ctx.invalidate = function() node:invalidate() end
  node.theme = node.ctx.theme
end
function M.unmount(node)
  if not node or not node.alive then return end
  node.alive = false
  local firstError
  local function safe(fn, ...)
    local ok, err = pcall(fn, ...); if not ok and not firstError then firstError = err end
  end
  for i = #node.children, 1, -1 do safe(M.unmount, node.children[i]) end
  safe(hook, node, "unmount", node.ctx)
  for i = #node.cleanups, 1, -1 do safe(node.cleanups[i]) end
  node.cleanups, node.children = {}, {}
  node.runtime:_cancelOwner(node)
  if firstError then error(firstError, 0) end
end
local reconcile
local function reconcileChildren(parent, vchildren, base)
  local seen = {}
  for _, v in ipairs(vchildren) do
    if v.key ~= nil then
      assert(not seen[v.key], "duplicate sibling key: " .. tostring(v.key)); seen[v.key] = true
    end
  end
  local old, keyed, used, nextChildren = parent.children, {}, {}, {}
  for _, node in ipairs(old) do if node.key ~= nil then keyed[node.key] = node end end
  -- Publish progressively so cleanup can reach nodes created before a failed mount.
  parent.children = nextChildren
  local ok, err = xpcall(function()
    for i, v in ipairs(vchildren) do
      local candidate = v.key ~= nil and keyed[v.key] or (old[i] and old[i].key == nil and old[i] or nil)
      if candidate then used[candidate] = true end
      nextChildren[i] = reconcile(candidate, v, parent, base)
    end
  end, debug.traceback)
  local cleanupError
  for _, node in ipairs(old) do
    if not ok or not used[node] then
      local good, why = pcall(M.unmount, node)
      if not good and not cleanupError then cleanupError = why end
    end
  end
  if not ok then error(err, 0) end
  if cleanupError then error(cleanupError, 0) end
end
reconcile = function(old, v, parent, base)
  assert(type(v) == "table" and type(v.type) == "table", "expected vnode")
  if old and (old.type ~= v.type or old.key ~= v.key) then M.unmount(old); old = nil end
  local node = old or setmetatable({type = v.type, key = v.key, children = {},
    state = {}, cleanups = {}, runtime = base.runtime, alive = true}, Node)
  local previous = node.props
  node.props, node.parent = v.props, parent
  local ok, err = xpcall(function()
    context(node, parent, base)
    if old then hook(node, "update", previous, node.ctx)
    else
      node.state = hook(node, "create", node.ctx) or node.state
      assert(type(node.state)=="table", "create must return state table or nil")
    end
    local list = v.children
    if node.type.build then list = children(node.type.build(node, node.ctx)) end
    reconcileChildren(node, list, base)
    if not old then hook(node, "mount", node.ctx) end
  end, debug.traceback)
  if not ok then pcall(M.unmount, node); error(err, 0) end
  return node
end
M.reconcile = reconcile
return M
