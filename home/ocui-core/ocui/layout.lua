-- Cell-based, single-line flex and overlay layout. No GPU or event dependencies.
local M = {}
local INF = math.huge
local max, min, floor = math.max, math.min, math.floor

local function integer(value, name, default, signed)
  if value == nil then return default end
  assert(type(value) == "number" and value == value and value ~= INF and
    value ~= -INF and value == floor(value) and (signed or value >= 0),
    name .. " must be " .. (signed and "an integer" or "a non-negative integer"))
  return value
end

local function weight(value, name)
  if value == nil then return 0 end
  assert(type(value) == "number" and value >= 0 and value < INF,
    name .. " must be a finite non-negative number")
  return value
end

local function choice(value, default, choices, name)
  value = value or default
  assert(choices[value], "invalid " .. name .. ": " .. tostring(value))
  return value
end

local aligns = {start=true, center=true, ["end"]=true, stretch=true}
local justifies = {start=true, center=true, ["end"]=true, ["space-between"]=true}
local directions = {row=true, column=true, stack=true}

local function style(pass, node)
  if pass.styles[node] then return pass.styles[node] end
  local l = (node.props or {}).layout or {}
  assert(type(l) == "table", "props.layout must be a table")
  local p = l.padding or 0
  local s = {}
  if type(p) == "number" then
    p = integer(p, "padding", 0)
    s.left, s.right, s.top, s.bottom = p, p, p, p
  else
    assert(type(p) == "table", "padding must be a number or table")
    s.left, s.right = integer(p.left, "padding.left", 0), integer(p.right, "padding.right", 0)
    s.top, s.bottom = integer(p.top, "padding.top", 0), integer(p.bottom, "padding.bottom", 0)
  end
  s.padWidth, s.padHeight = s.left+s.right, s.top+s.bottom
  for _, name in ipairs({"width", "height", "minWidth", "minHeight", "maxWidth", "maxHeight", "basis"}) do
    s[name] = integer(l[name], "layout." .. name)
  end
  s.minWidth, s.minHeight = s.minWidth or 0, s.minHeight or 0
  s.maxWidth, s.maxHeight = s.maxWidth or INF, s.maxHeight or INF
  assert(s.minWidth <= s.maxWidth and s.minHeight <= s.maxHeight, "layout minimum exceeds maximum")
  s.flexGrow, s.flexShrink = weight(l.flexGrow, "flexGrow"), weight(l.flexShrink, "flexShrink")
  s.gap = integer(l.gap, "layout.gap", 0)
  s.x, s.y = integer(l.x, "layout.x", 0, true), integer(l.y, "layout.y", 0, true)
  s.direction = choice(l.direction, "stack", directions, "direction")
  s.align = choice(l.align, "stretch", aligns, "align")
  s.alignSelf = l.alignSelf and choice(l.alignSelf, "stretch", aligns, "alignSelf")
  s.justify = choice(l.justify, "start", justifies, "justify")
  pass.styles[node] = s
  return s
end

local function clamp(value, lo, hi)
  return max(lo, min(hi, value))
end

local function constraint(value, name, default)
  if value == INF then return INF end
  return integer(value, name, default)
end

local function constraints(c)
  c = c or {}
  local result = {
    minWidth=constraint(c.minWidth, "constraints.minWidth", 0),
    minHeight=constraint(c.minHeight, "constraints.minHeight", 0),
    maxWidth=constraint(c.maxWidth, "constraints.maxWidth", INF),
    maxHeight=constraint(c.maxHeight, "constraints.maxHeight", INF)
  }
  assert(result.minWidth < INF and result.minHeight < INF, "constraint minima must be finite")
  assert(result.minWidth <= result.maxWidth and result.minHeight <= result.maxHeight,
    "constraint minimum exceeds maximum")
  return result
end

local function limits(c, s)
  -- The parent's maximum is a hard constraint, even when a child requests more.
  local maxW, maxH = min(c.maxWidth, s.maxWidth), min(c.maxHeight, s.maxHeight)
  return min(maxW, max(c.minWidth, s.minWidth)), min(maxH, max(c.minHeight, s.minHeight)), maxW, maxH
end

local function children(node)
  local result = {}
  for _, child in ipairs(node.children or {}) do
    if not (child.props or {}).hidden then result[#result+1] = child end
  end
  return result
end

-- Water filling with min/max freezing, then largest-remainder rounding. Stable
-- sibling order breaks equal remainders; an attainable integer budget is exact.
local function flex(items, available)
  local sizes, total = {}, 0
  for i, item in ipairs(items) do sizes[i], total = item.base, total+item.base end
  local grow = available > total
  local remaining = math.abs(available-total)
  local active = {}
  for i, item in ipairs(items) do
    local amount = grow and item.grow or item.shrink*item.base
    local capacity = grow and item.maximum-item.base or item.base-item.minimum
    if amount > 0 and capacity > 0 then active[#active+1] = {i=i, weight=amount, capacity=capacity} end
  end
  while remaining > 1e-8 and #active > 0 do
    local sum = 0
    for _, a in ipairs(active) do sum = sum+a.weight end
    local frozen, nextActive = 0, {}
    for _, a in ipairs(active) do
      local share = remaining*a.weight/sum
      if share >= a.capacity then
        sizes[a.i] = sizes[a.i]+(grow and a.capacity or -a.capacity)
        frozen = frozen+a.capacity
      else
        nextActive[#nextActive+1] = a
      end
    end
    if #nextActive == #active then
      for _, a in ipairs(active) do
        local share = remaining*a.weight/sum
        sizes[a.i] = sizes[a.i]+(grow and share or -share)
      end
      remaining = 0
    else
      remaining, active = max(0, remaining-frozen), nextActive
    end
  end
  local rounded, fractions, realTotal, integerTotal = {}, {}, 0, 0
  for i, value in ipairs(sizes) do
    -- Remove insignificant floating-point noise before flooring.
    local roundedDown = floor(value+1e-9)
    rounded[i], realTotal, integerTotal = roundedDown, realTotal+value, integerTotal+roundedDown
    fractions[#fractions+1] = {i=i, fraction=value-roundedDown}
  end
  table.sort(fractions, function(a,b)
    if math.abs(a.fraction-b.fraction) < 1e-9 then return a.i < b.i end
    return a.fraction > b.fraction
  end)
  local extra = floor(realTotal+0.5)-integerTotal
  for _, part in ipairs(fractions) do
    if extra <= 0 then break end
    if rounded[part.i] < items[part.i].maximum then
      rounded[part.i], extra = rounded[part.i]+1, extra-1
    end
  end
  return rounded
end

local function cacheKey(c)
  return table.concat({c.minWidth, c.minHeight, c.maxWidth, c.maxHeight}, ":")
end

local measureNode

local function rowItems(pass, node, row, crossMax)
  local items = {}
  for _, child in ipairs(children(node)) do
    local s = style(pass, child)
    local c = row and {maxWidth=INF, maxHeight=crossMax} or {maxWidth=crossMax, maxHeight=INF}
    local w,h = measureNode(pass, child, constraints(c))
    local minimum, maximum = row and s.minWidth or s.minHeight, row and s.maxWidth or s.maxHeight
    items[#items+1] = {node=child, base=clamp(s.basis or (row and w or h), minimum, maximum),
      minimum=minimum, maximum=maximum, grow=s.flexGrow, shrink=s.flexShrink}
  end
  return items
end

local function allocatedCross(pass, item, row, mainSize, crossMax)
  local c
  if row then c={minWidth=mainSize,maxWidth=mainSize,maxHeight=crossMax}
  else c={minHeight=mainSize,maxHeight=mainSize,maxWidth=crossMax} end
  local w,h = measureNode(pass, item.node, constraints(c))
  return row and h or w
end

measureNode = function(pass, node, c)
  if (node.props or {}).hidden then return 0,0 end
  local memo = pass.measures[node]
  local key = cacheKey(c)
  if memo and memo[key] then return memo[key][1], memo[key][2] end
  local s = style(pass,node)
  local minW,minH,maxW,maxH = limits(c,s)
  local finalW,finalH
  -- Explicit outer sizes narrow the constraints supplied to content measurement.
  local contentMaxW = max(0,(s.width and clamp(s.width,minW,maxW) or maxW)-s.padWidth)
  local contentMaxH = max(0,(s.height and clamp(s.height,minH,maxH) or maxH)-s.padHeight)
  local contentMinW = max(0,minW-s.padWidth)
  local contentMinH = max(0,minH-s.padHeight)
  if s.width then contentMinW=contentMaxW end
  if s.height then contentMinH=contentMaxH end
  local props = node.props or {}
  local measure = props.measure or (node.type or {}).measure
  if measure then
    local w,h = measure(node, {minWidth=min(contentMinW,contentMaxW),minHeight=min(contentMinH,contentMaxH),
      maxWidth=contentMaxW,maxHeight=contentMaxH}, node.ctx or pass.context)
    assert(type(w)=="number" and type(h)=="number" and w>=0 and h>=0 and w<INF and h<INF,
      "measure must return finite non-negative content width,height")
    finalW=clamp(s.width or math.ceil(w)+s.padWidth,minW,maxW)
    finalH=clamp(s.height or math.ceil(h)+s.padHeight,minH,maxH)
  elseif s.direction == "row" or s.direction == "column" then
    local row = s.direction == "row"
    local items = rowItems(pass,node,row,row and contentMaxH or contentMaxW)
    local gaps = max(0,#items-1)*s.gap
    local main = gaps
    for _, item in ipairs(items) do main=main+item.base end
    local outerMain = row and clamp(s.width or main+s.padWidth,minW,maxW)
      or clamp(s.height or main+s.padHeight,minH,maxH)
    local innerMain = max(0,outerMain-(row and s.padWidth or s.padHeight))
    local sizes=flex(items,max(0,innerMain-gaps))
    local cross=0
    for i,item in ipairs(items) do
      cross=max(cross,allocatedCross(pass,item,row,sizes[i],row and contentMaxH or contentMaxW))
    end
    if row then
      finalW,finalH=outerMain,clamp(s.height or cross+s.padHeight,minH,maxH)
    else
      finalW,finalH=clamp(s.width or cross+s.padWidth,minW,maxW),outerMain
    end
  else
    local w,h=0,0
    for _,child in ipairs(children(node)) do
      local cs=style(pass,child)
      local cw,ch=measureNode(pass,child,constraints({maxWidth=max(0,contentMaxW-cs.x),
        maxHeight=max(0,contentMaxH-cs.y)}))
      w,h=max(w,cw+cs.x),max(h,ch+cs.y)
    end
    finalW,finalH=clamp(s.width or w+s.padWidth,minW,maxW),clamp(s.height or h+s.padHeight,minH,maxH)
  end
  memo=memo or {}; pass.measures[node]=memo; memo[key]={finalW,finalH}
  return finalW,finalH
end

local function intersect(a,b)
  local x,y=max(a.x,b.x),max(a.y,b.y)
  return {x=x,y=y,width=max(0,min(a.x+a.width,b.x+b.width)-x),
    height=max(0,min(a.y+a.height,b.y+b.height)-y)}
end

local function collapse(node,x,y)
  node.bounds={x=x,y=y,width=0,height=0}
  node.clip={x=x,y=y,width=0,height=0}
  for _,child in ipairs(node.children or {}) do collapse(child,x,y) end
end

local function offset(align,available,size)
  if align=="center" then return floor((available-size)/2) end
  if align=="end" then return available-size end
  return 0
end

local arrange
arrange=function(pass,node,x,y,w,h,parentClip)
  if (node.props or {}).hidden then collapse(node,x,y); return end
  node.bounds={x=x,y=y,width=w,height=h}
  node.clip=intersect(parentClip,node.bounds)
  local s=style(pass,node)
  local ix,iy,iw,ih=x+s.left,y+s.top,max(0,w-s.padWidth),max(0,h-s.padHeight)
  -- Hidden descendants get fresh empty bounds too, avoiding stale hit rectangles.
  for _,child in ipairs(node.children or {}) do
    if (child.props or {}).hidden then collapse(child,ix,iy) end
  end
  if s.direction=="row" or s.direction=="column" then
    local row=s.direction=="row"
    local main,cross=row and iw or ih,row and ih or iw
    local items=rowItems(pass,node,row,cross)
    local gaps=max(0,#items-1)*s.gap
    local sizes=flex(items,max(0,main-gaps))
    local used=gaps
    for _,size in ipairs(sizes) do used=used+size end
    local spare=max(0,main-used)
    local cursor=offset(s.justify,main,used)
    local extraGap,extraRemainder=0,0
    if s.justify=="space-between" and #items>1 then
      extraGap=floor(spare/(#items-1)); extraRemainder=spare%(#items-1)
    end
    for i,item in ipairs(items) do
      local cs=style(pass,item.node)
      local align=cs.alignSelf or s.align
      local crossSize=allocatedCross(pass,item,row,sizes[i],cross)
      if align=="stretch" and (row and cs.height==nil or not row and cs.width==nil) then
        crossSize=clamp(cross,row and cs.minHeight or cs.minWidth,row and cs.maxHeight or cs.maxWidth)
        crossSize=min(cross,crossSize)
      end
      local crossOffset=offset(align,cross,crossSize)
      local cx,cy,cw,ch
      if row then cx,cy,cw,ch=ix+cursor,iy+crossOffset,sizes[i],crossSize
      else cx,cy,cw,ch=ix+crossOffset,iy+cursor,crossSize,sizes[i] end
      arrange(pass,item.node,cx,cy,cw,ch,node.clip)
      cursor=cursor+sizes[i]+s.gap+extraGap+(i<=extraRemainder and 1 or 0)
    end
  else
    for _,child in ipairs(children(node)) do
      local cs=style(pass,child)
      local availableW,availableH=max(0,iw-cs.x),max(0,ih-cs.y)
      local cw,ch=measureNode(pass,child,constraints({maxWidth=availableW,maxHeight=availableH}))
      local align=cs.alignSelf or s.align
      if align=="stretch" then
        if cs.width==nil then cw=min(availableW,clamp(availableW,cs.minWidth,cs.maxWidth)) end
        if cs.height==nil then ch=min(availableH,clamp(availableH,cs.minHeight,cs.maxHeight)) end
      end
      arrange(pass,child,ix+cs.x+offset(align,availableW,cw),iy+cs.y+offset(align,availableH,ch),cw,ch,node.clip)
    end
  end
end

local function newPass(ctx)
  return {context=ctx,styles={},measures={}}
end

function M.measure(node,c,ctx)
  assert(type(node)=="table", "node must be a table")
  return measureNode(newPass(ctx),node,constraints(c))
end

function M.layout(root,width,height,ctx)
  width,height=integer(width,"viewport width"),integer(height,"viewport height")
  assert(width and height,"viewport width,height required")
  arrange(newPass(ctx),root,1,1,width,height,{x=1,y=1,width=width,height=height})
  return root.bounds
end

return M
