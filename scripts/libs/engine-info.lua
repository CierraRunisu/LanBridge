local j=require('cjson')
local fs=require('nixio.fs')
local root=arg[1];local P=dofile(root..'/scripts/libs/paths.lua')
local function read(p)local f=io.open(p,'r');if not f then return '' end;local s=f:read('*a');f:close();return s end
local cfg=read(root..'/configs/lanbridge.conf')
local mode=('\n'..cfg):match("\nproxy_engine='([^']+)'") or 'xray'
local counts={xray=0,mihomo=0}
for p in fs.dir('/proc') do if p:match('^%d+$') then
 local exe=fs.readlink('/proc/'..p..'/exe')
 if exe==root..'/bin/xray' then local cmd=read('/proc/'..p..'/cmdline');if cmd:find((os.getenv('LB_TMPDIR')or'/tmp/LanBridge')..'/config.json',1,true)then counts.xray=counts.xray+1 end
 elseif exe==root..'/bin/mihomo' then local cmd=read('/proc/'..p..'/cmdline');if cmd:find(root..'/configs/mihomo/config.json',1,true)then counts.mihomo=counts.mihomo+1 end end
end end
local info={ok=true,engine=mode,counts=counts,source='converted'}
if arg[2]=='panel' then
 local secret=read(root..'/configs/mihomo/controller.secret'):gsub('%s','')
 local function enc(s)return(s:gsub('[^%w%-_%.~]',function(c)return string.format('%%%02X',c:byte())end))end
 info.url='/zashboard/#/setup?hostname='..enc(P.host(root))..'&port='..P.port(root)..'&secret='..secret..'&label='..enc('岚桥 Mihomo')..'&disableUpgradeCore=1&disableTunMode=1'
end
io.write(j.encode(info))
