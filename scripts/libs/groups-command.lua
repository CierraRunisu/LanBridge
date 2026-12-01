local root,cmd=arg[1],arg[2];local U=dofile(root..'/scripts/libs/webops-util.lua');local module=dofile(root..'/scripts/libs/mihomo-overrides.lua');local base=root..'/configs/mihomo'
local function run()
 local d=module.get(root)
 if cmd=='get'then
  local data=U.load(base..'/template.json',{});local original=U.j.decode(U.j.encode(data['proxy-groups']or{}));local default=original[1]and original[1].name or'DIRECT'
  local origin_ok,underlying=pcall(module.apply,root,U.j.decode(U.j.encode(data)),default,nil,true);if origin_ok then original=underlying['proxy-groups']or original end
  local ok,effective=pcall(module.apply,root,data,default)
  local warning;if not ok then warning=tostring(effective);effective=data end
  local nodes,providers={},{};for _,v in ipairs(effective.proxies or{})do nodes[#nodes+1]=v.name end;for k in pairs(effective['proxy-providers']or{})do providers[#providers+1]=k end
  table.sort(providers)
  return {ok=true,enabled=d.enabled~=false,groups=d.groups or{},base_groups=original,effective_groups=effective['proxy-groups']or{},nodes=nodes,providers=providers,warning=warning}
 end
 local request=U.j.decode(io.read('*a'));assert(type(request)=='table'and type(request.groups)=='table','策略组格式无效');assert(#request.groups<=100,'策略组最多100个');d.groups=request.groups
 local candidate=base..'/groups.candidate.json';local validation=U.j.decode(U.j.encode(d));validation.enabled=true;U.save(candidate,validation)
 local command='lua '..U.q(root..'/scripts/libs/mihomo-native.lua')..' '..U.q(root)..' '..U.q(base..'/template.json')..' '..U.q(base..'/groups-map.json')..' converted '..U.q(candidate)..' >'..U.q(base..'/groups-check.json')..' 2>'..U.q(base..'/groups-validation.log')
 assert(os.execute(command)==0,'策略组合并失败：'..U.read(base..'/groups-validation.log'):sub(-1200))
 assert(os.execute(U.q(root..'/bin/mihomo')..' -t -d '..U.q(base)..' -f '..U.q(base..'/groups-check.json')..' >>'..U.q(base..'/groups-validation.log')..' 2>&1')==0,'策略组未通过Mihomo校验，原设置未修改：'..U.read(base..'/groups-validation.log'):sub(-1200))
 U.write(base..'/overrides.groups-previous.json',U.read(base..'/overrides.json'));U.save(base..'/overrides.json',d);U.fs.unlink(candidate)
 return {ok=true,enabled=d.enabled~=false,msg=d.enabled==false and'策略组已校验保存；配置覆写总开关关闭，暂不生效'or'策略组已校验保存'}
end
local ok,d=pcall(run);io.write(U.j.encode(ok and d or{ok=false,error=tostring(d)}));if not ok then os.exit(1)end
