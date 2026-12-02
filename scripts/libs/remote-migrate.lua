-- Read the local fusion database in one SQLite snapshot. No writes to 3x-ui.
local root, path = ...
local U=dofile(root..'/scripts/libs/webops-util.lua')
local queries={
    groups='SELECT * FROM client_groups ORDER BY id',
    traffic='SELECT * FROM client_traffics ORDER BY id',
    global='SELECT * FROM client_global_traffics',
    clients='SELECT * FROM clients ORDER BY id',
    inbounds='SELECT * FROM inbounds ORDER BY id',
    bindings=[[SELECT ci.client_id || '-' || ci.inbound_id AS binding_id,ci.inbound_id,ci.flow_override,c.* FROM client_inbounds ci
               JOIN clients c ON c.id=ci.client_id ORDER BY ci.inbound_id,ci.client_id]]
}
local ok_sql,s=pcall(require,'lsqlite3')
local db, snapshot
if ok_sql then
    db=assert(s.open(path,s.OPEN_READONLY),'无法只读打开融合版数据库')
    db:busy_timeout(1500)
    assert(db:exec('BEGIN')==s.OK,'不能建立融合版数据库只读快照')
else
    -- Some builds only have the SQLite CLI. A single read-only process and
    -- transaction still give every query the same WAL-aware snapshot.
    local sql={'.timeout 1500','BEGIN;'}
    for key,query in pairs(queries) do
        sql[#sql+1]='.print LB_ROWSET_'..key
        sql[#sql+1]=query..';'
    end
    sql[#sql+1]='COMMIT;'
    sql[#sql+1]='.print LB_ROWSET_complete'
    local tool=U.fs.access(root..'/bin/sqlite3','x') and U.q(root..'/bin/sqlite3') or 'sqlite3'
    local script=table.concat(sql,'\n')..'\n'
    local output=U.exec('printf '..U.q('%s')..' '..U.q(script)..' | '..tool..' -batch -init /dev/null -bail -readonly -json '..U.q(path)..' 2>/dev/null')
    assert(output:match('\nLB_ROWSET_complete%s*$'),'只读读取融合版数据库失败；请检查 SQLite（lsqlite3 或支持 -json 的 sqlite3）及 3.12 数据库结构')
    snapshot={}
    local key, lines=nil,{}
    for line in output:gmatch('[^\r\n]+') do
        local new=line:match('^LB_ROWSET_(%w+)$')
        if new then
            if key then
                assert(queries[key] and not snapshot[key],'融合版数据库读取不完整')
                snapshot[key]=#lines==0 and {} or U.j.decode(table.concat(lines,'\n'))
            end
            key,lines=new,{}
        else lines[#lines+1]=line end
    end
end
local function rows(key, fn)
    if snapshot then
        for _,r in ipairs(assert(snapshot[key],'融合版数据库读取不完整')) do
            for k,v in pairs(r) do if v==U.j.null then r[k]=nil end end
            fn(r)
        end
        return
    end
    local stmt=assert(db:prepare(queries[key]),'融合版数据库结构与 3x-ui 3.12 不兼容')
    local ok,err=pcall(function()
        while true do
            local state=stmt:step()
            if state==s.DONE then return end
            assert(state==s.ROW,'读取融合版数据库失败')
            fn(stmt:get_named_values())
        end
    end)
    stmt:finalize()
    assert(ok,err)
end
local function text(v)
    return type(v)=='string' and v or ''
end
local function reset_enabled(v)
    return type(v)=='string' and v~='' and v~='never'
end
local function decode(v)
    if v==nil or v=='' then return {} end
    local ok,result=pcall(U.j.decode,v)
    assert(ok and type(result)=='table','融合版数据库包含无效的 JSON 字段')
    return result
end
local function read()
    local out={accounts={},groups={},users={},records={},issues={},warnings={}}
    local groups,traffic,global,entries={},{},{},{}
    rows('groups',function(r)
        local id='g3x-'..r.id
        groups[r.name]=id
        out.groups[#out.groups+1]={id=id,name=r.name,note=text(r.remark)}
    end)
    rows('traffic',function(r)
        assert(r.email and not traffic[r.email],'融合版客户端流量记录存在重复或缺少邮箱')
        traffic[r.email]=r
    end)
    rows('global',function(r)
        if r.email and r.email~='' then
            local a=global[r.email] or {up=0,down=0}
            a.up=math.max(a.up,r.up or 0);a.down=math.max(a.down,r.down or 0);global[r.email]=a
        end
    end)
    rows('clients',function(r)
        local t=traffic[r.email] or {}
        local group=groups[r.group_name]
        local name='客户端 # '..r.id
        local function issue(msg) out.issues[#out.issues+1]=name..'：'..msg end
        if t.enable==0 and r.enable~=0 then out.warnings[#out.warnings+1]=name..'：以实际流量记录中的停用状态为准' end
        if reset_enabled(r.traffic_reset) or (r.reset or 0)~=0 or (r.reset_max or 0)~=0 then issue('有自动重置或续期策略，须人工处理') end
        if (r.limit_ip or 0)>0 or (r.limit_hwid or 0)>0 then issue('存在 IP / 设备数量限制，须人工处理') end
        if text(r.reverse)~='' or text(r.ad_tag)~='' then issue('存在额外的客户端行为，须人工处理') end
        local expiry=t.expiry_time and t.expiry_time~=0 and t.expiry_time or r.expiry_time or 0
        if expiry<0 then issue('使用首次连接后开始计时的到期策略，须人工处理') end
        local imported={id='a3x-'..r.id,name=r.email,enabled=r.enable~=0 and t.enable~=0,note=text(r.comment),
            expires=math.ceil(math.max(0,expiry)/1000),quota=t.total and t.total~=0 and t.total or r.total_gb or 0,
            imported_up=(t.up or 0),imported_down=(t.down or 0),groups=group and {group} or {}}
        if global[r.email] then
            -- The central aggregate can overlap the local row. Never sum the two views.
            if global[r.email].up>imported.imported_up or global[r.email].down>imported.imported_down then
                issue('全局流量大于本地流量，须核对迁移口径')
            end
        end
        if text(r.group_name)~='' and not group then issue('引用的分组在数据库中不存在') end
        if text(r.sub_id)~='' then out.has_legacy_subscriptions=true end
        out.users[r.email]=imported
        out.accounts[#out.accounts+1]=imported
    end)
    rows('inbounds',function(r)
        if r.node_id and r.node_id~=0 then
            out.issues[#out.issues+1]='入站 # '..r.id..'：是远端节点入站，不能在本路由器重建'
            return
        end
        local e={id=r.id,tag=r.tag,name=r.remark,port=r.port,enabled=r.enable~=0,protocol=r.protocol,
            listen=text(r.listen),settings=decode(r.settings),streamSettings=decode(r.stream_settings),sniffing=decode(r.sniffing),
            quota=r.total or 0,expires=r.expiry_time or 0,up=r.up or 0,down=r.down or 0,bindings={},
            reset=reset_enabled(r.traffic_reset),exclude_from_sub=r.exclude_from_sub==1}
        entries[r.id]=e
        out.records[#out.records+1]=e
    end)
    rows('bindings',function(r)
        local e=entries[r.inbound_id]
        if e then e.bindings[#e.bindings+1]=r end
    end)
    return out
end
local ok,result=pcall(read)
if db then db:close() end
assert(ok,result)
return result
