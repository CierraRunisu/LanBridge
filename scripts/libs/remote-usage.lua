local root, command = arg[1],arg[2]
local U=dofile(root..'/scripts/libs/webops-util.lua')
local encode=dofile(root..'/scripts/libs/remote-json.lua')
local A=dofile(root..'/scripts/libs/remote-accounts.lua')
local path=root..'/configs/remote-usage.json'
local tmp=os.getenv('LB_TMPDIR') or '/tmp/LanBridge'
local function load()
    local v=U.load(path,{})
    v.totals=v.totals or {}
    v.counters=v.counters or {}
    v.inbounds=v.inbounds or {}
    return v
end
local function inbound_summary(settings,snapshot)
    local saved=(snapshot or load()).inbounds
    local result={}
    for _,p in ipairs(settings.inbounds) do
        local local_usage=saved[p.id] or {}
        result[p.id]={up=(local_usage.up or 0)+(p.imported_up or 0),
            down=(local_usage.down or 0)+(p.imported_down or 0),
            sample=local_usage.sample,last_active=local_usage.last_active,up_rate=local_usage.up_rate,down_rate=local_usage.down_rate}
    end
    return result
end
local function totals(v, account)
    local t=v.totals[account.id] or {}
    local up=(t.up or 0)+(t.reset and 0 or account.imported_up or 0)
    local down=(t.down or 0)+(t.reset and 0 or account.imported_down or 0)
    return up,down,t.last_active
end
local function summary(settings,snapshot,now)
    local v=snapshot or load()
    now=now or os.time()
    local out={}
    for _,a in ipairs(settings.accounts or {}) do
        local up,down,active=totals(v,a)
        out[a.id]={up=up,down=down,last_active=active,reason=A.reason(a,up+down,now)}
    end
    return out
end
local function core()
    local cfg=U.conf(root..'/configs/lanbridge.conf')
    local remote=cfg.proxy_engine=='mihomo'
    local pid=U.read(tmp..(remote and '/remote-xray.pid' or '/xray.pid')):match('^(%d+)')
    local config=tmp..(remote and '/remote-xray.json' or '/config.json')
    if not pid or U.fs.readlink('/proc/'..pid..'/exe')~=root..'/bin/xray'
        or not U.read('/proc/'..pid..'/cmdline'):find('\0'..config..'\0',1,true) then return end
    local boot=U.read('/proc/sys/kernel/random/boot_id')
    local start
    local tail=U.read('/proc/'..pid..'/stat'):match('^%d+ %b() (.+)')
    local index=0
    for item in (tail or ''):gmatch('%S+') do
        index=index+1
        if index==20 then start=item;break end
    end
    if not start then return end
    local port=tonumber(cfg.api_port) or 10085
    return boot..pid..':'..start, port,config,pid
end
local function collect()
    local generation,port,config=core()
    if not generation then return end
    local stats=U.exec(U.q(root..'/bin/xray')..' api statsquery --server=127.0.0.1:'..port.." --timeout=2 2>/dev/null")
    local ok,data=pcall(U.j.decode,stats)
    if not ok or type(data)~='table' then return end
    local v=load()
    local same_generation=v.generation==generation
    if not same_generation then v.generation=generation;v.counters={} end
    -- A successful empty sample also establishes the new process baseline.
    local changed=not same_generation
    local now=os.time()
    local elapsed=math.max(1,now-(v.sample_time or now-1))
    for _,stat in ipairs(data.stat or {}) do
        local email, direction=(stat.name or ''):match('^user>>>(lb%-remote%-.+)>>>traffic>>>(%a+)$')
        local account=email and email:match('^lb%-remote%-([A-Za-z0-9_-]+)%.')
        local side=direction=='uplink' and 'up' or direction=='downlink' and 'down' or nil
        if account and side then
            local n=tonumber(stat.value) or 0
            local prev=v.counters[stat.name] or 0
            local delta=n>=prev and n-prev or n
            if delta>0 then
                local entry=v.totals[account] or {}
                entry[side]=(entry[side] or 0)+delta
                if same_generation and n>prev then entry.last_active=now end
                v.totals[account]=entry
                changed=true
            end
            v.counters[stat.name]=n
        else
            local uid,dir=(stat.name or ''):match('^inbound>>>lb%-remote%-in%-([A-Za-z0-9_-]+)>>>traffic>>>(%a+)$')
            if uid and (dir=='uplink' or dir=='downlink') then
                local key=dir=='uplink' and 'up' or 'down'
                local n=tonumber(stat.value) or 0
                local prev=v.counters[stat.name] or 0
                local delta=n>=prev and n-prev or n
                local entry=v.inbounds[uid] or {}
                entry[key]=(entry[key] or 0)+delta
                entry[key..'_rate']=same_generation and n>=prev and math.floor(delta/elapsed) or nil
                entry.sample=now
                if same_generation and n>prev then entry.last_active=now end
                v.inbounds[uid]=entry
                v.counters[stat.name]=n
                changed=true
            end
        end
    end
    if changed then v.sample_time=now;U.write(path,encode(v)) end
    return config
end

local function reset(settings, ids)
    collect()
    local selected={}
    for _,id in ipairs(ids) do selected[A.id(id)]=true end
    local v=load()
    for _,a in ipairs(settings.accounts or {}) do
        if selected[a.id] then
            local previous=v.totals[a.id] or {}
            v.totals[a.id]={up=0,down=0,reset=true,last_active=previous.last_active}
            selected[a.id]=nil
        end
    end
    assert(not next(selected), '部分客户端已不存在')
    U.write(path,encode(v))
end

local M={snapshot=load,summary=summary,inbound_summary=inbound_summary,collect=collect,reset=reset,core=core}
if command=='usage-collect' and (arg[0] or ''):match('/remote%-usage%.lua$') then collect() end
return M
