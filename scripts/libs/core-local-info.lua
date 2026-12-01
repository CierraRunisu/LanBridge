local j=require('cjson')
local fs=require('nixio.fs')
local root=arg[1];local A=dofile(root..'/scripts/libs/architecture.lua')
local function version(cmd,pattern)local p=io.popen(cmd..' 2>/dev/null');if not p then return '' end;local s=p:read('*a');p:close();return s:match(pattern) or '' end
local d={ok=true}
d.xray={current=A.available(root..'/bin/xray')and version(root..'/bin/xray version','Xray%s+([^%s]+)')or'',size=(fs.stat(root..'/bin/xray') or {}).size or 0}
d.mihomo={current=A.available(root..'/bin/mihomo')and version(root..'/bin/mihomo -v','Mihomo%s+Meta%s+([^%s]+)')or'',size=(fs.stat(root..'/bin/mihomo') or {}).size or 0}
local P=dofile(root..'/scripts/libs/paths.lua')
local dir=P.converter(root)
local f=io.open(dir..'/BUILD-INFO.json','r')
local build={}
if f then
 local ok,meta=pcall(j.decode,f:read('*a'));f:close()
 if ok and type(meta)=='table' then build=meta end
end
d.subconverter={current=build.version or '',size=(fs.stat(dir..'/subconverter') or {}).size or 0}
if arg[2] then local v=d[arg[2]];v.ok=true;v.engine=arg[2];v.latest=arg[3] or '';v.zip_type='raw';io.write(j.encode(v));else io.write(j.encode(d)) end
