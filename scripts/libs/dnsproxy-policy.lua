local json = require('cjson')
local M = {domestic_port=15153, foreign_port=15154, relay_port=15155}
local cache_sizes = {[65536]=true,[262144]=true,[1048576]=true,[4194304]=true,[8388608]=true}

local function read(path)
    local file = io.open(path, 'r')
    if not file then return nil end
    local value = file:read('*a')
    file:close()
    return value
end

local function defaults()
    return {
        enabled=false, mode='split', cache=true, optimistic=true,
        cache_size=65536, upstream_mode='load_balance',
        min_ttl=0, max_ttl=86400, stale_ttl=30,
        domestic='https://223.5.5.5/dns-query\nhttps://1.12.12.12/dns-query',
        foreign='https://1.1.1.1/dns-query\nhttps://8.8.8.8/dns-query',
        bootstrap='https://223.5.5.5/dns-query\nhttps://1.12.12.12/dns-query',
        node_dns=''
    }
end

function M.get(root)
    local raw = read(root..'/configs/dnsproxy.json')
    if raw then return json.decode(raw) end
    return defaults()
end

function M.cn_rules_path(root)
    local current=root..'/geo/dns-cn-domains.txt'
    local f=io.open(current,'r')
    if f then f:close(); return current end
    return root..'/mosdns/geosite_cn.txt'
end

local function upstreams(text, allow_empty)
    assert(type(text)=='string' and #text<=4096, 'DNS 列表无效或过长')
    local result = {}
    for address in text:gmatch('[^\r\n]+') do
        address = address:match('^%s*(.-)%s*$')
        if address~='' then
            local scheme, rest = address:match('^([a-z][a-z0-9]*)://(.+)$')
            local protocols = {udp=true,tcp=true,tls=true,https=true,h3=true,quic=true,sdns=true}
            assert(not address:find('[%s%c#]') and (not scheme or protocols[scheme]),
                   'DNS 地址或协议无效')
            if scheme=='sdns' then
                assert(rest:match('^[A-Za-z0-9_-]+=*$'), 'DNS Stamp 格式无效')
            else
                local authority = (rest or address):match('^([^/?]+)')
                local host, port
                if authority then host,port = authority:match('^%[([%x:.]+)%]:?(%d*)$') end
                if not host and not scheme and authority and authority:match('^[%x:]+$') and authority:find(':.*:') then
                    host,port = authority,''
                end
                if not host and authority then host,port = authority:match('^([%w._-]+):?(%d*)$') end
                assert(host and (port=='' or (tonumber(port)>=1 and tonumber(port)<=65535)),
                       'DNS 地址或端口无效')
                host = host:lower():gsub('%.$','')
                assert(host~='localhost' and host~='::1' and host~='::' and not host:match('^::ffff:') and
                       not host:match('^127%.') and not host:match('^0%.'), '上游不能指向本机 DNS')
                if not scheme then assert(authority==address, '无协议前缀的 DNS 只接受地址和端口') end
            end
            result[#result+1] = address
        end
    end
    assert((allow_empty or #result>=1) and #result<=8, '每组最多填写 8 个 DNS 上游，主要上游至少填一个')
    return result
end

local function integer(value, lo, hi, label)
    local n = tonumber(value)
    assert(n and n==math.floor(n) and n>=lo and n<=hi, label..'超出允许范围')
    return n
end

function M.validate(d)
    assert(type(d)=='table' and type(d.enabled)=='boolean' and
           type(d.cache)=='boolean' and type(d.optimistic)=='boolean', 'DNS 缓存设置无效')
    assert(d.mode=='split' or d.mode=='remote', 'DNS 解析模式无效')
    assert(d.cache or not d.optimistic, '乐观缓存需要先开启缓存')
    local cache_size = d.cache_size==nil and 65536 or tonumber(d.cache_size)
    assert(cache_sizes[cache_size], '请选择列表中的 DNS 缓存大小')
    local upstream_mode = d.upstream_mode==nil and 'load_balance' or d.upstream_mode
    assert(upstream_mode=='load_balance' or upstream_mode=='fastest_addr' or upstream_mode=='parallel', 'DNS 上游模式无效')
    local min = integer(d.min_ttl, 0, 3600, '最小 TTL')
    local max = integer(d.max_ttl, 0, 604800, '最大 TTL')
    local stale = integer(d.stale_ttl, 1, 3600, '乐观缓存应答 TTL')
    assert(max==0 or max>=min, '最大 TTL 不能小于最小 TTL')
    return {enabled=d.enabled, mode=d.mode, cache=d.cache, optimistic=d.optimistic,
            cache_size=cache_size, upstream_mode=upstream_mode,
            min_ttl=min, max_ttl=max, stale_ttl=stale,
            optimistic_max_age=integer(d.optimistic_max_age or 12,1,168,'乐观缓存最长保留时间'),
            domestic_timeout=integer(d.domestic_timeout or 10,1,30,'国内 DNS 超时'),
            foreign_timeout=integer(d.foreign_timeout or 10,1,30,'国外 DNS 超时'),
            domestic_fallback=table.concat(upstreams(d.domestic_fallback or '',true),'\n'),
            foreign_fallback=table.concat(upstreams(d.foreign_fallback or '',true),'\n'),
            domestic=table.concat(upstreams(d.domestic),'\n'),
            foreign=table.concat(upstreams(d.foreign),'\n'),
            bootstrap=table.concat(upstreams(d.bootstrap or defaults().bootstrap),'\n'),
            node_dns=table.concat(upstreams(d.node_dns or '',true),'\n')}
end

local function write(path, callback)
    local file = assert(io.open(path, 'w'))
    local ok, err = pcall(callback, file)
    assert(file:close())
    if not ok then error(err, 0) end
end

local function node_domains(root, tmp, engine)
    local path = engine=='mihomo' and root..'/configs/mihomo/config.json' or tmp..'/config.json'
    local raw = read(path)
    local unique, result = {}, {}
    local function add(host)
        if type(host)~='string' then return end
        host = host:lower():gsub('%.$','')
        if host:match('^[a-z0-9][a-z0-9.%-]*%.[a-z][a-z0-9%-]*$') and not unique[host] then
            unique[host] = true
            result[#result+1] = host
        end
    end
    if raw then
        local data = json.decode(raw)
        if engine=='mihomo' then
            local nodes = dofile(root..'/scripts/libs/mihomo-nodes.lua')
            for _,entry in ipairs(nodes.entries(data)) do add(entry.node.server) end
        else
            for _,out in ipairs(data.outbounds or {}) do
                for _,key in ipairs({'servers','vnext'}) do
                    for _,server in ipairs((out.settings or {})[key] or {}) do add(server.address) end
                end
            end
        end
    end
    return result
end

function M.render(root, dir, d, tmp, engine)
    d = M.validate(d)
    local servers = node_domains(root, tmp, engine)
    write(dir..'/domestic.upstreams', function(f)
        f:write(d.domestic, '\n')
        for address in (d.foreign..'\n'..d.foreign_fallback):gmatch('[^\n]+') do
            local host = address:match('^[%w]+://([%w._-]+)') or address:match('^([%w._-]+)')
            if host and host:match('%.[a-zA-Z]') then
                for bootstrap in d.bootstrap:gmatch('[^\n]+') do f:write('[/',host,'/]',bootstrap,'\n') end
            end
        end
        for _,host in ipairs(servers) do
            for address in d.node_dns:gmatch('[^\n]+') do f:write('[/',host,'/]',address,'\n') end
        end
    end)
    local function foreign_rules(f)
        local domestic = '127.0.0.1:'..M.domestic_port
        for _,host in ipairs(servers) do f:write('[/',host,'/]',domestic,'\n') end
        if d.mode=='split' then
            local rules = assert(io.open(M.cn_rules_path(root)), '缺少大陆域名规则库')
            local suffixes, exacts = {}, {}
            for line in rules:lines() do
                local domain = line:match('^domain:([%w._-]+)%s*$')
                local exact = line:match('^full:([%w._-]+)%s*$')
                if domain then suffixes[domain]=true end
                if exact then exacts[exact]=true end
            end
            rules:close()
            for domain in pairs(suffixes) do f:write('[/',domain,'/]',domestic,'\n') end
            for domain in pairs(exacts) do
                local candidate=domain
                while candidate and not suffixes[candidate] do candidate=candidate:match('^[^.]+%.(.+)') end
                if not candidate then
                    f:write('[/',domain,'/]',domestic,'\n','[/*.',domain,'/]#\n')
                end
            end
        end
    end
    write(dir..'/foreign.upstreams', function(f)
        f:write(d.foreign, '\n')
        foreign_rules(f)
    end)
    write(dir..'/domestic.fallback', function(f) if d.domestic_fallback~='' then f:write(d.domestic_fallback,'\n') end end)
    write(dir..'/foreign.fallback', function(f)
        if d.foreign_fallback~='' then
            f:write(d.foreign_fallback,'\n')
            foreign_rules(f)
        end
    end)
    for _,side in ipairs({'domestic','foreign'}) do
        write(dir..'/'..side..'.timeout', function(f) f:write(d[side..'_timeout'],'s') end)
    end
    write(dir..'/bootstrap', function(f) f:write(d.bootstrap, '\n') end)
    write(dir..'/options', function(f)
        f:write('--upstream-mode=',d.upstream_mode,'\n')
        if d.cache then
            f:write('--cache\n--cache-size=',d.cache_size,'\n--cache-min-ttl=',d.min_ttl,'\n--cache-max-ttl=',d.max_ttl,'\n')
        end
        if d.optimistic then
            f:write('--cache-optimistic\n--optimistic-answer-ttl=',d.stale_ttl,'s\n',
                    '--optimistic-max-age=',d.optimistic_max_age,'h\n')
        end
    end)
end

return M
