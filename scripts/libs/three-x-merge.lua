-- Compose the upstream panel's generated config before its normal hot-diff and
-- process lifecycle. The input is trusted configuration from the two admins.
local root,manifest_path=arg[1],arg[2]
local U=dofile(root..'/scripts/libs/webops-util.lua')
local json=U.j
local mode=U.load(manifest_path,nil)
assert(type(mode)=='table' and (mode.engine=='xray' or mode.engine=='mihomo'),'岚桥融合模式无效')
local panel=json.decode(io.read('*a'))
assert(type(panel)=='table','3x-ui Xray 配置无效')
local mark=tonumber(mode.out_mark) or 536870912
local namespace='lb-shared-'
local function private_tag(tag)
    assert(type(tag)=='string' and tag~='','合并配置中的标签不能为空')
    return namespace..tag
end
local function append(target, source)
    for _,v in ipairs(source or {}) do target[#target+1]=v end
end
local function copy_rule(rule)
    local result={}
    for key,value in pairs(rule) do result[key]=value end
    return result
end
local function contains(values,value)
    for _,v in ipairs(values or {}) do if v==value then return true end end
    return false
end
local function ensure_socket(out)
    out.streamSettings=out.streamSettings or {}
    out.streamSettings.sockopt=out.streamSettings.sockopt or {}
    return out.streamSettings.sockopt
end
local function field(tag,out)
    return {type='field',inboundTag=tag,outboundTag=out}
end

panel.inbounds=panel.inbounds or {}
panel.outbounds=panel.outbounds or {}
panel.routing=panel.routing or {}
local original_rules=panel.routing.rules or {}
local result_rules={}
local remote_tags, used_inbound, used_outbound={},{},{}
local api_tag=(panel.api or {}).tag
assert(type(api_tag)=='string' and api_tag~='','3x-ui 管理 API 配置无效')
assert(#panel.outbounds>0,'3x-ui 至少需要一个出站')
for _,i in ipairs(panel.inbounds) do
    assert(type(i.tag)=='string' and not used_inbound[i.tag],'3x-ui 入站标签重复或无效')
    assert(i.tag:sub(1,#namespace)~=namespace,'3x-ui 标签占用了岚桥保留前缀')
    assert(i.protocol~='tun','岚桥融合模式使用 Redir / TProxy 接管透明流量，不能启用 3x-ui TUN')
    used_inbound[i.tag]=true
    if i.tag~=api_tag then remote_tags[#remote_tags+1]=i.tag end
end
for _,o in ipairs(panel.outbounds) do
    if o.tag then
        assert(not used_outbound[o.tag] and o.tag:sub(1,#namespace)~=namespace,'3x-ui 出站标签重复或占用保留前缀')
        used_outbound[o.tag]=true
    end
    if o.protocol~='blackhole' and o.protocol~='dns' then
        local socket=ensure_socket(o)
        socket.mark=mark
        if o.protocol=='freedom' and mode.remote_ipv4==true
            and not socket.domainStrategy and not (o.settings or {}).domainStrategy then
            socket.domainStrategy='UseIPv4'
        end
    end
end

if mode.engine=='xray' then
    local base=U.load(assert(mode.base,'缺少岚桥透明代理配置路径'),nil)
    assert(type(base)=='table' and type(base.inbounds)=='table' and #base.inbounds>0,'岚桥透明代理配置尚未生成')
    local base_in,base_out,base_group={},{},{}
    local lan_tags={}
    for _,i in ipairs(base.inbounds) do
        base_in[i.tag]=true
        if i.tag~=(base.api or {}).tag then
            i.tag=private_tag(i.tag)
            lan_tags[#lan_tags+1]=i.tag
            panel.inbounds[#panel.inbounds+1]=i
        end
    end
    for _,o in ipairs(base.outbounds or {}) do base_out[o.tag]=true end
    for _,o in ipairs(base.outbounds or {}) do
        o.tag=private_tag(o.tag)
        local socket=((o.streamSettings or {}).sockopt or {})
        if base_out[socket.dialerProxy] then socket.dialerProxy=private_tag(socket.dialerProxy) end
        local proxy=o.proxySettings
        if proxy and base_out[proxy.tag] then proxy.tag=private_tag(proxy.tag) end
        panel.outbounds[#panel.outbounds+1]=o
    end
    local b_router=base.routing or {}
    if b_router.domainStrategy then panel.routing.domainStrategy=b_router.domainStrategy end
    panel.routing.balancers=panel.routing.balancers or {}
    for _,b in ipairs(b_router.balancers or {}) do
        base_group[b.tag]=true
        b.tag=private_tag(b.tag)
        for n,v in ipairs(b.selector or {}) do b.selector[n]=private_tag(v) end
        if base_out[b.fallbackTag] then b.fallbackTag=private_tag(b.fallbackTag) end
        panel.routing.balancers[#panel.routing.balancers+1]=b
    end
    if #panel.routing.balancers==0 then panel.routing.balancers=nil end
    local lan_fallback=assert((base.outbounds or {})[1],'缺少岚桥出站').tag
    local function remap(rule)
        if base_out[rule.outboundTag] then rule.outboundTag=private_tag(rule.outboundTag) end
        if base_group[rule.balancerTag] then rule.balancerTag=private_tag(rule.balancerTag) end
        return rule
    end
    for _,rule in ipairs(b_router.rules or {}) do
        local r=remap(copy_rule(rule))
        if r.inboundTag then
            local tags={}
            for _,tag in ipairs(r.inboundTag) do
                if base_in[tag] and tag~=(base.api or {}).tag then tags[#tags+1]=private_tag(tag) end
            end
            if #tags>0 then r.inboundTag=tags;result_rules[#result_rules+1]=r end
        else
            r.inboundTag=lan_tags
            result_rules[#result_rules+1]=r
        end
    end
    result_rules[#result_rules+1]=field(lan_tags,lan_fallback)
    -- The upstream rules remain in native order for traffic received by its listeners.
    append(result_rules,original_rules)
    if mode.egress=='follow' and #remote_tags>0 then
        local direct=private_tag('remote-direct')
        panel.outbounds[#panel.outbounds+1]={tag=direct,protocol='freedom',
            streamSettings={sockopt={mark=mark,domainStrategy=mode.remote_ipv4==false and 'AsIs' or 'UseIPv4'}}}
        for _,rule in ipairs(b_router.rules or {}) do
            if not(rule.inboundTag or rule.source or rule.sourceIP or rule.user) then
                local r=remap(copy_rule(rule))
                r.inboundTag=remote_tags
                if r.outboundTag==private_tag('direct') then r.outboundTag=direct end
                result_rules[#result_rules+1]=r
            end
        end
        result_rules[#result_rules+1]=field(remote_tags,direct)
    end
    if base.dns then panel.dns=base.dns end
    if base.observatory then
        for n,v in ipairs(base.observatory.subjectSelector or {}) do
            base.observatory.subjectSelector[n]=private_tag(v)
        end
        if panel.observatory then
            local targets=panel.observatory.subjectSelector or {}
            append(targets,base.observatory.subjectSelector)
            panel.observatory.subjectSelector=targets
        else panel.observatory=base.observatory end
    end
    panel.policy=panel.policy or {}
    panel.policy.system=panel.policy.system or {}
    for k,v in pairs((base.policy or {}).system or {}) do
        if panel.policy.system[k]==nil then panel.policy.system[k]=v end
    end
    local api_port=tonumber(mode.lan_api_port)
    if api_port then
        local original=tonumber(((panel.api or {}).listen or ''):match(':(%d+)$'))
        local used=false
        for _,i in ipairs(panel.inbounds) do
            if tonumber(i.port)==api_port then
                assert(i.tag==api_tag and i.listen=='127.0.0.1','岚桥管理端口被 3x-ui 入站占用')
                used=true
            end
        end
        if not used and original~=api_port then
            local api_in=private_tag('api')
            panel.inbounds[#panel.inbounds+1]={tag=api_in,listen='127.0.0.1',port=api_port,protocol='dokodemo-door',
                settings={address='127.0.0.1',network='tcp'}}
            table.insert(result_rules,1,field({api_in},api_tag))
        end
    end
else
    append(result_rules,original_rules)
    if mode.egress=='follow' and #remote_tags>0 then
        local relay=private_tag('mihomo')
        local listen=tonumber(mode.mihomo_socks_port)
        assert(listen and listen>=1 and listen<=65535 and listen%1==0,'Mihomo SOCKS 端口无效')
        panel.outbounds[#panel.outbounds+1]={tag=relay,protocol='socks',
            settings={servers={{address='127.0.0.1',port=listen}}},
            streamSettings={sockopt={mark=mark}}}
        result_rules[#result_rules+1]=field(remote_tags,relay)
    end
end

panel.routing.rules=#result_rules>0 and result_rules or nil
io.write(json.encode(panel))
