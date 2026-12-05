-- Extract a named binary from an official release ZIP. Deflate data is wrapped in gzip
-- so the router's existing gunzip can verify CRC and decompress it.
local src,out=arg[1],arg[2];local entry=arg[3]or'xray'
local f=assert(io.open(src,'rb'))
local function le(s,p,n)local v=0;for i=n-1,0,-1 do v=v*256+s:byte(p+i) end;return v end
local size=f:seek('end');f:seek('set',math.max(0,size-65557));local tail=f:read('*a')
local pos
for i=#tail-21,1,-1 do if tail:sub(i,i+3)=='PK\005\006' then pos=i;break end end
assert(pos,'ZIP目录缺失')
local count=le(tail,pos+10,2);local offset=le(tail,pos+16,4)
f:seek('set',offset)
local found
for i=1,count do
 local h=f:read(46);assert(h and h:sub(1,4)=='PK\001\002','ZIP目录损坏')
 local nl,xl,cl=le(h,29,2),le(h,31,2),le(h,33,2)
 local name=f:read(nl);f:seek('cur',xl+cl)
 if name==entry or name:sub(-#entry-1)=='/'..entry then found={method=le(h,11,2),crc=h:sub(17,20),packed=le(h,21,4),raw=h:sub(25,28),offset=le(h,43,4)};break end
end
assert(found,'官方包内未找到'..entry)
assert(found.method==8,'此ZIP压缩方法不受支持')
f:seek('set',found.offset);local h=f:read(30);assert(h:sub(1,4)=='PK\003\004','ZIP数据头无效')
f:seek('cur',le(h,27,2)+le(h,29,2))
local w=assert(io.open(out,'wb'));w:write('\031\139\008\000\000\000\000\000\000\003')
local remain=found.packed
while remain>0 do local data=f:read(math.min(remain,65536));assert(data and #data>0,'ZIP数据不完整');w:write(data);remain=remain-#data end
w:write(found.crc..found.raw);w:close();f:close()
