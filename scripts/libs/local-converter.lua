local j=require('cjson')
local fs=require('nixio.fs')
local root=arg[1]
local function read(p) local f=io.open(p,'r');if not f then return '' end;local s=f:read('*a');f:close();return s end
local folder=dofile(root..'/scripts/libs/paths.lua').rules(root)..'/current'
if arg[2]=='export' then
 local s=read(root..'/configs/mihomo/converted.yaml')
 io.write(j.encode({ok=s~='',content=s,error=s=='' and '尚未生成转换配置' or nil}));return
end
local labels={}
for line in read(folder..'/templates.list'):gmatch('[^\r\n]+') do
 local label,url=line:match('^%d+%s+(%S+)%s+(%S+)')
 if url then local name=url:match('/([^/]+%.ini)');if name then labels[name]=label end end
end
local rules={}
if fs.access(folder) then
 for file in fs.dir(folder) do
  if file:match('^[%w_.-]+%.ini$') then rules[#rules+1]={file=file,label=labels[file] or file} end
 end
end
local custom=dofile(root..'/scripts/libs/converter-templates.lua')
for _,item in ipairs(custom.list()) do rules[#rules+1]=item end
table.sort(rules,function(a,b)return a.file<b.file end)
local cfg=read(root..'/configs/lanbridge.conf')
io.write(j.encode({ok=true,templates=rules,source='converted',direct_domains=read(root..'/configs/mihomo/direct-domains.txt'),direct_ips=read(root..'/configs/mihomo/direct-ips.txt'),template=('\n'..cfg):match("\nconverter_template='([^']+)'") or 'ACL4SSR_WithGFW.ini',generated=fs.access(root..'/configs/mihomo/converted.yaml') and true or false,backend='http://127.0.0.1:25500',rules_dir=folder}))
