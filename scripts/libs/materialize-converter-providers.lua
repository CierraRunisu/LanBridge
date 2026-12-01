-- Resolve converter-generated HTTP providers locally and embed their nodes.
local root,work,include,exclude=arg[1],arg[2],arg[3],arg[4]
local U=dofile(root..'/scripts/libs/webops-util.lua')
local N=dofile(root..'/scripts/libs/mihomo-nodes.lua')
local function fail(message)io.stderr:write(message..'\n');os.exit(1)end
local function run()
 local config=U.load(work..'/base.json',{})
 local providers=config['proxy-providers']
 if type(providers)~='table' then return end
 local input={}
 for url in U.read(work..'/urls'):gmatch('[^|]+')do input[url]=true end
 local keys={}
 for key,p in pairs(providers)do
  if type(p)=='table' and p.type=='http' and type(p.url)=='string' and input[p.url] then keys[#keys+1]=key end
 end
 if #keys==0 then return end
 table.sort(keys)
 local deadline=os.time()+120
 for i,key in ipairs(keys)do
  local p=providers[key]
  local time_left=deadline-os.time()
  assert(time_left>1,'订阅节点展开超时，原配置未修改')
  U.write(work..'/source',p.url)
  local cmd='curl -fsS --get --connect-timeout 10 --max-time '..time_left
   ..' --data-urlencode target=clash --data-urlencode list=true --data-urlencode insert=false --data-urlencode udp=true'
   ..' --data-urlencode '..U.q('include='..include)..' --data-urlencode '..U.q('exclude='..exclude)
   ..' --data-urlencode '..U.q('url@'..work..'/source')..' http://127.0.0.1:25500/sub'
   ..' >'..U.q(work..'/nodes.yaml')..' 2>/dev/null'
  assert(os.execute(cmd)==0,'第 '..i..' 个订阅提取节点失败，请检查订阅地址和网络')
  assert(os.execute(U.q(root..'/bin/yq')..' eval -o=json . '..U.q(work..'/nodes.yaml')
   ..' >'..U.q(work..'/nodes.json')..' 2>/dev/null')==0,'订阅节点列表格式无效')
  local list=U.load(work..'/nodes.json',{})
  assert(type(list)=='table' and N.count({proxies=list.proxies})>0,'第 '..i..' 个订阅没有可用节点，请检查订阅格式或过滤关键词')
  local embedded={type='inline',payload=list.proxies}
  for _,k in ipairs({'health-check','filter','exclude-filter','exclude-type','override'})do embedded[k]=p[k] end
  providers[key]=embedded
 end
 U.write(work..'/providers.json',(U.j.encode(providers):gsub(string.char(92)..'/', '/')))
end
local ok,err=pcall(run)
if not ok then fail(tostring(err):gsub('^.-:%d+: ','')) end
