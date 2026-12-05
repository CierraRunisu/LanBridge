local root,cmd=arg[1],arg[2];local U=dofile(root..'/scripts/libs/webops-util.lua');local A={}
function A.host()local p=io.popen('uname -m');local raw=p:read('*a'):match('(%S+)');p:close();local map={aarch64='arm64',arm64='arm64',x86_64='amd64',amd64='amd64',armv7l='armv7',armv6l='armv6',mips='mips',mipsel='mipsle'};return map[raw]or raw,raw end
function A.elf(path)local f=io.open(path,'rb');if not f then return nil end;local s=f:read(20);f:close();if not s or #s<20 or s:sub(1,4)~='\127ELF'then return nil end;local a,b=s:byte(19,20);local m=s:byte(6)==2 and(a*256+b)or(a+b*256);if m==183 then return'arm64'elseif m==62 then return'amd64'elseif m==40 then return'armv7'elseif m==8 then return s:byte(6)==2 and'mips'or'mipsle'elseif m==3 then return'386'end;return'unknown'end
function A.available(path)local h=A.host();return U.fs.access(path,'x')and A.elf(path)==h end
if not(cmd and (arg[0]or''):match('/architecture%.lua$'))then return A end
if cmd=='host'then local h=A.host();io.write(h);return end
if cmd=='check'then os.exit(A.available(arg[3])and 0 or 1)end
local arch,raw=A.host();local p=dofile(root..'/scripts/libs/paths.lua');local paths={xray=root..'/bin/xray',mihomo=root..'/bin/mihomo',dnsproxy=root..'/bin/dnsproxy',mosdns=root..'/bin/mosdns',yq=root..'/bin/yq',subconverter=p.converter(root)..'/subconverter'};local a={}
for _,name in ipairs({'xray','mihomo','dnsproxy','mosdns','yq','subconverter'})do local path=paths[name];local s=U.fs.stat(path);a[#a+1]={name=name,installed=s~=nil,arch=A.elf(path),matching=A.available(path),size=s and s.size or 0}end
io.write(U.j.encode({ok=true,arch=arch,machine=raw,supported=arch=='arm64'or arch=='amd64',components=a}))
