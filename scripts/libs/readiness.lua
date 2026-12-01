local j=require('cjson');local ok,d=pcall(j.decode,io.read('*a'))
if not ok or type(d)~='table'or type(d.rules)~='table'or #d.rules==0 then io.stderr:write('Mihomo配置必须包含有效分流规则，标准Geo文件不代表用户配置已就绪\n');os.exit(1)end
local nodes=dofile(arg[1]..'/scripts/libs/mihomo-nodes.lua')
if nodes.count(d)==0 then io.stderr:write('Mihomo配置没有有效代理节点；请用本地subconverter生成完整配置后再启动\n');os.exit(1)end
