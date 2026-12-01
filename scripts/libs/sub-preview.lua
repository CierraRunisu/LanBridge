local root,cmd,sid,token=arg[1],arg[2],arg[3],arg[4];local U=dofile(root..'/scripts/libs/webops-util.lua');local base=root..'/maintenance';U.mkdir(base);U.mkdir(base..'/subscriptions')
local function filters()return U.load(root..'/configs/sub-filters.json',{})end
local function pending()return U.load(root..'/configs/sub-pending.json',{})end
local function nodes(dir)local d={};U.walk(dir,function(n,p)if n:match('^n%d+%.conf$')or n:match('^n%d+%.json$')then d[n]=U.read(p)end end);return d end
local function cfg(s)local d={};for k,v in s:gmatch("([%w_]+)='([^\r\n]*)'")do d[k]=v end;return d end
local function identity(c)return table.concat({c.node_name or'',c.node_type or'',c.node_addr or'',c.node_port or''},'|')end
local function fingerprint(c,raw)local a={};for k,v in pairs(c)do if k~='node_name'and k~='node_source'and k~='node_id'then a[#a+1]=k..'='..v end end;table.sort(a);if raw and raw~=''then local d=U.j.decode(raw);d.tag=nil;local function canonical(v)if type(v)~='table'then return U.j.encode(v)end;local ks={};for k in pairs(v)do ks[#ks+1]=k end;table.sort(ks,function(x,y)return tostring(x)<tostring(y)end);local out={};for _,k in ipairs(ks)do out[#out+1]=tostring(k)..':'..canonical(v[k])end;return '{'..table.concat(out,',')..'}'end;a[#a+1]=canonical(d)end;return table.concat(a,'\n')end
local function validfilters(d)assert(type(d)=='table','过滤设置无效');for _,k in ipairs({'include','exclude'})do d[k]=d[k]or'';assert(type(d[k])=='string'and #d[k]<=1024 and not d[k]:find('%c'),'关键词过长或包含换行')end;d.auto_apply=d.auto_apply==true;return d end
local function run()
 if cmd=='list'then local a={};for s,t in pairs(pending())do local m=U.load(base..'/subscriptions/'..t..'/preview.json',{});if m.sid then a[#a+1]=m end end;return {ok=true,items=a,filters=filters()}
 elseif cmd=='save_filters'then assert(sid and sid:match('^s%d+$')and U.fs.access(root..'/configs/subs/'..sid..'.conf'),'订阅不存在');local d=validfilters(U.j.decode(io.read('*a')));local f=filters();f[sid]=d;U.save(root..'/configs/sub-filters.json',f);return {ok=true,msg='过滤设置已保存；自动应用默认关闭'}end
 assert(sid and sid:match('^s%d+$'),'订阅编号无效');if token then U.id(token)end
 if cmd=='prepare'then
  token=token or U.token();local stage=base..'/subscriptions/'..token;U.mkdir(stage);U.mkdir(stage..'/configs');for _,d in ipairs({'nodes','subs','rules','rules/clash'})do U.mkdir(stage..'/configs/'..d)end
  local old=nodes(root..'/configs/nodes');for n,s in pairs(old)do U.write(stage..'/configs/nodes/'..n,s)end
  local sc=U.read(root..'/configs/subs/'..sid..'.conf');assert(sc~='','订阅不存在');U.write(stage..'/configs/subs/'..sid..'.conf',sc);U.write(stage..'/configs/lanbridge.conf',U.read(root..'/configs/lanbridge.conf'))
  U.save(stage..'/baseline.json',{nodes=old,sub=sc,main=U.read(root..'/configs/lanbridge.conf'),rules=U.read(root..'/configs/rules/clash/'..sid..'.list'),filter=validfilters(filters()[sid]or{}),sid=sid});return {ok=true,token=token}
 end
 local stage=base..'/subscriptions/'..assert(token,'缺少预览编号');local old=U.load(stage..'/baseline.json',{});assert(old.sid==sid,'预览记录无效')
 if cmd=='finish'then
  local now=nodes(stage..'/configs/nodes');local oldgroup={};local other={};local max=0
  for n,s in pairs(old.nodes)do local id=n:match('^(n%d+)%.conf$');if id then max=math.max(max,tonumber(id:sub(2)));local c=cfg(s);if c.node_source=='sub:'..sid then oldgroup[identity(c)]=oldgroup[identity(c)]or{};table.insert(oldgroup[identity(c)],{id=id,c=c,raw=old.nodes[id..'.json']})else other[id]=true end end end
  local incoming={};for n,s in pairs(now)do local id=n:match('^(n%d+)%.conf$');if id then local c=cfg(s);if c.node_source=='sub:'..sid then incoming[#incoming+1]={c=c,raw=now[id..'.json']}end end end;table.sort(incoming,function(a,b)return identity(a.c)<identity(b.c)end)
  local out={};for id in pairs(other)do out[id..'.conf']=old.nodes[id..'.conf'];if old.nodes[id..'.json']then out[id..'.json']=old.nodes[id..'.json']end end
  local function hit(name,terms)for k in terms:gmatch('[^,]+')do k=k:match('^%s*(.-)%s*$');if k~=''and name:lower():find(k:lower(),1,true)then return true end end;return false end
  local seen,kept,changes={}, {},{};local counts={added=0,changed=0,removed=0,unchanged=0,filtered=0,duplicates=0}
  for _,v in ipairs(incoming)do local c=v.c;local f=old.filter
   if(f.include~=''and not hit(c.node_name or'',f.include))or(f.exclude~=''and hit(c.node_name or'',f.exclude))then counts.filtered=counts.filtered+1
   else local fp=fingerprint(c,v.raw);if seen[fp]then counts.duplicates=counts.duplicates+1 else
    seen[fp]=true;local group=oldgroup[identity(c)];local match=group and table.remove(group,1);local id
    if match then id=match.id else repeat max=max+1;id='n'..max until not other[id]end
    local kind=not match and'added'or fingerprint(match.c,match.raw)==fp and'unchanged'or'changed';counts[kind]=counts[kind]+1
    if kind~='unchanged'then changes[#changes+1]={name=c.node_name,type=c.node_type,kind=kind,id=id}end
    local lines={};for k,val in pairs(c)do lines[#lines+1]=k.."='"..val.."'"end;table.sort(lines);out[id..'.conf']=table.concat(lines,'\n')..'\n';if v.raw then out[id..'.json']=v.raw end;kept[#kept+1]=id
   end end
  end
  for _,g in pairs(oldgroup)do for _,v in ipairs(g)do counts.removed=counts.removed+1;changes[#changes+1]={name=v.c.node_name,type=v.c.node_type,kind='removed',id=v.id}end end
  U.remove(stage..'/configs/nodes');U.mkdir(stage..'/configs/nodes');for n,s in pairs(out)do U.write(stage..'/configs/nodes/'..n,s)end
  U.write(stage..'/configs/lanbridge.conf',old.main);local current=cfg(old.main).active_node;if current and old.nodes[current..'.conf']and cfg(old.nodes[current..'.conf']).node_source=='sub:'..sid and not out[current..'.conf']and #kept>0 then U.set(stage..'/configs/lanbridge.conf','active_node',kept[1])end
  U.set(stage..'/configs/subs/'..sid..'.conf','sub_node_count',tostring(#kept));U.set(stage..'/configs/subs/'..sid..'.conf','sub_nodes',table.concat(kept,' '));U.set(stage..'/configs/subs/'..sid..'.conf','sub_last_update',os.date('%Y-%m-%d %H:%M'))
  local valid=#kept>0;local reason=not valid and'过滤或解析后没有有效节点，禁止覆盖原订阅'or nil
  for _,v in ipairs(U.load(root..'/configs/device-policies.json',{rules={}}).rules)do if v.enabled~=false and v.xray_node and v.xray_node~=''and not out[v.xray_node..'.conf']then valid=false;reason='设备策略仍引用将被删除的节点，请先修改设备策略：'..v.name end end
  local m={ok=true,token=token,sid=sid,name=cfg(old.sub).sub_name,created=os.time(),counts=counts,changes=changes,valid=valid,reason=reason,auto_apply=old.filter.auto_apply}
  U.save(stage..'/preview.json',m);local p=pending();p[sid]=token;U.save(root..'/configs/sub-pending.json',p);return m
 elseif cmd=='invalidate'then local m=U.load(stage..'/preview.json',{});m.valid=false;m.reason='候选节点未通过Xray配置校验，原节点未修改';U.save(stage..'/preview.json',m);return m
 elseif cmd=='apply'then
  local m=U.load(stage..'/preview.json',{});assert(m.valid,m.reason or'预览未校验');assert(U.read(root..'/configs/lanbridge.conf')==old.main and U.read(root..'/configs/subs/'..sid..'.conf')==old.sub,'配置已发生变化，请重新生成预览')
  local live=nodes(root..'/configs/nodes');for n,s in pairs(old.nodes)do assert(live[n]==s,'节点已发生变化，请重新预览')end;for n,s in pairs(live)do assert(old.nodes[n]==s,'节点已发生变化，请重新预览')end
  local candidate_nodes=nodes(stage..'/configs/nodes')
  for _,v in ipairs(U.load(root..'/configs/device-policies.json',{rules={}}).rules)do assert(v.enabled==false or not v.xray_node or v.xray_node==''or candidate_nodes[v.xray_node..'.conf'],'设备策略仍引用将被删除的节点，请重新预览并先修改策略：'..tostring(v.name))end
  local backup=U.j.decode(U.exec('lua '..U.q(root..'/scripts/libs/config-backup.lua')..' '..U.q(root)..' create '..U.q('订阅更新前自动快照')));assert(backup.ok,'创建更新前快照失败')
  assert(U.fs.rename(root..'/configs/nodes',stage..'/nodes-before'));assert(U.fs.rename(stage..'/configs/nodes',root..'/configs/nodes'))
  U.write(root..'/configs/subs/'..sid..'.conf',U.read(stage..'/configs/subs/'..sid..'.conf'));U.write(root..'/configs/lanbridge.conf',U.read(stage..'/configs/lanbridge.conf'))
  local rp=stage..'/configs/rules/clash/'..sid..'.list';if U.fs.access(rp)then U.write(root..'/configs/rules/clash/'..sid..'.list',U.read(rp))else U.fs.unlink(root..'/configs/rules/clash/'..sid..'.list')end
  local p=pending();p[sid]=nil;U.save(root..'/configs/sub-pending.json',p);m.applied=true;U.save(stage..'/preview.json',m);return {ok=true,applied=true,msg='已应用订阅更新，保留原节点编号和更新前快照',backup=backup.id}
 elseif cmd=='rollback'then
  assert(U.fs.access(stage..'/nodes-before'),'没有可回退的节点快照');assert(U.fs.rename(root..'/configs/nodes',stage..'/configs/nodes'));assert(U.fs.rename(stage..'/nodes-before',root..'/configs/nodes'));U.write(root..'/configs/lanbridge.conf',old.main);U.write(root..'/configs/subs/'..sid..'.conf',old.sub)
  if old.rules~=''then U.write(root..'/configs/rules/clash/'..sid..'.list',old.rules)else U.fs.unlink(root..'/configs/rules/clash/'..sid..'.list')end
  local p=pending();p[sid]=token;U.save(root..'/configs/sub-pending.json',p);return {ok=true,msg='已恢复更新前节点与订阅设置'}
 elseif cmd=='discard'then local p=pending();if p[sid]==token then p[sid]=nil;U.save(root..'/configs/sub-pending.json',p)end;U.remove(stage);return {ok=true,msg='预览已丢弃，原节点未修改'}end
 error('未知操作')
end
local ok,d=pcall(run);io.write(U.j.encode(ok and d or{ok=false,error=tostring(d)}));if not ok then os.exit(1)end
