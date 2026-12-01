local j=require('cjson')
local raw=io.read('*a')
local ok,data=pcall(j.decode,raw)
local function fail(s) io.write(j.encode({ok=false,error=s}));os.exit(1) end
if not ok or type(data)~='table' or not raw:match('^%s*%[') or #data>500 then fail('节点必须为JSON数组，最多500项') end
local allowed={ss=true,ssr=true,vmess=true,vless=true,trojan=true,hysteria=true,hysteria2=true,tuic=true,socks5=true,http=true,wireguard=true,snell=true,anytls=true}
local seen={}
for i,p in ipairs(data) do
 if type(p)~='table' or not allowed[p.type] or type(p.server)~='string' or type(p.port)~='number' or p.port<1 or p.port>65535 then fail('第'..i..'个节点的类型、服务器或端口无效') end
 p.name=p.name or ('节点'..i)
 if type(p.name)~='string' or seen[p.name] then fail('节点名称重复或无效') end
 seen[p.name]=true;p['dialer-proxy']=nil
end
local file=arg[2] or (arg[1]..'/configs/mihomo/proxies.json')
local f=io.open(file..'.new','w');if not f then fail('无法保存节点') end;f:write(j.encode(data));f:close()
if not os.rename(file..'.new',file) then fail('替换节点文件失败') end
io.write(j.encode({ok=true,msg='Mihomo节点已保存，仅在Mihomo模式使用'}))
