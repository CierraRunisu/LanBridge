local root, action, runtime = arg[1], arg[2], arg[3]
local U = dofile(root..'/scripts/libs/webops-util.lua')
local M = dofile(root..'/scripts/libs/dnsproxy-policy.lua')
local path = root..'/configs/dnsproxy.json'

local function run()
    if action=='render' then
        M.render(root, runtime, M.get(root), arg[4], arg[5])
        return
    end
    if action=='get' then
        local d = M.validate(root,M.get(root))
        local dir = (runtime or '/tmp/LanBridge')..'/dnsproxy'
        local function alive(side)
            local pid = U.read(dir..'/'..side..'.pid'):match('^(%d+)%s*$')
            return pid and U.fs.readlink('/proc/'..pid..'/exe')==dir..'/dnsproxy'
        end
        d.ok = true
        d.installed = U.fs.access(root..'/bin/dnsproxy','x')==true
        d.running = not not (alive('domestic') and alive('foreign') and
            (not M.use_foreign_hop(d) or alive('foreign_upstream')))
        return d
    end
    assert(action=='save', 'DNS 操作无效')
    local d = M.validate(root,U.j.decode(io.read('*a')))
    if d.enabled then
        assert(U.fs.access(root..'/bin/dnsproxy','x'), '未安装 dnsproxy 组件')
        if d.mode=='split' then
            assert(U.fs.access(M.cn_rules_path(root),'r'), '缺少大陆域名规则库')
        end
    end
    U.save(path,d)
    return {ok=true,msg='双 dnsproxy 设置已保存'}
end

local ok,result = pcall(run)
if action=='render' then
    if not ok then io.stderr:write(tostring(result),'\n'); os.exit(1) end
else
    io.write(U.j.encode(ok and result or {ok=false,error=tostring(result)}))
    if not ok then os.exit(1) end
end
