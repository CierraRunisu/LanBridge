local j=require('cjson');local root,action=arg[1],arg[2];local base=root..'/configs/mihomo';local m=dofile(root..'/scripts/libs/mihomo-dns.lua');local U=dofile(root..'/scripts/libs/webops-util.lua')
local function q(s)return U.q(s)end
local function run()
 if action=='get'then local d=m.get(root);d.ok=true;return d end
 local d=j.decode(io.read('*a'));assert(type(d)=='table','DNS设置无效');U.mkdir(base)
 local candidate=base..'/dns.candidate.json';U.save(candidate,d)
 -- DNS schema is independent of whether a subscription has been configured yet.
 m.apply(root,{ipv6=false},'DIRECT',U.conf(root..'/configs/lanbridge.conf'),candidate)
 local A=dofile(root..'/scripts/libs/architecture.lua')
 if U.read(base..'/template.json')==''or not A.available(root..'/bin/mihomo')then
  assert(U.fs.rename(candidate,base..'/dns.json'));return {ok=true,validated='schema',msg='DNS格式已校验保存；生成有效节点配置后生效'}
 end
 local cmd='lua '..q(root..'/scripts/libs/mihomo-native.lua')..' '..q(root)..' '..q(base..'/template.json')..' '..q(base..'/dns-map.json')..' converted '..q(base..'/overrides.json')..' '..q(candidate)..' >'..q(base..'/dns-check.json')..' 2>'..q(base..'/dns-validation.log')
 assert(os.execute(cmd)==0,'DNS合并失败，请检查地址格式')
 assert(os.execute(q(root..'/bin/mihomo')..' -t -d '..q(base)..' -f '..q(base..'/dns-check.json')..' >>'..q(base..'/dns-validation.log')..' 2>&1')==0,'DNS设置未通过Mihomo校验，原设置未修改')
 assert(U.fs.rename(candidate,base..'/dns.json'));return {ok=true,validated='core',msg='Mihomo DNS已校验保存'}
end
local ok,d=pcall(run);if not ok then U.fs.unlink(base..'/dns.candidate.json')end;io.write(j.encode(ok and d or{ok=false,error=tostring(d)}));if not ok then os.exit(1)end
