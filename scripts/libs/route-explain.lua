local root=arg[1];local P=dofile(root..'/scripts/libs/paths.lua');local U=dofile(root..'/scripts/libs/webops-util.lua')
local function run()
 local d=U.j.decode(io.read('*a'));local host=(d.host or''):lower();local ip=d.ip or'';local src=d.source or'';local port=tonumber(d.port);local net=d.network
 assert(#host<=253 and not host:find('[^%w.%-:]'),'仅支持域名或IP，不含网址路径');if ip==''and U.ip(host)then ip=host end
 assert(host~=''or ip~='','请输入域名或目标IP');assert(ip==''or U.ip(ip),'目标IP无效');assert(src==''or U.ip(src),'来源IP无效');assert(port and port>=1 and port<=65535 and port%1==0,'端口无效');assert(net=='tcp'or net=='udp','协议无效')
 local cfg=U.conf(root..'/configs/lanbridge.conf');for k,v in pairs({cn_direct='ON',port_filter='ON',udp_proxy='ON',ipv6_redir='OFF',block_quic='ON',proxy_scope='both'})do cfg[k]=cfg[k]or v end;local engine=cfg.proxy_engine or'xray';local steps={};local uncertainties={};local selectedPolicy
 local function step(layer,result,detail)steps[#steps+1]={layer=layer,result=result,detail=detail}end
 local function done(result,detail,actual)return {ok=true,engine=engine,steps=steps,result=result,detail=detail,uncertainties=uncertainties,actual=actual or false}end
 local function listed(p,s)local t=U.read(p);for v in t:gmatch('[^\r\n]+')do if not v:match('^%s*#')and U.cidr(s,v:match('^%s*(.-)%s*$'))then return true end end;return false end
 if src~=''then
  if cfg.mac_filter_type=='whitelist'and U.read(root..'/configs/mac')==''and not listed(root..'/configs/ip_filter',src)then step('设备访问控制','直连','来源不在仅代理设备IP列表中');return done('直连','该设备未进入透明代理')end
  if cfg.mac_filter_type=='blacklist'and listed(root..'/configs/ip_filter',src)then step('设备访问控制','直连','来源命中不代理IP列表');return done('直连','该设备绕过核心')end
  local leases=U.read('/tmp/dhcp.leases');local mac;for line in leases:gmatch('[^\n]+')do local m,a=line:match('^%S+%s+(%S+)%s+(%S+)');if a==src then mac=m end end
  if cfg.mac_filter_type~='off'and U.read(root..'/configs/mac')~=''then uncertainties[#uncertainties+1]='MAC访问控制需结合终端的实际MAC确认；此处IP不能完整代表设备身份'end
 else uncertainties[#uncertainties+1]='未提供来源IP，无法确认设备访问控制和设备独立策略'end
 step('设备来源','继续','来源IP：'..src)
 if ip~=''then for _,n in ipairs({'10.0.0.0/8','172.16.0.0/12','192.168.0.0/16','127.0.0.0/8','169.254.0.0/16','::1/128','fc00::/7','fe80::/10'})do if U.cidr(ip,n)then step('保留地址','直连','目标为局域网或本机保留地址');return done('直连','核心分流通常不会处理此连接')end end end
 if src~=''then for _,v in ipairs(U.load(root..'/configs/device-policies.json',{rules={}}).rules)do if v.enabled~=false and U.cidr(src,v.source)and(v.network=='both'or v.network==net)and U.ports(v.ports,port)then
  step('设备独立策略',v.action,v.name);selectedPolicy=v
  if v.action=='direct'then return done('直连','设备策略在进入核心前绕过')elseif v.action=='block'then return done('阻断','设备策略阻断匹配的TCP/UDP流量')end
 end end end
 if src~=''and cfg.proxy_scope=='local'then step('作用范围','直连','当前仅代理路由器本机，局域网设备不接管');return done('直连','该设备不在透明代理作用范围内')end
 local bypass=assert(loadfile(root..'/scripts/libs/bypass-rules.lua'))(root)
 local bypass_rules=bypass.parse(U.read(bypass.path))
 if #bypass_rules>0 and ip~='' then
  local family=ip:find(':',1,true) and '6' or '4'
  for _,kind in ipairs({'LB_BY','LB_BD'}) do
   if os.execute('ipset test '..kind..family..' '..U.q(ip)..' >/dev/null 2>&1')==0 then
    step('全局绕过内核','直连',kind=='LB_BY' and '目标命中静态 IP 名单' or '目标 IP 已由 DNS 加入绕过集合')
    return done('直连','目标 IP 在防火墙绕过名单中')
   end
  end
 end
 host=host:gsub('%.$','')
 for _,rule in ipairs(bypass_rules) do
  if (rule.kind=='domain' and (host==rule.value or host:sub(-#rule.value-1)=='.'..rule.value)) or
     (rule.kind=='keyword' and host:find(rule.value,1,true)) then
   step('全局绕过内核','等待 DNS 对照','域名命中 '..rule.entry)
   uncertainties[#uncertainties+1]='域名命中绕过名单。需要路由器 DNS 解析后，再用实际目标 IP 判断是否绕过'
   break
  end
 end
 if net=='udp'and(cfg.udp_proxy~='ON'or cfg.redir_mode=='redirect')then if cfg.block_quic=='ON'and port==443 then step('UDP / QUIC','阻断','未代理UDP，且启用QUIC阻断');return done('阻断','UDP 443被阻断')end;step('UDP代理','直连','UDP代理未开启');return done('直连','UDP流量未进入核心')end
 if cfg.ipv6_redir~='ON'and ip:find(':',1,true)then step('IPv6透明代理','直连','IPv6透明代理未开启');return done('直连','IPv6流量未进入核心')end
 if cfg.cn_direct=='ON'then if ip~=''then local set=ip:find(':',1,true)and'LB_CN6'or'LB_CN4';local rc=os.execute('ipset test '..set..' '..U.q(ip)..' >/dev/null 2>&1');if rc==0 then step('大陆IP绕过','直连','目标IP命中 '..set);return done('直连','防火墙已绕过核心；核心自定义规则不会处理此连接')end
 else uncertainties[#uncertainties+1]='未提供目标IP，不能判断DNS解析后是否命中大陆IP绕过'end end
 if cfg.port_filter=='ON'and not U.ports(cfg.allow_ports or'80,443',port)then step('端口过滤','直连','目标端口不在允许代理范围');return done('直连','此端口未进入透明代理')end
 step('透明代理','进入核心','仍需结合LAN/本机作用范围、实际入口及访问控制确认')
 if engine=='mihomo'then
  local secret=U.read(root..'/configs/mihomo/controller.secret'):gsub('%s','');local ok,connections=pcall(U.j.decode,U.exec('curl -sf --max-time 3 -H '..U.q('Authorization: Bearer '..secret)..' '..U.q(P.controller(root)..'/connections')))
  if ok then for _,c in ipairs(connections.connections or{})do local m=c.metadata or{};if(m.host==host or(ip~=''and m.destinationIP==ip))and(src==''or m.sourceIP==src)and tonumber(m.destinationPort)==port and(m.network or''):lower()==net then step('Mihomo实际连接',c.rule or'未知规则',c.rulePayload or'');return done(table.concat(c.chains or{},' → '),'当前连接的实际命中记录；连接可能建立于最近配置变更之前',true)end end end
  local runtime=U.load(root..'/configs/mihomo/config.json',nil);if not runtime then runtime=U.load(root..'/configs/mihomo/runtime.json',nil)end
  if not runtime then return done('无法确认','尚无运行配置或连接，请启动Mihomo后重试')end
  if selectedPolicy and selectedPolicy.action=='proxy'then local target=selectedPolicy.mihomo_target~=''and selectedPolicy.mihomo_target or'默认策略组';step('Mihomo设备出口',target,'设备独立策略在模板规则之前生效');return done(target,'设备独立策略静态匹配，最终节点由策略组当前选择决定')end
  local unknown=false
  for i,line in ipairs(runtime.rules or{})do
   local t,v,target=line:match('^([^,]+),([^,]+),([^,]+)');local matched=false;local known=true
   if t=='DOMAIN'then matched=host==v elseif t=='DOMAIN-SUFFIX'then matched=host==v or host:sub(-#v-1)=='.'..v elseif t=='DOMAIN-KEYWORD'then matched=host:find(v,1,true)~=nil elseif t=='IP-CIDR'or t=='IP-CIDR6' then matched=ip~=''and U.cidr(ip,v);if ip==''then known=false end elseif t=='SRC-IP-CIDR'then matched=src~=''and U.cidr(src,v);if src==''then known=false end elseif t=='DST-PORT'then matched=U.ports(v:gsub('/',','),port)elseif t=='NETWORK'then matched=v:lower()==net elseif line:match('^MATCH,')then matched=true;target=line:match('^MATCH,([^,]+)')else known=false end
   if not known then if not unknown then uncertainties[#uncertainties+1]='第 '..i..' 条 '..(t or'逻辑/最终规则')..' 需Geo、规则集、逻辑条件或运行状态，静态分析无法确定是否先命中'end;unknown=true end
   if matched then step('核心规则候选',target or'未知',line);if unknown then return done('需实际连接确认','已有更靠前的规则无法静态确定；此条只是候选，不代表实际命中')end;return done(target,'静态匹配第 '..i..' 条规则；实际出口由策略组当前选择决定')end
  end
 else
  if selectedPolicy and selectedPolicy.action=='proxy'then step('Xray设备出口','代理',selectedPolicy.xray_node~=''and selectedPolicy.xray_node or'公共代理 / 负载均衡');return done('代理','设备独立策略在自定义域名规则之前生效')end
  local target={direct='直连',proxy='代理',block='阻断'};local unknown=false
  for line in U.read(root..'/configs/rules/custom.list'):gmatch('[^\r\n]+')do local typ,value,act=line:match('^(%w+):(%S+)%s+(%w+)$');local hit=false
   if typ=='domain'then hit=host==value or host:sub(-#value-1)=='.'..value elseif typ=='full'then hit=host==value elseif typ=='keyword'then hit=host:find(value,1,true)~=nil elseif typ=='ip'then hit=ip~=''and U.cidr(ip,value);if ip==''then unknown=true end elseif typ=='port'then hit=U.ports(value,port)elseif typ=='geoip'or typ=='geosite'then unknown=true end
   if hit then step('Xray自定义分流',target[act]or act,line);return done(unknown and'需实际连接确认'or(target[act]or act),unknown and'存在更靠前的Geo规则，不能保证此条先命中'or'自定义规则静态匹配')end
  end
  uncertainties[#uncertainties+1]='Xray预设Geo规则、订阅导入规则和DNS解析结果需结合运行状态确认'
 end
 return done('需实际连接确认','没有可确定的静态结果；请发起实际访问后结合Zashboard连接或核心日志查看')
end
local ok,d=pcall(run);io.write(U.j.encode(ok and d or{ok=false,error=tostring(d)}));if not ok then os.exit(1)end
