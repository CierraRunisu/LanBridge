local j=require('cjson');local root,action=arg[1],arg[2]
local function read(p)local f=io.open(p,'r');if not f then return ''end;local s=f:read('*a');f:close();return s end
local function q(s)local a=string.char(39);return a..s:gsub(a,string.char(39,34,39,34,39))..a end
local module=dofile(root..'/scripts/libs/mihomo-overrides.lua');local base=root..'/configs/mihomo'
local function run()
 if action=='get'then
  local d=module.get(root);d.ok=true;d.targets={'DIRECT','REJECT','__DEFAULT__'}
  local ok,c=pcall(j.decode,read(base..'/node-map.json'));if ok and c then for _,name in ipairs(c.targets or{c.group})do if name then d.targets[#d.targets+1]=name end end end
  io.write(j.encode(d));return
 end
 local raw=io.read('*a');assert(#raw<=262144,'覆写内容过长');local d=j.decode(raw);assert(type(d)=='table','覆写格式无效');if d.groups==nil then d.groups=module.get(root).groups or{}end
 local f=assert(io.open(base..'/overrides.candidate.json','w'));f:write(j.encode(d));f:close()
 local cmd='lua '..q(root..'/scripts/libs/mihomo-native.lua')..' '..q(root)..' '..q(base..'/template.json')..' '..q(base..'/override-map.json')..' converted '..q(base..'/overrides.candidate.json')..' >'..q(base..'/override-check.json')..' 2>'..q(base..'/override-validation.log')
 assert(os.execute(cmd)==0,'覆写合并失败：'..read(base..'/override-validation.log'):sub(-800))
 assert(os.execute(q(root..'/bin/mihomo')..' -t -d '..q(base)..' -f '..q(base..'/override-check.json')..' >>'..q(base..'/override-validation.log')..' 2>&1')==0,'Mihomo拒绝此覆写，原配置未修改：'..read(base..'/override-validation.log'):sub(-900))
 assert(os.rename(base..'/overrides.candidate.json',base..'/overrides.json'));io.write(j.encode({ok=true,msg='覆写已校验并保存'}))
end
local ok,e=pcall(run);if not ok then io.write(j.encode({ok=false,error=tostring(e):gsub('^.-:%d+: ','')}))end
