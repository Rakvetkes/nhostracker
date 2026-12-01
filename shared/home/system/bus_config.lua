-- Copy-once template. Configure each host's name and peer modem addresses.
return {
    name = "unconfigured",
    port = 4200,
    modemAddress = nil,
    peers = {},
    limits = {
        queue = 128,
        pendingRequests = 32,
        workers = 2,
        timeout = 5,
    },
}
