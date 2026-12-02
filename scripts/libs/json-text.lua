local json = require('cjson')
local field = arg[1] or 'content'
local result = {ok=field ~= 'error'}
result[field] = io.read('*a')
io.write(json.encode(result))
