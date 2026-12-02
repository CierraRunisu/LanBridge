local U={};U.j=require('cjson');U.fs=require('nixio.fs')
function U.read(p)local f=io.open(p,'rb');if not f then return ''end;local s=f:read('*a');f:close();return s end
function U.mkdir(p)if not U.fs.access(p)then assert(U.fs.mkdir(p,'700'),'无法创建目录：'..p)end end
function U.write(p,s)
 local temp=p..'.new'
 local f=assert(io.open(temp,'wb'))
 local written,write_error=f:write(s)
 local closed,close_error=f:close()
 if not written or not closed then
  U.fs.unlink(temp)
  error(write_error or close_error or '写入文件失败')
 end
 U.fs.chmod(temp,'600')
 assert(U.fs.rename(temp,p))
end
function U.load(p,d)local s=U.read(p);if s==''then return d end;return U.j.decode(s)end
function U.save(p,d)U.write(p,U.j.encode(d))end
function U.conf(p)local d={};for k,v in U.read(p):gmatch("([%w_]+)='([^\r\n]*)'")do d[k]=v end;return d end
function U.set(p,k,v)assert(k:match('^[%w_]+$')and not v:find("['\r\n]"));local s=U.read(p);local n;s,n=s:gsub(k.."='[^\r\n]*'",function()return k.."='"..v.."'"end);if n==0 then s=s..'\n'..k.."='"..v.."'\n"end;U.write(p,s)end
function U.q(s)return "'"..tostring(s):gsub("'","'\"'\"'").."'"end
function U.exec(s)local p=assert(io.popen(s));local v=p:read('*a');p:close();return v end
function U.token()return tostring(os.time())..'-'..require('nixio').getpid()end
function U.id(s)assert(type(s)=='string'and s:match('^%d+%-%d+$'),'记录编号无效');return s end
function U.remove(p)
 if U.fs.readlink(p)then assert(U.fs.unlink(p));return end
 local st=U.fs.stat(p);if not st then return end
 if st.type=='dir'then for n in U.fs.dir(p)do U.remove(p..'/'..n)end;assert(U.fs.rmdir(p))else assert(U.fs.unlink(p))end
end
function U.walk(p,fn,prefix)
 prefix=prefix or '';if not U.fs.access(p)then return end
 for n in U.fs.dir(p)do local path=p..'/'..n;if not U.fs.readlink(path)then local rel=prefix..n;local st=U.fs.stat(path);if st and st.type=='dir'then U.walk(path,fn,rel..'/')elseif st and st.type=='reg'then fn(rel,path,st)end end end
end
function U.ip(s)
 if type(s)~='string'then return nil end;local a,b=s:match('^([^/]+)/(%d+)$');a=a or s;local out={};local fam=4
 if a:find(':',1,true)then
  fam=6;if a:find('[^%x:]')or a:find(':::')then return nil end
  local l,h=a:match('^(.-)::(.-)$');local function parts(x)if x:sub(1,1)==':'or x:sub(-1)==':'or x:find('::',1,true)then return nil end;local t={};for v in x:gmatch('[^:]+')do if #v>4 then return nil end;t[#t+1]=tonumber(v,16)end;return t end
  if l then local x,y=parts(l),parts(h);if not x or not y or #x+#y>=8 then return nil end;for _,v in ipairs(x)do out[#out+1]=v end;for i=1,8-#x-#y do out[#out+1]=0 end;for _,v in ipairs(y)do out[#out+1]=v end
  else out=parts(a);if not out or #out~=8 or a:sub(1,1)==':'or a:sub(-1)==':'then return nil end end
 else
  for v in(a..'.'):gmatch('(.-)%.')do if not v:match('^%d+$')or #v>3 or tonumber(v)>255 then return nil end;out[#out+1]=tonumber(v)end;if #out~=4 then return nil end
 end
 local bits=b and tonumber(b)or(fam==4 and 32 or 128);if bits>(fam==4 and 32 or 128)then return nil end;return out,bits,fam
end
function U.cidr(ip,net)local a,_,f=U.ip(ip);local b,bits,g=U.ip(net);if not a or not b or f~=g then return false end;local width=f==4 and 8 or 16;for i=1,#a do local n=math.min(width,bits);if n>0 and math.floor(a[i]/2^(width-n))~=math.floor(b[i]/2^(width-n))then return false end;bits=bits-n;if bits<=0 then return true end end;return true end
function U.ports(s,p)if not s or s==''then return true end;for v in s:gmatch('[^,]+')do local a,b=v:match('^(%d+)%-(%d+)$');a=tonumber(a or v);b=tonumber(b)or a;if a and p>=a and p<=b then return true end end;return false end
return U
