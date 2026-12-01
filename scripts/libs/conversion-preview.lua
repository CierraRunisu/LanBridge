local root,cmd,oldpath,newpath,profile=arg[1],arg[2],arg[3],arg[4],arg[5];local U=dofile(root..'/scripts/libs/webops-util.lua');local N=dofile(root..'/scripts/libs/mihomo-nodes.lua');local base=root..'/configs/mihomo';local file=os.getenv('LB_CONVERSION_FILTER')or(base..'/conversion-filter.json')
local function regex(s)local a={};for v in(s or''):gmatch('[^,]+')do v=v:match('^%s*(.-)%s*$');if v~=''then a[#a+1]=v:gsub('([\\.^$|?*+(){}%[%]])','\\%1')end end;return table.concat(a,'|')end
local function run()
 local f=U.load(file,{include='',exclude='',auto_apply=false})
 if cmd=='get'then return {ok=true,filter=f,preview=U.load(base..'/update-preview.json',{})}
 elseif cmd=='save'then local d=U.j.decode(io.read('*a'));for _,k in ipairs({'include','exclude'})do assert(type(d[k])=='string'and #d[k]<=1024 and not d[k]:find('%c'),'关键词无效')end;d.auto_apply=d.auto_apply==true;U.save(file,d);return {ok=true,msg='Mihomo转换过滤设置已保存'}
 elseif cmd=='include'or cmd=='exclude'then io.write(regex(f[cmd]));return
 elseif cmd=='auto'then os.exit(f.auto_apply and 0 or 1)
 elseif cmd=='summary'then
  local old=U.load(oldpath,{});local new=U.load(newpath,{});local before={}
  local function key(entry)return (entry.provider or '')..'\0'..entry.node.name end
  for _,entry in ipairs(N.entries(old))do if type(entry.node.name)=='string' then before[key(entry)]=entry end end
  local changes={};local counts={added=0,changed=0,removed=0,unchanged=0}
  local function canonical(v)if type(v)~='table'then return U.j.encode(v)end;local ks={};for k in pairs(v)do ks[#ks+1]=k end;table.sort(ks,function(a,b)return tostring(a)<tostring(b)end);local a={};for _,k in ipairs(ks)do a[#a+1]=tostring(k)..':'..canonical(v[k])end;return '{'..table.concat(a,',')..'}'end
  for _,entry in ipairs(N.entries(new))do
   local v=entry.node
   if type(v.name)=='string' then
    local id=key(entry);local prior=before[id]
    local kind=not prior and 'added' or canonical(prior.node)==canonical(v) and 'unchanged' or 'changed'
    counts[kind]=counts[kind]+1
    if kind~='unchanged' then changes[#changes+1]={kind=kind,name=v.name,provider=entry.provider} end
    before[id]=nil
   end
  end
  for _,entry in pairs(before)do
   counts.removed=counts.removed+1;changes[#changes+1]={name=entry.node.name,provider=entry.provider,kind='removed'}
  end
  local d={ok=true,profile=profile,counts=counts,changes=changes,rules_before=#(old.rules or{}),rules_after=#(new.rules or{}),created=os.time(),msg='Mihomo更新候选已保存；确认启用后才会替换当前配置'};U.save(base..'/update-preview.json',d);return d
 end;error('未知操作')
end
local ok,d=pcall(run);if not ok then io.write(U.j.encode({ok=false,error=tostring(d)}));os.exit(1)end;if d then io.write(U.j.encode(d))end
