local M={}
function M.apply(data,entries)
 assert(type(entries or{})=='table'and #(entries or{})<=100,'图形策略组最多100个')
 local names={DIRECT=true,REJECT=true,['REJECT-DROP']=true,PASS=true,COMPATIBLE=true};local positions={};local graph={}
 for _,p in ipairs(data.proxies or{})do names[p.name]=true end
 data['proxy-groups']=data['proxy-groups']or{}
 for i,g in ipairs(data['proxy-groups'])do names[g.name]=true;positions[g.name]=i end
 local seen={}
 for _,entry in ipairs(entries or{})do
  assert(type(entry)=='table'and type(entry.group)=='table','策略组格式无效');local g=entry.group
  assert(type(g.name)=='string'and #g.name>0 and #g.name<=256 and not g.name:find('[,%c]'),'策略组名称不能为空、过长或包含逗号/控制字符')
  assert(not seen[g.name],'图形策略组名称重复：'..g.name);seen[g.name]=true
  assert(g.type=='select'or g.type=='url-test'or g.type=='fallback'or g.type=='load-balance','策略组类型无效：'..g.name)
  assert(entry.mode=='add'or entry.mode=='replace','策略组操作无效')
  if entry.mode=='replace'then assert(entry.original_name==g.name and positions[g.name],'被覆写的模板/高级策略组不存在或名称已改变：'..g.name)
  else assert(not names[g.name],'策略组与现有节点或组重名：'..g.name)end
  for _,key in ipairs({'proxies','use'})do
   local a=g[key]or{};assert(type(a)=='table'and #a<=2000,'成员数量或格式无效：'..g.name);local unique={}
   for _,v in ipairs(a)do assert(type(v)=='string'and #v>0 and #v<=512 and not v:find('%c')and not unique[v],'成员重复或名称无效：'..g.name);unique[v]=true end
   if #a==0 then g[key]=nil end
  end
  assert((g.proxies and #g.proxies>0)or(g.use and #g.use>0)or g['include-all-proxies']==true or g['include-all']==true or g['include-all-providers']==true,'策略组至少需要一个成员或启用自动包含节点：'..g.name)
  for _,key in ipairs({'filter','exclude-filter'})do if g[key]~=nil then assert(type(g[key])=='string'and #g[key]<=1024 and not g[key]:find('%c'),'筛选正则无效：'..g.name)end end
  if g.type~='select'then
   assert(type(g.url)=='string'and #g.url<=2048 and g.url:match('^https?://%S+$')and not g.url:find('%c'),'测速网址需为HTTP或HTTPS：'..g.name)
   local interval=tonumber(g.interval);assert(interval and interval>=10 and interval<=86400 and interval%1==0,'检测间隔需为10–86400秒：'..g.name);g.interval=interval
   if g.timeout~=nil then local n=tonumber(g.timeout);assert(n and n>=100 and n<=60000 and n%1==0,'超时需为100–60000毫秒');g.timeout=n end
   if g.type=='url-test'and g.tolerance~=nil then local n=tonumber(g.tolerance);assert(n and n>=0 and n<=10000 and n%1==0,'切换容差需为0–10000毫秒');g.tolerance=n end
   if g.type=='load-balance'then assert(g.strategy=='consistent-hashing'or g.strategy=='round-robin'or g.strategy=='sticky-sessions','负载均衡策略无效：'..g.name)end
  end
  if entry.mode=='replace'then data['proxy-groups'][positions[g.name]]=g else table.insert(data['proxy-groups'],g);positions[g.name]=#data['proxy-groups']end
  names[g.name]=true
 end
 for _,g in ipairs(data['proxy-groups'])do graph[g.name]=g end
 for _,g in ipairs(data['proxy-groups'])do
  for _,name in ipairs(g.proxies or{})do assert(names[name],'组“'..g.name..'”引用的节点或策略组不存在：'..name)end
  for _,name in ipairs(g.use or{})do assert((data['proxy-providers']or{})[name],'组“'..g.name..'”引用的订阅提供者不存在：'..name)end
 end
 local visiting,done={},{}
 local function visit(name)
  if done[name]or not graph[name]then return end
  assert(not visiting[name],'策略组存在循环引用：'..name);visiting[name]=true
  for _,v in ipairs(graph[name].proxies or{})do visit(v)end
  visiting[name]=nil;done[name]=true
 end
 for name in pairs(graph)do visit(name)end
 return data
end
return M
