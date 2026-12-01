local json = require('cjson')
local kind, mode, folder, tag = arg[1], arg[2], arg[3], arg[4]
local raw = io.read('*a')
local repo = ({xray='XTLS/Xray-core', mihomo='MetaCubeX/mihomo',subconverter='Aethersailor/SubConverter-Extended'})[kind]

local function fail(message)
    io.stderr:write(message..'\n')
    os.exit(1)
end

local function valid_tag(value)
    return type(value)=='string' and value:match('^[%w_.-]+$') and value~='.' and value~='..'
end

if not repo then fail('内核类型无效') end
if mode=='feed' then
    local first = raw:match('<entry>(.-)</entry>') or ''
    local release = first:match('<id>[%w%p]+/([%w_.-]+)</id>')
    if not valid_tag(release) then fail('官方发布源没有可用版本') end
    io.write(release)
    return
end

local host = assert(io.popen('uname -m'))
local cpu = host:read('*a'):match('(%S+)')
host:close()
local arch = ({aarch64='arm64', arm64='arm64', x86_64='amd64', amd64='amd64'})[cpu]
if not arch then fail('此架构暂不支持在线核心更新') end

local release, assets
if mode=='api' then
    local ok, data = pcall(json.decode, raw)
    if not ok or type(data)~='table' then fail('官方发布信息解析失败') end
    for _, item in ipairs(data) do
        if item.draft==false and valid_tag(item.tag_name) and type(item.published_at)=='string'
            and (not release or item.published_at>release.published_at) then
            release = item
        end
    end
    if not release then fail('未找到已发布版本') end
    tag, assets = release.tag_name, release.assets
elseif mode=='assets' and valid_tag(tag) then
    assets = {}
    local prefix = '/'..repo..'/releases/download/'..tag..'/'
    for row in raw:gmatch('<li[%s>].-</li>') do
        local href = row:match('href="([^"]+)"')
        local digest = row:match('sha256:%x+')
        if href and href:sub(1,#prefix)==prefix then
            assets[#assets+1] = {name=href:sub(#prefix+1), browser_download_url='https://github.com'..href, digest=digest}
        end
    end
else
    fail('官方发布信息来源无效')
end

local stem = 'mihomo-linux-'..(arch=='arm64' and 'arm64' or 'amd64-compatible')..'-'
local expected = kind=='xray' and (arch=='arm64' and 'Xray-linux-arm64-v8a.zip' or 'Xray-linux-64.zip') or (stem..tag..'.gz')
if kind=='subconverter' then expected='SubConverter-Extended-'..tag..'-linux-'..arch..'.tar.gz' end
local asset, build
for _, item in ipairs(assets or {}) do
    local name = item.name
    local alpha = kind=='mihomo' and tag=='Prerelease-Alpha' and type(name)=='string'
        and name:sub(1,#stem)==stem and name:sub(#stem+1):match('^(alpha%-%x+)%.gz$')
    if name==expected or alpha then asset, build = item, alpha;break end
end
if not asset then fail('最新发布没有匹配的 '..arch..' 内核') end

local url = 'https://github.com/'..repo..'/releases/download/'..tag..'/'..asset.name
if asset.browser_download_url~=url then fail('发布文件地址不属于官方版本') end
local digest = type(asset.digest)=='string' and asset.digest:match('^sha256:(%x+)$')
if not digest or #digest~=64 then fail('官方发布文件缺少有效 SHA256') end

for name, value in pairs({tag=tag, url=url, sha256=digest:lower(), asset=asset.name}) do
    local file = assert(io.open(folder..'/release.'..name,'w'))
    assert(file:write(value))
    assert(file:close())
end
io.write(build or tag)
