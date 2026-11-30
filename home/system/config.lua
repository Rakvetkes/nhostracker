return {
    logger = {
        capacity = 256,

        file = {
            enabled = true,
            directory = "/var/log",
            name = "system.log",
            maxSize = 128 * 1024,
            timeFormat = "%Y-%m-%d %H:%M:%S",
        },

        console = {
            enabled = true,
            timeFormat = "%H:%M:%S",
        },
    },

    clock = {
        syncInterval = 30,
        syncPath = "/tmp/.system-clock",
        utcOffset = -5,
    },
}