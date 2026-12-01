local unistd = require('posix.unistd')
local uid = assert(tonumber(arg[1]))
assert(uid==61256 or uid==61257, 'invalid dnsproxy user')
assert(unistd.setpid('g',uid))
assert(unistd.setpid('u',uid))
local binary = arg[2]
local args = {}
for i=3,#arg do args[#args+1] = arg[i] end
local ok, err = unistd.exec(binary,args)
if not ok then error(err,0) end
