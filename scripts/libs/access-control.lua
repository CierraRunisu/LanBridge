local j=require('cjson')
local root=arg[1]
local action=arg[2]
local base=root..'/configs/'
local function read(p) local f=io.open(p,'r');if not f then return '' end;local s=f:read('*a');f:close();return s end
local function fail(s) io.write(j.encode({ok=false,error=s}));os.exit(1) end
local function lines(s) local t={};for v in s:gmatch('[^\r\n]+') do v=v:match('^%s*(.-)%s*$');if v~='' and v:sub(1,1)~='#' then t[#t+1]=v end end;return t end
local function ip(s)
 local addr,prefix=s:match('^([^/]+)/(%d+)$');if not addr then if s:find('/',1,true) then return false end;addr=s end
 if addr:find(':',1,true) then
  if addr:find('[^%x:]') or addr:find(':::') then return false end
  local _,compress=addr:gsub('::','');if compress>1 then return false end
  local count=0;for g in addr:gmatch('[^:]+') do if #g>4 then return false end;count=count+1 end
  if (compress==0 and count~=8) or (compress==1 and count>=8) then return false end
  if compress==0 and (addr:sub(1,1)==':' or addr:sub(-1)==':') then return false end
  return not prefix or tonumber(prefix)<=128
 end
 local n=0
 for v in (addr..'.'):gmatch('(.-)%.') do if not v:match('^%d+$') or #v>3 or tonumber(v)>255 then return false end;n=n+1 end
 return n==4 and (not prefix or tonumber(prefix)<=32)
end
if action=='get' then
 local cfg=read(base..'lanbridge.conf')
 local devices={}
 for line in read('/tmp/dhcp.leases'):gmatch('[^\n]+') do local expiry,mac,addr,name=line:match('^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)');if addr then devices[#devices+1]={ip=addr,mac=mac,name=name} end end
 io.write(j.encode({ok=true,mode=('\n'..cfg):match("\nmac_filter_type='([^']*)'") or 'off',macs=read(base..'mac'),ips=read(base..'ip_filter'),devices=devices}))
elseif action=='save' then
 local ok,d=pcall(j.decode,io.read('*a'));if not ok or type(d)~='table' then fail('请求数据无效') end
 if d.mode~='off' and d.mode~='blacklist' and d.mode~='whitelist' then fail('访问控制模式无效') end
 if type(d.macs)~='string' or type(d.ips)~='string' or #d.macs+#d.ips>32768 then fail('列表无效或过长') end
 local macs,ips=lines(d.macs),lines(d.ips)
 for _,m in ipairs(macs) do if not m:match('^%x%x:%x%x:%x%x:%x%x:%x%x:%x%x$') then fail('MAC地址无效：'..m) end end
 for _,v in ipairs(ips) do if not ip(v) then fail('设备IP或网段无效：'..v) end end
 if d.mode=='whitelist' and #macs+#ips==0 then fail('仅列表设备代理时，列表不能为空') end
 local cfg=read(base..'lanbridge.conf')
 cfg=cfg:gsub('mac_filter_type=[^\n]*\n?','').."\nmac_filter_type='"..d.mode.."'\n"
 local function stage(p,v) local f=io.open(p..'.access-new','w');if not f then fail('无法保存配置') end;f:write(v);f:close() end
 stage(base..'mac',table.concat(macs,'\n')..'\n');stage(base..'ip_filter',table.concat(ips,'\n')..'\n');stage(base..'lanbridge.conf',cfg)
 for _,p in ipairs({'mac','ip_filter','lanbridge.conf'}) do
  local old=read(base..p);stage(base..p..'.previous',old);os.rename(base..p..'.previous.access-new',base..p..'.previous')
  if not os.rename(base..p..'.access-new',base..p) then fail('配置替换失败') end
 end
 io.write(j.encode({ok=true,msg='设备访问控制已保存'}))
else fail('未知操作') end
