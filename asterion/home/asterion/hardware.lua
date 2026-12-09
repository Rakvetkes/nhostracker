local component = require("component")
local computer = require("computer")
local Profiles = require("asterion.profiles")
local H = {}
local machines = {"source", "linac1", "linac2"}
H.machines = machines

function H.bindNetworks(cfg)
    local control, target, count
    count = 0
    for address in component.list("me_interface", true) do
        count = count + 1
        local p = component.proxy(address)
        assert(p.getCpus and p.getItemsInNetwork, "Incomplete ME API: " .. address)
        local cpus, err = p.getCpus()
        assert(type(cpus)=="table", err or "Cannot read CPUs: " .. address)
        local n, named = 0, 0
        for _, cpu in pairs(cpus) do
            n = n + 1
            if cpu.name == cfg.network.controlCpuName then named = named + 1 end
        end
        if n == 0 then
            assert(not target, "Multiple CPU-less interfaces")
            target = p
        elseif n == 1 and named == 1 then
            assert(not control, "Multiple control interfaces")
            assert(p.getCraftables, "Missing crafting API")
            control = p
        else
            error("Unexpected CPU configuration: " .. address)
        end
    end
    assert(count == 2 and control and target, "Expected exactly one control and one target network")
    return control, target
end

function H.bindRedstone(cfg)
    local rs, seen = {}, {}
    for _, name in ipairs({"source", "linac1", "linac2", "target"}) do
        local addr = assert(cfg.redstone[name], "No address: " .. name)
        assert(not seen[addr], "Duplicate redstone address")
        seen[addr] = true
        assert(component.type(addr)=="redstone", "Missing Redstone I/O: " .. name)
        local p = component.proxy(addr)
        assert(p.getInput and p.setOutput and p.getOutput, "Incomplete redstone API: " .. name)
        rs[name] = p
        local sides = {}
        for port, side in pairs(cfg.ports[name]) do
            assert(type(side)=="number" and side%1==0 and side>=0 and side<=5, "Invalid side: "..name.."."..port)
            assert(not sides[side], "Duplicate side: "..name)
            sides[side] = true
        end
    end
    assert(cfg.ports.source.trigger~=nil and cfg.ports.target.ready~=nil, "Missing trigger/ready port")
    for _, g in ipairs(Profiles.gears) do
        for _, m in ipairs(machines) do
            assert(cfg.ports[m][g[m]]~=nil, "Missing gear port: "..m.."."..g[m])
        end
    end
    return rs
end

function H.bind(cfg)
    local control, target = H.bindNetworks(cfg)
    return {control=control,target=target,redstone=H.bindRedstone(cfg)}
end

function H.verifyNetworks(hw, cfg)
    local control, target = H.bindNetworks(cfg)
    assert(control.address==hw.control.address and target.address==hw.target.address,
        "ME network binding changed; restart after inspection")
end

local function tokenLabels(cfg)
    return {cfg.tokens.source, cfg.tokens.linac1.ic2, cfg.tokens.linac1.super,
        cfg.tokens.linac2.ic2, cfg.tokens.linac2.super, cfg.tokens.synchrotron}
end

function H.bindTokens(hw, cfg)
    local expected, result = {}, {}
    for _, label in ipairs(tokenLabels(cfg)) do
        assert(type(label)=="string" and not expected[label], "Invalid/duplicate token label")
        expected[label] = true
    end
    local list, err = hw.control.getCraftables()
    assert(type(list)=="table", err or "Cannot enumerate craftables")
    local itemName, damage
    for _, c in pairs(list) do
        local stack = c.getStack()
        if stack and expected[stack.label] then
            assert(not result[stack.label], "Ambiguous token: "..stack.label)
            assert(type(stack.name)=="string" and type(stack.damage)=="number", "Invalid token stack")
            if not itemName then itemName, damage = stack.name, stack.damage end
            assert(stack.name==itemName and stack.damage==damage, "Token carrier mismatch: "..stack.label)
            result[stack.label] = c
        end
    end
    for label in pairs(expected) do assert(result[label], "Missing token: "..label) end
    return result
end

function H.ready(hw, cfg)
    local v = hw.redstone.target.getInput(cfg.ports.target.ready)
    assert(type(v)=="number", "Invalid target ready input")
    return v > 0
end

-- Snapshot only real stock; ignore zero-size craftable catalogue entries.
function H.inspect(hw)
    local list, err = hw.target.getItemsInNetwork()
    assert(type(list)=="table", err or "Cannot read target inventory")
    local inv = {counts={}, mask=nil, materialCount=0, maskCount=0, items={}}
    for _, item in pairs(list) do
        if type(item.size)=="number" and item.size>0 then
            assert(type(item.name)=="string" and type(item.damage)=="number", "Invalid inventory stack")
            local id = Profiles.maskId(item.name)
            local key = item.name .. ":" .. tostring(item.damage) .. ":" .. tostring(item.tag or "")
            inv.counts[key] = (inv.counts[key] or 0) + item.size
            inv.items[#inv.items+1] = {name=item.name, label=item.label, damage=item.damage, size=item.size}
            if id then
                assert(not inv.mask or inv.mask==id, "Multiple mask types in target")
                inv.mask=id; inv.maskCount=inv.maskCount+item.size
            else
                inv.materialCount=inv.materialCount+item.size
            end
        end
    end
    assert(inv.maskCount<=1, "Multiple masks in target")
    return inv
end

function H.sameInventory(a,b)
    for k,v in pairs(a.counts) do if b.counts[k]~=v then return false end end
    for k,v in pairs(b.counts) do if a.counts[k]~=v then return false end end
    return true
end

function H.consumed(before,after)
    for k,v in pairs(before.counts) do
        if (after.counts[k] or 0)<v then return true end
    end
    return false
end

function H.request(craftable, label, cfg)
    local job, err = craftable.request(1, true, cfg.network.controlCpuName)
    assert(job, label .. ": " .. tostring(err or "request returned no job"))
    local deadline = computer.uptime() + cfg.timing.requestTimeout
    while true do
        if not job.isComputing() then
            local cancelled, why = job.isCanceled()
            if cancelled then
                -- OC reports these explicit calculation/submission rejections
                -- before a crafting link has been established. Retrying is safe.
                if why == "request failed (missing resources)"
                    or why == "request failed (missing resources?)" then
                    return false, why
                end
                -- Cancellation after submission, or an unknown outcome, can
                -- mean that some or all of the consumables already arrived.
                error(label .. ": " .. tostring(why or "cancelled"))
            end
            local done, reason = job.isDone()
            if why == "no link" or reason == "no link" then error(label .. ": crafting link lost") end
            if done and not reason then return true end
            if (why and why ~= "computing") or (reason and reason ~= "computing") then
                error(label .. ": " .. tostring(why or reason))
            end
        end
        assert(computer.uptime()<deadline, "Request timed out; may still deliver: "..label)
        os.sleep(0.05)
    end
end

-- Nominal two game ticks. No automatic re-pulse after an exception.
function H.pulse(device, side)
    assert(device.getOutput(side)==0, "Output already high")
    device.setOutput(side,15)
    local ok, err = pcall(os.sleep,0.1)
    device.setOutput(side,0)
    assert(ok,err)
end

function H.assertLow(hw,cfg)
    for _,name in ipairs(machines) do
        for port,side in pairs(cfg.ports[name]) do
            assert(hw.redstone[name].getOutput(side)==0,"Output not low: "..name.."."..port)
        end
    end
end

-- A low output is not a mechanical reset; never send toggle pulses here.
function H.clearOutputs(hw,cfg)
    local errors = {}
    for _,name in ipairs(machines) do
        for port,side in pairs(cfg.ports[name]) do
            local ok,err=pcall(hw.redstone[name].setOutput,side,0)
            if not ok then errors[#errors+1]=name.."."..port..": "..tostring(err) end
        end
    end
    return #errors==0,table.concat(errors,"; ")
end
return H
