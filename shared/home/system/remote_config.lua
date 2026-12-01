-- Copy-once configuration. A listed Bus peer is a trusted administrator.
-- Enable on the host being managed, not merely on the client.
return {
    allowedPeers = {}, -- e.g. { main = true }
    maxOutput = 32768,
    resultTTL = 180,
}
