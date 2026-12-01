-- Character-grid compositor. GPU proxies use dot calls (OpenComputers API).
local Renderer = {}
Renderer.__index = Renderer
local Canvas = {}
Canvas.__index = Canvas

local function integer(n, name, low)
  if not (type(n) == "number" and n > -math.huge and n < math.huge and n == math.floor(n) and n >= (low or 1)) then
    error((name or "coordinate") .. " must be an integer >= " .. (low or 1), 2)
  end
  return n
end

-- Used only outside OC. OC's unicode.charWidth is the source of truth in-game.
local function fallbackWidth(ch)
  local cp = utf8.codepoint(ch)
  if cp < 32 or (cp >= 127 and cp < 160) then return 0 end
  if (cp >= 0x1100 and cp <= 0x115F) or cp == 0x2329 or cp == 0x232A or
    (cp >= 0x2E80 and cp <= 0xA4CF and cp ~= 0x303F) or
    (cp >= 0xAC00 and cp <= 0xD7A3) or (cp >= 0xF900 and cp <= 0xFAFF) or
    (cp >= 0xFE10 and cp <= 0xFE19) or (cp >= 0xFE30 and cp <= 0xFE6F) or
    (cp >= 0xFF00 and cp <= 0xFF60) or (cp >= 0xFFE0 and cp <= 0xFFE6) or
    (cp >= 0x20000 and cp <= 0x3FFFD) then return 2 end
  if (cp >= 0x0300 and cp <= 0x036F) or (cp >= 0xFE00 and cp <= 0xFE0F) then return 0 end
  return 1
end

local function unicodeAPI(injected)
  if injected then return injected end
  local ok, native = pcall(require, "unicode")
  if ok then return native end
  assert(utf8 and utf8.codes, "native unicode module or Lua 5.3 utf8 is required")
  return {charWidth = fallbackWidth}
end

local function chars(s)
  -- Lua 5.3 utf8.codes also rejects malformed UTF-8 instead of corrupting cells.
  local iter, state, pos = utf8.codes(s)
  return function()
    local start, cp = iter(state, pos)
    pos = start
    if not start then return end
    return utf8.char(cp)
  end
end

local function color(c)
  return integer(c, "RGB color", 0) <= 0xFFFFFF and c or error("RGB color exceeds 0xFFFFFF")
end

local function cell(ch, fg, bg, w)
  return {char = ch, foreground = fg, background = bg, width = w}
end

-- Fixed-size caches: at most 512 widths and 8 colour pairs of 128 glyphs.
-- Cells are immutable; eviction does not invalidate existing frame references.
local function charWidth(r, ch)
  local cache = r._widthCache
  local w = cache[ch]
  if w ~= nil then return w end
  local m = r._paintMetrics
  if m then m.WidthQueries = m.WidthQueries + 1 end
  w = r.unicode.charWidth(ch)
  if r._cacheWidths and r._widthCount < 512 then
    cache[ch], r._widthCount = w, r._widthCount + 1
  end
  return w
end

local function colourBucket(r, fg, bg)
  local key = fg*0x1000000+bg
  local bucket = r._cellCache[key]
  if bucket then return bucket end
  local slot = r._cellSlot
  local old = r._cellKeys[slot]
  if old then r._cellCache[old] = nil end
  bucket = {fg=fg, bg=bg, cells={}, count=0}
  r._cellCache[key], r._cellKeys[slot] = bucket, key
  r._cellSlot = slot % 8 + 1
  return bucket
end

local function newSingle(r, bucket, key, ch)
  local c = cell(ch, bucket.fg, bucket.bg, 1)
  if bucket.count < 128 then
    bucket.cells[key], bucket.count = c, bucket.count+1
  end
  local m = r._paintMetrics
  if m then m.CellAllocations = m.CellAllocations+1 end
  return c
end

local function singleCell(r, ch, fg, bg)
  local bucket = colourBucket(r, fg, bg)
  local key = #ch == 1 and ch:byte() or ch
  return bucket.cells[key] or newSingle(r, bucket, key, ch)
end

local function intersect(a, b)
  local x, y = math.max(a.x, b.x), math.max(a.y, b.y)
  return {x = x, y = y, width = math.max(0, math.min(a.x+a.width, b.x+b.width)-x),
    height = math.max(0, math.min(a.y+a.height, b.y+b.height)-y)}
end

function Renderer.new(gpu, opts)
  opts = opts or {}
  -- OC proxy methods are tables with __call; host mocks often use functions.
  local setter = gpu and gpu.set
  local methodMeta = getmetatable(setter)
  assert(type(setter) == "function" or (type(methodMeta) == "table" and
    type(methodMeta.__call) == "function"), "GPU proxy is required")
  local w, h
  if gpu.getViewport then w, h = gpu.getViewport() else w, h = gpu.getResolution() end
  local self = setmetatable({gpu = gpu, unicode = unicodeAPI(opts.unicode),
    foreground = color(opts.foreground or 0xFFFFFF), background = color(opts.background or 0),
    committed = {}, desired = {}, _fg = nil, _bg = nil}, Renderer)
  assert(type(self.unicode.charWidth) == "function", "unicode.charWidth is required")
  -- An injected width provider may have non-standard ASCII or mutable widths.
  self._cacheWidths = not opts.unicode
  self._widthCache, self._widthCount = {}, 0
  self._cellCache, self._cellKeys, self._cellSlot = {}, {}, 1
  self:resize(w, h)
  return self
end

function Renderer:resize(w, h)
  self.width, self.height = integer(w, "width"), integer(h, "height")
  self:invalidate()
  self:begin()
end

function Renderer:invalidate()
  self.committed = {}
  self._fg, self._bg = nil, nil
end

function Renderer:begin(fg, bg)
  self.foreground = color(fg or self.foreground)
  self.background = color(bg or self.background)
  -- Keep backing arrays between frames; replacing them creates substantial GC
  -- pressure on low-memory OC machines even when the visible frame is unchanged.
  self.desired = self.desired or {}
  -- Cell records are immutable. Sharing the clear cell avoids thousands of
  -- tables on small OC machines; committed frames hold only a shallow array.
  local blank = singleCell(self, " ", self.foreground, self.background)
  local count = self.width*self.height
  for i = 1, count do self.desired[i] = blank end
  for i = count+1, #self.desired do self.desired[i] = nil end
  return self
end

function Renderer:canvas(rect)
  rect = rect or {x = 1, y = 1, width = self.width, height = self.height}
  integer(rect.x, "x", -math.huge); integer(rect.y, "y", -math.huge)
  integer(rect.width, "width", 0); integer(rect.height, "height", 0)
  return setmetatable({renderer = self, originX = rect.x, originY = rect.y,
    width = rect.width, height = rect.height,
    _clip = intersect(rect, {x = 1, y = 1, width = self.width, height = self.height})}, Canvas)
end

function Canvas:clip(rect)
  integer(rect.x, "clip x", -math.huge); integer(rect.y, "clip y", -math.huge)
  integer(rect.width, "clip width", 0); integer(rect.height, "clip height", 0)
  return setmetatable({renderer = self.renderer, originX = self.originX, originY = self.originY,
    width = self.width, height = self.height,
    _clip = intersect(self._clip, {x = self.originX+rect.x-1, y = self.originY+rect.y-1,
      width = rect.width, height = rect.height})}, Canvas)
end

function Renderer:_clearFootprint(x, y)
  local i = (y-1)*self.width+x
  local old = self.desired[i]
  if old.width == 0 then i, x = i-1, x-1; old = self.desired[i] end
  if old.width == 2 then
    -- A GPU glyph is atomic: covering either half removes the old pair.
    local m = self._paintMetrics
    if m then m.WideClears = m.WideClears + 1 end
    local blank = singleCell(self, " ", old.foreground, old.background)
    self.desired[i], self.desired[i+1] = blank, blank
  end
end

function Canvas:_put(x, y, ch, fg, bg, w, shared)
  local r, clip = self.renderer, self._clip
  x, y = self.originX+x-1, self.originY+y-1
  if w < 1 or y < clip.y or y >= clip.y+clip.height or
    x < clip.x or x+w > clip.x+clip.width then return false end
  local i = (y-1)*r.width+x
  if r.desired[i].width ~= 1 then r:_clearFootprint(x, y) end
  if w == 2 and r.desired[i+1].width ~= 1 then r:_clearFootprint(x+1, y) end
  local m = r._paintMetrics
  if m then
    m.PutCalls = m.PutCalls + 1
    if w == 2 then m.CellAllocations = m.CellAllocations + 2 end
  end
  if w == 1 then
    r.desired[i] = shared or singleCell(r, ch, fg, bg)
  else
    r.desired[i] = shared or cell(ch, fg, bg, w)
    r.desired[i+1] = cell("", fg, bg, 0)
  end
  return true
end

function Canvas:set(x, y, ch, fg, bg)
  integer(x, "x", -math.huge); integer(y, "y", -math.huge)
  assert(type(ch) == "string" and utf8.len(ch) == 1, "set expects exactly one UTF-8 code point")
  fg, bg = color(fg or self.renderer.foreground), color(bg or self.renderer.background)
  local w = charWidth(self.renderer, ch)
  assert(w == 0 or w == 1 or w == 2, "unsupported character width")
  return self:_put(x, y, ch, fg, bg, w)
end

function Canvas:text(x, y, s, fg, bg)
  integer(x, "x", -math.huge); integer(y, "y", -math.huge)
  assert(type(s) == "string", "text expects a string")
  fg, bg = color(fg or self.renderer.foreground), color(bg or self.renderer.background)
  local r, clip = self.renderer, self._clip
  local m = r._paintMetrics
  -- Single-line printable ASCII has width one. Clip once and clear only
  -- wide glyphs crossing the two edges, exactly as in fill().
  if r._cacheWidths and not s:find("[^ -~]") then
    local len = #s
    if m then m.TextChars = m.TextChars + len end
    local ax, ay = self.originX+x-1, self.originY+y-1
    if ay < clip.y or ay >= clip.y+clip.height then return self end
    local first = math.max(1, clip.x-ax+1)
    local last = math.min(len, clip.x+clip.width-ax)
    if first > last then return self end
    local desired = r.desired
    local base = (ay-1)*r.width+ax-1
    if desired[base+first].width == 0 then r:_clearFootprint(ax+first-1, ay) end
    if desired[base+last].width == 2 then r:_clearFootprint(ax+last-1, ay) end
    local bucket = colourBucket(r, fg, bg)
    local cells = bucket.cells
    for i = first, last do
      local b = s:byte(i)
      desired[base+i] = cells[b] or newSingle(r, bucket, b, string.char(b))
    end
    return self
  end
  local initialX = x
  for ch in chars(s) do
    if ch == "\n" then x, y = initialX, y+1
    elseif ch ~= "\r" then
      if m then m.TextChars = m.TextChars + 1 end
      local w = charWidth(r, ch)
      assert(w == 0 or w == 1 or w == 2, "unsupported character width")
      self:_put(x, y, ch, fg, bg, w)
      x = x+w
    end
  end
  return self
end

function Canvas:measureText(s)
  local r = self.renderer
  if r._cacheWidths and not s:find("[^ -~]") then return #s, 1 end
  local w, line, h = 0, 0, 1
  for ch in chars(s) do
    if ch == "\n" then w, line, h = math.max(w, line), 0, h+1
    elseif ch ~= "\r" then
      line = line+charWidth(r, ch)
    end
  end
  return math.max(w, line), h
end

function Canvas:fill(x, y, w, h, ch, fg, bg)
  integer(x, "x", -math.huge); integer(y, "y", -math.huge)
  integer(w, "width", 0); integer(h, "height", 0)
  ch = ch or " "
  assert(type(ch) == "string" and utf8.len(ch) == 1 and charWidth(self.renderer, ch) == 1,
    "fill character must have display width one")
  fg, bg = color(fg or self.renderer.foreground), color(bg or self.renderer.background)
  -- Iterate only the visible rectangle even when callers use large geometry.
  local c = self._clip
  local x1, y1 = math.max(x, c.x-self.originX+1), math.max(y, c.y-self.originY+1)
  local x2 = math.min(x+w-1, c.x+c.width-self.originX)
  local y2 = math.min(y+h-1, c.y+c.height-self.originY)
  local shared = singleCell(self.renderer, ch, fg, bg)
  local m = self.renderer._paintMetrics
  if m then
    m.FillCells = m.FillCells + math.max(0, x2-x1+1)*math.max(0, y2-y1+1)
  end
  if x1 > x2 or y1 > y2 then return self end

  -- Clipping is already resolved. Only wide glyphs crossing either edge
  -- need clearing; pairs wholly inside the rectangle are overwritten.
  local r = self.renderer
  local desired, stride = r.desired, r.width
  local left, right = self.originX+x1-1, self.originX+x2-1
  local top, bottom = self.originY+y1-1, self.originY+y2-1
  for yy = top, bottom do
    local base = (yy-1)*stride
    local first, last = base+left, base+right
    if desired[first].width == 0 then r:_clearFootprint(left, yy) end
    if desired[last].width == 2 then r:_clearFootprint(right, yy) end
    for i = first, last do desired[i] = shared end
  end
  return self
end

function Canvas:halfPixel(x, y, value)
  integer(x, "x", -math.huge); integer(y, "half-pixel y", -math.huge)
  value = color(value)
  local row = math.floor((y-1)/2)+1
  local absX, absY = self.originX+x-1, self.originY+row-1
  local c, r = self._clip, self.renderer
  if absX < c.x or absX >= c.x+c.width or absY < c.y or absY >= c.y+c.height then return false end
  local old = r.desired[(absY-1)*r.width+absX]
  local top, bottom
  if old.char == "▀" then top, bottom = old.foreground, old.background
  elseif old.char == "▄" then top, bottom = old.background, old.foreground
  elseif old.char == "█" then top, bottom = old.foreground, old.foreground
  else top, bottom = old.background, old.background end
  if y % 2 == 1 then top = value else bottom = value end
  if top == bottom then return self:_put(x, row, " ", top, bottom, 1) end
  return self:_put(x, row, "▀", top, bottom, 1)
end

function Renderer:getCell(x, y)
  integer(x, "x"); integer(y, "y")
  if x > self.width or y > self.height then return nil end
  local c = self.desired[(y-1)*self.width+x]
  return cell(c.char, c.foreground, c.background, c.width)
end

local function call(gpu, method, ...)
  local ok, why = gpu[method](...)
  -- OC normally returns nil,reason for operational failures (e.g. low energy).
  -- Color setters return the previous numeric color, including zero.
  if ok == nil or ok == false then error("GPU " .. method .. " failed: " .. tostring(why), 2) end
end

function Renderer:flush()
  local stats = {setCalls = 0, colorCalls = 0, cells = 0}
  local ok, failure = xpcall(function()
    local w = self.width
    local desired, committed = self.desired, self.committed
    local dirty = self._dirty or {}
    self._dirty = dirty
    for y = 1, self.height do
      local base = (y-1)*w
      local first, last, count = w+1, 0, 0
      for x = 1, w do
        local new, old = desired[base+x], committed[base+x]
        local changed = new ~= old and (not old or new.char ~= old.char or
          new.foreground ~= old.foreground or new.background ~= old.background or new.width ~= old.width)
        dirty[x] = changed
        if changed then
          if first > x then first = x end
          last = x
          count = count+1
        end
      end
      -- Unchanged rows require no wide-character scan or GPU run building.
      if last > 0 then
        -- Dirty cells propagate across old and new wide-glyph edges. Expand
        -- the entire connected span (including a possible leftward chain).
        local x = first
        while count < w and x <= last do
          if dirty[x] then
            local left, right = x, x
            while left > 1 do
              local i = base+left-1
              local old = committed[i]
              if desired[i].width ~= 2 and (not old or old.width ~= 2) then break end
              left = left-1
            end
            while right < w do
              local i = base+right
              local old = committed[i]
              if not dirty[right+1] and desired[i].width ~= 2 and (not old or old.width ~= 2) then break end
              right = right+1
            end
            if left < first then first = left end
            if right > last then last = right end
            for j = left, right do dirty[j] = true end
            x = right+1
          else x = x+1 end
        end
        x = first
        while x <= last do
          local c = desired[base+x]
          if not dirty[x] or c.width == 0 then x = x+1
          else
            local start, fg, bg, run = x, c.foreground, c.background, {}
            while x <= last do
              c = desired[base+x]
              if not dirty[x] or c.foreground ~= fg or c.background ~= bg then break end
              if c.width > 0 then run[#run+1] = c.char; x = x+c.width else x = x+1 end
            end
            if self._fg ~= fg then call(self.gpu, "setForeground", fg, false); self._fg = fg; stats.colorCalls = stats.colorCalls+1 end
            if self._bg ~= bg then call(self.gpu, "setBackground", bg, false); self._bg = bg; stats.colorCalls = stats.colorCalls+1 end
            call(self.gpu, "set", start, y, table.concat(run))
            stats.setCalls, stats.cells = stats.setCalls+1, stats.cells+x-start
            -- Equal committed cells may retain their old immutable references.
            for j = base+start, base+x-1 do committed[j] = desired[j] end
          end
        end
      end
    end
  end, debug.traceback)
  if not ok then self:invalidate(); error(failure, 0) end
  return stats
end

-- Time public drawing primitives only, never the per-cell helpers.
-- The metrics table is present only during a profiled runtime Paint phase.
local function instrument(owner, method, name, getRenderer)
  local original = owner[method]
  owner[method] = function(self, ...)
    local m = getRenderer(self)._paintMetrics
    if not m then return original(self, ...) end
    local started = os.clock()
    local result = table.pack(original(self, ...))
    m.times[name] = m.times[name] + (os.clock() - started)
    m.calls[name] = m.calls[name] + 1
    return table.unpack(result, 1, result.n)
  end
end
local function rendererOf(canvas) return canvas.renderer end
instrument(Renderer, "begin", "Clear", function(r) return r end)
instrument(Canvas, "fill", "Fill", rendererOf)
instrument(Canvas, "text", "Text", rendererOf)
instrument(Canvas, "set", "Set", rendererOf)
instrument(Canvas, "measureText", "MeasureText", rendererOf)
instrument(Canvas, "halfPixel", "HalfPixel", rendererOf)

return Renderer
