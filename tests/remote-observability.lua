-- Run with the firmware Lua 5.1 and its bundled module paths: lua tests/remote-observability.lua
local root=arg[1] or '.'
local U=dofile(root..'/scripts/libs/webops-util.lua')
local encode=dofile(root..'/scripts/libs/remote-json.lua')
local D=assert(loadfile(root..'/scripts/libs/remote-diagnostics.lua'))(U)
local P=assert(loadfile(root..'/scripts/libs/remote-plan.lua'))(encode)
local A=dofile(root..'/scripts/libs/remote-accounts.lua')
local function eq(a,b) assert(encode(a)==encode(b),encode(a)..' != '..encode(b)) end
local function iface(name,v4,v6,prefix)
    return {interface=name,up=true,['ipv4-address']=v4,['ipv6-address']=v6,['ipv6-prefix-assignment']=prefix}
end
local data={interface={
    iface('wan',{{address='100.64.1.2'},{address='192.168.2.1'},{address='8.8.4.4'}},{{address='fe80::1'}}),
    iface('wan6',nil,{{address='2400:ab::5',valid=0},{address='2400:ab::6',preferred=0},{address='fd00::1'}}),
    iface('wan_6',nil,{{address='2400:0ab:0:0:0:0:0:6',preferred=100}}),
    iface('lan',nil,nil,{{address='2400:ab:20::', ['local-address']={address='2400:ab:20::1'}}}),
}}
local ips=D.addresses(data)
eq(#ips,6)
eq({ips[1].kind,ips[2].kind,ips[3].kind,ips[4].kind},{'cgnat','private','public','link_local'})
eq({ips[5].interface,ips[5].share,ips[6].kind},{'wan_6',true,'ula'})
table.remove(data.interface,3)
ips=D.addresses(data)
eq({ips[5].share,ips[7].address,ips[7].source},{false,'2400:ab:20::1','lan_delegated'})
eq(U.ip('2001::1::2'),nil)
assert(U.cidr('2400:AB::5','2000::/3'))
assert(encode(9007199254740991)=='9007199254740991')
assert(U.j.decode(encode(0.12345678901234567))==0.12345678901234567)
local settings={enabled=true,inbounds={
    {id='w1',name='dual stack',scope='wan',port=41001,enabled=true},
    {id='w2',name='specific v6',scope='wan',listen='2400:ab::1',port=41002,enabled=true},
    {id='w3',name='wrong owner',scope='wan',port=41003,enabled=true},
    {id='w4',name='unknown owner',scope='wan',port=41004,enabled=true},
    {id='w5',name='lan missing',scope='lan',port=41005,enabled=false},
}}
local live={inbounds={
    {tag='lb-remote-in-w1',listen='0.0.0.0',port=41001,protocol='shadowsocks',settings={network='tcp,udp'}},
    {tag='lb-remote-in-w2',listen='2400:ab::1',port=41002,protocol='vless',streamSettings={network='kcp'}},
    {tag='lb-remote-in-w3',listen='0.0.0.0',port=41003},
    {tag='lb-remote-in-w4',listen='0.0.0.0',port=41004},
}}
local function fake(command)
    if command:match('^ubus') then return encode(data) end
    return [[tcp 0 0 :::41001 :::* LISTEN 123/xray
udp6 0 0 2400:ab:0:0:0:0:0:1:41002 :::* 123/xray
tcp 0 0 0.0.0.0:41003 0.0.0.0:* LISTEN 456/other
tcp 0 0 0.0.0.0:41004 0.0.0.0:* LISTEN -
LB_NETSTAT_OK]]
end
U.exec=fake
local d=D.inspect(settings,live.inbounds,live,'123')
eq({d.inbounds[1].state,d.inbounds[2].state,d.inbounds[3].state,d.inbounds[4].state,d.inbounds[5].state},
   {'partial','listening','not_observed','owner_unknown','not_expected'})
eq(d.inbounds[3].other_sockets,{'tcp 0.0.0.0'})
assert(not d.inbounds[5].address)
assert(d.inbounds[1].wildcard and not d.inbounds[1].endpoint_drift)
settings.inbounds[1].port=41021
local changed={tag='lb-remote-in-w1',listen='2400:ab::5',port=41021,protocol='shadowsocks'}
d=D.inspect(settings,{changed},live,'123')
eq({d.inbounds[1].state,d.inbounds[1].port,d.inbounds[1].saved_port,d.inbounds[1].saved_address,d.inbounds[1].endpoint_drift},
   {'partial',41001,41021,'2400:ab::5',true})
U.exec=function() return '' end
d=D.inspect(settings,live.inbounds,live,'123')
assert(not d.socket_available and not d.address_available and d.inbounds[1].state=='unknown')
local function config()
    return {enabled=true,inbounds={{id='i1',name='entry',scope='wan',port=41001,enabled=true}},
        accounts={{id='a1',name='client',note='',token='secret-not-in-preview',groups={},quota=5,expires=20,enabled=true}},groups={}}
end
local old,new=config(),config()
new.accounts[1].note='new metadata'
local p,t=P.plan(old,new,live.inbounds,{},live.inbounds,{},live.inbounds,'xray')
eq(p.impact,'none')
assert(not encode(p):find('secret-not-in-preview',1,true))
local p2,t2=P.plan(old,new,live.inbounds,{},live.inbounds,{},live.inbounds,'xray')
eq(p,p2);eq(t,t2)
for context,impact in pairs({xray='shared_restart',['mihomo-running']='remote_restart',['mihomo-idle']='remote_start',stopped='deferred'}) do
    p=P.plan(old,new,{}, {},live.inbounds,{},nil,context)
    eq(p.impact,impact)
end
old.enabled=false
p=P.plan(old,new,{}, {},live.inbounds,{},nil,'xray')
assert(p.wan)
local a=new.accounts[1]
eq(A.reason(a,4,19),nil);eq(A.reason(a,5,19),'quota');eq(A.reason(a,5,20),'expired')
a.enabled=false;eq(A.reason(a,5,20),'disabled')
print('PASS: WAN classifications, IPv6 fallback, owned and partial listeners, endpoint drift, exact numbers, quota precedence, redacted preview')

-- Exercise traffic sampling independently from the running router.
local real_dofile,real_time=dofile,os.time
local state,stats,uptime,clock=nil,{},'1',1000
local mock={j=U.j,q=U.q,conf=function() return {} end,
    fs={readlink=function(p) if p=='/proc/123/exe' then return root..'/bin/xray' end end},
    load=function() return state and U.j.decode(state) or {} end,
    write=function(_,payload) state=payload end,
    exec=function() return encode({stat=stats}) end,
    read=function(p)
        if p:match('/xray%.pid$') then return '123' end
        if p:match('/cmdline$') then return '\0'..(os.getenv('LB_TMPDIR') or '/tmp/LanBridge')..'/config.json\0' end
        if p:match('/boot_id$') then return 'boot' end
        if p:match('/stat$') then return '123 (xray) S '..string.rep('0 ',18)..uptime end
        return ''
    end}
_G.dofile=function(p) if p:match('/webops%-util%.lua$') then return mock end;return real_dofile(p) end
os.time=function() return clock end
arg[1]=root
local usage=real_dofile(root..'/scripts/libs/remote-usage.lua')
local profile={accounts={{id='a1',enabled=true,imported_up=10,expires=0,quota=0}},inbounds={{id='i1',imported_up=20}}}
local function sample(n)
    stats={{name='user>>>lb-remote-a1.b1>>>traffic>>>uplink',value=n},
           {name='inbound>>>lb-remote-in-i1>>>traffic>>>uplink',value=n}}
    usage.collect()
    return usage.summary(profile).a1,usage.inbound_summary(profile).i1
end
assert(usage.collect()) -- Empty successful poll establishes a baseline.
clock=1005
local user,inbound=sample(25)
eq({user.up,user.last_active,inbound.up,inbound.last_active,inbound.up_rate},{35,1005,45,1005,5})
clock=1010;user,inbound=sample(25)
eq({user.last_active,inbound.last_active,inbound.up_rate},{1005,1005,0})
clock=1020;uptime='2';user,inbound=sample(20)
eq({user.up,user.last_active,inbound.up,inbound.last_active},{55,1005,65,1005})
assert(inbound.up_rate==nil)
usage.reset(profile,{'a1'})
user=usage.summary(profile).a1
eq({user.up,user.last_active},{0,1005})
clock=1025;user,inbound=sample(35)
eq({user.up,user.last_active,inbound.up,inbound.last_active,inbound.up_rate},{15,1025,80,1025,3})
_G.dofile=real_dofile;os.time=real_time
print('PASS: idle and active sampling, process generations, reset keeps last activity, rates and totals')
