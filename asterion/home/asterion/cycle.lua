local Profiles = require("asterion.profiles")
local H = require("asterion.hardware")
local computer = require("computer")
local C = {}

-- No UI and no concurrent requests. The journal is written before the first
-- irreversible operation, and removed only after a complete round.
function C.run(hw,cfg,inv,profile,hooks)
    local function phase(s) hooks.phase(s) end
    assert(cfg.enabledGears[profile.gear], "Gear not enabled: "..profile.gear)
    H.verifyNetworks(hw,cfg)
    H.assertLow(hw,cfg)
    assert(H.ready(hw,cfg), "Target not ready")
    assert(H.sameInventory(inv,H.inspect(hw)), "Target inventory changed before preparation")
    local tokens=H.bindTokens(hw,cfg)
    hooks.begin(profile)
    phase("PREPARING")
    local labels={cfg.tokens.source,cfg.tokens.linac1[profile.coolant1],
        cfg.tokens.linac2[profile.coolant2],cfg.tokens.synchrotron}
    for _,label in ipairs(labels) do
        hooks.detail(label)
        while true do
            local delivered, reason = H.request(tokens[label],label,cfg)
            if delivered then break end
            phase("RETRY_WAIT")
            hooks.detail(label .. ": " .. tostring(reason))
            if hooks.checkRetry then hooks.checkRetry() end
            os.sleep(cfg.timing.requestRetryInterval)
            if hooks.checkRetry then hooks.checkRetry() end
            H.verifyNetworks(hw,cfg)
            H.assertLow(hw,cfg)
            assert(H.ready(hw,cfg),"Target became busy during retry")
            assert(H.sameInventory(inv,H.inspect(hw)),"Target inventory changed during retry")
            phase("PREPARING")
            hooks.detail(label)
        end
    end
    hooks.detail(nil)
    assert(H.ready(hw,cfg),"Target became busy during preparation")
    assert(H.sameInventory(inv,H.inspect(hw)),"Target inventory changed during preparation")
    phase("ARMING")
    for _,name in ipairs(H.machines) do
        H.pulse(hw.redstone[name],cfg.ports[name][profile[name]])
    end
    os.sleep(cfg.timing.armDelay)
    H.verifyNetworks(hw,cfg)
    assert(H.ready(hw,cfg),"Target not ready before firing")
    assert(H.sameInventory(inv,H.inspect(hw)),"Target inventory changed before firing")
    phase("FIRING")
    local firedAt=computer.uptime()
    H.pulse(hw.redstone.source,cfg.ports.source.trigger)
    phase("COOLDOWN")
    while computer.uptime()<firedAt+cfg.timing.fireCooldown do os.sleep(0.05) end
    -- The upstream stages run for one second each and the target trigger is
    -- delayed four seconds. Keep hatches installed for the full cooldown.
    phase("DISARMING")
    for i=#H.machines,1,-1 do
        local name=H.machines[i]
        H.pulse(hw.redstone[name],cfg.ports[name][profile[name]])
    end
    H.assertLow(hw,cfg)
    phase("VERIFYING")
    local deadline=firedAt+cfg.timing.targetTimeout
    while true do
        local ready=H.ready(hw,cfg)
        local after=H.inspect(hw)
        if ready then
            assert(H.consumed(inv,after),"No target input consumed; inspect before retrying")
            break
        end
        assert(computer.uptime()<deadline,"Target did not become ready")
        os.sleep(cfg.timing.pollInterval)
    end
    hooks.finish()
    phase("IDLE")
end
return C
