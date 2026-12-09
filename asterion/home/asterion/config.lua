return {
    network = {controlCpuName = "Asterion Control"},
    redstone = {
        source = "b92cca62-399c-42b4-8bde-7138de1b56d5",
        linac1 = "834bf4ba-a04a-41bc-93d2-2e20da64fddc",
        linac2 = "0e3ea471-f1f6-4f2b-b550-53083694eb68",
        target = "2ba4112a-36a3-49bc-8c8e-dcc8b2db5448",
    },
    ports = {
        source = {IV = 2, LuV = 3, trigger = 5},
        linac1 = {LuV = 2, UHV = 3},
        linac2 = {EV = 2, IV = 4, UHV = 3},
        target = {ready = 5},
    },
    timing = {
        pollInterval = 0.5,
        fireCooldown = 5,
        armDelay = 3,
        requestRetryInterval = 5,
        requestTimeout = 30,
        targetTimeout = 60,
    },
    enabledGears = {
        [1] = true, [2] = true, [3] = true, [4] = true, [5] = true,
    },
    tokens = {
        source = "REQ Source Tungsten Rod",
        linac1 = {ic2 = "REQ LINAC X IC2 Coolant", super = "REQ LINAC X Super Coolant"},
        linac2 = {ic2 = "REQ LINAC Y IC2 Coolant", super = "REQ LINAC Y Super Coolant"},
        synchrotron = "REQ Synchrotron IC2 Coolant",
    },
}
