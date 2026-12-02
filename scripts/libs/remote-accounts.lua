local M = {}

local function text(v, limit, label, optional)
    if optional and (v == nil or v == '') then return '' end
    assert(type(v) == 'string' and #v > 0 and #v <= limit and not v:find('%c'), label..'无效')
    return v
end

local function number(v, max, label)
    local n = tonumber(v or 0)
    assert(n and n >= 0 and n <= max and n % 1 == 0, label..'无效')
    return n
end

function M.id(v)
    assert(type(v) == 'string' and #v <= 48 and v:match('^[A-Za-z][A-Za-z0-9_-]+$'), '远程接入记录编号无效')
    return v
end

local function array(v, limit)
    if v == nil then return {} end
    assert(type(v) == 'table' and #v <= limit, '远程接入记录数量或格式无效')
    for k in pairs(v) do
        assert(type(k) == 'number' and k >= 1 and k <= #v and k % 1 == 0, '远程接入列表格式无效')
    end
    return v
end

local function subscription(raw, current, tokens, parse_ip)
    local host=text(raw.host,253,'分享地址',true)
    local ipv6=host:match('^%[([^%]]+)%]$') or host
    local is_ipv6=false
    if parse_ip and ipv6:find(':',1,true) and not ipv6:find('/',1,true) then
        local address,_,family=parse_ip(ipv6)
        is_ipv6=address and family==6
    end
    assert(is_ipv6 or host=='' or host:match('^[A-Za-z0-9][A-Za-z0-9.-]*$'), '分享地址请填写域名、IPv4 或 IPv6')
    current.host=is_ipv6 and ipv6 or host
    if raw.token and raw.token~='' then
        assert(type(raw.token)=='string' and #raw.token==48 and raw.token:match('^[a-f0-9]+$')
            and not tokens[raw.token], '订阅令牌无效或重复')
        current.token=raw.token
        tokens[current.token]=true
    end
end

function M.prepare(input, result, parse_ip)
    local groups, accounts, names, tokens = {}, {}, {}, {}
    result.groups, result.accounts = {}, {}
    for _,raw in ipairs(array(input.groups,128)) do
        assert(type(raw) == 'table','分组格式无效')
        local g = {id=M.id(raw.id),name=text(raw.name,100,'分组名称'),note=text(raw.note,300,'分组备注',true)}
        subscription(raw,g,tokens,parse_ip)
        assert(not groups[g.id] and not names[g.name], '分组名称或编号重复')
        groups[g.id], names[g.name] = g,true
        result.groups[#result.groups+1] = g
    end
    for _,raw in ipairs(array(input.accounts,3072)) do
        assert(type(raw) == 'table','客户端格式无效')
        local a = {id=M.id(raw.id),name=text(raw.name,120,'客户端名称'),enabled=raw.enabled ~= false,
            note=text(raw.note,300,'客户端备注',true),
            expires=number(raw.expires,253402300799,'到期时间'),
            quota=number(raw.quota,9007199254740991,'流量配额'),
            imported_up=number(raw.imported_up,9007199254740991,'迁移上传流量'),
            imported_down=number(raw.imported_down,9007199254740991,'迁移下载流量'),
            groups={}}
        subscription(raw,a,tokens,parse_ip)
        assert(not accounts[a.id], '客户端编号重复')
        local seen={}
        for _,id in ipairs(array(raw.groups,128)) do
            assert(groups[id] and not seen[id], '客户端引用了无效或重复的分组')
            seen[id]=true
            a.groups[#a.groups+1]=id
        end
        accounts[a.id]=a
        result.accounts[#result.accounts+1]=a
    end
    return accounts
end

function M.bind(raw, client, inbound, n, result, accounts)
    local legacy_id='c'..inbound.port..'-'..n
    client.id=M.id(raw.id or legacy_id)
    client.account_id=M.id(raw.account_id or client.id)
    if not raw.account_id and not accounts[client.account_id] then
        local a={id=client.account_id,name=client.name,enabled=true,note='',expires=0,quota=0,groups={},host='',imported_up=0,imported_down=0}
        accounts[a.id]=a
        result.accounts[#result.accounts+1]=a
    end
    assert(accounts[client.account_id], '绑定的客户端已不存在')
    client.name=accounts[client.account_id].name
end

function M.email(account,binding)
    return 'lb-remote-'..account..'.'..binding
end

function M.reason(account, total, now)
    if not account.enabled then return 'disabled' end
    if account.expires > 0 and now >= account.expires then return 'expired' end
    if account.quota > 0 and total >= account.quota then return 'quota' end
end

return M
