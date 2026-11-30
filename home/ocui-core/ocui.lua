-- Public component-library contract. No concrete controls are part of Core.
local Element=require("ocui.element")
local State=require("ocui.state")
local ui={
  version="0.1.2",
  node=function(props,children) return Element.h(nil,props,children) end,
  row=Element.row,column=Element.column,stack=Element.stack,h=Element.h,
  signal=State.signal,computed=State.computed,effect=State.effect,batch=State.batch,untracked=State.untracked,
  theme=require("ocui.theme"),
  Runtime=require("ocui.runtime"),Renderer=require("ocui.renderer"),
  Layout=require("ocui.layout"),Events=require("ocui.events")
}
function ui.define(name,definition)
  assert(type(name)=="string" and type(definition)=="table","define needs name and definition")
  definition.name=name
  return function(props,children) return Element.h(definition,props,children) end
end
function ui.new(options) return ui.Runtime.new(options) end
return ui
