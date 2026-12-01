
if not package.path:find("/home/?.lua", 1, true) then
    package.path = "/home/?.lua;" .. package.path
end

local cj = require("crafting-janitor.service")

function start()
    local ok, err = cj.start()

    if ok then
        print("Crafting Janitor started")
    else
        print(err or "Startup failed")
    end
end

function stop()
    local ok, err = cj.stop()

    if ok then
        print("Crafting Janitor stopped")
    else
        print(err or "Stop failed")
    end
end

function status()
    local s = cj.status()

    print("Crafting Janitor")
    print("------------------------------")

    print("Status:",
        s.starting and "Starting"
        or s.running and "Running"
        or "Stopped")

    if s.dryRun == nil then return end

    print("Mode:",
        s.dryRun and "DRY RUN" or "LIVE")

    print("Interval:", s.interval .. "s")

    if s.uptime then
        print("Uptime:",
            math.floor(s.uptime) .. "s")
    end

    print("Scans:", s.scans or 0)
    print("Cancelled:", s.cancelled or 0)
    print("Errors:", s.errors or 0)

    if s.report then
        local r = s.report

        print("")
        print("Last scan:")
        print("  CPUs:", r.cpus)
        print("  Busy:", r.busy)
        print("  Matched:", r.matched)
        print("  Cancelled:", r.cancelled)

        print(string.format(
            "  Duration: %.3fs",
            s.lastDuration or 0
        ))

        if #r.matches > 0 then
            print("")
            print("Matched jobs:")

            for _, name in ipairs(r.matches) do
                print("  " .. name)
            end
        end
    end

    if s.lastCancelled then
        print("")
        print("Last cancellation:")
        print(s.lastCancelled)
    end

    if s.lastError then
        print("")
        print("Last error:")
        print(s.lastError)
    end
end
