-- Normalized comparison and credential-free summary. The proof stays in a private temp directory.
local canonical=...
local M={}
local function same(a,b) return canonical(a)==canonical(b) end
local function index(records)
    local out={}
    for _,v in ipairs(records) do out[v.id]=v end
    return out
end
local function endpoint(p)
    local addr=p.scope=='lan' and 'LAN IPv4' or p.listen or '0.0.0.0'
    return (addr:find(':',1,true) and '['..addr..']' or addr)..':'..p.port
end
local function groups(old,new,kind,changes)
    local before,after=index(old),index(new)
    local function add(a,b)
        local fields={}
        if a and b then
            if a.name~=b.name then fields[#fields+1]='名称' end
            if a.note~=b.note then fields[#fields+1]='备注' end
            if a.host~=b.host then fields[#fields+1]='分享地址' end
            if a.token~=b.token then fields[#fields+1]='订阅凭据' end
            if a.enabled~=b.enabled then fields[#fields+1]='启用状态' end
            if a.expires~=b.expires then fields[#fields+1]='到期时间' end
            if a.quota~=b.quota then fields[#fields+1]='流量配额' end
            if not same(a.groups,b.groups) then fields[#fields+1]='所属分组' end
            if a.imported_up~=b.imported_up or a.imported_down~=b.imported_down then fields[#fields+1]='历史流量' end
            if #fields==0 then fields[1]='其他设置' end
        end
        changes[#changes+1]={kind=kind,name=(b or a).name,op=not a and 'add' or not b and 'remove' or 'edit',fields=fields}
    end
    for _,a in ipairs(old) do local b=after[a.id];if not same(a,b) then add(a,b) end end
    for _,b in ipairs(new) do if not before[b.id] then add(nil,b) end end
end
function M.plan(old,new,old_in,old_routes,new_in,new_routes,live,context)
    local changed=not same(old,new)
    local diff={}
    if old.enabled~=new.enabled then diff[#diff+1]={kind='global',op=new.enabled and 'enable' or 'disable',name='远程接入总开关'} end
    local before,after=index(old.inbounds),index(new.inbounds)
    local wan=false
    local function inbound(a,b)
        local fields={}
        if a and b then
            if a.name~=b.name then fields[#fields+1]='备注' end
            if a.enabled~=b.enabled then fields[#fields+1]='启用状态' end
            if endpoint(a)~=endpoint(b) then fields[#fields+1]=endpoint(a)..' → '..endpoint(b) end
            if a.protocol~=b.protocol then fields[#fields+1]=a.protocol..' → '..b.protocol end
            if not same(a.clients,b.clients) then fields[#fields+1]='客户端绑定或凭据' end
            if a.quota~=b.quota or a.expires~=b.expires then fields[#fields+1]='配额或到期限制' end
            if a.outbound~=b.outbound or a.node_id~=b.node_id or a.ipv4~=b.ipv4 then fields[#fields+1]='出站策略' end
            if a.exclude_from_sub~=b.exclude_from_sub then fields[#fields+1]='订阅可见性' end
            local ignored={id=true,name=true,enabled=true,scope=true,listen=true,port=true,protocol=true,clients=true,quota=true,expires=true,outbound=true,node_id=true,ipv4=true,exclude_from_sub=true}
            for k in pairs(a) do if not ignored[k] and not same(a[k],b[k]) then fields[#fields+1]='协议、安全或其他设置';break end end
            if fields[#fields]~='协议、安全或其他设置' then
                for k in pairs(b) do if not ignored[k] and a[k]==nil then fields[#fields+1]='协议、安全或其他设置';break end end
            end
        else fields[1]=endpoint(a or b) end
        if new.enabled and b and b.enabled and b.scope=='wan' and (not old.enabled or not a or not a.enabled or a.scope~=b.scope or endpoint(a)~=endpoint(b)) then wan=true end
        diff[#diff+1]={kind='inbound',name=(b or a).name,op=not a and 'add' or not b and 'remove' or 'edit',fields=fields}
    end
    for _,a in ipairs(old.inbounds) do local b=after[a.id];if not same(a,b) then inbound(a,b) end end
    for _,b in ipairs(new.inbounds) do
        if not before[b.id] then inbound(nil,b) end
        if new.enabled and not old.enabled and b.enabled and b.scope=='wan' then wan=true end
    end
    groups(old.accounts,new.accounts,'account',diff)
    groups(old.groups,new.groups,'group',diff)
    if changed and #diff==0 then diff[1]={kind='global',name='记录顺序或其他设置',op='edit'} end
    local runtime_changed=not same(old_in,new_in) or not same(old_routes,new_routes) or (live~=nil and not same(live,new_in))
    local impact='none'
    if changed then
        if context=='stopped' then impact='deferred'
        elseif runtime_changed then
            if context=='xray' then impact='shared_restart'
            elseif context=='mihomo-running' then impact='remote_restart'
            elseif #new_in>0 then impact='remote_start' end
        end
    end
    local plan={changed=changed,impact=impact,changes=diff,wan=wan,remote_before=live and #live or #old_in,remote_after=#new_in}
    return plan,canonical({old=old,new=new,new_in=new_in,new_routes=new_routes,live=live,context=context,plan=plan})
end
return M
