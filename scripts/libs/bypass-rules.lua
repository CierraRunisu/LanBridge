local root, action, target, dir = ...
local U = dofile(root..'/scripts/libs/webops-util.lua')
local M = {path=root..'/configs/global-bypass.list'}

function M.parse(text)
    assert(#text<=131072,'绕过名单过长')
    local rules, seen = {}, {}
    local line = 0
    for raw in (text..'\n'):gmatch('([^\n]*)\n') do
        line=line+1
        local value=raw:match('^%s*(.-)%s*$'):lower()
        if value~='' and value:sub(1,1)~='#' then
            local kind='domain'
            local prefix,item=value:match('^(%a+):(.+)$')
            local address,bits,family=U.ip(value)
            if family then
                kind='ip'
                assert(bits>0,'第 '..line..' 行不能填写 /0 网段')
                if family==4 then value=table.concat(address,'.')..(value:find('/',1,true) and '/'..bits or '') end
            elseif prefix=='keyword' then
                kind,value='keyword',item:match('^%s*(.-)%s*$')
                assert(#value<=253 and value:match('^[a-z0-9.%_-]+$'),'第 '..line..' 行的域名关键词无效')
            else
                value=value:gsub('%.$','')
                local valid=#value<=253 and value:find('.',1,true) and not value:find('..',1,true)
                    and not value:match('^[0-9.]+$')
                    and value:match('^[a-z0-9_][a-z0-9_.%-]*[a-z0-9_]$')
                if valid then
                    for label in value:gmatch('[^.]+') do
                        if #label>63 or label:match('^%-') or label:match('%-$') then valid=false;break end
                    end
                end
                assert(valid,'第 '..line..' 行无效，请填写域名、IPv4、IPv6、网段或 keyword:关键词')
            end
            local entry=(kind=='keyword' and 'keyword:' or '')..value
            if not seen[entry] then
                assert(#rules<2048,'最多保存 2048 条绕过规则')
                rules[#rules+1]={kind=kind,value=value,family=family,entry=entry}
                seen[entry]=true
            end
        end
    end
    return rules
end

function M.check(rules)
    if #rules==0 then return end
    assert(os.execute('command -v ipset >/dev/null 2>&1')==0,'绕过名单需要固件支持 ipset')
    for _,rule in ipairs(rules) do
        if rule.kind~='ip' then
            local architecture=dofile(root..'/scripts/libs/architecture.lua')
            assert(architecture.available(root..'/bin/mosdns'),'域名或关键词绕过需要架构匹配的 mosdns 组件')
            local port=U.exec('uci -q get dhcp.@dnsmasq[0].port 2>/dev/null'):match('^%s*(%d+)%s*$')
            assert(os.execute('uci -q get dhcp.@dnsmasq[0] >/dev/null 2>&1')==0 and
                U.fs.access('/etc/init.d/dnsmasq','x') and (not port or port=='53'),
                '域名或关键词绕过需要路由器的 dnsmasq 监听 53 端口')
            return
        end
    end
end

local function saved()
    return M.parse(U.read(M.path))
end

local function cli()
    local rules=action=='save' and M.parse(io.read('*a')) or saved()
    if action=='save' or action=='check' then M.check(rules) end
    if action=='save' or action=='get' then
        local entries={}
        for _,rule in ipairs(rules) do entries[#entries+1]=rule.entry end
        local text=table.concat(entries,'\n')
        if action=='save' then U.write(M.path,text=='' and '' or text..'\n') end
        print(U.j.encode({ok=true,text=text,count=#entries}))
    elseif action=='ipset' then
        for _,family in ipairs({4,6}) do
            local set='LB_BY'..family
            local inet=family==4 and 'inet' or 'inet6'
            print('create '..set..' hash:net family '..inet)
            print('create '..set..'_NEW hash:net family '..inet)
            print('flush '..set..'_NEW')
            for _,rule in ipairs(rules) do
                if rule.kind=='ip' and rule.family==family then print('add '..set..'_NEW '..rule.value) end
            end
            print('swap '..set..'_NEW '..set)
            print('destroy '..set..'_NEW')
            print('create LB_BD'..family..' hash:net family '..inet..' timeout 3600')
        end
    elseif action=='dns' then
        assert(target:match('^127%.0%.0%.1:%d+$'),'DNS 转发地址无效')
        local lines={}
        for _,rule in ipairs(rules) do
            if rule.kind~='ip' then lines[#lines+1]=rule.kind..':'..rule.value end
        end
        assert(#lines>0,'没有域名绕过规则')
        U.write(dir..'/domains.txt',table.concat(lines,'\n')..'\n')
        U.write(dir..'/config.yaml',([[
plugins:
  - tag: bypass_names
    type: domain_set
    args:
      files: [%s]
  - tag: forward_dns
    type: forward
    args:
      upstreams:
        - addr: %s
  - tag: bypass_dns
    type: sequence
    args:
      - exec: $forward_dns
      - matches: qname $bypass_names
        exec: ipset LB_BD4,inet,32 LB_BD6,inet6,128
  - tag: bypass_udp
    type: udp_server
    args:
      entry: bypass_dns
      listen: "127.0.0.1:15157"
  - tag: bypass_tcp
    type: tcp_server
    args:
      entry: bypass_dns
      listen: "127.0.0.1:15157"
]]):format(U.j.encode(dir..'/domains.txt'):gsub('\\/','/'),U.j.encode(target)))
    elseif action~='check' then
        error('未知的绕过名单操作')
    end
end

if action then
    local ok,err=pcall(cli)
    if not ok then io.stderr:write((tostring(err):gsub('^.-:%d+: ','')),'\n');os.exit(1) end
end
return M
