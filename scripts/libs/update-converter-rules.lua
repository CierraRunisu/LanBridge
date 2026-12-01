local fs=require('nixio.fs');local app=assert(arg[1],'缺少安装目录');local root=dofile(app..'/scripts/libs/paths.lua').rules(app);local old=root..'/current'
local function read(p)local f=assert(io.open(p,'rb'));local s=f:read('*a');f:close();return s end
local function write(p,s)local f=assert(io.open(p,'wb'));f:write(s);f:close()end
local function q(s)local a=string.char(39);return a..s:gsub(a,string.char(39,34,39,34,39))..a end
local stage=root..'/set.lanbridge-'..os.date('%Y%m%d%H%M%S')..'-'..require('nixio').getpid();assert(fs.mkdir(stage,"700"));assert(fs.mkdir(stage..'/resources',"700"))
local templates=read(old..'/templates.list');write(stage..'/templates.list',templates)
local resources={};for line in read(old..'/resources.tsv'):gmatch('[^\r\n]+')do local h,u=line:match('^(%x+)%s+(%S+)');if h and u then resources[u]=h end end
local function md5(s)local path=stage..'/url.tmp';write(path,s);local p=io.popen('openssl dgst -md5 '..q(path));local out=p:read('*a');p:close();return assert(out:match('(%x+)%s*$'))end
local downloaded={}
local function fetch(u,path)
 print('更新 '..u);io.stdout:flush()
 assert(os.execute('curl -4 -fsSL --http1.1 --connect-timeout 10 --max-time 90 --retry 1 '..q(u)..' -o '..q(path))==0,'下载失败，保留旧规则：'..u)
 assert((fs.stat(path)or{}).size and fs.stat(path).size>2,'资源为空，保留旧规则')
end
for line in templates:gmatch('[^\r\n]+')do
 local u=line:match('^%d+%s+%S+%s+(%S+)');local name=u and u:match('/([%w_.-]+%.ini)')
 if name then
  fetch(u,stage..'/'..name);local text=read(stage..'/'..name);assert(text:find('[custom]',1,true),'转换模板格式不正确')
  local out={};for l in (text..'\n'):gmatch('(.-)\n')do
   if l:match('^%s*ruleset%s*=')or l:match('^%s*[%w_]+_rule_base%s*=')then
    local remote=l:match('https?://[^,%s]+')
    if remote and not remote:find('127.0.0.1',1,true)then
     local hash=resources[remote]or md5(remote);resources[remote]=hash
     if not downloaded[remote]then fetch(remote,stage..'/resources/'..hash);downloaded[remote]=true end
     local a,z=l:find(remote,1,true);l=l:sub(1,a-1)..'http://127.0.0.1:25500/resources/'..hash..l:sub(z+1)
    end
   end
   out[#out+1]=l
  end;write(stage..'/'..name,table.concat(out,'\n'))
 end
end
local map={};for u,h in pairs(resources)do
 if not downloaded[u]then fetch(u,stage..'/resources/'..h)end;map[#map+1]=h..'\t'..u
end
write(stage..'/resources.tsv',table.concat(map,'\n')..'\n');write(stage..'/updated-at',os.date('%Y-%m-%d %H:%M:%S'))
fs.unlink(stage..'/url.tmp')
assert(os.execute('lua '..q(app..'/scripts/libs/converter-rules-history.lua')..' '..q(app)..' commit '..q(stage)..' >/dev/null')==0,'无法启用新转换规则，原规则保留')
print('本地转换模板与规则已更新；原目录保留作备份。')
