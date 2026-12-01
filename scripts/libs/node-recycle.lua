local root,cmd,value=arg[1],arg[2],arg[3];local U=dofile(root..'/scripts/libs/webops-util.lua');local nodes=root..'/configs/nodes';local trash=root..'/configs/trash';U.mkdir(trash)
local function move_pair(from,to)
 assert(U.fs.rename(from..'.conf',to..'.conf'),'节点元数据移动失败')
 if U.fs.access(from..'.json')then if not U.fs.rename(from..'.json',to..'.json')then assert(U.fs.rename(to..'.conf',from..'.conf'),'移动失败且回退失败');error('节点JSON移动失败，原位置已恢复')end end
end
local function run()
 if cmd=='delete'then
  assert(type(value)=='string'and value:match('^n%d+$'),'节点编号无效');assert(U.fs.access(nodes..'/'..value..'.conf'),'节点不存在')
  local stamp=os.time();local file=value..'.'..stamp;while U.fs.access(trash..'/'..file..'.conf')or U.fs.access(trash..'/'..file..'.json')do stamp=stamp+1;file=value..'.'..stamp end
  move_pair(nodes..'/'..value,trash..'/'..file);return {ok=true,msg='节点及配套JSON已移至回收备份',file=file..'.conf'}
 end
 assert(type(value)=='string'and value:match('^n%d+%.%d+%.conf$'),'回收记录无效');local id=value:match('^(n%d+)%.');local from=trash..'/'..value:sub(1,-6);assert(U.fs.access(from..'.conf'),'回收记录不存在')
 if cmd=='restore'then
  assert(not U.fs.access(nodes..'/'..id..'.conf'),'同编号节点已存在，不能覆盖恢复')
  assert(not(U.fs.access(from..'.json')and U.fs.access(nodes..'/'..id..'.json')),'同编号JSON已存在，不能覆盖恢复')
  move_pair(from,nodes..'/'..id);return {ok=true,msg='节点及配套JSON已恢复'}
 elseif cmd=='purge'then
  if U.fs.access(from..'.json')then assert(U.fs.unlink(from..'.json'),'删除JSON失败')end
  local others=false;for n in U.fs.dir(trash)do if n~=value and n:match('^'..id..'%.%d+%.conf$')then others=true end end
  if not others and not U.fs.access(nodes..'/'..id..'.conf')and U.fs.access(nodes..'/'..id..'.json')then assert(U.fs.unlink(nodes..'/'..id..'.json'),'删除旧版遗留JSON失败')end
  assert(U.fs.unlink(from..'.conf'),'删除回收记录失败');return {ok=true,msg='回收节点及配套JSON已永久删除'}
 end;error('未知操作')
end
local ok,d=pcall(run);io.write(U.j.encode(ok and d or{ok=false,error=tostring(d)}));if not ok then os.exit(1)end
