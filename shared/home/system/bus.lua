local component = require("component")
local computer = require("computer")
local event = require("event")
local thread = require("thread")
local codec = require("system.bus.codec")

local Bus = {}
local MAGIC, VERSION = "NHOS", 1
local WORK, WAKE, REPLY = "nhos_bus_work", "nhos_bus_wake", "nhos_bus_reply"
local CONFIG = "/home/system/bus_config.lua"
local running, starting = false, false
local config, modem, ownedPort, limit
local addresses, queue, pending, threads = {}, {}, {}, {}
local subscriptions, services = {}, {}
local nextId, nextSubscription = 0, 0
local stats = {}

local function count(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end
local function bump(key)
    stats[key] = (stats[key] or 0) + 1
end
local function validName(s)
    return type(s) == "string" and #s > 0 and #s <= 80
        and s:match("^[%w_.%-]+$") ~= nil
end
local function boundedInt(n, lo, hi)
    return type(n) == "number" and n >= lo and n <= hi
        and n == math.floor(n)
end
local function timeoutValue(n)
    return type(n) == "number" and n > 0 and n <= 300
end
local function readConfig()
    local c = assert(loadfile(CONFIG))()
    assert(type(c) == "table" and validName(c.name), "Invalid node name")
    assert(boundedInt(c.port, 1, 65535), "Invalid port")
    assert(type(c.peers) == "table", "Invalid peers")
    c.limits = c.limits or {}
    local l = c.limits
    l.queue = l.queue or 128
    l.pendingRequests = l.pendingRequests or 32
    l.workers = l.workers or 2
    l.timeout = l.timeout or 5
    assert(boundedInt(l.queue, 1, 256), "Invalid queue limit")
    assert(boundedInt(l.pendingRequests, 1, 128), "Invalid pending limit")
    assert(boundedInt(l.workers, 1, 4), "Invalid worker count")
    assert(timeoutValue(l.timeout), "Invalid timeout")
    return c
end
local function send(peer, message)
    if not running then return nil, "Bus stopped" end
    local address = config.peers[peer]
    if not address then return nil, "Unknown peer: " .. tostring(peer) end
    local data, err = codec.encode(message, limit)
    if not data then bump("sendErrors"); return nil, err end
    local ok, sent, reason = pcall(modem.send, address, config.port, MAGIC, VERSION, data)
    if not ok or not sent then
        bump("sendErrors")
        return nil, tostring(ok and (reason or "Send failed") or sent)
    end
    bump("sent")
    return true -- Local send accepted, not a delivery acknowledgement.
end

local function complete(r, ok, payload, err)
    if r.done then return end
    if pending[r.id] == r then pending[r.id] = nil end
    r.done, r.ok, r.payload, r.err = true, ok, payload, err
    computer.pushSignal(REPLY, r.id)
end
local function expire()
    local now, nearest = computer.uptime(), math.huge
    for _, r in pairs(pending) do
        if now >= r.deadline then
            bump("timeouts")
            complete(r, false, nil, "Request timed out")
        else nearest = math.min(nearest, r.deadline) end
    end
    if nearest == math.huge then return nil end
    return math.max(0, nearest - computer.uptime())
end
local function reply(peer, id, ok, payload, err)
    local message = {kind = "response", id = id, ok = ok,
        payload = payload, error = err}
    local sent = send(peer, message)
    if not sent and ok then
        send(peer, {kind = "response", id = id, ok = false,
            error = "Could not encode or send response"})
    end
end
local function dispatch(job)
    local m, peer = job.message, job.peer
    if m.kind == "event" then
        local handlers = {}
        for _, s in pairs(subscriptions) do
            if s.name == m.method then handlers[#handlers + 1] = s.fn end
        end
        for _, fn in ipairs(handlers) do
            local ok = pcall(fn, peer, m.payload)
            if not ok then bump("handlerErrors") end
        end
    else
        local fn = services[m.method]
        if not fn then
            reply(peer, m.id, false, nil, "Unknown service")
            return
        end
        local ok, value, err = pcall(fn, peer, m.payload)
        if not ok then
            bump("handlerErrors")
            reply(peer, m.id, false, nil, tostring(value):sub(1, 256))
        elseif err ~= nil then
            reply(peer, m.id, false, nil, tostring(err):sub(1, 256))
        else
            reply(peer, m.id, true, value)
        end
    end
end
local function receive(localAddress, remoteAddress, port, magic, version, data)
    if localAddress ~= modem.address or port ~= config.port then return end
    if magic ~= MAGIC or version ~= VERSION then return end
    local peer = addresses[remoteAddress]
    if not peer then bump("rejected"); return end
    local m = codec.decode(data, limit)
    if type(m) ~= "table" then bump("invalid"); return end
    if m.kind == "response" then
        if not boundedInt(m.id, 1, 9007199254740991) or type(m.ok) ~= "boolean"
            or (not m.ok and type(m.error) ~= "string") then
            bump("invalid"); return
        end
        local r = pending[m.id]
        if r and r.peer == peer then
            if computer.uptime() >= r.deadline then
                bump("timeouts"); complete(r, false, nil, "Request timed out")
            else
                complete(r, m.ok, m.payload, m.error)
                bump("received")
            end
        else bump("unmatched") end
        return
    end
    if (m.kind ~= "event" and m.kind ~= "request") or not validName(m.method)
        or (m.kind == "request" and not boundedInt(m.id, 1, 9007199254740991)) then
        bump("invalid"); return
    end
    if #queue >= config.limits.queue then
        bump("dropped")
        -- Do not perform synchronous modem calls in the receive loop.
        -- A dropped request will expire at the caller.
        return
    end
    queue[#queue + 1] = {peer = peer, message = m}
    bump("received")
    computer.pushSignal(WORK)
end
local function receiver()
    while running do
        local wait = expire()
        local signal, localAddr, remoteAddr, port, _, magic, version, data = event.pull(wait)
        if signal == "modem_message" and running then
            receive(localAddr, remoteAddr, port, magic, version, data)
        end
    end
end
local function worker()
    while running do
        local job = table.remove(queue, 1)
        if job then
            local ok = pcall(dispatch, job)
            if not ok then bump("handlerErrors") end
            if #queue > 0 then os.sleep(0) end
        else event.pull(WORK) end
    end
end
local function spawn(fn)
    local t = thread.create(fn)
    threads[#threads + 1] = t
    assert(t:detach())
    assert(t:status() ~= "dead", "Bus thread failed")
end
function Bus.isRunning()
    if not running then return false end
    for _, t in ipairs(threads) do
        if t:status() == "dead" then return false end
    end
    return true
end
function Bus.stop()
    running = false
    for _, r in pairs(pending) do complete(r, false, nil, "Bus stopped") end
    for _, t in ipairs(threads) do pcall(function() t:kill() end) end
    threads, pending, queue = {}, {}, {}
    if modem and ownedPort then pcall(modem.close, ownedPort) end
    modem, ownedPort = nil, nil
    return true
end
function Bus.start()
    if starting or Bus.isRunning() then return nil, "Already running or starting" end
    starting = true
    Bus.stop()
    local ok, err = pcall(function()
        config = readConfig()
        local address = config.modemAddress
        if not address then
            local iter = component.list("modem", true)
            address = assert(iter(), "No modem available")
            assert(not iter(), "Multiple modems; configure modemAddress")
        end
        assert(component.type(address) == "modem", "Invalid modem address")
        modem = component.proxy(address)
        addresses = {}
        for name, addr in pairs(config.peers) do
            assert(validName(name) and name ~= config.name, "Invalid peer name")
            assert(type(addr) == "string" and #addr > 0 and addr ~= address
                and not addresses[addr], "Invalid or duplicate peer address")
            addresses[addr] = name
        end
        limit = math.min(4096, modem.maxPacketSize() - 128)
        assert(limit >= 256, "Modem packet size too small")
        assert(not modem.isOpen(config.port), "Bus port already open")
        assert(modem.open(config.port), "Could not open Bus port")
        ownedPort = config.port
        stats = {}
        running = true
        spawn(receiver)
        for _ = 1, config.limits.workers do spawn(worker) end
    end)
    starting = false
    if not ok then Bus.stop(); return nil, tostring(err) end
    return true
end
function Bus.emit(peer, name, payload)
    if not validName(name) then return nil, "Invalid event name" end
    return send(peer, {kind = "event", method = name, payload = payload})
end
function Bus.on(name, fn)
    assert(validName(name) and type(fn) == "function", "Invalid subscription")
    nextSubscription = nextSubscription + 1
    subscriptions[nextSubscription] = {name = name, fn = fn}
    return nextSubscription
end
function Bus.off(id)
    local existed = subscriptions[id] ~= nil
    subscriptions[id] = nil
    return existed
end
function Bus.register(name, fn)
    assert(validName(name) and type(fn) == "function", "Invalid service")
    if services[name] then return nil, "Service already registered" end
    services[name] = fn
    return true
end
function Bus.unregister(name)
    if name == "bus.ping" then return false end
    local existed = services[name] ~= nil
    services[name] = nil
    return existed
end
function Bus.request(peer, name, payload, timeout)
    if not Bus.isRunning() then return nil, "Bus stopped or unhealthy" end
    if not validName(name) then return nil, "Invalid service name" end
    if not config.peers[peer] then return nil, "Unknown peer" end
    timeout = timeout or config.limits.timeout
    if not timeoutValue(timeout) then return nil, "Invalid timeout" end
    if count(pending) >= config.limits.pendingRequests then return nil, "Too many pending requests" end
    nextId = nextId + 1
    local r = {id = nextId, peer = peer, deadline = computer.uptime() + timeout}
    pending[r.id] = r
    computer.pushSignal(WAKE)
    local sent, err = send(peer, {kind = "request", id = r.id, method = name, payload = payload})
    if not sent then complete(r, false, nil, err); return nil, err end
    local handle = {}
    function handle.isDone() return r.done == true end
    function handle.result()
        if not r.done then return nil, "Pending" end
        if not r.ok then return nil, r.err end
        return r.payload, nil
    end
    function handle.await(seconds)
        if seconds ~= nil and not timeoutValue(seconds) then return nil, "Invalid timeout" end
        local deadline = math.min(r.deadline, computer.uptime() + (seconds or timeout))
        while not r.done do
            local remaining = deadline - computer.uptime()
            if remaining <= 0 then
                if computer.uptime() >= r.deadline then
                    bump("timeouts"); complete(r, false, nil, "Request timed out")
                else return nil, "Wait timed out" end
                break
            end
            event.pull(remaining, REPLY, r.id)
        end
        return handle.result()
    end
    return handle
end
function Bus.call(peer, name, payload, timeout)
    local h, err = Bus.request(peer, name, payload, timeout)
    if not h then return nil, err end
    return h.await()
end
function Bus.status()
    local s = {running = Bus.isRunning(), starting = starting,
        node = config and config.name, port = config and config.port,
        modem = modem and modem.address, queue = #queue, pending = count(pending),
        peers = {}, stats = {}, queueLimit = config and config.limits.queue}
    for k, v in pairs(stats) do s.stats[k] = v end
    if config then for k, v in pairs(config.peers) do s.peers[k] = v end end
    return s
end
services["bus.ping"] = function()
    return {node = config.name, uptime = computer.uptime()}
end
return Bus
