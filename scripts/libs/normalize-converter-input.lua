local raw=io.read('*a')
local schemes={http=true,https=true,vmess=true,vless=true,trojan=true,ss=true,ssr=true,socks=true,socks5=true,hysteria=true,hysteria2=true,hy2=true,tuic=true,anytls=true,snell=true,wireguard=true}
if #raw>131072 then io.stderr:write('链接内容不能超过128KB\n');os.exit(1) end
local out,seen={},{}
for line in raw:gmatch('[^\r\n]+') do
 line=line:match('^%s*(.-)%s*$')
 if line~='' and line:sub(1,1)~='#' then
  local scheme=line:match('^([%w+.-]+)://')
  if not scheme or not schemes[scheme:lower()] or line:find('[%s%c|]') then
   io.stderr:write('每行须为有效订阅网址或节点链接；链接内部不能包含空格或竖线\n');os.exit(1)
  end
  if not seen[line] then out[#out+1]=line;seen[line]=true end
 end
end
if #out==0 then io.stderr:write('请填写至少一个订阅网址或节点链接\n');os.exit(1) end
if #out>300 then io.stderr:write('一次最多输入300条链接\n');os.exit(1) end
io.write(table.concat(out,'|'))
