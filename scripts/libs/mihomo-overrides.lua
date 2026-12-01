local j=require('cjson')
local M={}
local function read(p)local f=io.open(p,'r');if not f then return '' end;local s=f:read('*a');f:close();return s end
local function quote(s)local a=string.char(39);return a..s:gsub(a,string.char(39,34,39,34,39))..a end
function M.get(root,path)
 local raw=read(path or(root..'/configs/mihomo/overrides.json'))
 if raw=='' then return {enabled=true,bypass_nodes=false,rules={},extra_yaml=''} end
 local ok,d=pcall(j.decode,raw);assert(ok and type(d)=='table','覆写数据无效');return d
end
function M.apply(root,data,target,path,catalog_only)
 local d=M.get(root,path);if d.enabled==false then return data end
 local names={DIRECT=true,REJECT=true};for _,p in ipairs(data.proxies or {})do names[p.name]=true end;for _,g in ipairs(data['proxy-groups']or{})do names[g.name]=true end
 if d.extra_yaml and d.extra_yaml:match('%S')then
  assert(#d.extra_yaml<65536,'高级覆写过长')
  local p=root..'/configs/mihomo/.override-parse.'..require('nixio').getpid()
  local f=assert(io.open(p..'.yaml','w'));f:write(d.extra_yaml);f:close()
  local rc=os.execute(quote(root..'/bin/yq').." -o=json '.' "..quote(p..'.yaml')..' >'..quote(p..'.json')..' 2>/dev/null')
  local ok,x=pcall(j.decode,read(p..'.json'));os.remove(p..'.yaml');os.remove(p..'.json');assert(rc==0 and ok and type(x)=='table','高级覆写YAML格式无效')
  local allowed={hosts=true,sniffer=true,profile=true,['rule-providers']=true,['sub-rules']=true,['log-level']=true,['find-process-mode']=true,['tcp-concurrent']=true,['unified-delay']=true,['global-client-fingerprint']=true,['keep-alive-interval']=true}
  for k,v in pairs(x)do
   if k=='proxies' or k=='proxy-groups'then
    data[k]=data[k]or{};assert(type(v)=='table','节点或策略组必须为列表')
    for _,item in ipairs(v)do assert(type(item)=='table'and type(item.name)=='string'and not names[item.name],'节点或策略组名称重复/无效');names[item.name]=true;table.insert(data[k],item)end
   else assert(allowed[k],'此高级项不允许覆写：'..tostring(k));data[k]=v end
  end
 end
 if catalog_only then return data end
 local graph=dofile(root..'/scripts/libs/mihomo-groups.lua');data=graph.apply(data,d.groups or{})
 names={DIRECT=true,REJECT=true,['REJECT-DROP']=true,PASS=true,COMPATIBLE=true};for _,p in ipairs(data.proxies or{})do names[p.name]=true end;for _,g in ipairs(data['proxy-groups']or{})do names[g.name]=true end
 local types={['DOMAIN-SUFFIX']=true,['DOMAIN-KEYWORD']=true,['IP-CIDR']=true,['SRC-IP-CIDR']=true,['DST-PORT']=true,['SRC-PORT']=true,GEOIP=true,GEOSITE=true,['IP-CIDR6']=true,DOMAIN=true,['PROCESS-NAME']=true,['RULE-SET']=true}
 local rules={};assert(type(d.rules or{})=='table'and #(d.rules or{})<=500,'自定义规则最多500条')
 for i,r in ipairs(d.rules or{})do
  if r.enabled~=false then
   assert(types[r.type],'规则类型无效（第'..i..'条）');assert(type(r.value)=='string'and #r.value>0 and #r.value<=512 and not r.value:find('[,\r\n%c]'),'匹配值无效（第'..i..'条）')
   local dest=r.target=='__DEFAULT__'and target or r.target;assert(names[dest],'规则目标不存在（第'..i..'条）：'..tostring(dest))
   local line=r.type..','..r.value..','..dest
   if r.no_resolve and(r.type=='IP-CIDR'or r.type=='IP-CIDR6'or r.type=='SRC-IP-CIDR'or r.type=='GEOIP')then line=line..',no-resolve'end
   rules[#rules+1]=line
   if r.type=='PROCESS-NAME'then data['find-process-mode']='strict'end
  end
 end
 if d.bypass_nodes then
  local seen={}
  local nodes=dofile(root..'/scripts/libs/mihomo-nodes.lua')
  for _,entry in ipairs(nodes.entries(data))do local s=entry.node.server
   if type(s)=='string'and not seen[s]then seen[s]=true
    if s:find(':',1,true)then rules[#rules+1]='IP-CIDR6,'..s..'/128,DIRECT,no-resolve'
    elseif s:match('^%d+%.%d+%.%d+%.%d+$')then rules[#rules+1]='IP-CIDR,'..s..'/32,DIRECT,no-resolve'
    else rules[#rules+1]='DOMAIN,'..s..',DIRECT'end
   end
  end
 end
 for _,v in ipairs(data.rules or{})do rules[#rules+1]=v end;data.rules=rules
 return data
end
return M
