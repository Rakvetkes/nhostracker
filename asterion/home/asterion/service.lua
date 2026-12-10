local fs=require("filesystem")
local thread=require("thread")
local computer=require("computer")
local H=require("asterion.hardware")
local P=require("asterion.profiles")
local C=require("asterion.cycle")
local S={}
local PATH="/home/asterion/config.lua"
local JOURNAL="/home/asterion/pending"
local worker, starting, stopRequested, paused, cfg, hw
local state={phase="STOPPED",rounds=0}

local function log(level,msg)
    -- Bus logging is best effort. Do not depend on CJ's host-specific logger.
    pcall(function()
        require("system.bus").emit("main","log.write",{
            level=level,source="Asterion",message=tostring(msg):sub(1,2048)})
    end)
end
local function loadConfig()
    local c=assert(loadfile(PATH))()
    for _,key in ipairs({
        "pollInterval",
        "fireCooldown",
        "armDelay",
        "requestRetryInterval",
        "requestTimeout"
    }) do
        local v=c.timing[key]
        assert(type(v)=="number" and v>0 and v<math.huge,"Invalid timing: "..key)
    end
    return c
end
local function phase(value) state.phase=value end
local function begin(profile)
    assert(not fs.exists(JOURNAL),"Unresolved previous round")
    local f=assert(io.open(JOURNAL,"w"))
    local ok,err=f:write("mask=",profile.id," gear=",tostring(profile.gear),"\n")
    f:close()
    assert(ok, err)
    assert(fs.exists(JOURNAL),"Journal was not written")
    state.mask=profile.id; state.gear=profile.gear
    log("INFO","Starting "..profile.id.." gear "..profile.gear)
end
local function finish()
    assert(fs.remove(JOURNAL),"Cannot remove journal")
    state.rounds=state.rounds+1
    log("INFO","Round completed: "..tostring(state.mask))
end
local function fault(err)
    state.error = tostring(err)
    phase("ERROR")
    log("ERROR", state.error)
end

local function step()
    if paused then
        phase("PAUSED")
        return
    end

    phase("IDLE")

    if not H.permit(hw, cfg) then
        state.detail = "Waiting for permit"
        return
    end

    local inv = H.inspect(hw)

    if not inv.mask then
        state.detail = "Waiting for mask"
        return
    end

    if inv.materialCount == 0 then
        state.detail = "Waiting for target material"
        return
    end

    local profile = P.get(inv.mask)

    if not cfg.enabledGears[profile.gear] then
        state.detail = "Gear disabled: " .. profile.gear
        return
    end

    state.detail = nil

    C.run(hw, cfg, profile, {
        phase = phase,
        begin = begin,
        finish = finish,
        detail = function(v)
            state.detail = v
        end,
        checkRetry = function()
            assert(not stopRequested,
                "Stopped during delivery retry")
        end
    })
end

function S.isRunning() return worker~=nil and worker:status()~="dead" end
function S.start(singleRound)
    if starting or S.isRunning() then return nil,"Already running or starting" end
    starting=true
    local candidate,ready
    local ok,err=pcall(function()
        assert(not fs.exists(JOURNAL),"Pending round: inspect hardware and ast reset --confirm")
        cfg=loadConfig(); hw=H.bind(cfg)
        H.assertLow(hw,cfg)
        hw.tokens = H.bindTokens(hw,cfg)
        hw.gear = H.loadGear(cfg)
        state={phase="IDLE",rounds=0,startedAt=computer.uptime()}
        stopRequested=false; paused=false
        candidate=thread.create(function()
            while not ready do os.sleep(0.05) end
            local success,why=pcall(function()
                if singleRound then
                    step()
                else
                    while not stopRequested do
                        step()
                        os.sleep(cfg.timing.pollInterval)
                    end
                end
            end)
            if success then phase("STOPPED"); log("INFO","Stopped") else fault(why) end
        end)
        assert(candidate:detach()); worker=candidate; ready=true
    end)
    starting=false
    if not ok then
        if candidate then pcall(function() candidate:kill() end) end
        worker=nil; state.error=tostring(err); phase("ERROR"); return nil,state.error
    end
    log("INFO","Started"); return true
end
function S.once()
    return S.start(true)
end
function S.stop()
    if starting then return nil,"Starting" end
    if not S.isRunning() then return true end
    stopRequested=true
    -- Never kill a thread while a toggle pulse or a delivery is in flight.
    return true,"Stop requested; current round will finish or fault"
end
function S.pause()
    if not S.isRunning() then return nil,"Not running" end
    paused=true; return true,"Pause requested after current round"
end
function S.resume()
    if not S.isRunning() then return nil,"Not running; use ast start" end
    paused=false; return true
end
function S.status()
    local out={}
    for k,v in pairs(state) do out[k]=v end
    out.running=S.isRunning(); out.pending=fs.exists(JOURNAL)
    out.pauseRequested=not not paused; out.stopRequested=not not stopRequested
    return out
end
function S.inspect()
    local c=loadConfig(); local h=H.bind(c)
    local inv=H.inspect(h)
    return {control=h.control.address,target=h.target.address,permit=H.permit(h,c),
        inventory=inv,profile=inv.mask and P.get(inv.mask) or nil}
end
function S.reset(confirm)
    assert(confirm,"Use ast reset --confirm after manual inspection")
    assert(not starting and not S.isRunning(),"Stop service first")
    local c=loadConfig(); local h=H.bind(c)
    H.assertLow(h,c)
    -- Operator confirms all hatches parked, no job in flight, no old coolant
    -- or rods left over, and no outstanding delayed trigger.
    local cpus=h.control.getCpus()
    for _,cpu in pairs(cpus) do assert(cpu.busy==false,"CPU still busy or status unknown") end
    if fs.exists(JOURNAL) then assert(fs.remove(JOURNAL),"Cannot clear journal") end
    state={phase="STOPPED",rounds=0}; paused=false; stopRequested=false
    log("WARN","Manual reset acknowledged")
    return true
end
return S
