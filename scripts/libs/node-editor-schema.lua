-- Structured fields supported by LanBridge's Xray outbound generator.
-- Reference: https://xtls.github.io/config/transport.html and /config/outbounds/
local M={}
local function field(key,label,opts)
 opts=opts or{};opts.key='node_'..key;opts.label=label;return opts
end
local when_ss={node_type={'shadowsocks'}}
local when_vmess={node_type={'vmess'}}
local when_tls={node_security={'tls'}}
local when_reality={node_security={'reality'}}
local when_grpc={node_network={'grpc'}}
local when_header={node_network={'tcp'}}
local fingerprints={'chrome','firefox','safari','ios','android','edge','360','qq','random','randomized','randomizednoalpn'}
M.fields={
 field('name','节点名称',{required=true}),
 field('type','协议',{choices={'vless','vmess','trojan','shadowsocks','socks','http'},required=true,labels={shadowsocks='Shadowsocks (SS)',socks='SOCKS'}}),
 field('addr','服务器地址',{required=true,hint='域名、IPv4 或 IPv6，不含端口'}),
 field('port','端口',{kind='number',min=1,max=65535,required=true}),
 field('uuid','用户 ID / UUID',{when={node_type={'vless','vmess'}},required=true,hint='标准 UUID，或服务端约定的 1–30 字节字符串'}),
 field('method','Shadowsocks 加密方式',{when=when_ss,required=true,choices={'aes-128-gcm','aes-256-gcm','chacha20-poly1305','xchacha20-poly1305','2022-blake3-aes-128-gcm','2022-blake3-aes-256-gcm','2022-blake3-chacha20-poly1305'}}),
 field('username','用户名',{when={node_type={'socks','http'}}}),
 field('password','密码',{kind='password',when={node_type={'shadowsocks','trojan','socks','http'}}}),
 field('vmess_security','VMess 加密方式',{when=when_vmess,default='auto',choices={'auto','aes-128-gcm','chacha20-poly1305','none','zero'}}),
 field('alter_id','VMess alterId',{kind='number',when=when_vmess,min=0,max=65535,hint='留空使用 0'}),
 field('network','传输方式',{default='tcp',choices={'tcp','ws','grpc','httpupgrade','xhttp','kcp'},labels={tcp='RAW / TCP',ws='WebSocket',grpc='gRPC',httpupgrade='HTTPUpgrade',xhttp='XHTTP',kcp='mKCP'}}),
 field('security','传输安全',{default='none',choices={'none','tls','reality'},labels={none='无',tls='TLS',reality='REALITY'}}),
 field('flow','VLESS Flow',{when={node_type={'vless'},node_network={'tcp'},node_security={'tls','reality'}},choices={'','xtls-rprx-vision','xtls-rprx-vision-udp443'},labels={['']='不启用'}}),
 field('sni','服务器名称（SNI）',{when={node_security={'tls','reality'}},hint='留空使用服务器地址'}),
 field('alpn','TLS ALPN',{when=when_tls,suggestions={'h2,http/1.1','h2','http/1.1','h3','FromMitM'},hint='可选常用值，多个协议用逗号分隔'}),
 field('fp','TLS / REALITY 指纹',{when={node_security={'tls','reality'}},suggestions=fingerprints,hint='可选常用指纹，或填写 Xray 支持的 uTLS 指纹名'}),
 field('pbk','REALITY 公钥',{when=when_reality,required=true,hint='服务端提供的 43 位 X25519 公钥'}),
 field('sid','REALITY Short ID',{when=when_reality,hint='可留空，或输入偶数个十六进制字符，最多 16 个'}),
 field('spx','REALITY Spider X',{when=when_reality}),
 field('header_type','RAW 请求头',{when=when_header,default='none',choices={'none','http'},labels={none='无',http='HTTP'}}),
 field('path','请求路径',{when={node_network={'tcp','ws','httpupgrade','xhttp'}},hint='留空使用 /'}),
 field('host','HTTP Host',{when={node_network={'tcp','ws','httpupgrade','xhttp'}}}),
 field('early_data','WebSocket Early Data',{kind='number',when={node_network={'ws'}},min=0,max=2147483647}),
 field('service_name','gRPC 服务名',{when=when_grpc}),
 field('grpc_multi','gRPC 模式',{when=when_grpc,default='0',choices={'0','1'},labels={['0']='单流', ['1']='多流'}}),
 field('mode','XHTTP 模式',{when={node_network={'xhttp'}},default='auto',choices={'auto','packet-up','stream-up','stream-one'}})
}

local aliases={
 node_type={ss='shadowsocks',ss2022='shadowsocks',socks5='socks'},
 node_network={raw='tcp',none='tcp',websocket='ws',mkcp='kcp',splithttp='xhttp'},
 node_method={['chacha20-ietf-poly1305']='chacha20-poly1305',['xchacha20-ietf-poly1305']='xchacha20-poly1305',
              aead_aes_128_gcm='aes-128-gcm',aead_aes_256_gcm='aes-256-gcm',
              aead_chacha20_poly1305='chacha20-poly1305',aead_xchacha20_poly1305='xchacha20-poly1305'}
}
local function contains(list,value)
 for _,v in ipairs(list)do if v==value then return true end end
 return false
end
local function visible(f,values)
 for k,allowed in pairs(f.when or{})do
  if not contains(allowed,values[k])then return false end
 end
 return true
end

function M.form(fields)
 local values={}
 for _,f in ipairs(M.fields)do
  local v=fields[f.key] or ''
  if f.choices then v=v:lower() end
  values[f.key]=(aliases[f.key] or{})[v] or (v~='' and v or f.default or '')
 end
 return values
end

function M.validate(values,raw,is_ip)
 for _,f in ipairs(M.fields)do
  local k=f.key;local v=values[k]
  if (raw and k=='node_name') or (not raw and visible(f,values)) then
   if f.required and not v:find('%S') then return k,f.label..'不能为空' end
   if f.choices and not contains(f.choices,v) then
    if k=='node_network' and (v=='h2' or v=='http' or v=='quic')then
     return k,'该旧传输已被 Xray 26 移除，请按服务端配置选择可用传输'
    end
    return k,f.label..'无效，请从下拉列表选择'
   end
   if f.kind=='number' and v~='' then
    local n=tonumber(v)
    if not v:match('^%d+$') or not n or n<f.min or n>f.max then
     return k,f.label..'必须是 '..f.min..'–'..f.max..' 的整数'
    end
   end
  end
 end
 if raw then return end
 if values.node_type=='vless' or values.node_type=='vmess' then
  local id=values.node_uuid
  local hex=id:gsub('-','')
  if #id>30 and (not hex:match('^%x+$') or #hex~=32 or (#id~=32 and not id:match('^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$'))) then
   return 'node_uuid','用户 ID 应为标准 UUID、32 位十六进制 UUID 或 1–30 字节自定义 ID'
  end
 end
 local addr=values.node_addr
 local address=addr:match('^%[([^%]]+)%]$') or addr
 local ip_address=address
 local v6_prefix,v4_tail=address:match('^(.*:)([%d.]+)$')
 if v6_prefix then
  local bytes,_,family=is_ip(v4_tail)
  if family==4 then ip_address=v6_prefix..string.format('%x:%x',bytes[1]*256+bytes[2],bytes[3]*256+bytes[4]) end
 end
 local domain=address:gsub('%.$','')
 local valid_domain=not address:find('[:/]') and not domain:match('^[%d.]+$') and #domain<=253
     and domain:match('^[%w_.-]+$') and not domain:find('..',1,true)
 if valid_domain then
  for part in domain:gmatch('[^.]+')do
   if #part>63 or part:match('^%-') or part:match('%-$')then valid_domain=false;break end
  end
 end
 if not valid_domain and (address:find('/',1,true) or not is_ip(ip_address)) then return 'node_addr','服务器地址必须是域名、IPv4 或 IPv6，不能带协议、路径或端口' end
 if values.node_security=='reality' then
  if not contains({'tcp','grpc','xhttp'},values.node_network)then return 'node_network','REALITY 只支持 RAW / TCP、gRPC 或 XHTTP' end
  local k=values.node_pbk
  if #k~=43 or not k:match('^[%w_-]+$')then return 'node_pbk','REALITY 公钥应为 43 位 Base64URL 字符' end
  local sid=values.node_sid
  if #sid>16 or #sid%2~=0 or sid:find('[^%x]') then return 'node_sid','Short ID 必须是偶数个十六进制字符，最多 16 个' end
 end
 if (values.node_type=='trojan' or values.node_type=='shadowsocks') and values.node_password=='' then return 'node_password','这个协议需要填写密码' end
 if (values.node_type=='socks' or values.node_type=='http') and values.node_password~='' and values.node_username=='' then return 'node_username','已填密码时也需要填写用户名' end
end
return M
