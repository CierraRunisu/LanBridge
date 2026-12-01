local fs=require('nixio.fs')
local root,template,domainfile,ipfile=arg[1],arg[2],arg[3],arg[4]
local folder=arg[5] or dofile(root..'/scripts/libs/paths.lua').rules(root)..'/current'
local function read(p)local f=io.open(p,'r');if not f then return '' end;local s=f:read('*a');f:close();return s end
local function fail(s)io.stderr:write(s..'\n');os.exit(1)end
local function lines(s)local t={};for v in s:gmatch('[^\r\n]+')do v=v:match('^%s*(.-)%s*$');if v~='' and v:sub(1,1)~='#' then t[#t+1]=v end end;return t end
local function validip(value)
 local a,p=value:match('^([^/]+)/(%d+)$');if not a then if value:find('/',1,true)then return false end;a=value end
 if a:find(':',1,true)then
  if a:find('[^%x:]')or a:find(':::')then return false end
  local _,n=a:gsub('::','');local count=0;for g in a:gmatch('[^:]+')do if #g>4 then return false end;count=count+1 end
  if n>1 or(n==0 and count~=8)or(n==1 and count>=8)then return false end
  if n==0 and(a:sub(1,1)==':'or a:sub(-1)==':')then return false end
  return not p or tonumber(p)<=128
 end
 local n=0;for part in(a..'.'):gmatch('(.-)%.')do if not part:match('^%d+$')or #part>3 or tonumber(part)>255 then return false end;n=n+1 end
 return n==4 and(not p or tonumber(p)<=32)
end
local rules,seen={},{}
for _,d in ipairs(lines(read(domainfile)))do
 local typ='DOMAIN-SUFFIX'
 if d:sub(1,5)=='full:'then typ='DOMAIN';d=d:sub(6)elseif d:sub(1,7)=='domain:'then d=d:sub(8)end
 if d=='' or #d>253 or d:find('[^%w.-]')or d:find('%.%.')or d:match('^[.-]')or d:match('[.-]$')then fail('直连域名无效，请仅填写域名，不含网址路径')end
 local line=typ..','..d:lower();if not seen[line]then rules[#rules+1]=line;seen[line]=true end
end
for _,ip in ipairs(lines(read(ipfile)))do
 if not validip(ip)then fail('直连IP或网段格式无效')end
 local v6=ip:find(':',1,true)and true or false
 if not ip:find('/',1,true)then ip=ip..(v6 and '/128'or '/32')end
 local line=(v6 and 'IP-CIDR6,'or 'IP-CIDR,')..ip..',no-resolve'
 if not seen[line]then rules[#rules+1]=line;seen[line]=true end
end
local manager=dofile(root..'/scripts/libs/converter-templates.lua')
local custom=manager.valid(template)
local text
if custom then
 local ok,value=pcall(function()
  local record=assert(manager.get(template),'自定义模板不存在')
  return manager.validate(record.content)
 end)
 if not ok then fail(tostring(value)) end
 text=value
else
 text=read(folder..'/'..template)
 if text=='' then fail('本地规则模板不存在') end
end
if #rules==0 and not custom then io.write(template);return end
local dest=folder..'/lanbridge-generated'
if not fs.access(dest)then assert(fs.mkdir(dest,"700"))end
local suffix=tostring(os.time())..'-'..tostring(require('nixio').getpid())
local resource='direct-'..suffix..'.list'
local output='template-'..suffix..'.ini'
if #rules>0 then
 local n
 text,n=text:gsub('%[custom%]','[custom]\nruleset=DIRECT,http://127.0.0.1:25500/lanbridge-generated/'..resource,1)
 if n~=1 then fail('本地模板没有custom段，无法加入直连规则')end
 local f=assert(io.open(dest..'/'..resource,'w'));f:write(table.concat(rules,'\n')..'\n');f:close()
end
local f=assert(io.open(dest..'/'..output,'w'));f:write(text);f:close()
io.write('lanbridge-generated/'..output)
