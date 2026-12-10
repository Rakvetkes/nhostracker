-- Run from repository root using a standalone Lua interpreter (not OpenOS).
package.path = "asterion/home/?.lua;" .. package.path
local t=0
local components,events,requests,stock={}, {}, {}, {}
local failLabel, noLink, noConsumption, busyUntil
local rejectLabel, rejectsRemaining, requestTimes
local firedAt
os.sleep=function(s) t=t+s end
package.preload.computer=function() return {uptime=function() return t end} end
package.preload.component=function()
    return {
        list=function(typ)
            local keys={}; for a,p in pairs(components) do if p.type==typ then keys[#keys+1]=a end end
            table.sort(keys); local i=0; return function() i=i+1; return keys[i] end
        end,
        proxy=function(a) return assert(components[a]) end,
        type=function(a) return components[a] and components[a].type end,
    }
end
local cfg=require("asterion.config")
local P=require("asterion.profiles")
local H=require("asterion.hardware")
local C=require("asterion.cycle")
local masks=0
for id in pairs(P.masks) do local p=P.get(id); assert(p.focus>=P.masks[id][2]); masks=masks+1 end
assert(masks==22 and not P.masks.elc)
assert(P.get("ram").coolant1=="super" and P.get("ram").coolant2=="ic2")
assert(P.get("cpu").coolant1=="ic2" and P.get("cpu").coolant2=="super")
assert(P.get("pic").coolant1=="super" and P.get("pic").coolant2=="super")
local labels={cfg.tokens.source,cfg.tokens.linac1.ic2,cfg.tokens.linac1.super,cfg.tokens.linac2.ic2,cfg.tokens.linac2.super,cfg.tokens.synchrotron}
local function setup(id)
    t=0; firedAt=nil; failLabel=nil; noLink=false; noConsumption=false; busyUntil=nil; events={};requests={};components={}
    rejectLabel=nil; rejectsRemaining=0; requestTimes={}
    stock={{name="gtnhlanth:item.photomask."..id,damage=0,size=1},{name="gregtech:wafer",damage=0,size=10}}
    local function currentStock()
        if firedAt and t>=firedAt+4 and not noConsumption then return {} end
        return stock
    end
    local craftables={}
    for _,label in ipairs(labels) do
        craftables[#craftables+1]={getItemStack=function() return {label=label,name="gregtech:gear",damage=123} end,
            request=function(n,_,cpu)
                assert(n==1 and cpu==cfg.network.controlCpuName)
                requests[#requests+1]=label; local submitted=t
                requestTimes[#requestTimes+1]=t
                local rejected=label==rejectLabel and rejectsRemaining>0
                if rejected then rejectsRemaining=rejectsRemaining-1 end
                return {isComputing=function() return t<submitted+0.1 end,
                    isCanceled=function()
                        if rejected then return true,"request failed (missing resources?)" end
                        return label==failLabel
                    end,
                    isDone=function() if noLink then return true,"no link" end return t>=submitted+0.2 end}
            end}
    end
    components.control={type="me_interface",address="control",getCpus=function() return {{name=cfg.network.controlCpuName,busy=false}} end,
        getItemsInNetwork=function() return {} end,getCraftables=function() return craftables end}
    components.target={type="me_interface",address="target",getCpus=function() return {} end,getItemsInNetwork=currentStock}
    for name,a in pairs(cfg.redstone) do
        local out={}; components[a]={type="redstone",address=a,
            getOutput=function(side) return out[side] or 0 end,
            getInput=function() return busyUntil and t<busyUntil and firedAt and 0 or 15 end,
            setOutput=function(side,v)
                out[side]=v; events[#events+1]={name=name,side=side,value=v,time=t}
                if name=="source" and side==cfg.ports.source.trigger and v==15 then firedAt=t end
            end}
    end
    return H.bind(cfg)
end
local function run(hw,id)
    local journal=false
    local hooks={phase=function() end,detail=function() end,begin=function() journal=true end,finish=function() journal=false end}
    local ok,err=pcall(C.run,hw,cfg,H.inspect(hw),P.get(id),hooks)
    return ok,err,journal
end
local hw=setup("ram"); local ok,err,pending=run(hw,"ram"); assert(ok,err); assert(not pending and #requests==4 and #events==14)
assert(requests[2]==cfg.tokens.linac1.super and requests[3]==cfg.tokens.linac2.ic2)
assert(events[7].name=="source" and events[7].side==5 and events[7].value==15)
assert(events[9].time>=firedAt+5 and events[9].name=="linac2")
for i=1,#events,2 do assert(events[i].value==15 and events[i+1].value==0 and events[i].side==events[i+1].side) end
H.assertLow(hw,cfg)
hw=setup("pic"); failLabel=cfg.tokens.linac2.super; ok,err,pending=run(hw,"pic"); assert(not ok and pending and #requests==3 and #events==0,err)
hw=setup("pic"); rejectLabel=cfg.tokens.linac2.super; rejectsRemaining=2
ok,err,pending=run(hw,"pic"); assert(ok,err); assert(not pending and #requests==6 and #events==14)
assert(requests[1]==cfg.tokens.source and requests[2]==cfg.tokens.linac1.super)
for i=3,5 do assert(requests[i]==rejectLabel) end
assert(requestTimes[4]-requestTimes[3]>=5 and requestTimes[5]-requestTimes[4]>=5)
assert(requests[6]==cfg.tokens.synchrotron)
hw=setup("pic"); rejectLabel=cfg.tokens.source; rejectsRemaining=1
local journal=false
ok,err=pcall(C.run,hw,cfg,H.inspect(hw),P.get("pic"),{phase=function() end,detail=function() end,
    begin=function() journal=true end,finish=function() journal=false end,
    checkRetry=function() error("Stop requested") end})
assert(not ok and journal and #requests==1 and #events==0 and err:match("Stop requested"))
hw=setup("pic"); noLink=true; ok,err,pending=run(hw,"pic"); assert(not ok and pending and #requests==1 and #events==0,err)
hw=setup("ssoc"); noConsumption=true; ok,err,pending=run(hw,"ssoc"); assert(not ok and pending and #events==14 and err:match("No target input consumed"),err)
hw=setup("qpic"); ok,err,pending=run(hw,"qpic"); assert(not ok and not pending and #events==0 and #requests==0,err)
hw=setup("ssoc"); components.target.getCpus=components.control.getCpus; assert(not pcall(H.bindNetworks,cfg))
hw=setup("ssoc"); components.target.getItemsInNetwork=function() return {{name="gtnhlanth:item.photomask.ssoc",damage=0,size=1},{name="gtnhlanth:item.photomask.pic",damage=0,size=1}} end; assert(not pcall(H.inspect,hw))
print("OK: 22 profiles, normal cycle, cancellation lock, transient rejection retries, retry stop, lost link, no consumption, disabled gear, crossed networks, multiple masks")
