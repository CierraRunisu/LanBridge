local j=require('cjson');local fs=require('nixio.fs');local root,cmd,id=arg[1],arg[2],arg[3]
local U=dofile(root..'/scripts/libs/webops-util.lua')
local schema=dofile(root..'/scripts/libs/node-editor-schema.lua')
local function read(p)local f=io.open(p,'rb');if not f then return ''end;local s=f:read('*a');f:close();return s end
local function q(s)return "'"..s:gsub("'","'\"'\"'").."'"end
local function run()
 assert(id and id:match('^n%d+$'),'节点编号无效');local path=root..'/configs/nodes/'..id
 assert(fs.access(path..'.conf'),'节点不存在');local fields={}
 for line in (read(path..'.conf')..'\n'):gmatch('([^\n]*)\n')do
  local k,v=line:match("^([%w_]+)='([^']*)'$");if k then fields[k]=v end
 end
 local raw=fs.access(path..'.json') and read(path..'.json') or nil
 local allowed={}
 for _,f in ipairs(schema.fields)do if not raw or f.key=='node_name' then allowed[f.key]=true end end
 if cmd=='get' then
  local form={}
  for _,f in ipairs(schema.fields)do if allowed[f.key] then form[#form+1]=f end end
  return {ok=true,fields=schema.form(fields),schema=form,raw=raw}
 end
 local data=j.decode(io.read('*a'));assert(type(data.fields)=='table','节点设置无效')
 for k,v in pairs(data.fields)do
  if not allowed[k] or type(v)~='string' or #v>4096 or v:find("['%c]") then
   return {ok=false,field=k,error='字段无效，或包含单引号、换行等不支持的字符'}
  end
  fields[k]=v
 end
 local values=schema.form(fields)
 local field,message=schema.validate(values,raw~=nil,U.ip)
 if field then return {ok=false,field=field,error=message} end
 if raw then
  local candidate=data.raw or raw
  local ok,outbound=pcall(j.decode,candidate)
  if not ok or type(outbound)~='table' or type(outbound.protocol)~='string' or outbound.protocol=='' then
   return {ok=false,field='raw',error='请填写有效的 Xray 出站 JSON，并包含 protocol'}
  end
 else
  for k in pairs(data.fields)do fields[k]=values[k] end
  fields.node_type,fields.node_network,fields.node_security=values.node_type,values.node_network,values.node_security
  fields.node_addr=values.node_addr:match('^%[([^%]]+)%]$') or values.node_addr
 end
 local tmp=root..'/configs/node-edit-'..id;assert(fs.mkdir(tmp,'700'),'此节点正在保存')
 local function save(p,s)local f=assert(io.open(p,'wb'));f:write(s);f:close()end
 local lines={};for k,v in pairs(fields)do lines[#lines+1]=k.."='"..v.."'"end;table.sort(lines);save(tmp..'/'..id..'.conf',table.concat(lines,'\n')..'\n')
 local ok,err=pcall(function()
  if raw then local r=j.decode(data.raw or raw);assert(type(r)=='table' and r.protocol,'请填写有效Xray outbound JSON');save(tmp..'/'..id..'.json',data.raw or raw)end
  local sh='CRASHDIR='..q(root)..';NODE_DIR='..q(tmp)..';export CRASHDIR NODE_DIR;. '..q(root..'/scripts/libs/node.sh')..';node_validate '..q(id)..' && { printf %s '..q('{"outbounds":[')..';node_outbound_json '..q(id)..';printf %s '..q(']}')..'; } >'..q(tmp..'/test.json')..' && '..q(root..'/bin/xray')..' run -test -c '..q(tmp..'/test.json')
  assert(os.execute('/bin/sh -c '..q(sh)..' >'..q(tmp..'/validation.log')..' 2>&1')==0,'节点校验失败：'..read(tmp..'/validation.log'):sub(-1600))
  save(path..'.conf.previous',read(path..'.conf'));if raw then save(path..'.json.previous',raw);assert(fs.rename(tmp..'/'..id..'.json',path..'.json'))end
  assert(fs.rename(tmp..'/'..id..'.conf',path..'.conf'))
 end)
 for _,f in ipairs({id..'.conf',id..'.json','test.json','validation.log'})do fs.unlink(tmp..'/'..f)end;fs.rmdir(tmp);if not ok then
  return {ok=false,field=raw and 'raw' or nil,error=tostring(err):gsub('^.-:%d+: ','')}
 end
 return {ok=true,msg='节点已保存；订阅更新可能覆盖手动修改'}
end
local ok,r=pcall(run);io.write(j.encode(ok and r or {ok=false,error=tostring(r)}));if not ok or r.ok==false then os.exit(1)end
