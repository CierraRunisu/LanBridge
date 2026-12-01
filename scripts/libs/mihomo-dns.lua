local j=require('cjson');local M={}
local function read(p)local f=io.open(p,'r');if not f then return ''end;local s=f:read('*a');f:close();return s end
function M.get(root,path)
 local ok,d=pcall(j.decode,read(path or(root..'/configs/mihomo/dns.json')))
 if ok and type(d)=='table'then return d end
 return {mode='split',domestic_source='custom',remote_source='custom',domestic='https://dns.alidns.com/dns-query\nhttps://doh.pub/dns-query',remote='https://dns.google/dns-query\nhttps://cloudflare-dns.com/dns-query',bootstrap='223.5.5.5\n119.29.29.29',proxy_remote=true}
end
local function list(text,suffix)
 assert(type(text)=='string'and #text<8192,'DNS内容无效或过长');local a={}
 for s in text:gmatch('[^\r\n]+')do
  s=s:match('^%s*(.-)%s*$')
  if s~=''then
   assert(not s:find('[%s%c]'),'每行只能填写一个DNS地址')
   s=s:gsub('^dot://','tls://'):gsub('^doh://','https://')
   if not s:find('://',1,true)then s='udp://'..s end
   assert(s:match('^https?://')or s:match('^tls://')or s:match('^udp://')or s:match('^tcp://'),'DNS支持DoH、DoT、UDP、TCP')
   if not s:find('#',1,true)then
    if s:find('127.0.0.1',1,true)or s:find('[::1]',1,true)then s=s..'#DIRECT' else s=s..suffix end
   end
   a[#a+1]=s
  end
 end
 assert(#a>0,'DNS列表不能为空');return a
end
function M.uses_mosdns(root)
 local d=M.get(root)
 return d.remote_source=='mosdns'or(d.mode~='remote'and d.domestic_source=='mosdns')
end
function M.apply(root,data,target,cfg,path)
 local d=M.get(root,path);assert(d.mode=='split'or d.mode=='remote','DNS模式无效')
 local port=tonumber(cfg.mosdns_port)or 9995
 local domestic=d.domestic_source=='mosdns'and{'udp://127.0.0.1:'..port..'#DIRECT'}or list(d.domestic,'#DIRECT')
 local remote=d.remote_source=='mosdns'and{'udp://127.0.0.1:'..port..'#DIRECT'}or list(d.remote,d.proxy_remote~=false and('#'..target)or'#DIRECT')
 local boot=list(d.bootstrap,'#DIRECT')
 local listen=tonumber(cfg.dns_port)or 1053;local host=dofile(root..'/scripts/libs/paths.lua').host(root)
 for _,a in ipairs({domestic,remote,boot})do for _,s in ipairs(a)do for _,h in ipairs({'127.0.0.1','[::1]',host})do if s:find(h..':'..listen,1,true)or s:find(h..':53#',1,true)then error('DNS上游不能指向本机DNS入口或本机53端口，避免解析循环')end end end end
 for _,s in ipairs(boot)do assert(s:match('#DIRECT$'),'节点引导DNS必须直连，不能通过代理组解析');assert(not s:find('127.0.0.1:'..port,1,true),'节点引导DNS不能指向mosdns，避免循环')end
 data.dns={enable=true,listen='0.0.0.0:'..(tonumber(cfg.dns_port)or 1053),ipv6=data.ipv6,['enhanced-mode']='redir-host',['respect-rules']=true,['default-nameserver']={'223.5.5.5','119.29.29.29'},['proxy-server-nameserver']=boot,['direct-nameserver']=domestic,nameserver=remote}
 if d.mode=='split'then data.dns['nameserver-policy']={['geosite:cn']=domestic}end
 return data
end
return M
