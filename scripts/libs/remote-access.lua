-- The saved document is data. Generated core fields and outbound tags are owned here.
local root, command, path, extra = arg[1], arg[2], arg[3], arg[4]
local U = dofile(root .. '/scripts/libs/webops-util.lua')
local A = dofile(root .. '/scripts/libs/remote-accounts.lua')
local usage = dofile(root .. '/scripts/libs/remote-usage.lua')
local P = assert(loadfile(root .. '/scripts/libs/remote-protocols.lua'))(root)
local J = U.j
local encode=dofile(root..'/scripts/libs/remote-json.lua')
local fusion = U.load(root..'/configs/three-x-ui.json',{})
local file = root .. '/configs/remote-access.json'
local cfg = U.conf(root .. '/configs/lanbridge.conf')
local reserved = {
    http_port=7890, socks_port=7891, api_port=10085, controller_port=19090,
    dns_port=1053, redir_port=12345, tproxy_port=12346, webui_port=8889,
    mosdns_port=9995, mosdns_api_port=9996
}
local methods = P.methods

local function list(v, maximum, message)
    assert(type(v) == 'table' and #v <= maximum, message)
    for k in pairs(v) do
        assert(type(k) == 'number' and k >= 1 and k <= #v and k % 1 == 0, message)
    end
    return v
end

local function string_field(v, maximum, message)
    assert(type(v) == 'string' and #v > 0 and #v <= maximum and not v:find('%c'), message)
    return v
end

local function key(v, bytes, message)
    assert(type(v) == 'string' and #v == math.ceil(bytes * 4 / 3) + (3 - bytes % 3) % 3
        and v:match('^[A-Za-z0-9+/]+==?$'), message)
    return v
end

local function reality_key(v, message)
    assert(type(v) == 'string' and #v == 43 and v:match('^[A-Za-z0-9_%-]+$'), message)
    return v
end

local function uuid(v)
    assert(type(v) == 'string' and v:match('^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$'),
        '用户 UUID 格式无效')
    return v:lower()
end

local function hostname(v)
    string_field(v, 253, 'Reality 域名无效')
    assert(v:match('^[%w][%w.%-]*[%w]$') and not v:find('..',1,true), 'Reality 域名无效')
    return v
end

local function port(v)
    local n = tonumber(v)
    assert(n and n >= 1 and n <= 65535 and n % 1 == 0, '端口必须在 1–65535 之间')
    return n
end

local function reality_destination(v)
    string_field(v, 260, 'Reality 目标必须包含主机和端口')
    local host, p = v:match('^%[([%x:]+)%]:(%d+)$')
    if host then
        assert(U.ip(host), 'Reality 目标 IPv6 无效')
        return '['..host..']:'..port(p)
    end
    host,p = v:match('^([^:]+):(%d+)$')
    return hostname(host)..':'..port(p)
end

local function local_address()
    local addresses = U.exec('uci -q get network.lan.ipaddr 2>/dev/null')
    local value = addresses:match('^([%d.]+)')
    if not value then
        value = U.exec("ip -4 addr show dev br-lan 2>/dev/null"):match('inet%s+(%d+%.%d+%.%d+%.%d+)')
    end
    local a, _, family = U.ip(value)
    return a and family == 4 and value or nil
end

local function validate(input)
    assert(type(input) == 'table' and type(input.enabled) == 'boolean', '远程接入配置无效')
    local result = {enabled=input.enabled, inbounds={}}
    local accounts=A.prepare(input,result,U.ip)
    local bindings, inbound_ids = {}, {}
    local unavailable = {[25500]=true, [15153]=true, [15154]=true, [15155]=true}
    local bypass_text=U.read(root..'/configs/global-bypass.list')
    if bypass_text~='' then
        local bypass=assert(loadfile(root..'/scripts/libs/bypass-rules.lua'))(root)
        for _,rule in ipairs(bypass.parse(bypass_text)) do
            if rule.kind~='ip' then unavailable[15157]=true;break end
        end
    end
    for setting, default in pairs(reserved) do unavailable[tonumber(cfg[setting]) or default] = true end
    local active = 0
    for i, raw in ipairs(list(input.inbounds, 24, '入站列表无效或超过 24 个')) do
        assert(type(raw) == 'table', '入站格式无效')
        local p = {
            name=string_field(raw.name, 120, '请填写入站名称'),
            protocol=raw.protocol, port=port(raw.port), scope=raw.scope,
            outbound=raw.outbound, enabled=raw.enabled == true,
            ipv4=raw.ipv4 ~= false, clients={}
        }
        p.exclude_from_sub=raw.exclude_from_sub==true
        P.profile(raw,p)
        assert(p.scope == 'lan' or p.scope == 'wan', '请选择入站访问范围')
        assert(p.outbound == 'follow' or p.outbound == 'direct' or p.outbound == 'node', '请选择入站出站策略')
        if p.outbound == 'node' then
            assert(type(raw.node_id) == 'string' and raw.node_id:match('^n%d+$'), '请选择 Xray 节点')
            p.node_id = raw.node_id
        end
        assert(not unavailable[p.port], '端口 '..p.port..' 已被另一个入站或岚桥组件使用')
        unavailable[p.port] = true
        p.id=A.id(raw.id or ('i'..p.port))
        p.expires=tonumber(raw.expires) or 0
        p.quota=tonumber(raw.quota) or 0
        assert(p.expires>=0 and p.expires<=253402300799 and p.expires%1==0,'入站到期时间无效')
        assert(p.quota>=0 and p.quota<=9007199254740991 and p.quota%1==0,'入站流量配额无效')
        for _,k in ipairs({'imported_up','imported_down'}) do
            local n=tonumber(raw[k] or 0)
            assert(n and n>=0 and n<=9007199254740991 and n%1==0,'入站迁移流量无效')
            p[k]=n
        end
        assert(not inbound_ids[p.id],'入站编号重复')
        inbound_ids[p.id]=true
        local used = {}
        if p.security == 'reality' then
            p.target = reality_destination(raw.target)
            p.private_key = reality_key(raw.private_key, 'Reality 私钥无效')
            if raw.public_key and raw.public_key ~= '' then
                p.public_key = reality_key(raw.public_key, 'Reality 公钥无效')
            end
            p.server_names, p.short_ids = {}, {}
            for _, name in ipairs(list(raw.server_names, 12, 'Reality 域名列表无效')) do
                p.server_names[#p.server_names+1] = hostname(name)
            end
            for _, id in ipairs(list(raw.short_ids, 16, 'Reality Short ID 列表无效')) do
                assert(type(id) == 'string' and #id <= 16 and #id % 2 == 0 and id:match('^%x*$'), 'Reality Short ID 无效')
                p.short_ids[#p.short_ids+1] = id:lower()
            end
            assert(#p.server_names > 0 and #p.short_ids > 0, '请填写 Reality 域名和 Short ID')
        end
        local enabled_clients = 0
        local inbound_accounts={}
        for n, client in ipairs(list(raw.clients, 128, '用户列表无效或超过 128 人')) do
            assert(type(client) == 'table', '用户格式无效')
            local c = {name=string_field(client.name, 120, '请填写用户名'), enabled=client.enabled ~= false}
            local identity=P.client(client,c,p,uuid)
            assert(not used[identity], '同一个入站内的用户凭据或用户名重复')
            used[identity] = true
            A.bind(client,c,p,n,result,accounts)
            assert(not bindings[c.id] and not inbound_accounts[c.account_id], '重复绑定同一客户端')
            bindings[c.id], inbound_accounts[c.account_id] = true,true
            if c.enabled then enabled_clients = enabled_clients + 1 end
            p.clients[#p.clients+1] = c
        end
        if p.enabled then
            assert(enabled_clients > 0, '入站「'..i..'」至少需要一个启用的用户')
            active = active + 1
        end
        result.inbounds[#result.inbounds+1] = p
    end
    assert(not result.enabled or active > 0, '开启远程接入前，请先启用一个入站')
    return result
end

local function read_settings(p)
    return validate(U.load(p and p ~= '' and p or file, {enabled=false, inbounds={}}))
end

-- The configured addresses are explicit. WAN reachability is controlled by the router firewall.
local function inbounds(settings, snapshot, now, lan)
    local out, routes = {}, {}
    if not settings.enabled then return out,routes end
    snapshot=snapshot or usage.snapshot()
    now=now or os.time()
    local account_status,profile_status=usage.summary(settings,snapshot,now),usage.inbound_summary(settings,snapshot)
    for _,p in ipairs(settings.inbounds) do
        local v=profile_status[p.id] or {}
        if p.enabled and (p.expires==0 or now<p.expires) and
            (p.quota==0 or (v.up or 0)+(v.down or 0)<p.quota) then
            local tag = 'lb-remote-in-'..p.id
            local clients={}
            for _,c in ipairs(p.clients) do
                if c.enabled and not account_status[c.account_id].reason then
                    clients[#clients+1]=c
                end
            end
            if #clients>0 then
                if p.scope=='lan' then lan=assert(lan or (lan==nil and local_address()), '未识别路由器 LAN IPv4 地址') end
                local listen=p.scope=='lan' and lan or p.listen or '0.0.0.0'
                local entry=P.inbound(p,clients,tag,listen,A.email)
                out[#out+1],routes[#routes+1] = entry,{tag=tag,outbound=p.outbound,ipv4=p.ipv4,node_id=p.node_id}
            end
        end
    end
    return out,routes
end

local function routing_rule(tag, outbound, fields)
    local rule = {type='field', inboundTag={tag}, outboundTag=outbound}
    for k,v in pairs(fields or {}) do rule[k] = v end
    return rule
end

local function freedom(only_v4)
    return {
        tag=only_v4 and 'lb-remote-direct-v4' or 'lb-remote-direct', protocol='freedom',
        settings={domainStrategy=only_v4 and 'UseIPv4' or 'AsIs'},
        streamSettings={sockopt={mark=tonumber(cfg.out_mark) or 536870912}}
    }
end

local function add_routes(conf, routes, standalone)
    local rules = conf.routing.rules
    local new = {}
    for _,r in ipairs(routes) do
        local direct = r.ipv4 and 'lb-remote-direct-v4' or 'lb-remote-direct'
        if r.outbound == 'direct' then
            new[#new+1] = routing_rule(r.tag,direct)
        elseif r.outbound == 'node' then
            local tag = 'node_'..r.node_id
            local found = false
            for _,node in ipairs(conf.outbounds) do if node.tag == tag then found = true;break end end
            assert(found, '远程入站绑定的 Xray 节点不存在或无效')
            new[#new+1] = routing_rule(r.tag,tag)
        elseif standalone then
            new[#new+1] = routing_rule(r.tag,'lb-remote-mihomo')
        else
            -- Reuse destination policy, excluding local DNS and LAN source/device rules.
            for _,rule in ipairs(rules) do
                if not(rule.inboundTag or rule.source or rule.sourceIP or rule.user) then
                    local copy = routing_rule(r.tag,nil,rule)
                    if copy.outboundTag == 'direct' then copy.outboundTag = direct end
                    new[#new+1] = copy
                end
            end
            new[#new+1] = routing_rule(r.tag,direct)
        end
    end
    for _,rule in ipairs(rules) do new[#new+1] = rule end
    conf.routing.rules = new
end

local function generate(base, settings, nodes)
    local extra_in, routes = inbounds(settings)
    if #extra_in == 0 then return base end
    local standalone = base == nil
    local conf = base or {
        log={loglevel='warning',access='none'}, inbounds={}, outbounds={},
        routing={domainStrategy='AsIs',rules={}},
        api={tag='api',listen='127.0.0.1:'..(tonumber(cfg.api_port) or 10085),services={'HandlerService','StatsService'}},
        stats={}
    }
    conf.policy=conf.policy or {}
    conf.policy.system=conf.policy.system or {}
    conf.policy.system.statsInboundUplink,conf.policy.system.statsInboundDownlink=true,true
    conf.policy.levels=conf.policy.levels or {}
    local level=conf.policy.levels['0'] or {}
    level.statsUserUplink,level.statsUserDownlink=true,true
    conf.policy.levels['0']=level
    for _,item in ipairs(extra_in) do conf.inbounds[#conf.inbounds+1] = item end
    conf.outbounds[#conf.outbounds+1] = freedom(true)
    conf.outbounds[#conf.outbounds+1] = freedom(false)
    if standalone then
        conf.outbounds[#conf.outbounds+1] = {
            tag='lb-remote-mihomo', protocol='socks',
            settings={servers={{address='127.0.0.1',port=tonumber(cfg.socks_port) or 7891}}}
        }
        for _,node in ipairs(nodes or {}) do conf.outbounds[#conf.outbounds+1] = node end
    end
    add_routes(conf,routes,standalone)
    return conf
end

local function unique_credentials()
    local out = U.exec(U.q(root..'/bin/xray')..' x25519 2>/dev/null')
    local private = out:match('Private[Kk]ey:%s*(%S+)') or out:match('Private key:%s*(%S+)')
    local public = out:match('Password %(PublicKey%):%s*(%S+)') or out:match('Password:%s*(%S+)')
        or out:match('Public[Kk]ey:%s*(%S+)') or out:match('Public key:%s*(%S+)')
    return reality_key(private,'无法生成 Reality 私钥'),reality_key(public,'无法生成 Reality 公钥')
end

local function keys(protocol, variant)
    if protocol == 'vless' then
        local private, public = unique_credentials()
        return {private_key=private,public_key=public,
            short_id=U.exec('openssl rand -hex 8'):match('^(%x+)'),
            credential=uuid(U.exec(U.q(root..'/bin/xray')..' uuid'):match('^(%S+)'))}
    end
    if protocol=='vmess' then return {credential=uuid(U.exec(U.q(root..'/bin/xray')..' uuid'):match('^(%S+)'))} end
    if protocol=='trojan' then
        return {credential=assert(U.exec('openssl rand -hex 18'):match('^(%x+)'),'无法生成随机密码')}
    end
    assert(protocol == 'shadowsocks', '不支持此入站协议')
    local n = assert(methods[variant], '请选择 Shadowsocks 加密方式')
    if n==0 then return {credential=assert(U.exec('openssl rand -hex 18'):match('^(%x+)'),'无法生成随机密码')} end
    local function random() return key(U.exec('openssl rand -base64 '..n):match('^(%S+)'),n,'无法生成 Shadowsocks 密钥') end
    return {password=random(),credential=random()}
end

local function reality_public(private)
    local ok,result = pcall(function()
        reality_key(private, 'Reality 私钥无效')
        local bin = require('nixio').bin
        local raw = bin.b64decode(private:gsub('-','+'):gsub('_','/')..'=')
        assert(#raw == 32)
        local fd = assert(io.popen('umask 077; mktemp /tmp/lb-reality.XXXXXX'))
        local temp = fd:read('*l')
        fd:close()
        assert(temp and temp:match('^/tmp/lb%-reality%.%w+$'))
        local success, public = pcall(function()
            local f = assert(io.open(temp,'wb'))
            assert(f:write(string.char(48,46,2,1,0,48,5,6,3,43,101,110,4,34,4,32),raw))
            assert(f:close())
            local der = U.exec('openssl pkey -inform DER -in '..U.q(temp)..' -pubout -outform DER 2>/dev/null')
            assert(#der==44)
            return bin.b64encode(der:sub(-32)):gsub('%+','-'):gsub('/','_'):gsub('=+$','')
        end)
        os.remove(temp)
        if success then return public end
    end)
    if ok then return result end
end

local function preview()
    local base_path=(os.getenv('LB_TMPDIR') or '/tmp/LanBridge')..'/three-x-panel/base.json'
    return assert(loadfile(root..'/scripts/libs/remote-preview.lua'))(root,validate,reality_public,local_address(),fusion,base_path)
end

local function live_inbounds(config)
    local out={}
    for _,i in ipairs(config and config.inbounds or {}) do
        if (i.tag or ''):match('^lb%-remote%-in%-') then out[#out+1]=i end
    end
    return out
end

local function runtime()
    local _,_,path,pid=usage.core()
    if not path then return nil end
    return U.load(path,nil),pid
end

local function reconcile()
    local settings=read_settings()
    if not settings.enabled then return false end
    local _,_,config=usage.core()
    local desired=inbounds(settings)
    if not config then
        return cfg.proxy_engine=='mihomo' and #desired > 0
    end
    local function signature(inbound)
        local members={}
        for _,item in ipairs(inbound.settings.clients or {}) do
            if item.email and not item.email:find('.',1,true) then return nil end
            members[#members+1]=item.email or item.id or item.password
        end
        table.sort(members)
        return table.concat(members,'\0')
    end
    local wanted={}
    for _,i in ipairs(desired) do wanted[i.tag]=signature(i) end
    local data=U.load(config,{})
    for _,i in ipairs(data.inbounds or {}) do
        if (i.tag or ''):match('^lb%-remote%-in%-') then
            local sig=signature(i)
            if not sig then return false end -- legacy process until the next save/restart
            if wanted[i.tag]~=sig then return true end
            wanted[i.tag]=nil
        end
    end
    return next(wanted)~=nil
end

local function subscription(token)
    assert(#token==48 and token:match('^[a-f0-9]+$'), '订阅不存在')
    assert(fusion.enabled~=true, '订阅不存在')
    local settings=read_settings()
    local selected,group,hosts={},{},{}
    for _,a in ipairs(settings.accounts) do
        if a.token==token then selected[a.id]=true;hosts[a.id]=a.host end
    end
    for _,g in ipairs(settings.groups) do
        if g.token==token then group=g;break end
    end
    if group.id then
        for _,a in ipairs(settings.accounts) do
            for _,id in ipairs(a.groups) do
                if id==group.id then selected[a.id]=true;hosts[a.id]=group.host end
            end
        end
    else
        assert(next(selected),'订阅不存在')
    end
    if not settings.enabled then return '' end
    local link=assert(loadfile(root..'/scripts/libs/remote-links.lua'))(root)
    local bin=require('nixio').bin
    local state,profiles,links=usage.summary(settings),usage.inbound_summary(settings),{}
    local lan,now=nil,os.time()
    for _,p in ipairs(settings.inbounds) do
        local traffic=profiles[p.id] or {}
        if p.enabled and not p.exclude_from_sub and (p.expires==0 or now<p.expires)
            and (p.quota==0 or (traffic.up or 0)+(traffic.down or 0)<p.quota) then
            for _,c in ipairs(p.clients) do
                if c.enabled and selected[c.account_id] and not state[c.account_id].reason then
                    local host=hosts[c.account_id]
                    if p.scope=='lan' then lan=lan or local_address();host=lan end
                    if host and host~='' then links[#links+1]=link(p,c,host) end
                end
            end
        end
    end
    return bin.b64encode(table.concat(links,'\n'))
end

local function handler()
    if command == 'enabled' then os.exit(read_settings(path).enabled and 0 or 1) end
    if command == 'validate' then
        local settings=validate(J.decode(io.read('*a')))
        for _,p in ipairs(settings.inbounds) do
            if p.security=='reality' then
                assert(p.transport=='raw' or p.transport=='xhttp' or p.transport=='grpc',
                    '入站「'..p.name..'」的 REALITY 传输须使用 TCP (RAW)、XHTTP 或 gRPC')
                local public=assert(reality_public(p.private_key),'无法从 REALITY 私钥推导公钥')
                assert(not p.public_key or p.public_key==public,'入站「'..p.name..'」的 REALITY 公钥与私钥不匹配')
                p.public_key=public
            end
        end
        return settings
    end
    if command == 'get' then
        local checksum='if [ -f '..U.q(file)..' ]; then openssl dgst -sha256 <'..U.q(file)..'; else openssl dgst -sha256 </dev/null; fi'
        local function revision()
            local hash=U.exec(checksum):match('(%x+)%s*$')
            assert(hash and #hash==64,'无法读取远程接入配置版本')
            return hash
        end
        local version=revision()
        local settings=read_settings()
        assert(version==revision(),'远程配置正在修改，请刷新重试')
        local snapshot,now=usage.snapshot(),os.time()
        return {settings=settings,revision=version,usage=usage.summary(settings,snapshot,now),inbound_usage=usage.inbound_summary(settings,snapshot),fused=fusion.enabled==true,
            lan_address=local_address(),running=#live_inbounds(runtime())>0,mode=cfg.proxy_engine=='mihomo' and 'mihomo' or 'xray'}
    end
    if command == 'diagnose' then
        assert(fusion.enabled~=true,'融合版入站不在岚桥原生诊断范围内')
        local settings=read_settings()
        local config,pid=runtime()
        local ok,desired=pcall(inbounds,settings)
        local D=assert(loadfile(root..'/scripts/libs/remote-diagnostics.lua'))(U)
        local result=D.inspect(settings,ok and desired or {},config,pid,local_address())
        if not ok then result.desired_unavailable=true end
        return result
    end
    if command == 'plan' then
        assert(fusion.enabled~=true,'远程入站已交给 3x-ui 原版面板管理')
        local old,new=read_settings(),read_settings(path..'/candidate')
        local snapshot,now,lan=usage.snapshot(),os.time(),local_address() or false
        local old_ok,old_in,old_routes=pcall(inbounds,old,snapshot,now,lan)
        local new_in,new_routes=inbounds(new,snapshot,now,lan)
        if not old_ok then old_in,old_routes={},{} end
        local config=runtime()
        local live=config and live_inbounds(config) or nil
        local context=extra
        if context=='mihomo' then context=config and 'mihomo-running' or 'mihomo-idle' end
        local M=assert(loadfile(root..'/scripts/libs/remote-plan.lua'))(encode)
        local plan,proof=M.plan(old,new,old_in,old_routes,new_in,new_routes,live,context)
        U.write(path..'/proof',proof)
        return plan
    end
    if command == 'meter' then
        if read_settings().enabled then usage.collect() end
        return nil
    end
    if command == 'needs-sync' then os.exit(reconcile() and 0 or 1) end
    if command == 'subscription' then io.write(subscription(io.read('*a')));return nil end
    if command == 'reset-usage' then
        usage.reset(read_settings(),list(J.decode(io.read('*a')),3072,'请选择要重置流量的客户端'))
        return nil
    end
    if command == 'preview' then return preview() end
    if command == 'migration-candidate' then
        local d=preview()
        assert(fusion.enabled==true,'融合版未启用')
        assert(d.ready,'迁移存在阻塞项；请先查看只读预览')
        return d.settings
    end
    if command == 'keys' then return keys(path,extra) end
    if command == 'ports' then
        for _,p in ipairs(inbounds(read_settings(path))) do io.write(p.port,'\n') end
        return nil
    end
    if command == 'node-ids' then
        local _,routes=inbounds(read_settings(path))
        local seen={}
        for _,p in ipairs(routes) do
            if p.node_id and not seen[p.node_id] then
                seen[p.node_id]=true
                io.write(p.node_id,'\n')
            end
        end
        return nil
    end
    if command == 'standalone' then
        local nodes={}
        for line in io.lines() do nodes[#nodes+1]=J.decode(line) end
        return generate(nil,read_settings(path),nodes)
    end
    if command == 'augment' then
        local settings = read_settings(extra)
        if settings.enabled then U.save(path,generate(U.load(path,nil),settings)) end
        return nil
    end
    error('未知远程接入操作')
end

local ok,value = pcall(handler)
if not ok then
    io.stderr:write(tostring(value):gsub('^.-:%d+: ',''),'\n')
    os.exit(1)
end
if value then
    local lossless=command=='get' or command=='validate' or command=='migration-candidate' or command=='preview'
    io.write(lossless and encode(value) or J.encode(value),'\n')
end
