local root,dest,arch,host,port=arg[1],arg[2],arg[3],arg[4],arg[5];local U=dofile(root..'/scripts/libs/webops-util.lua');local A=dofile(root..'/scripts/libs/architecture.lua')
local dirs={'configs','configs/nodes','configs/subs','configs/trash','configs/rules','configs/task','configs/mihomo','configs/mihomo/profiles','configs/mosdns','bin','downloads','backups','maintenance','logs'}
for _,p in ipairs(dirs)do U.mkdir(root..'/'..p)end
if U.fs.access(root..'/subconverter-local/bundled')and not U.fs.readlink(root..'/subconverter-local/current')and not U.fs.access(root..'/subconverter-local/current')then assert(U.fs.symlink('bundled',root..'/subconverter-local/current'))end
if dest=='quarantine'then
 U.mkdir(root..'/downloads/incompatible')
 for _,name in ipairs({'xray','mihomo','dnsproxy','mosdns','yq'})do local p=root..'/bin/'..name;if U.fs.access(p)and not A.available(p)then assert(U.fs.rename(p,root..'/downloads/incompatible/'..name..'.other-arch'))end end
 local p=root..'/subconverter/subconverter';if U.fs.access(p)and not A.available(p)then assert(U.fs.rename(root..'/subconverter',root..'/downloads/incompatible/subconverter'));U.mkdir(root..'/subconverter')end
 return
end
assert(arch=='arm64'or arch=='amd64');local version=assert(U.read(root..'/VERSION'):match('^(%d+%.%d+%.%d+)'),'版本文件无效');local cfg=root..'/configs/lanbridge.conf';assert(U.read(cfg)~='','缺少默认设置')
for k,v in pairs({install_dir=dest,arch=arch,webui_enabled='ON',webui_port=port,web_bind_ip=host,converter_dir='auto',converter_rules_dir='auto',active_node='',runtime_active='',mac_filter_type='off',version=version})do U.set(cfg,k,v)end
local dns=root..'/configs/dnsproxy.json'
if not U.fs.access(dns) then
 local policy=dofile(root..'/scripts/libs/dnsproxy-policy.lua')
 local settings=policy.validate(root,policy.get(root));settings.enabled=true
 U.save(dns,settings)
end
local function command(s)local p=assert(io.popen(s));local v=p:read('*a');p:close();return v:match('^%s*(.-)%s*$')end
local salt=command('openssl rand -hex 8');assert(#salt==16,'无法生成随机账户盐')
local hash=command("printf '%s\\n' admin | openssl passwd -6 -salt "..U.q(salt)..' -stdin');assert(hash:sub(1,3)=='$6$','账户初始化失败');U.set(cfg,'webui_password_hash',hash)
local secret=command('openssl rand -hex 24');assert(#secret==48,'密钥初始化失败');U.write(root..'/configs/mihomo/controller.secret',secret..'\n');U.set(cfg,'webui_token',command('openssl rand -hex 24'))
U.save(root..'/configs/installation.json',{version=version,arch=arch,installed=os.time(),proxy_started=false})
