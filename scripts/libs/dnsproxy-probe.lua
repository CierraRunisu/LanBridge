local root, runtime, side, index, domain = arg[1],arg[2],arg[3],tonumber(arg[4]),arg[5]
local U = dofile(root..'/scripts/libs/webops-util.lua')
local M = dofile(root..'/scripts/libs/dnsproxy-policy.lua')
local n = require('nixio')
local dir = runtime..'/dnsproxy'
local port = 15156
local pid

local function packet(name)
    name = (name or ''):gsub('%.$','')
    assert(#name>0 and #name<=253 and not name:find('..',1,true) and name:sub(1,1)~='.', '请输入有效域名')
    local labels = {}
    for label in name:gmatch('[^.]+') do
        assert(#label<=63 and label:match('^[%w-]+$') and label:sub(1,1)~='-' and label:sub(-1)~='-', '请输入有效域名')
        labels[#labels+1] = string.char(#label)..label
    end
    return '\76\66\1\0\0\1\0\0\0\0\0\0'..table.concat(labels)..'\0\0\1\0\1'
end

local function response(s)
    assert(s and #s>=12 and s:sub(1,2)=='LB' and s:byte(3)>=128, 'DNS 未返回有效响应')
    local function word(at) return s:byte(at)*256+s:byte(at+1) end
    local function skip_name(at)
        while at<=#s do
            local size=s:byte(at)
            if size==0 then return at+1 end
            if size>=192 then return at+2 end
            assert(size<=63,'DNS 响应格式无效')
            at=at+size+1
        end
        error('DNS 响应不完整')
    end
    local pos=13
    for _=1,word(5) do pos=skip_name(pos)+4 end
    local ips={}
    for _=1,word(7) do
        pos=skip_name(pos)
        assert(pos+9<=#s,'DNS 响应不完整')
        local size=word(pos+8)
        if word(pos)==1 and size==4 and pos+13<=#s then
            ips[#ips+1]=table.concat({s:byte(pos+10,pos+13)},'.')
        end
        pos=pos+10+size
    end
    return s:byte(4)%16,ips
end

local function run()
    local query=packet(domain)
    local d=M.validate(root,M.get(root))
    local groups={domestic=d.domestic,foreign=d.foreign,bootstrap=d.bootstrap,
                  node_dns=d.node_dns~='' and d.node_dns or d.domestic,
                  domestic_fallback=d.domestic_fallback,foreign_fallback=d.foreign_fallback}
    local text=assert(groups[side],'DNS 测试分组无效')
    local addresses={}
    for address in text:gmatch('[^\n]+') do addresses[#addresses+1]=address end
    local address=assert(addresses[index],'该组没有所选上游，请先保存 DNS 设置')
    local foreign=side=='foreign' or side=='foreign_fallback'
    local need=foreign and 'foreign' or 'domestic'
    local running=U.read(dir..'/'..need..'.pid'):match('^(%d+)%s*$')
    assert(d.enabled and running and U.fs.readlink('/proc/'..running..'/exe')==dir..'/dnsproxy',
           '请先启动启用了双 dnsproxy 的代理服务')
    if foreign then
        local function guarded(tool)
            return os.execute(tool..' -t mangle -C POSTROUTING -j LB_DP_LOCK >/dev/null 2>&1')==0
        end
        assert(guarded('iptables') and (U.read('/proc/net/if_inet6')=='' or guarded('ip6tables')),
               '国外 DNS 的代理出站规则未就绪')
    end
    assert(os.execute("netstat -lnut 2>/dev/null | awk '$4 ~ /:15156$/ {found=1} END {exit !found}'")==256,
           'DNS 测试端口被占用')
    local seconds=math.min(foreign and d.foreign_timeout or d.domestic_timeout,8)
    local args={root..'/scripts/libs/dnsproxy-exec.lua',foreign and '61257' or '61256',dir..'/dnsproxy',
                '-l','127.0.0.1','-p',tostring(port),'-u',address,'--timeout='..seconds..'s'}
    if side~='bootstrap' then
        for _,option in ipairs(M.edns_options(d,need)) do args[#args+1]=option end
    end
    if foreign then
        args[#args+1]='-b'; args[#args+1]='127.0.0.1:15153'
    elseif side~='bootstrap' then
        for boot in d.bootstrap:gmatch('[^\n]+') do args[#args+1]='-b'; args[#args+1]=boot end
    else
        -- Avoid using the router's own resolver to bootstrap a bootstrap server.
        args[#args+1]='-b'; args[#args+1]='https://223.5.5.5/dns-query'
    end
    local command={}
    for _,value in ipairs(args) do command[#command+1]=U.q(value) end
    pid=tonumber(U.exec('lua '..table.concat(command,' ')..' </dev/null >/dev/null 2>&1 & echo $!'))
    assert(pid,'无法启动测试实例')
    n.nanosleep(0,300000000)
    assert(U.fs.readlink('/proc/'..pid..'/exe')==dir..'/dnsproxy','测试实例未启动，请检查上游格式')
    local sock=assert(n.socket('inet','dgram'))
    assert(sock:connect('127.0.0.1',port))
    local t,us=n.gettimeofday()
    assert(sock:send(query))
    local events={{fd=sock,events=n.poll_flags('in')}}
    assert(n.poll(events,(seconds+1)*1000)>0,'DNS 查询超时')
    local data=sock:recv(4096)
    local endt,endus=n.gettimeofday()
    sock:close()
    local rcode,ips=response(data)
    return {ok=true,rcode=rcode,addresses=ips,ms=math.floor((endt-t)*1000+(endus-us)/1000)}
end

local ok,result=pcall(run)
if pid and U.fs.readlink('/proc/'..pid..'/exe')==dir..'/dnsproxy' then n.kill(pid,15) end
io.write(U.j.encode(ok and result or {ok=false,error=tostring(result)}))
if not ok then os.exit(1) end
