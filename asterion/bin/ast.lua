if not package.path:find("/home/?.lua",1,true) then package.path="/home/?.lua;"..package.path end
local S=require("asterion.service")
local args={...}
local cmd=args[1] or "status"
local ok,err=pcall(function()
    if cmd=="status" then
        local s=S.status()
        print("Asterion: "..s.phase)
        for _,k in ipairs({"running","pending","pauseRequested","stopRequested","rounds","mask","gear","detail","error"}) do
            if s[k]~=nil then print(k..": "..tostring(s[k])) end
        end
    elseif cmd=="inspect" then
        local s=S.inspect()
        print("Control: "..s.control);
        print("Target: "..s.target);
        print("Permit: " .. tostring(s.permit))
        for _,v in ipairs(s.inventory.items) do print(v.size,v.name,v.damage,v.label) end
        local p=s.profile
        if p then
            print(string.format("%s gear %d | %.6f keV | focus %.3f",p.id,p.gear,p.energy,p.focus))
            print(p.source,p.linac1,p.linac2,p.coolant1,p.coolant2)
        end
    elseif cmd=="reset" then
        assert(S.reset(args[2]=="--confirm")); print("Reset acknowledged")
    elseif cmd=="start" or cmd=="stop" or cmd=="pause"
        or cmd=="resume" or cmd=="once" then
        local success,msg=S[cmd](); assert(success,msg); print(msg or "OK")
    else
        error("ast start|stop|pause|resume|status|inspect|reset --confirm")
    end
end)
if not ok then io.stderr:write(tostring(err).."\n"); return 1 end
