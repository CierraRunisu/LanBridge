local root,dir,rules=arg[1],arg[2],arg[3];local port=tonumber(arg[4]) or 25500;assert(port>=1024 and port<=65535);local U=dofile(root..'/scripts/libs/webops-util.lua');local s=U.read(dir..'/base/pref.example.toml');assert(s~='','转换器默认配置缺失')
local function value(section,key,v)
 local start=s:find('['..section..']',1,true);assert(start,'缺少配置段：'..section);local after=s:find('\n[',start+1,true)or(#s+1);local part=s:sub(start,after-1);local n;part,n=part:gsub('\n'..key..'%s*=[^\n]*','\n'..key..' = '..v,1);if n==0 then part=part..'\n'..key..' = '..v..'\n'end;s=s:sub(1,start-1)..part..s:sub(after)
end
local function q(v)return U.j.encode(v):gsub(string.char(92)..'/','/')end
value('server','listen','"127.0.0.1"');value('server','port',tostring(port));value('server','serve_file_root',q(rules));value('common','default_url','[]');value('common','insert_url','[]');value('common','enable_insert','false');value('common','base_path',q(dir..'/base'));value('common','default_external_config',q(rules..'/ACL4SSR_WithGFW.ini'))
for _,k in ipairs({'proxy_config','proxy_ruleset','proxy_subscription'})do value('common',k,'"NONE"')end
value('advanced','log_level','"warning"');value('advanced','max_server_threads','8');value('advanced','max_concurrent_threads','4');value('advanced','request_deadline_ms','120000');U.write(dir..'/base/lanbridge.toml',s)
