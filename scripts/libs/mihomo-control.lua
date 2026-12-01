local j=require('cjson')
local function read(p) local f=io.open(p,'r');if not f then return '' end;local s=f:read('*a');f:close();return s end
local function enc(s) return (s:gsub('[^%w%-_%.~]',function(c)return string.format('%%%02X',c:byte()) end)) end
local cmd=arg[1]
if cmd=='traffic' then local ok,d=pcall(j.decode,io.read('*a'));if ok and d then print(tostring(d.uploadTotal or 0)..' '..tostring(d.downloadTotal or 0)) end;return end
if cmd=='selected' then local ok,d=pcall(j.decode,io.read('*a'));if ok and d then io.write(d.now or '') end;return end
if cmd=='delay-result' then
 local ok,d=pcall(j.decode,io.read('*a'));if ok and type(d)=='table' and tonumber(d.delay) then print(d.delay);os.exit(0) end;os.exit(1)
end
local root=arg[2]
local ok,d=pcall(j.decode,read(root..'/configs/mihomo/node-map.json'))
if not ok or type(d)~='table' then os.exit(1) end
if cmd=='name' then local n=d.nodes[arg[3]];if not n then os.exit(1) end;io.write(enc(n))
elseif cmd=='select-url' then io.write(enc(d.group))
elseif cmd=='select-body' then local n=d.nodes[arg[3]];if not n then os.exit(1) end;io.write(j.encode({name=n}))
else os.exit(1) end
