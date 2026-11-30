-- Raw OpenComputers signals -> generic tree events. No widget semantics.
local Events = {}
Events.__index = Events

local Event = {}
Event.__index = Event
local NO_PLAYER = {}

function Event:stopPropagation()
  self.propagationStopped = true
end

function Event:stopImmediatePropagation()
  self.immediatePropagationStopped = true
  self.propagationStopped = true
end

function Event:preventDefault()
  self.defaultPrevented = true
end

function Event:capturePointer()
  if self.button == nil then return false end
  return self._owner:capture(self.currentTarget or self.target, self.button, self.player)
end

function Event:releasePointer()
  if self.button == nil then return false end
  return self._owner:release(self.button, self.player)
end

function Event:focus(node)
  return self._owner:focus(node or self.currentTarget or self.target)
end

local function props(node)
  return node.props or {}
end

local function contains(rect, x, y)
  return rect and rect.width > 0 and rect.height > 0
    and x >= rect.x and y >= rect.y
    and x < rect.x + rect.width and y < rect.y + rect.height
end

function Events.new(options)
  options = options or {}
  return setmetatable({
    root = options.root,
    screen = options.screen,
    keyboards = options.keyboards,
    context = options.context,
    onInvalidate = options.onInvalidate,
    focused = nil,
    captures = {},
    shifts = {},
    disposed = false,
  }, Events)
end

-- Reachability is checked as well as alive: a stale tree cannot capture input.
function Events:_eligible(node, pointer)
  if not node or self.disposed then return false end
  local current = node
  while current do
    local p = props(current)
    if current.alive == false or p.hidden or p.disabled
      or (pointer and p.pointerEvents == "none") then return false end
    if current == self.root then return true end
    current = current.parent
  end
  return false
end

function Events:setRoot(root)
  self.root = root
  self:prune()
end

function Events:hitTest(x, y)
  if type(x) ~= "number" or type(y) ~= "number" then return nil end
  local function visit(node)
    local p = props(node)
    if node.alive == false or p.hidden or p.disabled or p.pointerEvents == "none"
      or not contains(node.bounds, x, y)
      or (node.clip and not contains(node.clip, x, y)) then return nil end
    local children = node.children or {}
    for i = #children, 1, -1 do
      local hit = visit(children[i])
      if hit then return hit end
    end
    if p.pointerEvents ~= "children" then return node end
  end
  if self.root and not self.disposed then return visit(self.root) end
end

function Events:_event(kind, fields)
  local event = fields or {}
  event.type = kind
  event._owner = self
  event.defaultPrevented = false
  event.propagationStopped = false
  event.immediatePropagationStopped = false
  return setmetatable(event, Event)
end

function Events:_invoke(node, event, capture, phase)
  if node.alive == false then return end
  event.currentTarget = node
  event.phase = phase
  if event.x and node.bounds then
    event.localX = event.x - node.bounds.x + 1
    event.localY = event.y - node.bounds.y + 1
  else
    event.localX, event.localY = nil, nil
  end
  local name = capture and "onCapture" or "onEvent"
  local handler = props(node)[name]
  if handler == nil then handler = node.type and node.type[name] end
  if handler then handler(event, node, node.ctx or self.context) end
end

function Events:_propagate(event)
  if not event.target then return event end
  -- Freeze the route before calling user code; reconciliation may change it.
  local route, node = {}, event.target
  while node do
    route[#route + 1] = node
    if node == self.root then break end
    node = node.parent
  end
  if route[#route] ~= self.root then return event end
  for i = #route, 2, -1 do
    self:_invoke(route[i], event, true, "capture")
    if event.propagationStopped then
      event.currentTarget, event.phase, event.localX, event.localY = nil, nil, nil, nil
      return event
    end
  end
  self:_invoke(route[1], event, true, "target")
  if not event.immediatePropagationStopped then
    self:_invoke(route[1], event, false, "target")
  end
  if not event.propagationStopped then
    for i = 2, #route do
      self:_invoke(route[i], event, false, "bubble")
      if event.propagationStopped then break end
    end
  end
  event.currentTarget, event.phase, event.localX, event.localY = nil, nil, nil, nil
  return event
end

function Events:focus(node)
  if node and (not self:_eligible(node, false) or not props(node).focusable) then
    return false
  end
  if self.disposed then return false end
  if self.focused == node then return true end
  local previous = self.focused
  self.focused = node
  if self.onInvalidate then self.onInvalidate() end
  if previous then
    self:_propagate(self:_event("blur", { target = previous, relatedTarget = node }))
  end
  -- A blur handler may choose a different focus.
  if node and self.focused == node then
    self:_propagate(self:_event("focus", { target = node, relatedTarget = previous }))
  end
  return self.focused == node
end

function Events:getFocus()
  self:prune()
  return self.focused
end

function Events:focusNext(reverse)
  local list = {}
  local function visit(node)
    if not self:_eligible(node, false) then return end
    if props(node).focusable then list[#list + 1] = node end
    for _, child in ipairs(node.children or {}) do visit(child) end
  end
  if self.root then visit(self.root) end
  if #list == 0 then return self:focus(nil) end
  local index
  for i, item in ipairs(list) do
    if item == self.focused then index = i; break end
  end
  local nextIndex
  if not index then nextIndex = reverse and #list or 1
  else nextIndex = (index - 1 + (reverse and -1 or 1)) % #list + 1 end
  return self:focus(list[nextIndex])
end

function Events:capture(node, button, player)
  if type(button) ~= "number" or not self:_eligible(node, true) then return false end
  local key = player == nil and NO_PLAYER or player
  local captures = self.captures[key]
  if not captures then captures = {}; self.captures[key] = captures end
  captures[button] = node
  return true
end

function Events:release(button, player)
  local key = player == nil and NO_PLAYER or player
  local captures = self.captures[key]
  if not captures or button == nil then return false end
  local existed = captures[button] ~= nil
  captures[button] = nil
  if next(captures) == nil then self.captures[key] = nil end
  return existed
end

function Events:prune()
  if self.focused and (not self:_eligible(self.focused, false)
    or not props(self.focused).focusable) then self:focus(nil) end
  for player, captures in pairs(self.captures) do
    for button, node in pairs(captures) do
      if not self:_eligible(node, true) then captures[button] = nil end
    end
    if next(captures) == nil then self.captures[player] = nil end
  end
end

function Events:_shift(address, player, code, down)
  local playerKey = player == nil and NO_PLAYER or player
  local keyboard = self.shifts[address]
  if not keyboard then keyboard = {}; self.shifts[address] = keyboard end
  local keys = keyboard[playerKey]
  if not keys then keys = {}; keyboard[playerKey] = keys end
  if code == 42 or code == 54 then keys[code] = down or nil end
  local result = keys[42] or keys[54] or false
  if next(keys) == nil then keyboard[playerKey] = nil end
  if next(keyboard) == nil then self.shifts[address] = nil end
  return result
end

function Events:dispatch(name, ...)
  if self.disposed then return nil end
  local address, a, b, c, player = ...
  local pointer = name == "touch" or name == "drag" or name == "drop" or name == "scroll"
  local keyboard = name == "key_down" or name == "key_up" or name == "clipboard"
  if not pointer and not keyboard then return nil end
  if type(address) ~= "string" then return nil end
  if pointer and self.screen and address ~= self.screen then return nil end
  if keyboard and self.keyboards and not self.keyboards[address] then return nil end
  self:prune()
  local event
  if pointer then
    if type(a) ~= "number" or type(b) ~= "number" then return nil end
    local button = name ~= "scroll" and c or nil
    -- A new touch begins a new gesture even if an earlier drop was lost.
    if name == "touch" then self:release(button, player) end
    local captures = self.captures[player == nil and NO_PLAYER or player]
    local target = button ~= nil and captures and captures[button] or nil
    target = target or self:hitTest(a, b)
    event = self:_event(name, {
      target = target, address = address, x = a, y = b,
      button = button, direction = name == "scroll" and c or nil, player = player,
    })
    -- Release in a finally-style path, including when a drop handler throws.
    if name == "drop" then
      local ok, result = pcall(self._propagate, self, event)
      self:release(button, player)
      if not ok then error(result, 0) end
    else
      self:_propagate(event)
    end
    if name == "touch" and not event.defaultPrevented then
      local focusTarget = target
      while focusTarget and not props(focusTarget).focusable do
        focusTarget = focusTarget.parent
      end
      self:focus(focusTarget)
    end
  else
    if name == "clipboard" then
      event = self:_event(name, { target = self.focused, address = address, text = a, player = b })
    else
      -- key_down/up: keyboardAddress, char, scancode, playerName.
      event = self:_event(name, {
        target = self.focused, address = address, char = a, code = b, player = c,
        shift = self:_shift(address, c, b, name == "key_down"),
      })
    end
    self:_propagate(event)
    if name == "key_down" and b == 15 and not event.defaultPrevented then
      self:focusNext(event.shift)
    end
  end
  return event
end

function Events:dispose()
  self.focused, self.root = nil, nil
  self.captures, self.shifts = {}, {}
  self.disposed = true
end

return Events
