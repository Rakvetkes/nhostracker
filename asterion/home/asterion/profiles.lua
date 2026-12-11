local P = {}
-- Calculated tungsten configurations; energies in keV.
P.gears = {
    {source = "IV",  linac1 = "LuV", linac2 = "EV",  energy = 0.002702},
    {source = "LuV", linac1 = "LuV", linac2 = "IV",  energy = 0.009186},
    {source = "LuV", linac1 = "UHV", linac2 = "EV",  energy = 0.192760},
    {source = "IV",  linac1 = "UHV", linac2 = "UHV", energy = 2.158},
    {source = "LuV", linac1 = "UHV", linac2 = "UHV", energy = 6.730},
}
-- MaskList.java, GT5-Unofficial 5.09.51.482. {gear, minFocus, minEnergy, maxEnergy}
P.masks = {
    ssoc={1,25,.002,.004}, ulpic={1,30,.002,.004}, lpic={1,30,.002,.004},
    ilc={1,35,.0005,.004}, ram={1,40,.002,.004},
    nand={2,40,.007,.012}, nor={2,40,.008,.010}, cpu={2,45,.006,.012},
    soc={2,45,.003,.010}, pic={2,50,.005,.010}, ncpu={2,50,.005,.010},
    qbit={2,50,.003,.010}, asoc={3,50,.100,.200}, hpic={3,50,.100,.200},
    uhpic={3,50,.190,.400}, npic={4,50,1,4}, ccpu={4,50,1,3},
    ppic={4,50,1.5,10}, csoc={5,60,5,12}, qpic={5,50,3.2,9},
    acc={5,55,3,9}, lcc={5,60,5,12},
}
P.cooling = {
    {linac1="ic2",   linac2="ic2",   focus=36.668891},
    {linac1="super", linac2="ic2",   focus=42.115},
    {linac1="ic2",   linac2="super", focus=45.773479},
    {linac1="super", linac2="super", focus=63.546062},
}
function P.maskId(name)
    return type(name)=="string" and name:match("^gtnhlanth:item%.photomask%.(%w+)$") or nil
end
function P.get(id)
    local m = P.masks[id]
    assert(m, "Unsupported mask: " .. tostring(id))
    local g = P.gears[m[1]]
    assert(g.energy >= m[3] and g.energy <= m[4], "Invalid energy profile: " .. id)
    for _, c in ipairs(P.cooling) do
        if c.focus >= m[2] then
            return {id=id, gear=m[1], source=g.source, linac1=g.linac1, linac2=g.linac2,
                energy=g.energy, focus=c.focus, coolant1=c.linac1, coolant2=c.linac2}
        end
    end
    error("No cooling profile: " .. id)
end
return P
