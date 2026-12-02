local root = ...
local U = dofile(root..'/scripts/libs/webops-util.lua')
local M = {}
M.names={vless='VLESS',vmess='VMess',trojan='Trojan',shadowsocks='Shadowsocks'}
M.methods={['2022-blake3-aes-128-gcm']=16,['2022-blake3-aes-256-gcm']=32,
    ['aes-128-gcm']=0,['aes-256-gcm']=0,['chacha20-poly1305']=0,['xchacha20-poly1305']=0}
M.transports={raw='rawSettings',ws='wsSettings',grpc='grpcSettings',xhttp='xhttpSettings',
    httpupgrade='httpupgradeSettings',kcp='kcpSettings'}
local security={none=true,tls=true,reality=true}

local function text(v,max,label,optional)
    if optional and (v==nil or v=='') then return '' end
    assert(type(v)=='string' and #v>0 and #v<=max and not v:find('%c'),label..'无效')
    return v
end

local function b64(v,bytes,label)
    assert(type(v)=='string' and #v==4*math.ceil(bytes/3) and
        v:match('^[A-Za-z0-9+/]+==?$'),label..'无效')
    local ok,decoded=pcall(require('nixio').bin.b64decode,v)
    assert(ok and type(decoded)=='string' and #decoded==bytes,label..'长度无效')
    return v
end

local function options(v,label,keyset)
    if v==nil then return {} end
    assert(type(v)=='table' and #U.j.encode(v)<=24576,label..'的 JSON 无效或过大')
    for k in pairs(v) do assert(type(k)=='string' and (not keyset or keyset[k]),label..'包含不支持的字段') end
    return v
end

function M.profile(raw,p)
    local protocol=p.protocol
    assert(M.names[protocol],'不支持此入站协议；仅支持 VMess、Trojan、Shadowsocks 和 VLESS')
    p.transport=raw.transport or 'raw'
    if p.transport=='tcp' then p.transport='raw' end
    assert(M.transports[p.transport],'Xray 入站传输方式无效')
    p.security=raw.security or (protocol=='vless' and 'reality' or 'none')
    assert(security[p.security],'入站安全类型无效')
    assert(protocol~='trojan' or p.security~='none','Trojan 需要 TLS / Reality')
    p.transport_options=options(raw.transport_options,'传输参数')
    if p.security=='tls' then
        p.security_options=options(raw.security_options,'TLS 参数',{alpn=true,minVersion=true,maxVersion=true,
            cipherSuites=true,rejectUnknownSni=true,disableSystemRoot=true,enableSessionResumption=true,allowInsecure=true,verifyPeerCertInNames=true})
        p.certificate_options=options(raw.certificate_options,'证书参数',{ocspStapling=true,oneTimeLoading=true,usage=true,buildChain=true})
    elseif p.security=='reality' then
        p.security_options=options(raw.security_options,'Reality 参数',{show=true,xver=true,minClientVer=true,maxClientVer=true,
            maxTimeDiff=true,mldsa65Seed=true,limitFallbackUpload=true,limitFallbackDownload=true})
    end
    if protocol=='vmess' then p.protocol_options=options(raw.protocol_options,'VMess 参数',{disableInsecureEncryption=true}) end
    if protocol=='vless' then
        p.protocol_options=options(raw.protocol_options,'VLESS 参数',{testseed=true})
        local seed=p.protocol_options.testseed
        if seed~=nil then
            assert(type(seed)=='table' and #seed==4,'VLESS testseed 参数无效')
            for k,v in pairs(seed) do
                assert(type(k)=='number' and k%1==0 and k>=1 and k<=4 and type(v)=='number'
                    and v%1==0 and v>=0 and v<=4294967295,'VLESS testseed 参数无效')
            end
        end
    end
    if protocol=='shadowsocks' then
        p.protocol_options=options(raw.protocol_options,'Shadowsocks 参数',{ivCheck=true})
        assert(p.protocol_options.ivCheck==nil or type(p.protocol_options.ivCheck)=='boolean','Shadowsocks ivCheck 参数无效')
    end
    if raw.share_options then
        p.share_options={}
        for k,v in pairs(options(raw.share_options,'分享参数',{fingerprint=true,spiderX=true,serverName=true})) do
            if v~='' then p.share_options[k]=text(v,500,'分享参数') end
        end
    end
    local listen=text(raw.listen,80,'监听地址',true)
    if listen~='' then
        assert(U.ip(listen) and not listen:find('/',1,true), '监听地址必须为单个 IPv4 / IPv6')
        assert(p.scope=='wan','指定监听地址时请选择自定义监听')
        p.listen=listen
    end
    local sniff=raw.sniffing
    if sniff~=nil then
        assert(type(sniff)=='table','嗅探配置无效')
        local allowed={http=true,tls=true,quic=true,fakedns=true}
        local a={}
        for _,s in ipairs(type(sniff.destOverride)=='table' and sniff.destOverride or {}) do
            assert(allowed[s],'嗅探协议无效');a[#a+1]=s
        end
        p.sniffing={enabled=sniff.enabled==true,routeOnly=sniff.routeOnly==true,destOverride=a,
            metadataOnly=sniff.metadataOnly==true}
        if sniff.domainsExcluded~=nil then
            assert(type(sniff.domainsExcluded)=='table' and #sniff.domainsExcluded<=256,'嗅探排除域名无效')
            p.sniffing.domainsExcluded={}
            for _,domain in ipairs(sniff.domainsExcluded) do
                p.sniffing.domainsExcluded[#p.sniffing.domainsExcluded+1]=text(domain,253,'嗅探排除域名')
            end
        end
    end
    if p.security=='tls' then
        p.certificate=text(raw.certificate,500,'TLS 证书路径')
        p.certificate_key=text(raw.certificate_key,500,'TLS 私钥路径')
        assert(p.certificate:sub(1,1)=='/' and p.certificate_key:sub(1,1)=='/','TLS 证书和私钥需使用路由器绝对路径')
        p.tls_server_name=text(raw.tls_server_name,253,'分享 SNI',true)
    end
    if protocol=='shadowsocks' then
        p.method=raw.method
        local size=assert(M.methods[p.method],'请选择 Shadowsocks 加密方式')
        p.udp_network=raw.udp_network or 'tcp,udp'
        assert(p.udp_network=='tcp' or p.udp_network=='udp' or p.udp_network=='tcp,udp','请选择 TCP、UDP 或 TCP+UDP')
        if size>0 then p.password=b64(raw.password,size,'Shadowsocks 2022 服务端密钥') end
    end
end

function M.client(raw,c,p,uuid)
    if p.protocol=='vless' or p.protocol=='vmess' then
        c.credential=uuid(raw.credential)
        if p.protocol=='vmess' and raw.vmess_security and raw.vmess_security~='' then
            assert(({auto=true,none=true,zero=true,['aes-128-gcm']=true,['chacha20-poly1305']=true})[raw.vmess_security], 'VMess 客户端加密方式无效')
            c.vmess_security=raw.vmess_security
        end
        if p.protocol=='vless' then
            c.flow=raw.flow or ''
            assert(c.flow=='' or c.flow=='xtls-rprx-vision','VLESS Flow 无效')
            assert(c.flow=='' or (p.transport=='raw' and p.security~='none'),'XTLS Vision 需要 TCP 及 TLS / Reality')
        end
    elseif p.protocol=='shadowsocks' and M.methods[p.method]>0 then
        c.credential=b64(raw.credential,M.methods[p.method],'Shadowsocks 2022 用户密钥')
        assert(c.credential~=p.password,'服务端密钥和客户端密钥需不同')
    else
        c.credential=text(raw.credential,300,'客户端密码')
    end
    if p.protocol=='shadowsocks' and raw.ss_method and raw.ss_method~='' then
        assert(M.methods[p.method]==0,'Shadowsocks 2022 客户端必须使用入站加密方式')
        assert(M.methods[raw.ss_method]==0,'Shadowsocks 客户端须选择有效的 AEAD 加密方式')
        c.ss_method=raw.ss_method
    end
    return c.credential
end

function M.inbound(p,clients,tag,listen,email)
    local protocol=p.protocol
    local settings={clients={}}
    local stream={network=p.transport,security=p.security}
    local entry={tag=tag,port=p.port,listen=listen,protocol=protocol,settings=settings,streamSettings=stream}
    if next(p.transport_options) then stream[M.transports[p.transport]]=p.transport_options end
    local function copy(a,b)
        for k,v in pairs(b or {}) do a[k]=v end
        return a
    end
    if p.security=='tls' then
        local cert=copy({certificateFile=p.certificate,keyFile=p.certificate_key},p.certificate_options)
        stream.tlsSettings=copy({certificates={cert}},p.security_options)
    elseif p.security=='reality' then
        stream.realitySettings=copy({target=p.target,serverNames=p.server_names,shortIds=p.short_ids,privateKey=p.private_key},p.security_options)
    end
    if protocol=='vless' then settings.decryption='none' end
    copy(settings,p.protocol_options)
    if protocol=='shadowsocks' then settings.method,settings.password,settings.network=p.method,p.password,p.udp_network end
    for _,c in ipairs(clients) do
        local u={email=email(c.account_id,c.id),level=0}
        if protocol=='vless' or protocol=='vmess' then u.id,u.flow=c.credential,c.flow
        else u.password=c.credential end
        if protocol=='shadowsocks' and M.methods[p.method]==0 then u.method=c.ss_method or p.method end
        settings.clients[#settings.clients+1]=u
    end
    if p.sniffing and p.sniffing.enabled then
        entry.sniffing={enabled=true,routeOnly=p.sniffing.routeOnly,metadataOnly=p.sniffing.metadataOnly}
        if p.sniffing.domainsExcluded and #p.sniffing.domainsExcluded>0 then entry.sniffing.domainsExcluded=p.sniffing.domainsExcluded end
        if #p.sniffing.destOverride>0 then entry.sniffing.destOverride=p.sniffing.destOverride end
    end
    return entry
end

return M
