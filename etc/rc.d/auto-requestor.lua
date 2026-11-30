if not package.path:find('/home/?.lua', 1, true) then
    package.path = '/home/?.lua;' .. package.path
end

local ar = require('auto-requestor.service')

function start()
    local ok, err = ar.start()

    print(
        ok and 'Auto Requestor started'
        or err
    )
end

function stop()
    local ok, err = ar.stop()

    print(
        ok and 'Auto Requestor stopped'
        or err
    )
end

function status()
    local s = ar.status()

    print('Auto Requestor')

    print(
        'Status:',
        s.starting and 'Starting'
        or s.stopping and 'Stopping'
        or s.running and 'Running'
        or 'Stopped'
    )

    print('Mode:', s.mode)
    print('Paused:', s.paused)
    print('Rules:', s.rules)
    print('Pending:', s.pending)
    print('Version:', s.version)

    if s.lastError then
        print('Last error:', s.lastError)
    end
end