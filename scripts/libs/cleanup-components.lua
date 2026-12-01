local root,job=arg[1],arg[2];local U=dofile(root..'/scripts/libs/webops-util.lua');local A=dofile(root..'/scripts/libs/architecture.lua');local host=A.host()
local paths={root..'/downloads/incompatible',root..'/bin/incompatible'}
for _,dir in ipairs(paths)do if U.fs.access(dir)then U.remove(dir)end end
for _,dir in ipairs({root..'/bin',job})do if U.fs.access(dir)then U.walk(dir,function(rel,p)if A.elf(p)and A.elf(p)~=host then U.fs.unlink(p)end end)end end

for _,arch in ipairs({'arm64','amd64'})do if arch~=host and U.fs.access(root..'/runtime/'..arch)then U.remove(root..'/runtime/'..arch)end end
