-- Read-only observations, never an Internet reachability or authentication test.
local U=...
local M={}
local function classify(ip,family)
    local function innet(net) return U.cidr(ip,net) end
    if family==4 then
        if innet('100.64.0.0/10') then return 'cgnat' end
        if innet('10.0.0.0/8') or innet('172.16.0.0/12') or innet('192.168.0.0/16') then return 'private' end
        for _,net in ipairs({'0.0.0.0/8','127.0.0.0/8','169.254.0.0/16','192.0.0.0/24','192.0.2.0/24','198.18.0.0/15','198.51.100.0/24','203.0.113.0/24','224.0.0.0/3'}) do
            if innet(net) then return 'special' end
        end
        return 'public'
    end
    if innet('fc00::/7') then return 'ula' end
    if innet('fe80::/10') then return 'link_local' end
    if innet('2000::/3') and not innet('2001:db8::/32') and not innet('3fff::/20') then return 'global' end
    return 'special'
end
local function key(ip)
    local a,_,f=U.ip(ip)
    return a and f..':'..table.concat(a,':') or ip
end
function M.addresses(data)
    local out,seen={},{}
    local function add(item,family,name,source,deprecated)
        if type(item)~='table' or item.valid==0 then return end
        local ip=item.address
        local parts,_,f=U.ip(ip)
        if not parts or f~=family or ip:find('/',1,true) then return end
        if family==4 then ip=table.concat(parts,'.') else ip=ip:lower() end
        local id=key(ip)
        local kind=classify(ip,family)
        if source=='lan_delegated' and kind~='global' then return end
        local preferred=item.preferred~=0 and not deprecated
        local entry={address=ip,family=family,interface=name,source=source,kind=kind,preferred=preferred,
            share=(kind=='public' or kind=='global') and preferred}
        if seen[id] then
            if preferred and not out[seen[id]].preferred then out[seen[id]]=entry end
        else
            out[#out+1]=entry
            seen[id]=#out
        end
    end
    local interfaces=data.interface or {}
    for _,ifc in ipairs(interfaces) do
        local name=ifc.interface
        if ifc.up==true and type(name)=='string' and (name=='wan' or name=='wan6' or name:match('^wan_6')) then
            for _,a in ipairs(ifc['ipv4-address'] or {}) do add(a,4,name,'wan') end
            for _,a in ipairs(ifc['ipv6-address'] or {}) do add(a,6,name,'wan') end
        end
    end
    for _,a in ipairs(out) do if a.family==6 and a.share then return out end end
    for _,ifc in ipairs(interfaces) do
        if ifc.up==true and ifc.interface=='lan' then
            for _,p in ipairs(ifc['ipv6-prefix-assignment'] or {}) do
                -- The prefix itself is not a host address.
                if p.valid~=0 then add(p['local-address'],6,'lan','lan_delegated',p.preferred==0) end
            end
        end
    end
    return out
end
function M.sockets(text)
    local out={}
    for line in text:gmatch('[^\r\n]+') do
        local proto,localaddr,rest=line:match('^%s*(%a+%d*)%s+%d+%s+%d+%s+(%S+)%s+(.+)$')
        if proto and (proto:match('^tcp') or proto:match('^udp')) and (not proto:match('^tcp') or rest:find('LISTEN',1,true)) then
            local addr,port=localaddr:match('^(.*):(%d+)$')
            local pid=rest:match('%s(%d+)/%S+%s*$')
            if addr and port then
                addr=addr:gsub('^%[(.*)%]$','%1')
                out[#out+1]={address=addr,port=tonumber(port),protocol=proto:sub(1,3),pid=pid}
            end
        end
    end
    return out
end
function M.inspect(settings,desired,config,pid,lan)
    local raw=U.exec('ubus -S call network.interface dump 2>/dev/null')
    local ok,data=pcall(U.j.decode,raw)
    local available=ok and type(data)=='table' and type(data.interface)=='table'
    local text=U.exec('LC_ALL=C netstat -lntup 2>/dev/null && printf "\\nLB_NETSTAT_OK\\n"')
    local socket_ok=text:find('LB_NETSTAT_OK',1,true)~=nil
    local sockets,live,expected=M.sockets(text),{},{}
    for _,i in ipairs(config and config.inbounds or {}) do live[i.tag]=i end
    for _,i in ipairs(desired) do expected[i.tag]=i end
    local entries={}
    for _,p in ipairs(settings.inbounds) do
        local tag='lb-remote-in-'..p.id
        local runtime=live[tag]
        local want=expected[tag]
        local saved_addr=want and want.listen
        if not saved_addr then
            if p.scope=='lan' then saved_addr=lan else saved_addr=p.listen or '0.0.0.0' end
        end
        local addr=runtime and runtime.listen or saved_addr
        local port=runtime and runtime.port or p.port
        local _,_,family=U.ip(addr)
        local wildcard=addr=='0.0.0.0' or key(addr)==key('::')
        local matching,occupied,ambiguous={},{},false
        for _,s in ipairs(sockets) do
            if s.port==port then
                -- Xray/Go can expose a wildcard configured as 0.0.0.0 as :::port.
                -- The PID and port still have to match; this doesn't prove IPv4/IPv6 reachability.
                local match=addr and (key(s.address)==key(addr) or
                    (wildcard and (s.address=='0.0.0.0' or key(s.address)==key('::') or s.address=='*')))
                if match and pid and s.pid==pid and runtime then matching[#matching+1]=s.protocol
                elseif match and not s.pid then ambiguous=true
                elseif s.pid~=pid or not runtime then occupied[#occupied+1]=s.protocol..' '..s.address end
            end
        end
        local state
        if not socket_ok then state='unknown'
        elseif #matching>0 then state='listening'
        elseif ambiguous then state='owner_unknown'
        elseif runtime then state='not_observed'
        elseif not want then state='not_expected'
        else state='not_loaded' end
        local transport=runtime and runtime.streamSettings and runtime.streamSettings.network
        local protocols={}
        for _,v in ipairs(matching) do protocols[v]=true end
        local network=runtime and runtime.settings and runtime.settings.network
        if state=='listening' then
            if runtime.protocol=='shadowsocks' and (not transport or transport=='tcp' or transport=='raw') then
                network=network or 'tcp'
            else network=(transport=='kcp' or transport=='quic') and 'udp' or 'tcp' end
            if (network:find('tcp',1,true) and not protocols.tcp) or (network:find('udp',1,true) and not protocols.udp) then state='partial' end
        end
        local drift=runtime and (not want or runtime.protocol~=want.protocol or port~=p.port or key(addr)~=key(saved_addr)) or false
        entries[#entries+1]={id=p.id,name=p.name,address=addr,port=port,family=family,wildcard=wildcard,configured=p.enabled and settings.enabled,
            desired=want~=nil,loaded=runtime~=nil,state=state,protocols=matching,other_sockets=occupied,
            endpoint_drift=drift,saved_address=saved_addr,saved_port=p.port}
    end
    return {addresses=available and M.addresses(data) or {},address_available=available,socket_available=socket_ok,inbounds=entries}
end
return M
