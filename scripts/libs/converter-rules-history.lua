local root, action, candidate=arg[1],arg[2],arg[3]
local U=dofile(root..'/scripts/libs/webops-util.lua')
local base=dofile(root..'/scripts/libs/paths.lua').rules(root)
local fs=U.fs

local function version(path)
    if not path or path=='' then return nil end
    if path:sub(1,1)~='/' then path=base..'/'..path end
    local name=path:match('([^/]+)$')
    if not name or path~=base..'/'..name or not name:match('^[%w_.-]+$') or name=='.' or name=='..' then return nil end
    if fs.readlink(path) or not fs.access(path..'/templates.list') or not fs.access(path..'/resources.tsv') then return nil end
    return path
end

local function history()
    local current=version(fs.readlink(base..'/current'))
    local previous=version(fs.readlink(base..'/previous'))
    local versions={}
    for name in fs.dir(base) do
        local path=name:match('^set%.') and version(name)
        if path then versions[#versions+1]={path=path,time=fs.stat(path).mtime} end
    end
    table.sort(versions,function(a,b) return a.time==b.time and a.path>b.path or a.time>b.time end)
    if not previous or previous==current then
        previous=nil
        for _,entry in ipairs(versions) do if entry.path~=current then previous=entry.path;break end end
    end
    return current,previous,versions
end

local function link(name,path)
    local tmp=base..'/'..name..'.new-'..U.token()
    assert(fs.symlink(path,tmp))
    if not fs.rename(tmp,base..'/'..name) then fs.unlink(tmp);error('无法切换本地规则版本') end
end

local function run()
    local current,previous,versions=history()
    if action=='status' then
        if not current then return {rollback=false,size=0,templates=0,resources=0,revision=''} end
        local function lines(path)
            local count=0
            for _ in U.read(current..'/'..path):gmatch('[^\r\n]+') do count=count+1 end
            return count
        end
        local size=0
        U.walk(current,function(_,_,st) size=size+st.size end)
        return {rollback=previous~=nil,size=size,templates=lines('templates.list'),
                resources=lines('resources.tsv'),revision=current:match('([^/]+)$')}
    end
    local target=action=='rollback' and previous or (action=='commit' and version(candidate))
    assert(current and target and target~=current,'没有可切换的规则版本')
    link('previous',current)
    link('current',target)
    if action=='commit' then
        local retained=0
        for _,entry in ipairs(versions) do
            if entry.path~=target and entry.path~=current and entry.path:match('/set%.lanbridge%-%d+%-%d+$') then
                retained=retained+1
                if retained>1 then pcall(U.remove,entry.path) end
            end
        end
    end
    return {rollback=true}
end

local ok,result=pcall(run)
if not ok then io.stderr:write(tostring(result),'\n');os.exit(1) end
io.write(U.j.encode(result))
