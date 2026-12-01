local Element = require("ocui.element")
local Layout = require("ocui.layout")
local Renderer = require("ocui.renderer")
local Events = require("ocui.events")
local State = require("ocui.state")
local Theme = require("ocui.theme")
local Runtime = {}; Runtime.__index = Runtime

local function noop() end

local NO_PROFILER = {
  begin = noop,
  finish = noop,
  observe = noop,
}

local function positive(value, name, zero)
  assert(type(value) == "number" and value < math.huge and value >= (zero and 0 or 0)
    and (zero or value > 0), name .. " must be a finite " .. (zero and "non-negative" or "positive") .. " number")
  return value
end
local function tryRequire(name)
  local ok, mod = pcall(require, name); if ok then return mod end
end
function Runtime.new(options)
  local o = options or {}
  assert(type(o.view) == "function", "runtime requires view(ctx)")
  local component = o.component or tryRequire("component")
  local gpu = o.gpu or (component and component.gpu)
  assert(gpu, "no primary GPU")
  local computer = not o.clock and tryRequire("computer")
  local self = setmetatable({options=o, gpu=gpu, component=component,
    clock=o.clock or (computer and computer.uptime) or os.clock,
    pull=o.pull, view=o.view, timers={}, nextTimer=0, dirty=true,
    lastFrame=-math.huge, nextSizeCheck=0, closed=false, stopped=false,
    frameInterval=1/positive(o.fps or 20, "fps"),
    pollInterval=positive(o.pollInterval or 0.5, "pollInterval"),
    theme=Theme.extend(nil, o.theme), started=false}, Runtime)
  self.screen = o.screen or (gpu.getScreen and gpu.getScreen())
  self.context = {runtime=self, theme=self.theme, invalidate=function() self:invalidate() end}
  self.renderer = Renderer.new(gpu, {unicode=o.unicode,
    foreground=Theme.get(self.theme,"foreground",0xFFFFFF), background=Theme.get(self.theme,"background",0)})
  self.events = Events.new({screen=self.screen, keyboards=o.keyboards,
    context=self.context, onInvalidate=function() self:invalidate() end})
  self.effect = State.effect(function() self:_frame() end,
    {lazy=true, scheduler=function() self:invalidate() end})
  return self
end
function Runtime:invalidate()
  if not self.closed then self.dirty=true end
end
function Runtime:invalidateScreen()
  self.renderer:invalidate(); self:invalidate()
end
function Runtime:setTheme(tokens)
  self.theme=Theme.extend(nil, tokens); self.context.theme=self.theme; self:invalidate()
end
function Runtime:_refreshKeyboards()
  if self.options.keyboards ~= nil then return end
  if not self.component then return end -- injected host adapter may accept all keyboards
  local keyboards = {}
  if self.screen then
    local ok, addresses = pcall(function() return self.component.proxy(self.screen).getKeyboards() end)
    if ok then for _, address in ipairs(addresses or {}) do keyboards[address]=true end end
  end
  self.events.keyboards=keyboards
end
function Runtime:_start()
  if self.started then return end
  self.started=true
  local g = self.gpu
  -- No depth, palette or resolution change. Select screen buffer on cards that have VRAM.
  self.saved={}
  if g.getActiveBuffer and g.setActiveBuffer then
    self.saved.active=g.getActiveBuffer(); assert(g.setActiveBuffer(0), "cannot select GPU screen buffer")
  end
  self.saved.fg,self.saved.fgPalette=g.getForeground()
  self.saved.bg,self.saved.bgPalette=g.getBackground()
  self.term=self.options.term or (not self.options.gpu and tryRequire("term"))
  if self.term then
    self.saved.cursorX,self.saved.cursorY=self.term.getCursor()
    self.saved.blink=self.term.getCursorBlink()
    self.term.setCursorBlink(false)
  end
  self:_refreshKeyboards()
  self:_checkSize(true)
end
function Runtime:_checkSize(force)
  local now=self.clock()
  if not force and now < self.nextSizeCheck then return end
  self.nextSizeCheck=now+self.pollInterval
  local g=self.gpu
  if g.getScreen then assert(g.getScreen()==self.screen, "GPU screen binding changed; create a new runtime") end
  if g.getActiveBuffer then assert(g.getActiveBuffer()==0, "GPU active buffer changed while UI owns screen") end
  local w,h
  if g.getViewport then w,h=g.getViewport() else w,h=g.getResolution() end
  local depth=g.getDepth and g.getDepth()
  if w~=self.renderer.width or h~=self.renderer.height then
    self.renderer:resize(w,h); self:invalidate()
  end
  if depth~=self.depth then self.depth=depth; self:invalidateScreen() end
end
local PAINT_OPERATIONS = {"Clear", "Fill", "Text", "Set", "MeasureText", "HalfPixel"}
local PAINT_COUNTERS = {"FillCells", "TextChars", "WidthQueries", "CellAllocations",
  "PutCalls", "PaintedNodes", "WideClears"}

local function newPaintMetrics()
  local m = {times={}, calls={}, widgets={}}
  for _, name in ipairs(PAINT_OPERATIONS) do m.times[name], m.calls[name] = 0, 0 end
  for _, name in ipairs(PAINT_COUNTERS) do m[name] = 0 end
  return m
end

local function paint(node, renderer, m)
  if node.props.hidden or not node.bounds or node.bounds.width==0 or node.bounds.height==0 then return end
  if node.type.paint or node.props.paint then
    local b,c=node.bounds,node.clip or node.bounds
    local canvas=renderer:canvas(b):clip({x=c.x-b.x+1,y=c.y-b.y+1,width=c.width,height=c.height})
    local draw = node.props.paint or node.type.paint
    if m then
      local started = os.clock()
      draw(node, canvas, node.ctx)
      local elapsed = os.clock() - started
      local name = node.type.name or "node"
      m.widgets[name] = (m.widgets[name] or 0) + elapsed
      m.PaintedNodes = m.PaintedNodes + 1
    else
      draw(node, canvas, node.ctx)
    end
  end
  for _,child in ipairs(node.children) do paint(child,renderer,m) end
end

local function reportPaint(p, epoch, m, elapsed)
  local total = 0
  for _, name in ipairs(PAINT_OPERATIONS) do
    local t = m.times[name]
    total = total + t
    p.observe("OCUI.Paint." .. name .. ".cpu", epoch, t)
    p.observe("OCUI.Paint." .. name .. "Calls", epoch, m.calls[name])
  end
  p.observe("OCUI.Paint.Other.cpu", epoch, math.max(0, elapsed - total))
  for _, name in ipairs(PAINT_COUNTERS) do
    p.observe("OCUI.Paint." .. name, epoch, m[name])
  end
  -- Widget totals include their Canvas calls; do not add them to primitive totals.
  for name, t in pairs(m.widgets) do
    p.observe("OCUI.Paint.Widget." .. name .. ".cpu", epoch, t)
  end
end

function Runtime:_frame()
  local p = self.options.profiler or NO_PROFILER
  local frameStarted = self.clock()

  local fe, fw, fc = p.begin()

  self.dirty = false

  -- View
  local e, w, c = p.begin()

  local vnode = self.view(self.context)

  assert(vnode and vnode.type,
    "view must return one vnode (wrap multiple roots in stack/row/column)")

  p.finish("OCUI.View", e, w, c)

  -- Reconcile
  e, w, c = p.begin()

  self.root = Element.reconcile(
    self.root, vnode, nil, self.context
  )

  p.finish("OCUI.Reconcile", e, w, c)

  -- Layout
  e, w, c = p.begin()

  Layout.layout(
    self.root,
    self.renderer.width,
    self.renderer.height,
    self.context
  )

  self.events:setRoot(self.root)

  p.finish("OCUI.Layout", e, w, c)

  -- Paint
  e, w, c = p.begin()
  local m = e and newPaintMetrics()
  local paintStarted = m and os.clock()
  self.renderer._paintMetrics = m or nil

  self.renderer:begin(
    Theme.get(self.theme, "foreground", 0xFFFFFF),
    Theme.get(self.theme, "background", 0)
  )

  paint(self.root, self.renderer, m)

  local paintElapsed = m and (os.clock() - paintStarted)
  self.renderer._paintMetrics = nil
  p.finish("OCUI.Paint", e, w, c)
  if m then reportPaint(p, e, m, paintElapsed) end

  -- GPU flush
  e, w, c = p.begin()

  self.stats = self.renderer:flush()

  p.finish("OCUI.Flush", e, w, c)

  p.observe("OCUI.GPU.setCalls",
    fe, self.stats.setCalls)

  p.observe("OCUI.GPU.colorCalls",
    fe, self.stats.colorCalls)

  p.observe("OCUI.GPU.cells",
    fe, self.stats.cells)

  p.finish("OCUI.Frame", fe, fw, fc)

  -- Input-to-frame latency
  if self.keyProfileEpoch then
    p.finish(
      "OCUI.KeyToFrame",
      self.keyProfileEpoch,
      self.keyProfileWall,
      self.keyProfileCPU
    )

    self.keyProfileEpoch = nil
  end

  self.lastFrame = frameStarted
end
function Runtime:_fail(err)
  self.stopped=true
  local ok,why=self:dispose()
  if not ok then err=tostring(err).."\ncleanup: "..tostring(why) end
  self.error=err
  return nil,err
end
-- Immediate frame for embedding/tests. Normal run/step respects fps.
function Runtime:render()
  if self.closed then return nil,"runtime is closed" end
  local ok,err=xpcall(function() self:_start(); self:_checkSize(true); self.effect:run() end,debug.traceback)
  if not ok then return self:_fail(err) end
  return self.stats
end
function Runtime:_addTimer(delay,interval,fn,owner)
  assert(not self.closed,"runtime is closed")
  positive(delay,"timer delay",true); assert(type(fn)=="function","timer callback must be a function")
  assert(not owner or (owner.runtime==self and owner.alive),"timer owner must be a live node in this runtime")
  self.nextTimer=self.nextTimer+1
  local id=self.nextTimer
  self.timers[id]={id=id,due=self.clock()+delay,interval=interval,fn=fn,owner=owner}
  return id
end
function Runtime:after(delay,fn,owner) return self:_addTimer(delay,nil,fn,owner) end
function Runtime:every(interval,fn,owner)
  positive(interval,"timer interval"); return self:_addTimer(interval,interval,fn,owner)
end
function Runtime:cancel(id) local found=self.timers[id]~=nil; self.timers[id]=nil; return found end
function Runtime:_cancelOwner(owner)
  for id,t in pairs(self.timers) do if t.owner==owner then self.timers[id]=nil end end
end
function Runtime:_timers()
  local now=self.clock(); local due={}
  for _,t in pairs(self.timers) do if t.due<=now then due[#due+1]=t end end
  table.sort(due,function(a,b) return a.due<b.due or (a.due==b.due and a.id<b.id) end)
  for _,t in ipairs(due) do
    if self.stopped then break end
    if self.timers[t.id]==t then
      if t.owner and not t.owner.alive then self.timers[t.id]=nil
      else
        if t.interval then t.due=now+t.interval else self.timers[t.id]=nil end
        t.fn(self,t.id)
      end
    end
  end
end
function Runtime:_signal(name,...)
  if name=="interrupted" then self:stop(); return end
  if name=="screen_resized" and select(1,...)==self.screen then self:_checkSize(true); self:invalidateScreen() end
  if name=="component_added" or name=="component_removed" then self:_refreshKeyboards(); self:_checkSize(true) end
  if self.options.onSignal then self.options.onSignal(self,name,...) end
  if not self.stopped then
    -- Signals, focus changes and explicit invalidate() schedule actual changes.
    -- Read-only input should not rebuild/layout/paint the entire tree.
    local p = self.options.profiler or NO_PROFILER
    local e, w, c = p.begin()

    self.events:dispatch(name, ...)

    p.finish("OCUI.Event", e, w, c)

    if name == "key_down" and e and self.dirty then
      if self.keyProfileEpoch ~= e then
        self.keyProfileEpoch = e
        self.keyProfileWall = w
        self.keyProfileCPU = c
      end
    end
  end
end
function Runtime:dispatch(name,...)
  if self.closed then return nil,"runtime is closed" end
  local args=table.pack(...)
  local ok,err=xpcall(function()
    self:_start()
    State.batch(function() self:_signal(name,table.unpack(args,1,args.n)) end)
  end,debug.traceback)
  if not ok then return self:_fail(err) end
  return true
end
function Runtime:_step(timeout)
  self:_start(); self:_checkSize(); self:_timers()
  local now=self.clock()
  if self.dirty and now>=self.lastFrame+self.frameInterval and not self.stopped then self.effect:run() end
  if self.stopped then return end
  local wait=math.min(timeout,self.pollInterval,math.max(0,self.nextSizeCheck-self.clock()))
  if self.dirty then wait=math.min(wait,math.max(0,self.lastFrame+self.frameInterval-self.clock())) end
  for _,t in pairs(self.timers) do wait=math.min(wait,math.max(0,t.due-self.clock())) end
  if not self.pull then self.pull=require("event").pull end
  local signal=table.pack(self.pull(wait))
  if signal[1] then State.batch(function() self:_signal(table.unpack(signal,1,signal.n)) end) end
  self:_timers()
  if self.dirty and self.clock()>=self.lastFrame+self.frameInterval and not self.stopped then self.effect:run() end
end
function Runtime:step(timeout)
  if self.closed then return nil,"runtime is closed" end
  timeout=timeout==nil and self.pollInterval or positive(timeout,"step timeout",true)
  local ok,err=xpcall(function() self:_step(timeout) end,debug.traceback)
  if not ok then return self:_fail(err) end
  return true
end
function Runtime:stop() self.stopped=true end
function Runtime:run()
  while not self.closed and not self.stopped do
    local ok,err=self:step()
    if not ok then return nil,err end
  end
  if self.error then return nil,self.error end
  return self:dispose()
end
function Runtime:dispose()
  if self.closed then return true end
  self.closed,self.stopped=true,true
  local errors={}
  local function safe(fn,...)
    local ok,err=pcall(fn,...); if not ok then errors[#errors+1]=tostring(err) end
  end
  safe(self.effect.dispose,self.effect)
  safe(Element.unmount,self.root); self.root=nil
  safe(self.events.dispose,self.events); self.timers={}
  if self.started and self.saved then
    local g,s=self.gpu,self.saved
    -- Do not paint or change a different screen if another program rebound the card.
    local own=true
    if g.getScreen then local ok,screen=pcall(g.getScreen); own=ok and screen==self.screen end
    if own then
      if g.setActiveBuffer then safe(function() assert(g.setActiveBuffer(0),"GPU buffer selection failed") end) end
      if s.fg~=nil then safe(function() assert(g.setForeground(s.fg,s.fgPalette),"GPU foreground restore failed") end) end
      if s.bg~=nil then safe(function() assert(g.setBackground(s.bg,s.bgPalette),"GPU background restore failed") end) end
      if self.options.clearOnExit~=false then
        safe(function() local w,h=g.getResolution(); assert(g.fill(1,1,w,h," "),"GPU clear failed") end)
      end
      if s.active~=nil then safe(function() assert(g.setActiveBuffer(s.active),"GPU buffer restore failed") end) end
    end
    if self.term and s.cursorX then
      safe(self.term.setCursor,s.cursorX,s.cursorY)
      safe(self.term.setCursorBlink,s.blink)
    end
  end
  if #errors>0 then return nil,table.concat(errors,"\n") end
  return true
end
return Runtime
