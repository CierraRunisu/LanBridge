local fs=require('nixio.fs')
local M={}
local function read(path)
 local f=io.open(path,'r')
 if not f then return '' end
 local s=f:read('*a')
 f:close()
 return s
end
local function young(path)
 local st=fs.stat(path)
 return st and os.time()-st.mtime<20
end
local function owns(base,pid)
 if not pid:match('^%d+$') then return false end
 local command=read('/proc/'..pid..'/cmdline'):gsub('%z',' ')
 local core=base:match('/updates/(xray)$') or base:match('/updates/(mihomo)$') or base:match('/updates/(subconverter)$')
 local asset=base:match('/assets/([%w-]+)$')
 if core then return command:find('/scripts/libs/update-core.sh '..core..' ',1,true)~=nil end
 if asset then return command:find('/scripts/libs/assets-update.sh '..asset..' ',1,true)~=nil end
 if base:match('/components$') then return command:find('/scripts/libs/fetch-components.sh ',1,true)~=nil end
 return false
end
function M.running(base)
 return fs.access(base..'/running') and (young(base..'/running') or owns(base,read(base..'/worker.pid'):match('^%d+') or ''))
end
function M.reap(lock)
 local job=read(lock..'/job'):match('^([^\r\n]+)')
 if young(lock) or (job and M.running(job)) then return false end
 if not fs.mkdir(lock..'/reaping','700') then return false end
 if job and M.running(job) then fs.rmdir(lock..'/reaping');return false end
 if job and job:match('^/tmp/LanBridge/') then
  if fs.access(job..'/running') then
   local f=io.open(job..'/status','w')
   if f then f:write('1\n');f:close() end
   fs.unlink(job..'/running')
  end
  fs.rmdir(job..'/lock')
 end
 fs.unlink(lock..'/job');fs.unlink(lock..'/pid')
 fs.rmdir(lock..'/reaping')
 return fs.rmdir(lock) and true or false
end
if arg[2]=='reap' then os.exit(M.reap(arg[1]) and 0 or 1) end
return M
