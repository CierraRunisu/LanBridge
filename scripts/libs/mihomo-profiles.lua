local j=require('cjson');local fs=require('nixio.fs')
local root,cmd,id,name,template=arg[1],arg[2],arg[3],arg[4],arg[5]
local base=root..'/configs/mihomo';local dir=base..'/profiles'
local function read(p)local f=io.open(p,'rb');if not f then return '' end;local s=f:read('*a');f:close();return s end
local function write(p,s)local f=assert(io.open(p..'.new','wb'));assert(f:write(s));f:close();assert(fs.chmod(p..'.new','600'));assert(fs.rename(p..'.new',p))end
local function q(s)return "'"..s:gsub("'","'\"'\"'").."'" end
local function valid(s)return s and (s=='p0' or s:match('^p%d+%-%d+$'))end
local files={'converted.yaml','source-links.txt','direct-domains.txt','direct-ips.txt'}
local function copy(a,b)for _,f in ipairs(files)do write(b..'/'..f,read(a..'/'..f))end end
local function meta(i)local ok,m=pcall(j.decode,read(dir..'/'..i..'/meta.json'));if not ok or type(m)~='table'then m={name=i,template='ACL4SSR_WithGFW.ini'}end;assert(type(m.template)=='string'and m.template:match('^[%w_.-]+%.ini$'),'配置模板名称无效');return m end
local function active()return read(base..'/active-profile'):match('^(%S+)') end
local function configtemplate()return ('\n'..read(root..'/configs/lanbridge.conf')):match("\nconverter_template='([^']+)'") or 'ACL4SSR_WithGFW.ini' end
local function settemplate(value)assert(value:match('^[%w_.-]+%.ini$'),'模板名无效');local p=root..'/configs/lanbridge.conf';local s=read(p);local n;s,n=s:gsub("converter_template='[^']*'",function()return"converter_template='"..value.."'"end);if n==0 then s=s.."\nconverter_template='"..value.."'\n"end;write(p,s)end
local function restore(previous)for _,f in ipairs(files)do if previous.present[f]then write(base..'/'..f,previous.files[f])else fs.unlink(base..'/'..f)end end;settemplate(previous.template);write(base..'/active-profile',(previous.active or'')..'\n')end
local function snapshot()local a=active();if valid(a) and fs.access(dir..'/'..a..'/meta.json')then copy(base,dir..'/'..a);local m=meta(a);m.template=configtemplate();write(dir..'/'..a..'/meta.json',j.encode(m))end end
local function digest(path)
 local f=assert(io.popen('openssl dgst -sha256 '..q(path)..' 2>/dev/null'))
 local value=f:read('*a'):match('(%x+)%s*$');f:close()
 assert(value and #value==64,'无法读取配置版本')
 return value
end
local function validate(path,tmp)
 local command=q(root..'/bin/yq')..' eval -o=json . '..q(path)..' >'..q(tmp..'/base.json')
 local function step(c,message)
  assert(os.execute(c..' 2>'..q(tmp..'/validation.log'))==0,message)
 end
 step(command,'YAML 格式有误，请检查缩进和语法')
 step('lua '..q(root..'/scripts/libs/mihomo-native.lua')..' '..q(root)..' '..q(tmp..'/base.json')..' '..q(tmp..'/map.json')..' converted >'..q(tmp..'/runtime.json'),
  '配置未通过岚桥检查。请检查代理节点、分流规则和覆写引用')
 step(q(root..'/bin/mihomo')..' -t -d '..q(base)..' -f '..q(tmp..'/runtime.json')..' >/dev/null','配置未通过 Mihomo 核心校验，原配置未修改')
end
local function run()
 if not fs.access(dir)then assert(fs.mkdir(dir,'700'))end
 if not active() and read(base..'/converted.yaml')~=''then
  if not fs.access(dir..'/p0')then assert(fs.mkdir(dir..'/p0','700'))end
  copy(base,dir..'/p0');write(dir..'/p0/meta.json',j.encode({name='默认配置',template=configtemplate(),created=os.time()}));write(base..'/active-profile','p0\n')
 end
 if cmd=='list'then
  local items={};for i in fs.dir(dir)do if valid(i) and fs.access(dir..'/'..i..'/meta.json')then local m=meta(i);m.id=i;m.active=i==active();items[#items+1]=m end end
  table.sort(items,function(a,b)return a.id<b.id end);return {ok=true,items=items,active=active()}
 elseif cmd=='current'then return meta(active() or '').name
 elseif cmd=='snapshot'then snapshot();return {ok=true}
 elseif cmd=='rollback'then
  local f=read(base..'/activation-previous.json');local previous=j.decode(f);assert(valid(id)and previous.target==id and active()==id,'配置已变化，拒绝回退其他启用操作');restore(previous);return {ok=true,msg='已恢复上一配置'}
 end
 assert(valid(id),'配置编号无效');local dest=dir..'/'..id
 if cmd=='commit' or cmd=='rename'then
  assert(name and #name>0 and #name<=240 and not name:find('%c'),'配置名称不能为空、过长或包含控制字符')
  assert(read(dest..'/converted.yaml')~='','配置文件不存在');local m=meta(id);m.name=name;m.created=m.created or os.time();m.template=template or m.template
  write(dest..'/meta.json',j.encode(m));return {ok=true,msg='配置已保存'}
 end
 assert(fs.access(dest..'/meta.json'),'配置不存在')
 local profile_file=dest..'/converted.yaml'
 local current_file=active()==id and (base..'/converted.yaml') or profile_file
 if cmd=='edit_read' then
  local content=read(current_file)
  assert(content~='','未找到配置文件')
  return {ok=true,content=content,revision=digest(current_file),name=meta(id).name,active=active()==id}
 elseif cmd=='edit_save' then
  local revision,length=name,tonumber(template)
  assert(revision and digest(current_file)==revision,'配置已变化，请重新打开编辑器后再保存')
  assert(length and length>0 and length<=4194304,'YAML 文件必须小于或等于 4 MB')
  local yaml=io.read(length)
  assert(yaml and #yaml==length and yaml:find('%S') and not yaml:find('%z'),'YAML 文件为空或内容不完整')
  local old=read(current_file)
  if old==yaml then return {ok=true,changed=false,msg='配置没有变化'} end
  local tmp=base..'/profile-check-'..os.time()..'-'..require('nixio').getpid()
  assert(fs.mkdir(tmp,'700'),'另一个配置校验正在进行')
  local ok,err=pcall(function()
   write(tmp..'/candidate.yaml',yaml)
   validate(tmp..'/candidate.yaml',tmp)
   local prior=read(profile_file)
   write(profile_file,yaml)
   if active()==id then
    local saved,why=pcall(write,base..'/converted.yaml',yaml)
    if not saved then write(profile_file,prior);error(why) end
   end
  end)
  for _,f in ipairs({'candidate.yaml','candidate.yaml.new','base.json','map.json','runtime.json','validation.log'})do fs.unlink(tmp..'/'..f)end
  fs.rmdir(tmp)
  assert(ok,err)
  return {ok=true,changed=true,active=active()==id,msg='完整 YAML 已校验并保存'}
 end
 if cmd=='delete'then
  local current=id==active()
  assert(not current or name=='active','此配置现已启用，请刷新列表后确认删除')
  local U=dofile(root..'/scripts/libs/webops-util.lua')
  local tmp=template or '/tmp/LanBridge'
  local pid=read(tmp..'/mihomo.pid'):match('^(%d+)%s*$')
  local running=current and pid and fs.readlink('/proc/'..pid..'/exe')==root..'/bin/mihomo'
  if running then
   assert(os.execute('/bin/sh '..q(root..'/scripts/start.sh')..' stop >/dev/null 2>&1')==0,'Mihomo 停止失败，配置未删除')
  end
  local removed=dir..'/.deleted-'..id..'-'..U.token()
  assert(fs.rename(dest,removed),'无法移走配置目录')
  if current then
   local moved={}
   local function move(f)
    if not fs.access(base..'/'..f) then return true end
    if not fs.rename(base..'/'..f,removed..'/active-'..f) then return false end
    moved[#moved+1]=f
    return true
   end
   local good=true
   for _,f in ipairs({'converted.yaml','source-links.txt','direct-domains.txt','direct-ips.txt',
                      'config.json','template.json','node-map.json','activation-previous.json','active-profile'}) do
    if not move(f) then good=false;break end
   end
   if not good then
    for i=#moved,1,-1 do
     local f=moved[i]
     assert(fs.rename(removed..'/active-'..f,base..'/'..f),'配置删除失败，回退未完成')
    end
    assert(fs.rename(removed,dest),'配置删除失败，回退未完成')
    error('无法删除已启用的配置，原配置已恢复')
   end
  end
  U.remove(removed)
  return {ok=true,msg=running and 'Mihomo 已停止，配置已删除' or '配置已删除'}
 elseif cmd=='activate'then
  if active()==id then return {ok=true,changed=false,msg='当前已启用此配置，未重复重启'}end
  local tmp=base..'/profile-check-'..os.time()..'-'..require('nixio').getpid();assert(fs.mkdir(tmp,'700'),'另一个配置启用任务正在进行')
  local check=q(root..'/bin/yq')..' eval -o=json . '..q(dest..'/converted.yaml')..' >'..q(tmp..'/base.json')..' && lua '..q(root..'/scripts/libs/mihomo-native.lua')..' '..q(root)..' '..q(tmp..'/base.json')..' '..q(tmp..'/map.json')..' converted >'..q(tmp..'/runtime.json')..' && '..q(root..'/bin/mihomo')..' -t -d '..q(base)..' -f '..q(tmp..'/runtime.json')..' >'..q(tmp..'/validation.log')..' 2>&1'
  local rc=os.execute(check);for _,f in ipairs({'base.json','map.json','runtime.json','validation.log'})do fs.unlink(tmp..'/'..f)end;fs.rmdir(tmp)
  assert(rc==0,'配置未通过Mihomo校验，当前配置未修改')
  local previous={target=id,active=active(),template=configtemplate(),files={},present={}}
  for _,f in ipairs(files)do previous.present[f]=fs.access(base..'/'..f)and true or false;previous.files[f]=read(base..'/'..f)end
  write(base..'/activation-previous.json',j.encode(previous));snapshot()
  local good,err=pcall(function()copy(dest,base);settemplate(meta(id).template);write(base..'/active-profile',id..'\n')end)
  if not good then local restored=pcall(restore,previous);error(restored and('启用写入失败，原配置已恢复：'..tostring(err))or'启用及回退写入失败，请从配置备份恢复')end
  return {ok=true,changed=true,msg='配置已启用'}
 end
 error('未知操作')
end
local ok,result=pcall(run);if not ok then io.write(j.encode({ok=false,error=tostring(result)}));os.exit(1)end
if cmd=='current'then io.write(result)else io.write(j.encode(result))end
