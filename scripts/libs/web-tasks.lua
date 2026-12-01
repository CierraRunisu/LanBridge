local root,cmd,id=arg[1],arg[2],arg[3];local U=dofile(root..'/scripts/libs/webops-util.lua');local path=root..'/configs/web-tasks.json';local state=root..'/maintenance/tasks';U.mkdir(root..'/maintenance');U.mkdir(state)
local kinds={subscriptions='订阅过滤与预览',conversion='刷新当前Mihomo配置',geoip='GeoIP更新',geosite='GeoSite更新',cn='大陆IP名单更新',converter='本地转换模板与规则更新',backup='配置备份'}
local function defaults()local cfg=U.conf(root..'/configs/lanbridge.conf');local a={};local any=false;for n in U.fs.dir(root..'/configs/subs')do if n:match('^s%d+%.conf$')then any=true end end
 for _,k in ipairs({'subscriptions','conversion','geoip','geosite','cn','converter','backup'})do a[#a+1]={id='t'..tostring(#a+1),kind=k,name=kinds[k],enabled=(k=='subscriptions'and any)or(k=='conversion'and U.read(root..'/configs/mihomo/source-links.txt')~='')or false,mode='interval',hours=(k=='subscriptions'or k=='conversion')and(tonumber(cfg.sub_update_interval)or 12)or 168,time='04:30',weekday=0,retries=1}end;return a end
local function all()local d=U.load(path,nil);if not d then d=defaults();U.save(path,d)end;return d end
local function nexttime(t,now)
 if t.mode=='interval'then return now+t.hours*3600 end
 local h,m=t.time:match('^(%d%d):(%d%d)$');local d=os.date('*t',now);d.hour=tonumber(h);d.min=tonumber(m);d.sec=0;d.isdst=nil;local n=os.time(d);if n<=now then d.day=d.day+1;n=os.time(d)end
 if t.mode=='weekly'then while os.date('*t',n).wday-1~=t.weekday do d.day=d.day+1;n=os.time(d)end end;return n
end
local function find(a,x)for _,v in ipairs(a)do if v.id==x then return v end end;error('任务不存在')end
local function running(t)
 for _,path in ipairs({state..'/'..t.id..'.lock/pid',state..'/'..t.id..'.worker.pid'})do
  local pid=U.read(path):match('^(%d+)');if pid then local cmdline=U.read('/proc/'..pid..'/cmdline'):gsub('%z',' ');if cmdline:find(root..'/scripts/libs/web-task.sh '..t.id..' ',1,true)then return true end end
 end;return false
end
local function status(t)return U.load(state..'/'..t.id..'.json',{})end
local function run()
 local a=all()
 if cmd=='get'then for _,t in ipairs(a)do t.status=status(t);t.next=t.status.next or nexttime(t,os.time());t.running=running(t);if t.status.result=='running'and not t.running then t.status.result='interrupted'end end;return {ok=true,items=a,kinds=kinds,timezone=os.date('%Z'),server_time=os.date('%Y-%m-%d %H:%M:%S'),note='系统看门狗、Xray自动切换和日志清理由系统维护；此处管理订阅、数据和备份任务。'}
 elseif cmd=='save'or cmd=='save_one'then
  local d=U.j.decode(io.read('*a'));if cmd=='save_one'then assert(type(d)=='table'and d.id==id,'任务编号不匹配');local found=false;for i,t in ipairs(a)do if t.id==id then a[i]=d;found=true;break end end;if not found then a[#a+1]=d end;d=a end;assert(type(d)=='table'and #d<=30,'任务最多30条');local seen={};local pending_states={}
  for _,t in ipairs(d)do assert(type(t.id)=='string'and t.id:match('^t%d+$')and not seen[t.id],'任务编号无效');seen[t.id]=true;assert(kinds[t.kind],'任务类型无效');assert(type(t.name)=='string'and #t.name>0 and #t.name<180 and not t.name:find('%c'),'任务名无效');assert(t.mode=='interval'or t.mode=='daily'or t.mode=='weekly','周期无效');t.hours=tonumber(t.hours)or 12;assert(t.hours>=1 and t.hours<=720 and t.hours%1==0,'间隔为1–720小时');local h,m=(t.time or''):match('^(%d%d):(%d%d)$');assert(h and tonumber(h)<24 and tonumber(m)<60,'时间无效');t.weekday=tonumber(t.weekday)or 0;assert(t.weekday>=0 and t.weekday<=6 and t.weekday%1==0,'星期无效');t.retries=tonumber(t.retries)or 0;assert(t.retries>=0 and t.retries<=2 and t.retries%1==0,'重试次数为0–2');t.enabled=t.enabled==true;t.status=nil;t.next=nil;t.running=nil
  if cmd=='save'or t.id==id then
   local old;for _,v in ipairs(U.load(path,{}))do if v.id==t.id then old=v;break end end
   local st=status(t);local changed=not old;for _,k in ipairs({'kind','mode','hours','time','weekday','enabled'})do if old and tostring(old[k])~=tostring(t[k])then changed=true end end
   if not old or old.kind~=t.kind then st={}end
   if changed or not st.next then st.next=nexttime(t,os.time());pending_states[t.id]=st end
  end
  end;U.save(path,d);for key,st in pairs(pending_states)do U.save(state..'/'..key..'.json',st)end;return {ok=true,msg='任务已保存，按路由器时间运行'}
 elseif cmd=='due'then local now=os.time();for _,t in ipairs(a)do if t.enabled then local s=status(t);if not s.next then s.next=nexttime(t,now);U.save(state..'/'..t.id..'.json',s)elseif s.next<=now then print(t.id)end end end;return
 elseif cmd=='describe'then local t=find(a,id);print(t.kind..'|'..t.retries);return
 elseif cmd=='worker_active'then os.exit(running(find(a,id))and 0 or 1)
 elseif cmd=='start'then local t=find(a,id);assert(arg[4]~='scheduled'or t.enabled,'自动任务已停用，本次不执行');local s=status(t);s.last=os.time();s.next=nexttime(t,os.time());s.result='running';U.save(state..'/'..t.id..'.json',s);print(t.kind..'|'..t.retries);return
 elseif cmd=='finish'then local t=find(a,id);local s=status(t);s.result=arg[4]=='0'and'success'or'failed';s.finished=os.time();s.code=arg[4];if s.result=='success'then s.last_success=s.finished end;U.save(state..'/'..t.id..'.json',s);return {ok=true}
 elseif cmd=='log'then find(a,id);return {ok=true,log=U.read(state..'/'..id..'.log'):sub(-12000)}
 end;error('未知操作')
end
local ok,d=pcall(run);if not ok then io.write(U.j.encode({ok=false,error=tostring(d)}));os.exit(1)end;if d then io.write(U.j.encode(d))end
