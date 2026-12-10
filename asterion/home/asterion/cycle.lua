
local H = require("asterion.hardware")
local C = {}

function C.run(hw, cfg, profile, hooks)
    hooks.begin(profile)

    hooks.phase("PREPARING")

    local labels = {
        cfg.tokens.source,
        cfg.tokens.linac1[profile.coolant1],
        cfg.tokens.linac2[profile.coolant2],
        cfg.tokens.synchrotron
    }

    for _, label in ipairs(labels) do
        while true do
            hooks.phase("PREPARING")
            hooks.detail(label)

            local delivered, reason =
                H.request(hw.tokens[label], label, cfg)

            if delivered then break end

            hooks.phase("RETRY_WAIT")
            hooks.detail(label .. ": " .. tostring(reason))

            hooks.checkRetry()
            os.sleep(cfg.timing.requestRetryInterval)
            hooks.checkRetry()
        end
    end

    hooks.detail(nil)
    hooks.phase("ARMING")

    if H.switchGear(hw, cfg, profile) then
        os.sleep(cfg.timing.armDelay)
    end

    hooks.phase("FIRING")

    H.pulse(hw.redstone.target, cfg.ports.target.reset)
    H.pulse(hw.redstone.source, cfg.ports.source.trigger)

    hooks.phase("COOLDOWN")
    os.sleep(cfg.timing.fireCooldown)

    hooks.finish()
    hooks.phase("IDLE")
end

return C
