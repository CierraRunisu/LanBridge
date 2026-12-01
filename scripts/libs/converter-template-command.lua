local root,action,id=arg[1],arg[2],arg[3] or ''
local json=require('cjson')
local M=dofile(root..'/scripts/libs/converter-templates.lua')
local ok,result=pcall(function()
    local input
    if action=='save' or action=='validate' then
        input=json.decode(io.read('*a'))
        assert(type(input)=='table','模板表单无效')
    end
    return M.manage(action,id,input)
end)
io.write(json.encode(ok and result or {ok=false,error=tostring(result)}))
if not ok then os.exit(1) end
