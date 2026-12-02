local cjson=require('cjson');local j={decode=cjson.decode,encode=function(v)return(cjson.encode(v):gsub(string.char(92)..'/','/'))end}
local root=arg[1];local P=dofile(root..'/scripts/libs/paths.lua')
local function read(p)local f=io.open(p,'r');if not f then return '' end;local s=f:read('*a');f:close();return s end
local function conf(p)local d={};for line in read(p):gmatch('[^\n]+') do local k,v=line:match("^([%w_]+)='(.*)'$");if k then d[k]=v end end;return d end
local cfg=conf(root..'/configs/lanbridge.conf')
local function number(k,d)return tonumber(cfg[k]) or d end
local function enabled(k,d)if cfg[k]==nil then return d end;return cfg[k]=='ON' or cfg[k]=='1' end
local function split(s)local t={};for x in (s or ''):gmatch('[^,%s]+')do t[#t+1]=x end;return t end
local function fail(s)io.stderr:write(s..'\n');os.exit(1)end
local ok,data=pcall(j.decode,read(arg[2]))
if not ok or type(data)~='table' then fail('请先用本地subconverter生成有效配置')end
if type(data.rules)~='table' or #data.rules==0 then fail('转换结果没有分流规则，原配置未修改')end
local nodes=dofile(root..'/scripts/libs/mihomo-nodes.lua')
if nodes.count(data)==0 then fail('配置没有有效代理节点，请先使用本地subconverter生成带节点和规则的配置')end
local groups=data['proxy-groups'] or {}
local target=groups[1] and groups[1].name
if not target then target=data.proxies and data.proxies[1] and data.proxies[1].name end
if not target then fail('转换结果缺少可用节点或策略组')end
local map,skipped={},{}
-- The selected core is the sole owner of transparent listeners and DNS.
data['mixed-port']=nil;data.port=number('http_port',7890);data['socks-port']=number('socks_port',7891)
data['redir-port']=number('redir_port',12345);data['tproxy-port']=number('tproxy_port',12346)
data.mode=data.mode or 'rule';data.authentication=nil;data['allow-lan']=true;data['bind-address']='*';data.ipv6=enabled('ipv6_redir',false)
data['routing-mark']=number('out_mark',536870912);data['geodata-mode']=true;data['geo-auto-update']=false
data['log-level']=cfg.log_level=='none' and 'silent' or cfg.log_level or 'warning'
data['external-controller']=P.host(root)..':'..P.port(root);data['external-controller-tls']=nil;data['external-controller-unix']=nil
data.secret=read(root..'/configs/mihomo/controller.secret'):gsub('%s','')
if #data.secret<32 then fail('控制器密钥缺失') end
data['external-ui']='ui';data['external-ui-url']=nil;data['external-ui-name']=nil
data['external-controller-cors']={['allow-origins']={'http://'..P.host(root)..':'..number('webui_port',8889),P.controller(root)},['allow-private-network']=true}
data.tun={enable=false}
data.listeners=nil;if not data.hosts or next(data.hosts)==nil then data.hosts=nil end
data['find-process-mode']='off';data['profile']={['store-selected']=true,['store-fake-ip']=false}
local dnsmod=dofile(root..'/scripts/libs/mihomo-dns.lua');data=dnsmod.apply(root,data,target,cfg,arg[6])
data.sniffer={enable=true,['force-dns-mapping']=true,['parse-pure-ip']=true,['override-destination']=false,sniff={TLS={ports={443,8443}},HTTP={ports={80,8080,8880}},QUIC={ports={443,8443}}}}
local overlay=dofile(root..'/scripts/libs/mihomo-overrides.lua')
local good,result=pcall(overlay.apply,root,data,target,arg[5]);if not good then fail(tostring(result))end;data=result
local policies=dofile(root..'/scripts/libs/device-policies.lua');local good,result=pcall(policies.mihomo,root,data,target);if not good then fail(tostring(result))end;data=result
data.sniffer=data.sniffer or {};data.sniffer.enable=enabled('sniffing',true)
local dnsproxy=dofile(root..'/scripts/libs/dnsproxy-policy.lua')
local dnsproxy_settings=dnsproxy.get(root)
if dnsproxy_settings.enabled then
 local dns_ipv6=dnsproxy_settings.allow_ipv6
 if dns_ipv6==nil then dns_ipv6=data.ipv6 end
 -- Mihomo also checks the global IPv6 capability before answering AAAA.
 -- The IPv6 transparent proxy setting is still applied by the firewall.
 data.ipv6=data.ipv6 or dns_ipv6
 data.dns={enable=true,listen='0.0.0.0:'..number('dns_port',1053),ipv6=dns_ipv6,
  ['enhanced-mode']='redir-host', ['default-nameserver']={'127.0.0.1:'..dnsproxy.domestic_port},
  ['proxy-server-nameserver']={'udp://127.0.0.1:'..dnsproxy.domestic_port..'#DIRECT'},
  nameserver={'udp://127.0.0.1:'..dnsproxy.foreign_port..'#DIRECT'}}
 data.listeners={{name='dnsproxy-relay',type='tproxy',listen='::',port=dnsproxy.relay_port,udp=true}}
 table.insert(data.rules,1,'IN-NAME,dnsproxy-relay,'..target)
end
for _,entry in ipairs(nodes.entries(data))do entry.node['skip-cert-verify']=enabled('skip_cert_verify',false)end
local function write(p,s) local f=assert(io.open(p,'w'));f:write(s);f:close() end
local names={};for _,g in ipairs(data['proxy-groups']or{})do names[#names+1]=g.name end
write(arg[3],j.encode({nodes=map,group=target,skipped=skipped,targets=names}))
if type(data['proxy-groups'])=='table' and next(data['proxy-groups'])==nil then data['proxy-groups']=nil end
io.write(j.encode(data))
