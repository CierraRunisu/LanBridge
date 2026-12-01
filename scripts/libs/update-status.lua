local json=require('cjson')
local fs=require('nixio.fs')
local base=arg[1]
local script=arg[0]:match('^(.*)/')
local job=dofile(script..'/update-job.lua')
local function read(name)
 local f=io.open(base..'/'..name,'r')
 if not f then return '' end
 local s=f:read('*a');f:close()
 return s
end
local code=read('status'):match('%d+')
local log=read('log')
local running=job.running(base) and true or false
if not running and not code and fs.access(base..'/running') then
 code='1'
 log=log..'\n更新进程已中断，可以重新执行。'
end
io.write(json.encode({ok=true,running=running,done=code~=nil,code=code or '',log=log:sub(-65536)}))
