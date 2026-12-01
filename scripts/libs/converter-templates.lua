local root=arg[1]
local U=dofile(root..'/scripts/libs/webops-util.lua')
local P=dofile(root..'/scripts/libs/paths.lua')
local M={}
local store=root..'/configs/converter-templates'

function M.valid(id)
    return type(id)=='string' and id:match('^user%-%d+%-%d+%.ini$')
end

local function path(id)
    assert(M.valid(id),'模板编号无效')
    return store..'/'..id..'.json'
end

function M.get(id)
    return U.load(path(id),nil)
end

function M.list()
    local result={}
    if U.fs.access(store) then
        for name in U.fs.dir(store) do
            local id=name:match('^(.*)%.json$')
            if M.valid(id) then
                local ok,d=pcall(M.get,id)
                if ok and type(d)=='table' and type(d.label)=='string' then
                    result[#result+1]={file=id,label=d.label,custom=true}
                end
            end
        end
    end
    return result
end

local function referenced(id)
    if U.conf(root..'/configs/lanbridge.conf').converter_template==id and
       U.fs.access(root..'/configs/mihomo/converted.yaml') then return true end
    local profiles=root..'/configs/mihomo/profiles'
    if not U.fs.access(profiles) then return false end
    for item in U.fs.dir(profiles) do
        if item=='p0' or item:match('^p%d+%-%d+$') then
            local d=U.load(profiles..'/'..item..'/meta.json',{})
            if d.template==id then return true end
        end
    end
    return false
end

function M.validate(text)
    assert(type(text)=='string' and #text<=131072,'INI 模板不能超过 128 KiB')
    text=text:gsub('^\239\187\191',''):gsub('\r\n','\n')
    assert(not text:find('[%z\1-\8\11-\31\127]'),'模板含不支持的控制字符，请使用 UTF-8 INI')
    local folder=P.rules(root)..'/current'
    local urls,hashes,aliases={},{},{}
    for hash,url in U.read(folder..'/resources.tsv'):gmatch('(%x+)\t([^\r\n]+)') do
        if #hash==32 and U.fs.access(folder..'/resources/'..hash,'r') then
            urls[url]=hash
            hashes[hash]=true
            local tree=url:match('^https://raw%.githubusercontent%.com/ACL4SSR/ACL4SSR/[^/]+/(Clash/.+)$')
            if tree then aliases['rules/ACL4SSR/'..tree]=hash end
        end
    end
    local out,groups,targets={}, {}, {}
    local section,num=false,0
    for line in (text..'\n'):gmatch('(.-)\n') do
        num=num+1
        local value=line:match('^%s*(.-)%s*$')
        local function require_line(test,msg) assert(test,'第 '..num..' 行：'..msg) end
        if value=='[custom]' then
            require_line(not section,'只允许一个 [custom] 段')
            section=true
            out[#out+1]='[custom]'
        elseif value~='' and not value:match('^[#;]') then
            local key,body=value:match('^([a-z_]+)%s*=%s*(.+)$')
            require_line(section and key and not body:find('!!',1,true),'仅支持 [custom] 段内的规则和策略组，不支持导入或脚本')
            if key=='ruleset' then
                local target,ref=body:match('^([^,]+),%s*(.+)$')
                require_line(target and ref,'规则需填写策略组和规则内容')
                target=target:match('^%s*(.-)%s*$')
                if ref:sub(1,2)=='[]' then
                    local rule=ref:match('^%[%]([A-Z0-9-]+)')
                    local inline={FINAL=true,MATCH=true,DOMAIN=true,['DOMAIN-SUFFIX']=true,['DOMAIN-KEYWORD']=true,
                                  ['IP-CIDR']=true,['IP-CIDR6']=true,GEOIP=true,GEOSITE=true,['DST-PORT']=true,
                                  ['SRC-IP-CIDR']=true,['IP-ASN']=true,NETWORK=true}
                    require_line(inline[rule] and not ref:find('://',1,true),'内联规则类型无效')
                else
                    local hash=ref:match('^http://127%.0%.0%.1:25500/resources/(%x+)$')
                    hash=(hashes[hash] and hash) or urls[ref] or aliases[ref]
                    require_line(hash,'规则资源未收录在本地，请先更新规则资源，或改用内联规则')
                    ref='http://127.0.0.1:25500/resources/'..hash
                end
                targets[target]=true
                body=target..','..ref
            elseif key=='custom_proxy_group' then
                local group,mode=body:match('^([^`]+)`([a-z-]+)`')
                local modes={select=true,['url-test']=true,fallback=true,['load-balance']=true,relay=true}
                require_line(group and modes[mode] and not groups[group],'策略组名称重复或类型不支持')
                groups[group]=true
            elseif key=='enable_rule_generator' or key=='overwrite_original_rules' then
                require_line(body=='true' or body=='false','此项只能填 true 或 false')
            else
                require_line(false,'不支持该模板选项')
            end
            out[#out+1]=key..'='..body
        end
    end
    assert(section and next(targets),'模板须包含 [custom] 和至少一条 ruleset')
    for target in pairs(targets) do
        assert(groups[target] or target=='DIRECT' or target=='REJECT' or target=='REJECT-DROP',
               '规则引用了未定义的策略组：'..target)
    end
    return table.concat(out,'\n')..'\n'
end

function M.manage(action,id,input)
    if action=='get' then
        local record=assert(M.get(id),'自定义模板不存在')
        return {ok=true,label=record.label,content=record.content}
    end
    if action=='delete' then
        assert(M.get(id),'自定义模板不存在')
        assert(not referenced(id),'该模板仍被配置使用，请先切换或删除引用它的配置')
        assert(U.fs.unlink(path(id)),'删除模板失败')
        return {ok=true,msg='自定义模板已删除'}
    end
    assert(action=='validate' or action=='save','未知模板操作')
    local label=input.label
    assert(type(label)=='string' and #label<=120 and label:find('%S') and not label:find('%c'),'请填写有效的模板名称')
    if id~='' then assert(M.get(id),'自定义模板不存在') end
    local checked=M.validate(input.content)
    local dir=U.exec('mktemp -d /tmp/lb-template-input.XXXXXX'):match('^(%S+)')
    assert(dir,'无法创建模板校验目录')
    local ok,err=pcall(function()
        U.write(dir..'/template.ini',checked)
        local command='/bin/sh '..U.q(root..'/scripts/libs/converter-template-check.sh')..
                      ' <'..U.q(dir..'/template.ini')..' >'..U.q(dir..'/log')..' 2>&1'
        if os.execute(command)~=0 then
            error('试转换未通过：'..U.read(dir..'/log'):sub(1,900),0)
        end
    end)
    U.remove(dir)
    if not ok then error(err,0) end
    if action=='validate' then return {ok=true,msg='INI 格式、试转换和 Mihomo 配置均已通过校验'} end
    U.mkdir(store)
    if id=='' then id='user-'..U.token()..'.ini' end
    U.save(path(id),{label=label,content=input.content})
    return {ok=true,id=id,msg='自定义模板已校验并保存'}
end

return M
