local root=...
local J=dofile(root..'/scripts/libs/webops-util.lua').j
local bin=require('nixio').bin
local function encode(s)
    return (tostring(s):gsub('[^A-Za-z0-9%-%._~]',function(c) return string.format('%%%02X',c:byte()) end))
end
local function url_b64(s)
    return (bin.b64encode(s):gsub('%+','-'):gsub('/','_'):gsub('=+$',''))
end
return function(p,c,host)
    host=host:gsub('^%[',''):gsub('%]$','')
    local address=(host:find(':',1,true) and '['..host..']' or host)..':'..p.port
    local name=p.name..' · '..c.name
    local label='#'..encode(name)
    local network=p.transport=='raw' and 'tcp' or p.transport
    local security=p.security
    if p.protocol=='shadowsocks' then
        if network~='tcp' or security~='none' then return end
        local auth=p.method:sub(1,5)=='2022-' and p.method..':'..encode(p.password..':'..c.credential)
            or url_b64((c.ss_method or p.method)..':'..c.credential)
        return 'ss://'..auth..'@'..address..label
    end
    local o=p.transport_options
    local fields={type=network,security=security}
    local header=type(o.header)=='table' and o.header.type or nil
    if network=='ws' or network=='httpupgrade' or network=='xhttp' then
        fields.path=o.path
        fields.host=o.host or (type(o.headers)=='table' and o.headers.Host or nil)
        if network=='xhttp' then fields.mode=o.mode;fields.extra=o.extra and J.encode(o.extra) end
    elseif network=='grpc' then
        fields.serviceName,fields.authority=o.serviceName,o.authority
        if o.multiMode then fields.mode='multi' end
    elseif network=='tcp' and header and header~='none' then return
    elseif network=='kcp' then fields.headerType,fields.seed=header,o.seed end
    local share=p.share_options or {}
    if security=='reality' then
        if not p.public_key or p.protocol=='vmess' then return end
        fields.pbk,fields.sid,fields.sni,fields.fp,fields.spx=p.public_key,p.short_ids[1],share.serverName or p.server_names[1],share.fingerprint or 'chrome',share.spiderX
    elseif security=='tls' then fields.sni,fields.fp=share.serverName or p.tls_server_name,share.fingerprint end
    if p.protocol=='vmess' then
        if not ({tcp=true,ws=true,grpc=true,kcp=true})[network] then return end
        return 'vmess://'..bin.b64encode(J.encode({v='2',ps=name,add=host,port=tostring(p.port),id=c.credential,
            aid='0',scy=c.vmess_security or 'auto',net=network,type=fields.headerType or fields.mode or 'none',host=fields.host or fields.authority or '',
            path=fields.path or fields.serviceName or fields.seed or '',tls=security=='tls' and 'tls' or '',sni=fields.sni or ''}))
    end
    if p.protocol=='vless' then fields.encryption='none';fields.flow=c.flow end
    local query={}
    for k,v in pairs(fields) do
        if type(v)=='string' and (v~='' or k=='sid') then query[#query+1]=k..'='..encode(v) end
    end
    table.sort(query)
    return p.protocol..'://'..encode(c.credential)..'@'..address..'?'..table.concat(query,'&')..label
end
