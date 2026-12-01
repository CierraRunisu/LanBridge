local root,cmd=arg[1],arg[2];local U=dofile(root..'/scripts/libs/webops-util.lua')
local M={}
function M.get(r)return U.load(os.getenv('LB_DEVICE_FILE')or(r..'/configs/device-policies.json'),{rules={}})end
function M.validate(r,d)
 assert(type(d)=='table'and type(d.rules)=='table'and #d.rules<=100,'设备策略最多100条')
 for i,v in ipairs(d.rules)do
  assert(type(v.name)=='string'and #v.name>0 and #v.name<=180 and not v.name:find('%c'),'设备名称无效')
  assert(U.ip(v.source),'来源IP或网段无效');assert(v.action=='direct'or v.action=='proxy'or v.action=='block','动作无效')
  assert(v.network=='both'or v.network=='tcp'or v.network=='udp','协议无效');assert(type(v.ports)=='string'and #v.ports<=256,'端口无效')
  if v.ports~=''then for p in(v.ports..','):gmatch('(.-),')do local a,b=p:match('^(%d+)%-(%d+)$');a=tonumber(a or p);b=tonumber(b)or a;assert(a and a>=1 and b<=65535 and a<=b,'端口必须为1–65535或范围，以逗号分隔')end end
  v.xray_node=v.xray_node or '';v.mihomo_target=v.mihomo_target or ''
  assert(v.xray_node==''or(v.xray_node:match('^n%d+$')and U.fs.access(r..'/configs/nodes/'..v.xray_node..'.conf')),'Xray节点不存在')
  assert(type(v.mihomo_target)=='string'and #v.mihomo_target<=256 and not v.mihomo_target:find('[,%c]'),'Mihomo策略目标无效')
  if v.enabled~=false then for k=1,i-1 do local a=d.rules[k];if a.enabled~=false and(a.network=='both'or v.network=='both'or a.network==v.network)and(U.cidr(a.source:match('^[^/]+'),v.source)or U.cidr(v.source:match('^[^/]+'),a.source))then
   local overlap=a.ports==''or v.ports=='';for p in a.ports:gmatch('[^,]+')do local x,y=p:match('^(%d+)%-(%d+)$');x=tonumber(x or p);y=tonumber(y)or x;for z in v.ports:gmatch('[^,]+')do local m,n=z:match('^(%d+)%-(%d+)$');m=tonumber(m or z);n=tonumber(n)or m;if x<=n and m<=y then overlap=true end end end
   assert(not overlap,'设备策略不能重叠，请拆分来源IP、协议或端口：'..a.name)
  end end end
 end;return d
end
function M.mihomo(r,data,target)
 local names={DIRECT=true,REJECT=true};for _,g in ipairs(data['proxy-groups']or{})do names[g.name]=true end;for _,g in ipairs(data.proxies or{})do names[g.name]=true end
 local out={};for _,v in ipairs(M.get(r).rules)do if v.enabled~=false then
  local t=v.action=='direct'and'DIRECT'or v.action=='block'and'REJECT'or(v.mihomo_target~=''and v.mihomo_target or target);assert(names[t],'设备策略引用的Mihomo目标不在当前配置中：'..v.name..' / '..t)
  local c={'(SRC-IP-CIDR,'..v.source..')'};if v.network~='both'then c[#c+1]='(NETWORK,'..v.network..')'end
  if v.ports~=''then c[#c+1]='(DST-PORT,'..v.ports:gsub(',','/')..')'end
  out[#out+1]=#c==1 and('SRC-IP-CIDR,'..v.source..','..t)or('AND,('..table.concat(c,',')..'),'..t)
 end end;for _,v in ipairs(data.rules)do out[#out+1]=v end;data.rules=out;return data
end
if not (arg[0]or''):match('/device%-policies%.lua$')then return M end
local function run()
 local d=M.get(root)
 if cmd=='get'then local targets={};local runtime=U.load(root..'/configs/mihomo/config.json',{});for _,v in ipairs(runtime['proxy-groups']or{})do targets[#targets+1]=v.name end;for _,v in ipairs(runtime.proxies or{})do targets[#targets+1]=v.name end;return {ok=true,rules=d.rules,targets=targets}end
 if cmd=='save'then d=M.validate(root,U.j.decode(io.read('*a')));local p=root..'/configs/device-policies.candidate.json';U.save(p,d)
  local rc=os.execute('LB_DEVICE_FILE='..U.q(p)..' sh '..U.q(root..'/scripts/libs/validate-settings.sh')..' '..U.q(root)..' >/tmp/LanBridge/device-validation.log 2>&1')
  if rc~=0 then U.fs.unlink(p);error('策略未通过核心校验，原设置未修改：'..U.read('/tmp/LanBridge/device-validation.log'):sub(-900))end
  U.write(root..'/configs/device-policies.previous.json',U.read(root..'/configs/device-policies.json'));assert(U.fs.rename(p,root..'/configs/device-policies.json'));return {ok=true,msg='设备策略已保存'}
 elseif cmd=='used'then for _,v in ipairs(d.rules)do if v.xray_node==arg[3]then print(v.name)end end;return
 elseif cmd=='ids'then for _,v in ipairs(d.rules)do if v.enabled~=false and v.action=='proxy'and v.xray_node~=''then print(v.xray_node)end end;return
 elseif cmd=='firewall'then for _,v in ipairs(d.rules)do if v.enabled~=false then local _,_,f=U.ip(v.source);print(table.concat({f,v.source,v.network,v.ports==''and'all'or v.ports,v.action},'|'))end end;return
 elseif cmd=='xray'then local cfg=U.conf(root..'/configs/lanbridge.conf');for _,v in ipairs(d.rules)do if v.enabled~=false then
  local t=v.action=='direct'and'direct'or v.action=='block'and'block'or(v.xray_node~=''and'node_'..v.xray_node or'node_'..(cfg.active_node or''))
  local rule={type='field',source={v.source},outboundTag=t};if v.action=='proxy'and v.xray_node==''and cfg.balancer=='ON'then rule.outboundTag=nil;rule.balancerTag='auto'end
  if v.network~='both'then rule.network=v.network end;if v.ports~=''then rule.port=v.ports end;print(U.j.encode(rule))
 end end;return
 end;error('未知操作')
end
local ok,d=pcall(run);if not ok then io.write(U.j.encode({ok=false,error=tostring(d)}));os.exit(1)end;if d then io.write(U.j.encode(d))end
