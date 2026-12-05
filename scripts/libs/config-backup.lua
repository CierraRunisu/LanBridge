local root,cmd,id=arg[1],arg[2],arg[3];local U=dofile(root..'/scripts/libs/webops-util.lua');local base=root..'/backups';U.mkdir(base)
local main_keys={}
for key in ([[
active_node alias allow_ports api_port arch auto_switch auto_switch_interval balancer
balancer_strategy block_quic boot_delay cn_direct controller_port converter_dir converter_rules_dir converter_template
core_asset core_version core_zip_type dns_disable_cache dns_domestic dns_engine dns_fallback dns_mode
dns_port dns_query_strategy dns_remote ecm_fix fw_backend fw_wan_block geo_auto_update geo_last_update
geo_profile geo_version gfw_tags http_port install_dir ipv6_redir log_level mac_filter_type
mark mihomo_source mosdns_api_port mosdns_auto_update mosdns_cache_size mosdns_concurrent mosdns_domestic_upstreams mosdns_fallback_threshold
mosdns_lazy_ttl mosdns_port mosdns_remote_upstreams out_mark port_filter proxy_engine proxy_scope redir_mode
redir_port release_type route_table routing_mode runtime_active skip_cert_verify sniffing socks_port
sub_converter sub_update_interval systype tproxy_port udp_proxy update_last update_url urltest_url
version vm_cidrs vm_redir watchdog web_bind_ip webui_enabled webui_password_hash webui_port
webui_token
]]):gmatch('%S+') do main_keys[key]=true end
local config_files={
 ['lanbridge.conf']=true, ['dns_hosts.list']=true, ['dnsproxy.json']=true, mac=true, ip_filter=true, ['web-tasks.json']=true,
 ['device-policies.json']=true, ['remote-access.json']=true, ['remote-usage.json']=true,
 ['global-bypass.list']=true,
 ['sub-filters.json']=true, ['task/cron']=true, ['rules/custom.list']=true,
 ['mihomo/active-profile']=true, ['mihomo/controller.secret']=true,
 ['mihomo/dns.json']=true, ['mihomo/overrides.json']=true,
 ['mihomo/conversion-filter.json']=true, ['mihomo/update-preview.json']=true
}
local profile_files={
 ['meta.json']=true, ['converted.yaml']=true, ['source-links.txt']=true,
 ['direct-domains.txt']=true, ['direct-ips.txt']=true
}
local builtin_tasks={local_convert=true,sub_update=true,geo_update=true,core_check=true,
 log_clean=true,watchdog=true,autoswitch=true,mosdns_update=true}
local function safe(path)
 if type(path)~='string' or path:find('[^%w_./%-]') or path:find('..',1,true) or path:find('//',1,true) then return false end
 local rel=path:match('^configs/(.+)$')
 if rel then
  if config_files[rel] then return true end
  if rel:match('^converter%-templates/user%-%d+%-%d+%.ini%.json$') then return true end
  local profile_file=rel:match('^mihomo/([^/]+)$') or rel:match('^mihomo/profiles/p%d+%-%d+/([^/]+)$') or rel:match('^mihomo/profiles/p0/([^/]+)$')
  if profile_files[profile_file] then return true end
  return rel:match('^nodes/n%d+%.conf$') or rel:match('^nodes/n%d+%.json$')
      or rel:match('^subs/s%d+%.conf$') or rel:match('^subs/s%d+%.nodes$')
      or rel:match('^trash/n%d+%.%d+%.conf$') or rel:match('^trash/n%d+%.%d+%.json$')
      or rel:match('^rules/clash/s%d+%.list$') or rel:match('^subs/filters/s%d+%.json$')
 end
 rel=path:match('^converter/(.+)$')
 if not rel then return false end
 local resource=rel:match('^resources/(%x+)$')
 return (resource and #resource==32) or rel=='updated-at' or rel:match('%.ini$')
      or rel:match('%.list$') or rel:match('%.tsv$') or rel:match('%.txt$')
      or rel:match('%.yaml$') or rel:match('%.json$')
end
local function check(bundle)
 assert(bundle.format=='LanBridge-config-v1' and type(bundle.files)=='table','不是岚桥配置备份')
 -- Older backups included these generated files. Restore regenerates them.
 for _,p in ipairs({'installation.json','lanbridge.conf.example','mosdns/cache.dump','mosdns/config.yaml','sub-pending.json'}) do
  bundle.files['configs/'..p]=nil
 end
 local total,count=0,0
 for p,s in pairs(bundle.files) do
  assert(safe(p) and type(s)=='string','备份含不允许的文件路径：'..tostring(p))
  total=total+#s;count=count+1
  assert(total<67108864 and count<12000,'备份过大')
  if p:match('%.conf$') then
   local seen={}
   for line in s:gmatch('[^\n]+') do
    line=line:gsub('\r$','')
    if not line:match('^%s*#') and not line:match('^%s*$') then
     local key,value=line:match("^([a-z][a-z0-9_]*)='([^']*)'$")
     assert(key and not value:find('%c') and not seen[key],'配置条目无效或重复：'..p)
     seen[key]=true
     if p=='configs/lanbridge.conf' then assert(main_keys[key],'不支持的主配置项：'..key)
     elseif p:match('^configs/subs/') then assert(key:match('^sub_'),'订阅配置键无效')
     else assert(key:match('^node_'),'节点配置键无效') end
    end
   end
  elseif p=='configs/task/cron' then
   for line in s:gmatch('[^\r\n]+') do
    local key=line:match('^[%d*/,%s%-]+|@builtin:([%w_]+)|[^\r\n]*$')
    assert(builtin_tasks[key],'备份含不支持的定时任务')
   end
  elseif p:match('%.json$') then
   assert(pcall(U.j.decode,s),'JSON格式无效：'..p)
  end
 end
 assert(bundle.files['configs/lanbridge.conf'],'缺少主配置')
 return count,total
end
local function create(label)
 local b={format='LanBridge-config-v1',created=os.time(),label=label and label~=''and label or'手动备份',files={}};local size=0
 local function add(prefix,folder)U.walk(folder,function(rel,path,st)
  if not rel:find('%.lock')and not rel:find('candidate',1,true)and not rel:find('%.previous')and not rel:find('cache%.db')and not rel:find('validation%.log')and not rel:match('^node%-edit%-')and not rel:match('^mihomo/ui/')and not(prefix=='configs/'and rel:match('^mihomo/')and not(rel:match('^mihomo/profiles/')or rel:match('^mihomo/converted%.yaml$')or rel:match('^mihomo/source%-links%.txt$')or rel:match('^mihomo/direct%-[%w-]+%.txt$')or rel:match('^mihomo/controller%.secret$')or rel:match('^mihomo/dns%.json$')or rel:match('^mihomo/overrides%.json$')or rel=='mihomo/active-profile'or rel=='mihomo/conversion-filter.json'or rel=='mihomo/update-preview.json'))and safe(prefix..rel)then size=size+st.size;assert(size<67108864,'配置超过64MB，请先清理不再使用的配置');b.files[prefix..rel]=U.read(path)end
 end)end
 add('configs/',root..'/configs');add('converter/',dofile(root..'/scripts/libs/paths.lua').rules(root)..'/current');check(b)
 local token=U.token();U.save(base..'/'..token..'.json',b);assert(os.execute('gzip -c '..U.q(base..'/'..token..'.json')..' >'..U.q(base..'/'..token..'.json.gz'))==0);U.fs.chmod(base..'/'..token..'.json.gz','600');U.fs.unlink(base..'/'..token..'.json')
 U.save(base..'/'..token..'.meta.json',{id=token,created=b.created,label=b.label,size=U.fs.stat(base..'/'..token..'.json.gz').size,files=(function()local n=0;for _ in pairs(b.files)do n=n+1 end;return n end)()});return token
end
local function preview(token)
 U.id(token);local p=base..'/restore-'..token..'.json';local b=U.load(p,{});local n,size=check(b);local changes={};local counts={added=0,changed=0,unchanged=0,removed=0}
 for rel,s in pairs(b.files)do local dest=rel:match('^configs/')and root..'/'..rel or dofile(root..'/scripts/libs/paths.lua').rules(root)..'/current/'..rel:sub(11);local old=U.read(dest);local kind=old==s and'unchanged'or U.fs.access(dest)and'changed'or'added';counts[kind]=counts[kind]+1;if kind~='unchanged'then changes[#changes+1]={path=rel,kind=kind}end end
 U.walk(root..'/configs',function(rel,path)if safe('configs/'..rel)and not b.files['configs/'..rel]then counts.removed=counts.removed+1;if #changes<1000 then changes[#changes+1]={path='configs/'..rel,kind='removed'}end end end)
 table.sort(changes,function(a,c)return a.path<c.path end);return {ok=true,token=token,created=b.created,label=b.label,counts=counts,changes=changes,total=n,bytes=size,msg='恢复会替换配置；已生成预览。备份包含节点凭据及管理员账户。恢复保留本机网页访问地址、端口和组件路径。'}
end
local function run()
 if cmd=='create'then return {ok=true,id=create(id),msg='完整配置备份已创建，可下载保存'}
 elseif cmd=='list'then local a={};for n in U.fs.dir(base)do if n:match('^%d+%-%d+%.meta%.json$')then a[#a+1]=U.load(base..'/'..n,{})end end;table.sort(a,function(x,y)return x.created>y.created end);return {ok=true,items=a}
 elseif cmd=='delete'then U.id(id);assert(U.fs.unlink(base..'/'..id..'.json.gz'),'备份不存在');U.fs.unlink(base..'/'..id..'.meta.json');return {ok=true,msg='备份已删除'}
 elseif cmd=='import'then
  U.id(id);local input=base..'/upload-'..id..'.gz';local output=base..'/restore-'..id..'.json'
  local rc=os.execute('(ulimit -f 131072;gzip -dc '..U.q(input)..' >'..U.q(output)..') 2>/dev/null');U.fs.unlink(input);assert(rc==0,'备份解压失败或超过大小限制');local b=U.load(output,{});check(b);return preview(id)
 elseif cmd=='preview'then
  U.id(id);assert(os.execute('(ulimit -f 131072;gzip -dc '..U.q(base..'/'..id..'.json.gz')..' >'..U.q(base..'/restore-'..id..'.json')..') 2>/dev/null')==0,'备份解压失败');return preview(id)
 elseif cmd=='apply'or cmd=='validate'then
  U.id(id);local b=U.load(base..'/restore-'..id..'.json',{});check(b);local stage=base..'/stage-'..id;U.remove(stage);U.mkdir(stage);U.mkdir(stage..'/configs');U.mkdir(stage..'/converter')
  for rel,s in pairs(b.files)do local path=stage..'/'..rel;local parent=path:match('^(.*)/');assert(os.execute('mkdir -p '..U.q(parent))==0);U.write(path,s)end
  local live=U.conf(root..'/configs/lanbridge.conf')
  local restored_main=stage..'/configs/lanbridge.conf'
  local restored_values={}
  for line in (U.read(restored_main)..'\n'):gmatch('([^\n]*)\n') do
   local key,value=line:gsub('\r$',''):match("^([a-z][a-z0-9_]*)='([^']*)'$")
   if key then restored_values[key]=value end
  end
  for _,key in ipairs({'webui_port','web_bind_ip','webui_enabled','install_dir','arch','systype','converter_dir','converter_rules_dir','version'}) do
   restored_values[key]=live[key]
  end
  local lines={}
  for key,value in pairs(restored_values) do
   if main_keys[key] then lines[#lines+1]=key.."='"..value.."'" end
  end
  table.sort(lines)
  U.write(restored_main,table.concat(lines,'\n')..'\n')
  for _,dir in ipairs({'nodes','subs','trash','rules','task','mihomo','mosdns'}) do U.mkdir(stage..'/configs/'..dir) end
  for _,p in ipairs({'scripts','bin','geo'})do assert(U.fs.symlink(root..'/'..p,stage..'/'..p))end
  assert(os.execute('sh '..U.q(root..'/scripts/libs/validate-settings.sh')..' '..U.q(stage)..' >/tmp/LanBridge/restore-validation.log 2>&1')==0,'备份未通过核心校验，当前配置未修改；可查看恢复校验日志')
  if cmd=='validate'then return {ok=true,msg='备份已通过核心校验，未修改运行配置'}end
  local backup=create('恢复前自动快照');local cfg=U.conf(root..'/configs/lanbridge.conf');local engine=cfg.proxy_engine or'xray';local pid=U.read('/tmp/LanBridge/'..engine..'.pid'):match('^(%d+)');local running=pid and U.fs.readlink('/proc/'..pid..'/exe')==root..'/bin/'..engine
  local old=root..'/configs.restore-'..U.token();local converter=dofile(root..'/scripts/libs/paths.lua').rules(root);local prior=assert(U.fs.readlink(converter..'/current'),'本地模板目录不是受管链接，恢复未应用');local target=converter..'/set.restore-'..U.token()
  assert(U.fs.rename(stage..'/converter',target));local swapped=false
  local success,why=pcall(function()
   if running then assert(os.execute('sh '..U.q(root..'/scripts/start.sh')..' stop >/tmp/LanBridge/restore.log 2>&1')==0,'停止代理失败')end
   assert(U.fs.rename(root..'/configs',old));assert(U.fs.rename(stage..'/configs',root..'/configs'));swapped=true
   for _,f in ipairs({'web_env.sh','dns.state','installation.json','lanbridge.conf.example','three-x-ui.json'})do if U.fs.access(old..'/'..f)then U.write(root..'/configs/'..f,U.read(old..'/'..f))end end
   for _,n in ipairs({'GeoIP.dat','GeoSite.dat'})do local p=root..'/configs/mihomo/'..n;U.fs.unlink(p);assert(U.fs.symlink(root..'/geo/'..n:lower(),p))end
   if not U.fs.access(root..'/configs/mihomo/ui')then assert(U.fs.symlink(root..'/web/zashboard',root..'/configs/mihomo/ui'))end
   U.fs.unlink(converter..'/current.restore-new');assert(U.fs.symlink(target,converter..'/current.restore-new'));assert(U.fs.rename(converter..'/current.restore-new',converter..'/current'))
   if running then assert(os.execute('sh '..U.q(root..'/scripts/start.sh')..' start >>/tmp/LanBridge/restore.log 2>&1')==0,'新配置启动失败')end
  end)
  if not success then
   if swapped then
    os.execute('sh '..U.q(root..'/scripts/start.sh')..' stop >>/tmp/LanBridge/restore.log 2>&1');assert(U.fs.rename(root..'/configs',stage..'/failed-configs'));assert(U.fs.rename(old,root..'/configs'))
   elseif U.fs.access(old)and not U.fs.access(root..'/configs')then assert(U.fs.rename(old,root..'/configs'))end
   U.fs.unlink(converter..'/current.restore-new');assert(U.fs.symlink(prior,converter..'/current.restore-new'));assert(U.fs.rename(converter..'/current.restore-new',converter..'/current'))
   local recovered=not running or os.execute('sh '..U.q(root..'/scripts/start.sh')..' start >>/tmp/LanBridge/restore.log 2>&1')==0
   local state=recovered and '已回退原配置及此前服务状态' or '已回退原配置，但代理未能重新启动'
   error('恢复未完成，'..state..'；原因：'..tostring(why)..'；恢复前快照：'..backup)
  end
  os.execute('sh '..U.q(root..'/lanbridge.sh')..' task sync >/dev/null 2>&1');return {ok=true,msg='配置恢复完成，已保留恢复前快照；网页地址和端口保持原样，管理员密码按备份恢复，请重新登录',backup=backup}
 end;error('未知操作')
end
local ok,d=pcall(run);io.write(U.j.encode(ok and d or {ok=false,error=tostring(d)}));if not ok then os.exit(1)end
