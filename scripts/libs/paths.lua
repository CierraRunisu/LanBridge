local fs=require('nixio.fs');local P={}
local function read(p)local f=io.open(p,'r');if not f then return ''end;local s=f:read('*a');f:close();return s end
local function cfg(r,k)return ('\n'..read(r..'/configs/lanbridge.conf')):match("\n"..k.."='([^'\r\n]*)'")end
function P.rules(r)local p=cfg(r,'converter_rules_dir');if p and p~=''and p~='auto'then return p end;if fs.access(r..'/subconverter-local')then return r..'/subconverter-local'end;return r:match('^(.*)/')..'/subconverter-local'end
function P.converter(r)local p=cfg(r,'converter_dir');if p and p~=''and p~='auto'then return p end;if fs.access(r..'/subconverter')then return r..'/subconverter'end;return r:match('^(.*)/')..'/subconverter'end
function P.host(r)
 local p=cfg(r,'web_bind_ip');if not p or p==''or p=='auto'then local f=io.popen('uci -q get network.lan.ipaddr 2>/dev/null');p=f and f:read('*a')or'';if f then f:close()end;p=p:match('^([%d.]+)')end
 if not p or not p:match('^%d+%.%d+%.%d+%.%d+$')then return '127.0.0.1'end;local n=0;for v in p:gmatch('%d+')do if tonumber(v)>255 then return '127.0.0.1'end;n=n+1 end;return n==4 and p or'127.0.0.1'
end
function P.port(r)local n=tonumber(cfg(r,'controller_port'));return n and n>=1024 and n<=65535 and n or 19090 end
function P.controller(r)return 'http://'..P.host(r)..':'..P.port(r)end
return P
