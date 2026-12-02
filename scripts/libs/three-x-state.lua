local root,command,engine,base=arg[1],arg[2],arg[3],arg[4]
local U=dofile(root..'/scripts/libs/webops-util.lua')
local cfg=U.conf(root..'/configs/lanbridge.conf')
local path=root..'/configs/three-x-ui.json'
local d=U.load(path,{})
local function validate_port(value)
    local n=tonumber(value)
    assert(n and n%1==0 and n>=1024 and n<=65535,'3x-ui 管理端口无效')
    for k in ('webui_port controller_port api_port http_port socks_port redir_port tproxy_port dns_port'):gmatch('%S+') do
        assert(tonumber(cfg[k])~=n,'3x-ui 管理端口与岚桥已有端口重复')
    end
    return n
end
if command=='enabled' then os.exit(d.enabled==true and 0 or 1) end
if command=='manifest' then
    assert(d.enabled==true,'尚未启用 3x-ui 融合')
    assert(engine=='xray' or engine=='mihomo','模式无效')
    assert(d.egress==nil or d.egress=='follow' or d.egress=='panel','远程接入的出站策略无效')
    io.write(U.j.encode({engine=engine,base=base,egress=d.egress or 'follow',
        remote_ipv4=d.remote_ipv4~=false,lan_api_port=tonumber(cfg.api_port) or 10085,
        mihomo_socks_port=tonumber(cfg.socks_port) or 7891,out_mark=tonumber(cfg.out_mark) or 536870912}))
elseif command=='port' then
    io.write(validate_port(d.port or 8892))
elseif command=='entry' then
    local wanted=arg[3]
    assert(wanted=='inbounds' or wanted=='clients' or wanted=='groups','未知的 3x-ui 页面')
    if d.enabled==true and U.fs.access(root..'/three-x-ui/x-ui','x') then
        io.write(U.j.encode({ok=true,managed=true,url='/lanbridge-3x/panel/'..wanted}))
        return
    end
    local addr=U.exec('uci -q get network.lan.ipaddr 2>/dev/null'):match('^([%d.]+)')
    assert(U.ip(addr),'无法识别管理地址')
    local old=root..'/../3x-ui'
    if not U.fs.access(old..'/x-ui/x-ui','x') then
        io.write(U.j.encode({ok=true,managed=false}))
        return
    end
    local raw=U.exec('cd '..U.q(old..'/x-ui')..' && XUI_DB_FOLDER='..U.q(old..'/db')..
        " ./x-ui setting -show 2>/dev/null | awk '/^(port:|webBasePath:)/{print}'")
    local p=tonumber(raw:match('port:%s*(%d+)'))
    local prefix=raw:match('webBasePath:%s*(%S+)')
    if p and p>=1 and p<=65535 and prefix and prefix:match('^/[%w_./%-]*$')
        and not prefix:find('..',1,true) and not prefix:find('//',1,true) then
        if prefix:sub(-1)~='/' then prefix=prefix..'/' end
        io.write(U.j.encode({ok=true,managed=false,preview='http://'..addr..':'..p..prefix..'panel/'..wanted}))
    else
        io.write(U.j.encode({ok=true,managed=false}))
    end
else
    error('未知的 3x-ui 配置操作')
end
