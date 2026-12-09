if not package.path:find("/home/?.lua",1,true) then package.path="/home/?.lua;"..package.path end
local S=require("asterion.service")
function start() local ok,err=S.start(); assert(ok,err); print("Asterion started") end
function stop() local ok,err=S.stop(); assert(ok,err); print(err or "Asterion stopped") end
function status() local s=S.status(); print("Asterion: "..s.phase); if s.error then print(s.error) end end
