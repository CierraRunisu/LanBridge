local root=arg[1]
local U=dofile(root..'/scripts/libs/webops-util.lua')
local policy=dofile(root..'/scripts/libs/dnsproxy-policy.lua')
local rules=dofile(root..'/scripts/libs/paths.lua').rules(root)..'/current'
local geo=root..'/geo/'
local items={
 {'geoip','GeoIP.dat（Xray / Mihomo 共享）',geo..'geoip.dat','Loyalsoldier/v2ray-rules-dat'},
 {'geosite','GeoSite.dat（Xray / Mihomo 共享）',geo..'geosite.dat','Loyalsoldier/v2ray-rules-dat'},
 {'cn','大陆 IPv4 / IPv6 文本名单（绕过内核）',geo..'cn-bypass.txt','Loyalsoldier/geoip'},
 {'cndns','大陆 DNS 域名名单',policy.cn_rules_path(root),'Loyalsoldier/v2ray-rules-dat',
  '支持域名后缀和完整域名。正则和关键词规则不参与 DNS 分流。'},
 {'converter','subconverter 本地模板与规则',rules..'/updated-at','各模板声明的规则来源'}
}
local rows={}
for _,item in ipairs(items) do
 local kind,path=item[1],item[3]
 local st=U.fs.stat(path) or {}
 local prefix=root..'/maintenance/assets/'..kind
 local time,code,operation=U.read(prefix..'.last'):match('^(%d+) (%d+) (%w+)')
 local last_success=U.read(prefix..'.success'):match('^(%d+)')
 local row={kind=kind,label=item[2],source=item[4],hint=item[5],size=st.size or 0,
            modified=st.mtime or 0,last_attempt=tonumber(time),last_ok=code=='0',
            operation=operation,last_success=tonumber(last_success)}
 if code and code~='0' then row.reason=U.read(prefix..'.error') end
 if kind=='cn' or kind=='cndns' then
  local count,v6=0,0
  for line in U.read(path):gmatch('[^\r\n]+') do
   if kind=='cn' and line:match('^[%x:.]+/%d+$') then
    count=count+1
    if line:find(':',1,true) then v6=v6+1 end
   elseif kind=='cndns' and (line:match('^domain:') or line:match('^full:')) then count=count+1 end
  end
  if kind=='cn' then row.detail=('IPv4 %d 条 · IPv6 %d 条'):format(count-v6,v6)
  else row.detail=('%d 条域名'):format(count) end
 elseif kind=='converter' then
  local cmd='lua '..U.q(root..'/scripts/libs/converter-rules-history.lua')..' '..U.q(root)..' status 2>/dev/null'
  local ok,h=pcall(U.j.decode,U.exec(cmd))
  if ok then
   row.rollback=h.rollback
   row.size=h.size
   row.revision=h.revision
   row.detail=('%d 个模板 · %d 个资源'):format(h.templates,h.resources)
  end
 end
 rows[#rows+1]=row
end
io.write(U.j.encode({ok=true,rows=rows}))
