
return {
    interval = 2,
    dryRun = false,

    -- Set an explicit address if multiple
    -- ME interfaces are connected.
    meAddress = nil,

    itemName = "gregtech:gt.metaitem.02",

    tokens = {
        [20599] = "PBI",
        [20649] = "PVC",
        [20470] = "Epoxid",
    },

    logging = {
        mode = "summary",       -- full/summary/off
        summaryInterval = 600,
    },
}
