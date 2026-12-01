local root,cmd=arg[1],arg[2];local U=dofile(root..'/scripts/libs/webops-util.lua');local dir=root..'/maintenance';U.mkdir(dir)
local path=dir..'/diagnostics.json'
local function run()
 if cmd=='get'then local d=U.load(path,{ok=true,items={},message='尚未运行诊断'});d.ok=true;return d end
 local timeout_prefix=U.exec('timeout --help 2>&1'):find('-t SECS',1,true)and'timeout -t 10 'or'timeout 10 '
 local cfg=U.conf(root..'/configs/lanbridge.conf');local engine=cfg.proxy_engine or'xray';local items={}
 local function add(name,status,detail)items[#items+1]={name=name,status=status,detail=detail};U.save(path,{ok=true,running=true,created=os.time(),engine=engine,items=items})end
 local pid=U.read('/tmp/LanBridge/'..engine..'.pid'):match('^(%d+)');local alive=pid and U.fs.readlink('/proc/'..pid..'/exe')==root..'/bin/'..engine
 add('代理核心进程',alive and'pass'or'fail',alive and(engine..' 正在运行')or'所选核心未运行；先从概览启动')
 local redirect=cfg.redir_mode=='redirect'
 local transparent=redirect and (cfg.redir_port or '12345') or (cfg.tproxy_port or '12346')
 local sockets=U.exec('netstat -ln 2>/dev/null');for _,v in ipairs({{'HTTP代理',cfg.http_port or'7890'},{'SOCKS代理',cfg.socks_port or'7891'},{redirect and 'Redir' or 'TProxy',transparent},{'系统DNS','53'}})do local found=sockets:match(':'..v[2]..'%s');add(v[1]..'监听',found and'pass'or'warn',found and('端口 '..v[2]..' 正在监听（未单独验证所属进程）')or('端口 '..v[2]..' 未监听，请检查代理模式与端口设置'))end
 local policy=dofile(root..'/scripts/libs/dnsproxy-policy.lua')
 local valid,dns=pcall(policy.get,root)
 if not valid then
  add('双 dnsproxy','fail','DNS 配置文件读取失败')
 elseif dns.enabled and alive then
  for _,row in ipairs({{'domestic','国内上游','www.qq.com'},{'foreign','国外上游','www.google.com'},{'bootstrap','引导 DNS','example.com'},{'node_dns','节点解析 DNS','example.com'}}) do
   local output=U.exec('lua '..U.q(root..'/scripts/libs/dnsproxy-probe.lua')..' '..U.q(root)..' '..U.q(os.getenv('LB_TMPDIR') or '/tmp/LanBridge')..' '..row[1]..' 1 '..row[3]..' 2>/dev/null')
   local parsed,result=pcall(U.j.decode,output)
   local pass=parsed and result.ok and result.rcode==0 and next(result.addresses or {})~=nil
   add(row[2],pass and 'pass' or 'fail',pass and ('上游 1 返回 IPv4，耗时 '..result.ms..' ms') or '上游 1 未返回可用 A 记录；在 DNS 设置中可逐个复测')
  end
 end
 local function curl(name,proxy,url)
  local p=dir..'/diag-curl';local command='curl -s -o /dev/null --connect-timeout 4 --max-time 10 -w '..U.q('%{http_code}|%{time_total}')..(proxy and(' --socks5-hostname 127.0.0.1:'..(cfg.socks_port or'7891'))or' --noproxy "*"')..' '..U.q(url)..' >'..U.q(p)..' 2>/dev/null';local rc=os.execute(command);local s=U.read(p);U.fs.unlink(p);local code,time=s:match('^(%d+)|([%d.]+)');local ok=rc==0 and tonumber(code or 0)>=200 and tonumber(code or 0)<400
  add(name,ok and'pass'or'fail',ok and('HTTP '..code..'，耗时 '..time..' 秒')or('请求失败，HTTP '..(code or'无')..'；检查'..(proxy and'策略组、节点及国外DNS'or'路由器网络和国内DNS')))
 end
 curl('国内直连HTTPS',false,'https://www.baidu.com/')
 curl('代理出口HTTPS',true,'https://www.gstatic.com/generate_204')
 for _,domain in ipairs({'www.qq.com','www.google.com'})do local p=dir..'/diag-dns';local rc=os.execute(timeout_prefix..'nslookup '..U.q(domain)..' 127.0.0.1 >'..U.q(p)..' 2>&1');local s=U.read(p);U.fs.unlink(p);local ok=rc==0 and not s:find('NXDOMAIN',1,true)and not s:find('timed out',1,true);add('系统DNS：'..domain,ok and'pass'or'fail',ok and'本机53端口已返回解析结果（未判断结果是否污染）'or'本机DNS查询失败，请检查DNS劫持及上游连通性')end
 local chain=redirect and 'LB_TP_PRE' or 'LB_TPROXY_PRE'
 local hook=cfg.proxy_scope=='local' and 'OUTPUT' or 'PREROUTING'
 if hook=='OUTPUT' then chain=redirect and 'LB_TP_OUT' or 'LB_TPROXY_OUT' end
 local fw=U.exec('iptables -t '..(redirect and 'nat' or 'mangle')..' -S '..hook..' 2>/dev/null')
 local captured=fw:find('-j '..chain,1,true)
 add('IPv4透明代理入口',captured and'pass'or'warn',captured and'已发现岚桥专属接管链；不等同于验证所有局域网设备流量' or'未发现接管入口；检查作用范围和代理模式')
 for _,f in ipairs({'geoip.dat','geosite.dat'})do local st=U.fs.stat(root..'/geo/'..f);add('规则库 '..f,st and st.size>0 and'pass'or'fail',st and('文件存在，'..math.floor(st.size/1024)..' KB')or'缺少文件，请到Geo更新页下载')end
 local rc=os.execute('sh '..U.q(root..'/scripts/libs/validate-settings.sh')..' '..U.q(root)..' >'..U.q(dir..'/diag-validation.log')..' 2>&1');add('当前配置核心校验',rc==0 and'pass'or'fail',rc==0 and'配置格式和核心支持项校验通过；未改动运行状态' or'核心校验失败，请检查节点、DNS和覆写设置')
 local df=U.exec('df -k '..U.q(root)..' 2>/dev/null');local free=df:match('\n[^\n]*%s%d+%s+%d+%s+(%d+)%s+%d+%%');add('配置存储空间',tonumber(free or 0)>10240 and'pass'or'warn',free and('可用约 '..math.floor(tonumber(free)/1024)..' MB')or'无法获取可用空间')
 local d={ok=true,running=false,created=os.time(),engine=engine,items=items,note='仅检查路由器本机；终端设备需结合分流解释与实际访问确认。报告不包含订阅地址、节点凭据或控制器密钥。'};U.save(path,d);return d
end
local ok,d=pcall(run);if not ok then d={ok=false,running=false,error=tostring(d)};U.save(path,d)end;io.write(U.j.encode(d));if not ok then os.exit(1)end
