-- Convert panel data into editable native settings; never modify the source or activate anything.
local root, validate, reality_public, lan, fusion, base_path = ...
local U=dofile(root..'/scripts/libs/webops-util.lua')
local P=assert(loadfile(root..'/scripts/libs/remote-protocols.lua'))(root)
local dir=root..'/three-x-ui'
local raw=assert(U.load(dir..'/bin/config.json',nil),'未找到融合版正在使用的 Xray 配置')
assert(type(raw.inbounds)=='table','融合版 Xray 配置缺少入站列表')
local db=assert(loadfile(root..'/scripts/libs/remote-migrate.lua'))(root,dir..'/db/x-ui.db')
local issues,warnings=db.issues,db.warnings
local mode=U.conf(root..'/configs/lanbridge.conf').proxy_engine=='mihomo' and 'mihomo' or 'xray'
local panel_egress=fusion.egress=='panel'
local result={enabled=false,inbounds={},accounts=db.accounts,groups=db.groups}
local api=(raw.api or {}).tag
local active, used, skipped={}, {}, 0
local function issue(subject,text) issues[#issues+1]=subject..'：'..text end
local function allowed(obj,keys,label)
    for k,v in pairs(obj) do
        if v~=nil and not keys[k] then error(label..'含未映射参数 '..tostring(k),0) end
    end
end
local function has(o) return type(o)=='table' and next(o)~=nil end
local function normalized_listen(v)
    -- Empty Xray listens on all IPv4 and IPv6 addresses; do not silently narrow it.
    if v==nil or v=='' then return '::' end
    return v
end
for _,i in ipairs(raw.inbounds) do
    local tag=i.tag or ''
    if tag~=api and not tag:match('^lb%-shared%-') then
        assert(tag~='' and not active[tag],'融合版运行入站标签缺失或重复')
        active[tag]=i
    end
end
local function convert(entry, live, report)
    local e=live or entry
    local s,stream=e.settings or {},e.streamSettings or {}
    local r=stream.realitySettings or {}
    local t=stream.tlsSettings or {}
    assert(entry.expires>=0,'不支持相对入站到期时间')
    assert(not entry.reset,'入站使用自动流量重置')
    if live then
        local db_listen, actual_listen=normalized_listen(entry.listen),normalized_listen(live.listen)
        -- The panel may render an omitted bind address as 0.0.0.0. Copy
        -- that effective value, but never overlook an explicitly set address.
        local default_wildcard=entry.listen=='' and actual_listen=='0.0.0.0'
        assert(entry.protocol==live.protocol and tonumber(entry.port)==tonumber(live.port)
            and (db_listen==actual_listen or default_wildcard),'运行配置和数据库的协议、端口或地址不一致')
    end
    local transport=stream.network or 'raw'
    if transport=='tcp' then transport='raw' end
    local listen=normalized_listen(e.listen)
    local p={id='i3x-'..entry.id,name=entry.name and entry.name~='' and entry.name or entry.tag,
        protocol=entry.protocol,port=entry.port,enabled=entry.enabled,
        scope=lan and listen==lan and 'lan' or 'wan',listen=listen,
        outbound=panel_egress and 'direct' or 'follow',ipv4=fusion.remote_ipv4~=false,clients={},
        quota=entry.quota,expires=math.ceil(entry.expires/1000),imported_up=entry.up,imported_down=entry.down,
        exclude_from_sub=entry.exclude_from_sub,transport=transport,security=stream.security or 'none',
        transport_options=stream[P.transports[transport]] or (transport=='raw' and stream.tcpSettings or nil),sniffing=e.sniffing}
    if p.scope=='lan' then p.listen=nil end
    if p.security=='' then p.security='none' end
    assert(not has(stream.sockopt),'额外 socket 参数尚未映射')
    local keys={network=true,security=true,sockopt=true,externalProxy=true}
    if P.transports[transport] then keys[P.transports[transport]]=true end
    if transport=='raw' then keys.tcpSettings=true end
    if p.security=='reality' then keys.realitySettings=true end
    if p.security=='tls' then keys.tlsSettings=true end
    assert(not has(stream.externalProxy),'额外公开代理入口尚未映射')
    allowed(stream,keys,'传输配置')
    local db_transport=entry.streamSettings or {}
    local client_reality=(db_transport.realitySettings or {}).settings or {}
    local client_tls=(db_transport.tlsSettings or {}).settings or {}
    local function client_options(o, label)
        local opts={}
        for k,v in pairs(o) do
            if k=='fingerprint' and type(v)=='string' then opts.fingerprint=v
            elseif k=='spiderX' and type(v)=='string' then opts.spiderX=v
            elseif k=='serverName' and type(v)=='string' then opts.serverName=v
            elseif k~='publicKey' and v~='' and v~=false and not (type(v)=='table' and not next(v)) then
                warnings[#warnings+1]=report..'：'..label..' 的链接参数 '..tostring(k)..' 不在原生导出范围，请保留现有客户端配置。'
            end
        end
        return opts
    end
    if p.security=='reality' then
        p.share_options=client_options(client_reality,'Reality')
        allowed(r,{target=true,dest=true,privateKey=true,serverNames=true,shortIds=true,show=true,xver=true,settings=true,
            minClientVer=true,maxClientVer=true,maxTimeDiff=true,maxTimediff=true,mldsa65Seed=true,limitFallbackUpload=true,limitFallbackDownload=true},'Reality')
        assert(r.maxTimeDiff==nil or r.maxTimediff==nil or r.maxTimeDiff==r.maxTimediff,'Reality 时间偏差配置重复且不一致')
        p.target,p.private_key=r.target or r.dest,r.privateKey
        p.server_names,p.short_ids=r.serverNames,r.shortIds
        p.public_key=reality_public(p.private_key)
        assert(p.public_key,'无法从 Reality 私钥校验并派生公钥')
        p.security_options={show=r.show,xver=r.xver,minClientVer=r.minClientVer,maxClientVer=r.maxClientVer,
            maxTimeDiff=r.maxTimeDiff or r.maxTimediff,mldsa65Seed=r.mldsa65Seed,limitFallbackUpload=r.limitFallbackUpload,limitFallbackDownload=r.limitFallbackDownload}
        if type(r.settings)=='table' then
            assert(not r.settings.publicKey or r.settings.publicKey=='' or r.settings.publicKey==p.public_key,'Reality 公钥与私钥不匹配')
        end
        assert(not client_reality.publicKey or client_reality.publicKey=='' or client_reality.publicKey==p.public_key,'数据库的 Reality 公钥与运行私钥不匹配')
    elseif p.security=='tls' then
        p.share_options=client_options(client_tls,'TLS')
        allowed(t,{certificates=true,serverName=true,settings=true,alpn=true,minVersion=true,maxVersion=true,cipherSuites=true,
            rejectUnknownSni=true,disableSystemRoot=true,enableSessionResumption=true,allowInsecure=true,verifyPeerCertInNames=true},'TLS')
        assert(type(t.certificates)=='table' and #t.certificates==1,'只支持一对路径式 TLS 证书与私钥')
        local cert=t.certificates[1]
        allowed(cert,{certificateFile=true,keyFile=true,ocspStapling=true,oneTimeLoading=true,usage=true,buildChain=true},'TLS 证书')
        p.certificate,p.certificate_key,p.tls_server_name=cert.certificateFile,cert.keyFile,t.serverName
        p.security_options={alpn=t.alpn,minVersion=t.minVersion,maxVersion=t.maxVersion,cipherSuites=t.cipherSuites,
            rejectUnknownSni=t.rejectUnknownSni,disableSystemRoot=t.disableSystemRoot,enableSessionResumption=t.enableSessionResumption,
            allowInsecure=t.allowInsecure,verifyPeerCertInNames=t.verifyPeerCertInNames}
        p.certificate_options={ocspStapling=cert.ocspStapling,oneTimeLoading=cert.oneTimeLoading,usage=cert.usage,buildChain=cert.buildChain}
    end
    assert(not has(s.fallbacks),'入站含其他服务的回落配置')
    if p.protocol=='vless' then
        assert(s.decryption==nil or s.decryption=='' or s.decryption=='none','VLESS 使用额外加密')
        allowed(s,{clients=true,decryption=true,fallbacks=true,encryption=true,testseed=true},'VLESS')
        p.protocol_options={testseed=s.testseed}
        assert(s.encryption==nil or s.encryption=='' or s.encryption=='none','VLESS 使用额外加密')
    elseif p.protocol=='vmess' then allowed(s,{clients=true,disableInsecureEncryption=true},'VMess')
        p.protocol_options={disableInsecureEncryption=s.disableInsecureEncryption}
    elseif p.protocol=='trojan' then allowed(s,{clients=true,fallbacks=true},'Trojan')
    elseif p.protocol=='shadowsocks' then
        allowed(s,{clients=true,method=true,password=true,network=true,ivCheck=true},'Shadowsocks')
        p.method,p.password,p.udp_network=s.method,s.password,s.network
        if p.method==nil or p.method=='' then p.method=((s.clients or {})[1] or {}).method end
        p.protocol_options={ivCheck=s.ivCheck}
        if #(s.clients or {})==0 and s.password and s.password~='' and (P.methods[s.method] or 0)==0 and #entry.bindings==0 then
            error('单密码 Shadowsocks 来源缺少可关联的客户端流量记录',0)
        end
    end
    local members={}
    for _,c in ipairs(s.clients or {}) do
        assert(c.email and c.email~='' and not members[c.email],'运行客户端邮箱缺失或重复')
        members[c.email]=c
    end
    for _,r in ipairs(entry.bindings) do
        local a=db.users[r.email]
        local client=members[r.email]
        members[r.email]=nil
        local cred=(p.protocol=='vless' or p.protocol=='vmess') and r.uuid or r.password
        local flow=r.flow_override and r.flow_override~='' and r.flow_override or r.flow or ''
        if flow=='xtls-rprx-vision-udp443' then flow='xtls-rprx-vision' end
        if not (transport=='raw' and p.security~='none') then flow='' end
        if client then
            assert((client.level or 0)==0,'客户端使用额外的 Xray 流量等级')
            assert((client.alterId or 0)==0,'VMess 使用非零 alterId')
            assert(not has(client.reverse) and not has(client.testseed),'客户端使用额外的 Xray 选项')
            assert((client.id or client.password)==cred,'运行凭据与数据库不一致')
            if p.protocol=='vless' then assert((client.flow or '')==flow,'运行 Flow 与数据库不一致') end
        end
        if p.enabled and r.enable~=0 and a.enabled and (a.expires==0 or a.expires>os.time())
            and (a.quota==0 or a.imported_up+a.imported_down<a.quota) and live and not client then
            issue(report,'启用的数据库客户端未出现在运行配置中，须确认是否为动态加载')
        end
        if p.enabled and client and (not a.enabled or (a.expires~=0 and a.expires<=os.time())
            or (a.quota>0 and a.imported_up+a.imported_down>=a.quota)) then
            issue(report,'运行客户端状态与数据库停用、到期或配额状态不一致')
        end
        p.clients[#p.clients+1]={id='b3x-'..r.binding_id,account_id=a.id,name=a.name,credential=cred,
            flow=p.protocol=='vless' and flow or nil,enabled=r.enable~=0,
            vmess_security=p.protocol=='vmess' and ((client or {}).security or r.security) or nil,
            ss_method=p.protocol=='shadowsocks' and client and client.method and client.method~=p.method and client.method or nil}
    end
    assert(not next(members),'存在无法从数据库关联的运行客户端')
    return p
end
for _,e in ipairs(db.records) do
    local report='入站 # '..e.id..'（端口 '..tostring(e.port)..'）'
    local live=active[e.tag]
    if live then used[e.tag]=true end
    if not P.names[e.protocol] then
        skipped=skipped+1
        if e.enabled or live then issue(report,'不在四种原生协议范围内')
        else warnings[#warnings+1]=report..'：已停用的其他协议不导入' end
    else
        local should_listen=e.enabled and (e.expires==0 or e.expires>os.time()*1000) and (e.quota==0 or e.up+e.down<e.quota)
        if should_listen~=not not live then issue(report,'启用状态与运行配置不一致') end
        local ok,p=pcall(convert,e,live,report)
        if ok then
            local valid,checked=pcall(validate,{enabled=false,inbounds={p},accounts=db.accounts,groups=db.groups})
            if valid then
                result.inbounds[#result.inbounds+1]=checked.inbounds[1]
                result.enabled=result.enabled or p.enabled
            else ok,p=false,checked end
        end
        if not ok then skipped=skipped+1;issue(report,tostring(p):gsub('^.-:%d+: ','')) end
    end
end
for tag in pairs(active) do if not used[tag] then issue('运行配置','存在数据库中未登记的入站') end end
-- Only exclude rules scoped to management or LanBridge's own transparent listeners.
-- In follow mode, compare the remaining rules with fusion's generated follow suffix.
local function same(a,b)
    if type(a)~=type(b) then return false end
    if type(a)~='table' then return a==b end
    for k,v in pairs(a) do if not same(v,b[k]) then return false end end
    for k in pairs(b) do if a[k]==nil then return false end end
    return true
end
local expected,actual={},{}
if not panel_egress and next(active) then
    if mode=='xray' then
        local base=base_path and U.load(base_path,nil)
        if not base then issue('路由','找不到共享 Xray 模式的透明代理基准配置') end
        local b_route=(base or {}).routing or {}
        local out_tags,group_tags={},{}
        for _,o in ipairs((base or {}).outbounds or {}) do out_tags[o.tag]=true end
        for _,g in ipairs(b_route.balancers or {}) do group_tags[g.tag]=true end
        for _,rule in ipairs(b_route.rules or {}) do
            if not (rule.inboundTag or rule.source or rule.sourceIP or rule.user) then
                local r={}
                for k,v in pairs(rule) do r[k]=v end
                if r.outboundTag=='direct' then r.outboundTag='lb-shared-remote-direct'
                elseif out_tags[r.outboundTag] then r.outboundTag='lb-shared-'..r.outboundTag end
                if group_tags[r.balancerTag] then r.balancerTag='lb-shared-'..r.balancerTag end
                expected[#expected+1]=r
            end
        end
        expected[#expected+1]={type='field',outboundTag='lb-shared-remote-direct'}
    else expected[1]={type='field',outboundTag='lb-shared-mihomo'} end
end
for _,r in ipairs((raw.routing or {}).rules or {}) do
    local tags=type(r.inboundTag)=='table' and r.inboundTag or {}
    local internal,all_remote=#tags>0,#tags>0
    local count,seen=0,{}
    for _,tag in ipairs(tags) do
        if tag~=api and not tag:match('^lb%-shared%-') then internal=false end
        if not active[tag] or seen[tag] then all_remote=false end
        seen[tag]=true
    end
    if not internal and next(active) then
        for _ in pairs(active) do count=count+1 end
        local copy={}
        for k,v in pairs(r) do if k~='inboundTag' then copy[k]=v end end
        if not all_remote or #tags~=count then copy.inboundTag=r.inboundTag or false end
        actual[#actual+1]=copy
    end
end
if not same(expected,actual) then
    issue('路由','存在无法证明等效的远程出站规则；须先核对面板模板和岚桥分流规则')
end
if result.enabled and panel_egress then
    local out=(raw.outbounds or {})[1] or {}
    local socket=(out.streamSettings or {}).sockopt or {}
    if out.protocol~='freedom' or has(out.proxySettings) or has(out.settings) or out.sendThrough and out.sendThrough~=''
        or (socket.domainStrategy or 'AsIs')~=(fusion.remote_ipv4==false and 'AsIs' or 'UseIPv4') then
        issue('路由','面板默认出站与原生直连不完全相同')
    end
end
if db.has_legacy_subscriptions then warnings[#warnings+1]='旧 3x-ui 订阅地址不会迁移；切换前需安排更换订阅地址。' end
local valid,checked=pcall(validate,result)
if valid then result=checked else issue('原生配置',tostring(checked):gsub('^.-:%d+: ','')) end
return {settings=result,issues=issues,warnings=warnings,skipped=skipped,ready=valid and #issues==0,
    mode=mode,source='fusion-3x-ui'}
