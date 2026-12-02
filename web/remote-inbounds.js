const remoteProtocols={vless:'VLESS',vmess:'VMess',trojan:'Trojan',shadowsocks:'Shadowsocks'};
const remoteMethods=['2022-blake3-aes-256-gcm','2022-blake3-aes-128-gcm','aes-128-gcm','aes-256-gcm','chacha20-poly1305','xchacha20-poly1305'];
const remoteVmessCiphers=[['auto','自动（auto）'],['aes-128-gcm','AES-128-GCM'],['chacha20-poly1305','ChaCha20-Poly1305']];
const remoteExpanded=new Set();
const remoteColumns=[['name','备注'],['port','端口'],['protocol','协议'],['status','状态'],['clients','客户端'],['traffic','流量'],['rate','速度'],['expiry','到期时间']];
let remoteSortKey='port',remoteSortDirection=1,remoteEditing=null,remoteShareId='';
const remoteFind=id=>remoteDraft.inbounds.find(p=>p.id===id);
const remoteValue=id=>$(id).value.trim();
const remoteList=(value,empty=false)=>value.split(/[,，\n]/).map(x=>x.trim()).filter(x=>empty||x);
const remoteClone=data=>JSON.parse(JSON.stringify(data));
const remoteAmount=bytes=>Number(bytes||0)/remoteGiB;
const remoteSet=(id,value)=>{$(id).value=value??'';};
const remoteCheck=(id,value)=>{$(id).checked=Boolean(value);};
const remoteB64=bytes=>btoa(String.fromCharCode(...bytes));
const remoteSecret=size=>remoteB64(crypto.getRandomValues(new Uint8Array(size)));
const remoteTextB64=s=>remoteB64(new TextEncoder().encode(s));
const remoteURLB64=s=>remoteTextB64(s).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');

function remoteInboundState(p,up,down) {
  return remoteInboundReason(p,up+down)||'已配置可用';
}
function remoteRows() {
  const query=remoteValue('remote-inbound-search').toLowerCase();
  return remoteDraft.inbounds.filter(p=>!query||[p.name,p.port,p.protocol,remoteProtocols[p.protocol],...p.clients.map(c=>remoteAccount(c.account_id)?.name||c.name)].join(' ').toLowerCase().includes(query)).map(p=>{
    const meter=remoteInboundUsage[p.id]||{};
    const up=Number(meter.up??p.imported_up??0),down=Number(meter.down??p.imported_down??0);
    const hasRate=meter.sample && Date.now()/1000-meter.sample<180;
    const upRate=hasRate?Number(meter.up_rate||0):0,downRate=hasRate?Number(meter.down_rate||0):0;
    return {p,up,down,hasRate,upRate,downRate,traffic:up+down,rate:upRate+downRate,expiry:p.expires||Infinity,
      name:p.name,port:p.port,protocol:remoteProtocols[p.protocol]||p.protocol,status:remoteInboundState(p,up,down),clients:p.clients.length};
  }).sort((a,b)=>{
    const x=a[remoteSortKey],y=b[remoteSortKey];
    return remoteSortDirection*(typeof x==='string'?x.localeCompare(y,'zh-CN'):x===y?0:x<y?-1:1)||a.port-b.port;
  });
}
function remoteAction(id,action,label,opts={}) {
  return `<button class="${opts.danger?'red':'gray'} sm" type="button" data-remote-inbound="${esc(id)}" data-remote-action="${action}"${opts.binding?` data-remote-binding="${esc(opts.binding)}"`:''}>${label}</button>`;
}
function renderRemoteInboundClients(p) {
  const rows=p.clients.map(c=>{
    const a=remoteAccount(c.account_id);
    const usage=remoteUsage[c.account_id]||{};
    const up=usage.up??a?.imported_up??0,down=usage.down??a?.imported_down??0;
    const action=(op,label,opts={})=>remoteAction(p.id,op,label,{...opts,binding:c.id});
    const st=remoteInboundUsage[p.id]||{};
    const reason=!c.enabled?'绑定停用':remoteAccountLimit(c.account_id)||remoteInboundReason(p,(st.up??p.imported_up??0)+(st.down??p.imported_down??0))||'已配置可用';
    return `<div class="node"><span><b>${esc(a?.name||c.name)}</b> · ${esc(reason)}
      <br><small>↑ ${fmtBytes(up)} · ↓ ${fmtBytes(down)}${a&&(a.quota||a.expires)?' · '+remoteLimitNotice(a,up+down):''}</small>
      <br><small>${remoteLastActive(usage)}（账号合计）</small></span>
      <span class="ops">${action('credential','编辑凭据')}${a?action('account','配额 / 分组'):''}${action('toggleBinding',c.enabled?'停用绑定':'启用绑定')}${c.enabled?action('share','链接 / 二维码'):''}${a?.token?action('subscription','订阅'):''}${a?action('reset','重置流量'):''}${action('detach','解除绑定',{danger:true})}</span></div>`;
  }).join('');
  return `<div class="btns">${remoteAction(p.id,'addClient','新增 / 绑定客户端')}</div>${rows||'<p class="muted">此入站尚未绑定客户端。</p>'}`;
}
function renderRemoteList() {
  $('btn-remote-discard').hidden=!remoteModified;
  const list=$('remote-list');
  const focus=list.contains(document.activeElement)?{...document.activeElement.dataset}:null;
  const headers=remoteColumns.map(([key,label])=>`<th scope="col" aria-sort="${key===remoteSortKey?(remoteSortDirection>0?'ascending':'descending'):'none'}"><button type="button" data-remote-sort="${key}">${label}${key===remoteSortKey?(remoteSortDirection>0?' ▲':' ▼'):''}</button></th>`).join('');
  const rows=remoteRows().map(r=>{
    const p=r.p,id=esc(p.id),open=remoteExpanded.has(p.id);
    return `<tr><td><button class="gray sm" type="button" data-remote-inbound="${id}" data-remote-action="expand" aria-expanded="${open}" aria-controls="remote-detail-${id}" aria-label="${open?'收起':'展开'} ${esc(p.name)}">${open?'−':'+'}</button> <b>${esc(p.name)}</b>
      <br><small class="muted">${p.scope==='lan'?'仅 LAN':esc(p.listen||'LAN + WAN')}</small></td>
      <td>${p.port}</td><td>${esc(r.protocol)}</td><td>${esc(r.status)}</td><td>${r.clients}</td>
      <td>↑ ${fmtBytes(r.up)}<br>↓ ${fmtBytes(r.down)}${p.quota||p.expires?`<br><small class="muted">${remoteLimitNotice(p,r.traffic)}</small>`:''}<br><small class="muted">${remoteLastActive(remoteInboundUsage[p.id]||{})}</small></td>
      <td>${r.hasRate?`↑ ${fmtBytes(r.upRate)}/s<br>↓ ${fmtBytes(r.downRate)}/s`:'—'}</td>
      <td>${p.expires?esc(new Date(p.expires*1000).toLocaleString()):'长期'}</td>
      <td><div class="ops">${remoteAction(p.id,'edit','编辑')}${remoteAction(p.id,'toggle',p.enabled?'停用':'启用')}${remoteAction(p.id,'copy','复制')}${remoteAction(p.id,'remove','删除',{danger:true})}</div></td></tr>
      <tr id="remote-detail-${id}" ${open?'':'hidden'}><td colspan="9" class="remote-detail">${open?renderRemoteInboundClients(p):''}</td></tr>`;
  }).join('');
  list.innerHTML=`<table class="remote-table"><thead><tr>${headers}<th scope="col">操作</th></tr></thead><tbody>${rows||'<tr><td colspan="9" class="muted">没有匹配的入站。</td></tr>'}</tbody></table>`;
  if(focus) [...list.querySelectorAll('button')].find(x=>Object.keys(focus).length&&Object.entries(focus).every(([k,v])=>x.dataset[k]===v))?.focus({preventScroll:true});
  renderRemoteManagement();
}
$('remote-list').addEventListener('click',event=>{
  const button=event.target.closest('button');
  if(!button) return;
  const {remoteSort,remoteInbound,remoteAction:action,remoteBinding}=button.dataset;
  if(remoteSort) {
    remoteSortDirection=remoteSortKey===remoteSort?-remoteSortDirection:1;
    remoteSortKey=remoteSort;
    renderRemoteList();return;
  }
  const p=remoteFind(remoteInbound);
  if(!p) return;
  const c=p.clients.find(c=>c.id===remoteBinding);
  if(action==='expand') {
    if(remoteExpanded.has(p.id)) remoteExpanded.delete(p.id);else remoteExpanded.add(p.id);
    renderRemoteList();
  } else if(action==='edit'||action==='copy'||action==='addClient'||action==='credential') {
    openRemoteEditor(p.id,{copy:action==='copy',client:action==='addClient'||action==='credential',binding:c?.id});
  } else if(action==='share'&&c) openRemoteShare(p.id,c.id);
  else if(action==='account'&&c) editRemoteAccount(c.account_id);
  else if(action==='subscription'&&c) showRemoteSubscription(remoteAccount(c.account_id));
  else if(action==='reset'&&c) resetRemoteUsage([c.account_id]);
  else if(action==='toggle') {
    if(!p.enabled&&!p.clients.some(c=>c.enabled)) {toast('先启用至少一个客户端绑定');return;}
    p.enabled=!p.enabled;manageRemoteDraft();
  } else if(action==='toggleBinding'&&c) {
    c.enabled=!c.enabled;
    if(!p.clients.some(c=>c.enabled)) p.enabled=false;
    manageRemoteDraft();
  } else if(action==='detach'&&c&&confirm('解除此入站的客户端绑定？客户端账户会保留。')) {
    removeAccountBinding(p,new Set([c.account_id]));manageRemoteDraft();
  } else if(action==='remove'&&confirm('删除此入站？应用后，客户端不能再通过此入站连接。')) {
    remoteDraft.inbounds=remoteDraft.inbounds.filter(i=>i.id!==p.id);
    remoteExpanded.delete(p.id);manageRemoteDraft();
  }
});

function newRemoteBinding(protocol,method,a) {
  let credential;
  if(protocol==='vless'||protocol==='vmess') credential=remoteUUID();
  else if(protocol==='shadowsocks'&&method.startsWith('2022-')) credential=remoteSecret(method.includes('128')?16:32);
  else credential=remoteId('');
  return {id:remoteId('b'),account_id:a?.id||'',name:a?.name||'',enabled:true,credential,flow:''};
}
function remoteClientCipher(c,protocol,method) {
  if(protocol==='vmess') {
    const choices=[...remoteVmessCiphers];
    if(['none','zero'].includes(c.vmess_security)) choices.push([c.vmess_security,c.vmess_security+'（旧设置）']);
    return `<label class="f">客户端加密方式（用于分享）<select data-vmess-security>${choices.map(([v,label])=>
      `<option value="${v}" ${v===(c.vmess_security||'auto')?'selected':''}>${label}</option>`).join('')}</select></label>`;
  }
  if(protocol!=='shadowsocks') return '';
  if(method.startsWith('2022-')) return `<label class="f">客户端加密方式<input readonly value="${esc(method)}（与入站相同）"></label>`;
  const choices=remoteMethods.filter(m=>!m.startsWith('2022-'));
  return `<label class="f">客户端加密方式<select data-ss-method><option value="">跟随入站（${esc(method)}）</option>${choices.map(m=>
    `<option value="${m}" ${m===c.ss_method?'selected':''}>${m}</option>`).join('')}</select></label>`;
}
function renderRemoteClients(clients) {
  const protocol=$('remote-protocol').value,method=$('remote-method').value;
  const vless=protocol==='vless',uuid=vless||protocol==='vmess';
  $('remote-clients').innerHTML=clients.map((c,i)=>`<div data-remote-client data-id="${esc(c.id)}" data-account-id="${esc(c.account_id||'')}" class="grid2 node">
    <label class="f">客户端名称<input data-name value="${esc(c.name)}" maxlength="120" required ${c.account_id?'readonly':''}></label>
    <label class="f">${uuid?'UUID':'密码 / 用户密钥'}<input data-credential type="password" value="${esc(c.credential||'')}" autocomplete="new-password" required></label>
    ${vless?`<label class="f">Flow<select data-flow><option value="">默认</option><option value="xtls-rprx-vision" ${c.flow==='xtls-rprx-vision'?'selected':''}>xtls-rprx-vision</option></select></label>`:''}
    ${remoteClientCipher(c,protocol,method)}
    <div class="btns"><label><input type="checkbox" data-enabled style="width:auto" ${c.enabled!==false?'checked':''}>启用绑定</label>
    <button type="button" class="gray sm" data-remote-generate="${i}">生成凭据</button><button type="button" class="red sm" data-remote-detach="${i}">移除</button></div></div>`).join('');
  const used=new Set(clients.map(c=>c.account_id));
  $('remote-client-pick').innerHTML='<option value="">选择未绑定的客户端</option>'+remoteOptions(remoteDraft.accounts.filter(a=>!used.has(a.id)));
}
function remoteClientRows() {
  return [...$('remote-clients').querySelectorAll('[data-remote-client]')].map(row=>({
    id:row.dataset.id,account_id:row.dataset.accountId,
    name:row.querySelector('[data-name]').value.trim(),credential:row.querySelector('[data-credential]').value,
    enabled:row.querySelector('[data-enabled]').checked,flow:row.querySelector('[data-flow]')?.value||'',
    vmess_security:row.querySelector('[data-vmess-security]')?.value,
    ss_method:row.querySelector('[data-ss-method]')?.value||undefined
  }));
}
function renderRemoteForm() {
  const proto=$('remote-protocol').value,ss=proto==='shadowsocks',key=ss&&$('remote-method').value.startsWith('2022-');
  const security=$('remote-security').value;
  const notice=$('remote-reality-notice');
  notice.hidden=security!=='reality'||(!ss&&proto!=='vmess');
  notice.textContent=ss
    ? 'REALITY 只保护 Shadowsocks 的流连接。独立 UDP 包不走 REALITY，岚桥的 ss:// 分享链接和订阅也无法携带 REALITY 参数。'
    : 'VMess 支持 REALITY。岚桥的 vmess:// 分享链接和订阅无法携带 REALITY 参数，请在客户端手动配置。';
  $('remote-protocol-options').hidden=!ss;
  $('remote-ss-key').hidden=!key;
  $('remote-reality').hidden=security!=='reality';
  $('remote-tls').hidden=security!=='tls';
  $('remote-node-choice').hidden=$('remote-outbound').value!=='node';
  $('remote-listen-choice').hidden=$('remote-scope').value!=='wan';
  $('btn-remote-keys').hidden=security!=='reality'&&!key;
  $('btn-remote-keys').textContent=security==='reality'?'生成 Reality 密钥':'生成 Shadowsocks 服务端密钥';
}
function openRemoteEditor(id='',opts={}) {
  const ports=new Set(remoteDraft.inbounds.map(p=>p.port));
  let port=61000;
  while(ports.has(port)) port++;
  const source=remoteFind(id);
  if(!source&&id) return;
  const p=source?remoteClone(source):{id:remoteId('i'),name:'',port,protocol:'vless',transport:'raw',security:'reality',scope:'lan',outbound:'follow',ipv4:true,enabled:true,clients:[]};
  if(opts.copy) Object.assign(p,{id:remoteId('i'),name:p.name.slice(0,100)+' 副本',port,enabled:false,imported_up:0,imported_down:0,
    clients:p.clients.map(c=>({...c,id:remoteId('b')}))});
  remoteEditing={p,id:source&&!opts.copy?id:'',formIdentity:Symbol()};
  $('remote-editor-title').textContent=opts.copy?'复制入站':source?'编辑入站':'新增入站';
  $('remote-editor-error').textContent='';
  $('remote-protocol').innerHTML=Object.entries(remoteProtocols).map(([v,label])=>`<option value="${v}">${label}</option>`).join('');
  $('remote-method').innerHTML=remoteMethods.map(x=>`<option>${x}</option>`).join('');
  $('remote-protocol').disabled=Boolean(source);
  const fields={name:p.name,port:p.port,protocol:p.protocol,scope:p.scope,listen:p.listen,outbound:p.outbound,
    'inbound-quota':remoteAmount(p.quota),'inbound-expiry':remoteDate(p.expires),method:p.method||remoteMethods[0],password:p.password,
    'udp-network':p.udp_network||'tcp,udp',transport:p.transport==='tcp'?'raw':p.transport||'raw',security:p.security||(p.protocol==='vless'?'reality':'none'),
    'transport-options':p.transport_options&&!Array.isArray(p.transport_options)&&Object.keys(p.transport_options).length?JSON.stringify(p.transport_options,null,2):'',
    certificate:p.certificate,'certificate-key':p.certificate_key,'tls-name':p.tls_server_name,target:p.target,'private-key':p.private_key,
    'public-key':p.public_key,'server-names':asArray(p.server_names).join(','),'short-ids':asArray(p.short_ids).join(',')};
  for(const [key,value] of Object.entries(fields)) remoteSet('remote-'+key,value);
  $('remote-node').innerHTML='<option value="">选择 Xray 节点</option>'+remoteOptions(cachedNodes);
  if(p.node_id && !cachedNodes.some(n=>n.id===p.node_id)) $('remote-node').add(new Option('当前节点 '+p.node_id,p.node_id));
  remoteSet('remote-node',p.node_id);
  remoteCheck('remote-ipv4',p.ipv4!==false);
  remoteCheck('remote-inbound-enabled',p.enabled);
  remoteCheck('remote-sniff-enabled',p.sniffing?.enabled);
  remoteCheck('remote-sniff-route',p.sniffing?.routeOnly);
  for(const o of $('remote-sniff-dest').options) o.selected=asArray(p.sniffing?.destOverride).includes(o.value);
  renderRemoteClients(p.clients);
  renderRemoteForm();
  $('remote-editor').showModal();
  if(opts.client) {
    const row=[...$('remote-clients').querySelectorAll('[data-remote-client]')].find(r=>r.dataset.id===opts.binding);
    (row?.querySelector('[data-credential]')||$('remote-client-add')).focus();
  }
}
function addRemoteBinding(a) {
  const clients=remoteClientRows();
  if(clients.length>=128) {toast('每个入站最多绑定 128 人');return;}
  const c=newRemoteBinding($('remote-protocol').value,$('remote-method').value,a);
  renderRemoteClients([...clients,c]);
  $('remote-clients').lastElementChild.querySelector(a?'[data-credential]':'[data-name]').focus();
}
$('remote-client-add').addEventListener('click',()=>addRemoteBinding());
$('remote-client-pick').addEventListener('change',event=>{
  const a=remoteAccount(event.target.value);if(a) addRemoteBinding(a);
});
$('remote-clients').addEventListener('click',event=>{
  const {remoteGenerate,remoteDetach}=event.target.dataset;
  if(remoteGenerate!==undefined) {
    const field=$('remote-clients').querySelectorAll('[data-credential]')[Number(remoteGenerate)];
    if(field.value&&!confirm('替换此客户端已有的凭据？')) return;
    field.value=newRemoteBinding($('remote-protocol').value,$('remote-method').value).credential;
  }
  if(remoteDetach!==undefined) {
    const clients=remoteClientRows();clients.splice(Number(remoteDetach),1);renderRemoteClients(clients);
  }
});
$('remote-protocol').addEventListener('change',()=>{
  const protocol=$('remote-protocol').value,method=$('remote-method').value;
  $('remote-security').value=({vless:'reality',trojan:'tls'})[protocol]||'none';
  renderRemoteClients(remoteClientRows().map(c=>({...newRemoteBinding(protocol,method),id:c.id,name:c.name,account_id:c.account_id,enabled:c.enabled})));
  renderRemoteForm();
});
$('remote-method').addEventListener('change',()=>{
  renderRemoteClients(remoteClientRows());
  renderRemoteForm();
});
for(const id of ['remote-scope','remote-outbound','remote-security']) $(id).addEventListener('change',renderRemoteForm);
$('btn-remote-keys').addEventListener('click',async()=>{
  const reality=$('remote-security').value==='reality';
  const field=$(reality?'remote-private-key':'remote-password');
  if(field.value&&!confirm('替换服务端密钥会使现有客户端配置失效。继续？')) return;
  const current=remoteEditing?.formIdentity;
  if(!reality) {field.value=remoteSecret($('remote-method').value.includes('128')?16:32);return;}
  await busy($('btn-remote-keys'),async()=>{
    try {
      const d=await api({action:'get_remote_credentials',protocol:'vless'});
      if(remoteEditing?.formIdentity!==current||!$('remote-editor').open||$('remote-security').value!=='reality') return;
      field.value=d.private_key;
      $('remote-public-key').value=d.public_key;
      if(!$('remote-short-ids').value) $('remote-short-ids').value=d.short_id;
    } catch(e) {toast(e.message);}
  });
});
$('remote-editor-form').addEventListener('submit',event=>{
  event.preventDefault();
  const error=$('remote-editor-error');error.textContent='';
  if(!remoteEditing) return;
  const {p:old,id}=remoteEditing;
  try {
    const p={id:old.id,imported_up:old.imported_up,imported_down:old.imported_down,name:remoteValue('remote-name'),
      port:Number(remoteValue('remote-port')),protocol:remoteValue('remote-protocol'),scope:remoteValue('remote-scope'),
      outbound:remoteValue('remote-outbound'),ipv4:$('remote-ipv4').checked,enabled:$('remote-inbound-enabled').checked,
      quota:remoteQuota('remote-inbound-quota'),expires:remoteDateValue('remote-inbound-expiry'),clients:remoteClientRows(),
      transport:remoteValue('remote-transport'),security:remoteValue('remote-security'),
      exclude_from_sub:old.exclude_from_sub,protocol_options:old.protocol_options};
    if(p.security===old.security) {
      p.security_options=old.security_options;p.certificate_options=old.certificate_options;p.share_options=old.share_options;
    }
    if(p.expires&&remoteValue('remote-inbound-expiry')===remoteDate(old.expires)) p.expires=old.expires;
    if(remoteValue('remote-inbound-quota')===String(remoteAmount(old.quota)??'')) p.quota=old.quota||0;
    if(p.protocol==='trojan'&&p.security==='none') throw Error('Trojan 需要 TLS 或 Reality');
    if(!p.name||!remoteProtocols[p.protocol]) throw Error('请填写备注并选择协议');
    if(!Number.isSafeInteger(p.quota)||p.quota<0) throw Error('流量配额超出有效范围');
    if(remoteDraft.inbounds.some(x=>x.id!==id&&x.port===p.port)) throw Error('该端口已在草稿中使用');
    if(!id&&remoteDraft.inbounds.length>=24) throw Error('最多可保存 24 个入站');
    if(p.scope==='wan'&&remoteValue('remote-listen')) p.listen=remoteValue('remote-listen');
    if(p.outbound==='node') {
      p.node_id=remoteValue('remote-node');if(!p.node_id) throw Error('请选择出站节点');
    }
    const opts=remoteValue('remote-transport-options');
    if(opts) {
      let value;try {value=JSON.parse(opts);} catch {throw Error('高级传输参数不是有效的 JSON');}
      if(!value||typeof value!=='object'||Array.isArray(value)) throw Error('高级传输参数必须是 JSON 对象');
      p.transport_options=value;
    }
    if(p.security==='reality') {
      if(!['raw','xhttp','grpc'].includes(p.transport)) throw Error('REALITY 传输须使用 TCP (RAW)、XHTTP 或 gRPC');
      Object.assign(p,{target:remoteValue('remote-target'),private_key:remoteValue('remote-private-key'),public_key:remoteValue('remote-public-key'),
        server_names:remoteList(remoteValue('remote-server-names')),short_ids:remoteList(remoteValue('remote-short-ids'),true)});
      if(!p.target||!p.private_key||!p.server_names.length) throw Error('请填写 Reality 目标、私钥和 SNI');
    } else if(p.security==='tls') {
      Object.assign(p,{certificate:remoteValue('remote-certificate'),certificate_key:remoteValue('remote-certificate-key'),tls_server_name:remoteValue('remote-tls-name')});
      if(!p.certificate.startsWith('/')||!p.certificate_key.startsWith('/')) throw Error('TLS 证书和私钥需为路由器绝对路径');
    }
    if(p.protocol==='shadowsocks') {
      Object.assign(p,{method:remoteValue('remote-method'),udp_network:remoteValue('remote-udp-network')});
      if(p.method.startsWith('2022-')) {
        p.password=remoteValue('remote-password');if(!p.password) throw Error('请填写或生成 Shadowsocks 服务端密钥');
      }
    }
    const sniffing={...old.sniffing,enabled:$('remote-sniff-enabled').checked,routeOnly:$('remote-sniff-route').checked,
      destOverride:[...$('remote-sniff-dest').selectedOptions].map(o=>o.value)};
    if(old.sniffing||sniffing.enabled||sniffing.routeOnly||sniffing.destOverride.length) p.sniffing=sniffing;
    if(p.enabled&&!p.clients.some(c=>c.enabled)) throw Error('启用入站前至少启用一个客户端绑定');
    const newAccounts=[];
    const used=new Set();
    for(const c of p.clients) {
      if(!c.name||!c.credential) throw Error('请填写客户端名称和凭据');
      if(c.flow&&(p.transport!=='raw'||p.security==='none')) throw Error('XTLS Vision 需要 TCP 及 TLS / Reality');
      if(used.has(c.credential)) throw Error('同一入站内的客户端凭据不能重复');
      used.add(c.credential);
      if(!c.account_id) {const a=newRemoteAccount(c.name);newAccounts.push(a);c.account_id=a.id;}
      else if(!remoteAccount(c.account_id)) throw Error('此绑定的客户端账户已不存在，请重新打开入站');
    }
    const index=remoteDraft.inbounds.findIndex(p=>p.id===id);
    if(id&&index<0) throw Error('此入站已不存在，请重新打开');
    remoteDraft.accounts.push(...newAccounts);
    if(index<0) remoteDraft.inbounds.push(p);else remoteDraft.inbounds[index]=p;
    remoteExpanded.add(p.id);
    $('remote-editor').close();
    manageRemoteDraft();
  } catch(e) {error.textContent=e.message;}
});
$('remote-editor').addEventListener('close',()=>{
  if($('remote-editor').open) return;
  remoteEditing=null;
  $('remote-editor-form').reset();
  $('remote-clients').replaceChildren();
});
$('remote-enabled').addEventListener('change',()=>{remoteModified=true;renderRemoteList();});

const remoteAddressKinds={public:'公网 IPv4 地址段',private:'私网',cgnat:'运营商级 NAT',global:'全局 IPv6 地址段',ula:'私有 IPv6（ULA）',link_local:'链路本地',special:'保留或特殊用途'};
const remoteSocketStates={listening:'已观察到本机监听',partial:'只观察到部分监听协议',not_observed:'已加载，但未观察到匹配的监听',not_loaded:'应启用，但未加载到原生 Xray',not_expected:'未达到启用条件',owner_unknown:'看到匹配端口，但无法确认所属进程',unknown:'无法读取监听套接字'};
let remoteDiagnosticSerial=0,remoteShareSerial=0;
function remoteAddressLabel(a) {
  return `${a.address} · ${a.interface}${a.source==='lan_delegated'?'（下发前缀中的路由器地址）':''} · ${remoteAddressKinds[a.kind]||a.kind}${a.preferred?'':' · 地址已弃用'}`;
}
function openRemoteDiagnostics() {
  $('remote-diagnostics').showModal();
  refreshRemoteDiagnostics();
}
async function refreshRemoteDiagnostics() {
  const serial=++remoteDiagnosticSerial,el=$('remote-diagnostics-result');
  el.textContent='读取 OpenWrt 接口和本机监听…';
  try {
    const d=await api({action:'diagnose_remote_access'});
    if(serial!==remoteDiagnosticSerial) return;
    const addresses=asArray(d.addresses);
    const addressList=family=>addresses.filter(a=>a.family===family).map(a=>`<li>${esc(remoteAddressLabel(a))}</li>`).join('')||'<li>未检测到</li>';
    const formatAddr=a=>a?.includes(':')?`[${a}]`:a||'LAN 地址未识别';
    const endpoints=asArray(d.inbounds).map(r=>{
      const sockets=asArray(r.protocols).map(p=>p.toUpperCase()).join(' / ');
      const other=asArray(r.other_sockets);
      const drift=r.endpoint_drift?`<br><small class="warn">已加载监听与当前预期不符${r.desired?'；预期 '+esc(formatAddr(r.saved_address))+':'+esc(r.saved_port):''}</small>`:'';
      return `<div class="row"><span><b>${esc(r.name)}</b> · ${esc(formatAddr(r.address))}:${esc(r.port)}${r.wildcard?' · 通配监听（双栈未验证）':r.family?' · IPv'+r.family:''}<br><small>${r.configured?'配置已启用':'配置未启用'} · ${r.loaded?'配置已加载':'未加载'}${other.length?' · 同端口另有监听：'+esc(other.join('、')):''}</small>${drift}</span><span>${esc(d.desired_unavailable&&r.state==='not_expected'?'无法生成预期监听配置':remoteSocketStates[r.state]||r.state)}${sockets?' · '+esc(sockets):''}</span></div>`;
    }).join('');
    el.innerHTML=`<h3>接口地址</h3>${d.address_available?`<b>IPv4</b><ul>${addressList(4)}</ul><b>IPv6</b><ul>${addressList(6)}</ul>`:'<p>无法读取 OpenWrt WAN 接口状态。</p>'}
      <h3>已保存的入站</h3>${remoteModified?'<p class="muted">本次诊断不包含未应用的草稿。</p>':''}${endpoints||'<p class="muted">暂无已保存的入站。</p>'}`;
  } catch(e) { if(serial===remoteDiagnosticSerial) el.textContent=e.message; }
}
function confirmRemotePlan(plan) {
  const dialog=$('remote-apply-review');
  const impact={none:'本次只保存设置，不重启核心。',deferred:'主服务未运行：只保存，待下次启动生效。',shared_restart:'将重启共享 Xray。现有远程入站和透明代理连接都可能中断。',remote_restart:'将重启或停止入站专用 Xray。现有远程连接可能中断；不会重启 Mihomo 透明代理。',remote_start:'将启动入站专用 Xray，不会重启 Mihomo 透明代理。'};
  const labels={inbound:'入站',account:'客户端',group:'分组',global:'全局'};
  const verbs={add:'新增',remove:'删除',edit:'修改',enable:'开启',disable:'关闭'};
  $('remote-apply-impact').textContent=plan.changed?(impact[plan.impact]||'无法判断应用影响。')+` 生效入站：${plan.remote_before} → ${plan.remote_after}。`:'没有需要保存的更改。';
  $('remote-apply-wan').hidden=!plan.wan;
  $('remote-apply-changes').innerHTML=asArray(plan.changes).map(r=>`<li>${esc(verbs[r.op]||r.op)}${esc(labels[r.kind]||r.kind)}：${esc(r.name)}${asArray(r.fields).length?' — '+esc(r.fields.join('、')):''}</li>`).join('');
  $('remote-apply-confirm').hidden=!plan.changed||!impact[plan.impact];
  dialog.returnValue='cancel';
  dialog.showModal();
  return new Promise(resolve=>dialog.addEventListener('close',()=>resolve(dialog.returnValue==='apply'),{once:true}));
}
function compatibleRemoteWan(p,a) {
  if(!a.share) return false;
  const listen=p.listen||'0.0.0.0';
  try {
    const normalize=ip=>new URL('http://'+remoteLinkHost(ip)).hostname;
    const target=normalize(listen);
    // Both wildcard spellings may be dual-stack in Xray; verify from outside.
    if(target==='0.0.0.0'||target==='[::]') return true;
    return normalize(a.address)===target;
  } catch { return false; }
}
async function loadRemoteShareAddresses(p) {
  const serial=++remoteShareSerial, box=$('remote-share-wan'), choice=$('remote-share-wan-choice');
  const button=$('remote-share-use-wan'),note=$('remote-share-wan-note');
  box.hidden=p.scope!=='wan';
  choice.replaceChildren();button.disabled=true;
  if(box.hidden) return;
  note.textContent='读取路由器接口地址…';
  try {
    const d=await api({action:'diagnose_remote_access'});
    if(serial!==remoteShareSerial||!$('remote-share').open) return;
    const addresses=asArray(d.addresses).filter(a=>compatibleRemoteWan(p,a));
    choice.innerHTML=addresses.map(a=>`<option value="${esc(a.address)}">${esc(remoteAddressLabel(a))}</option>`).join('');
    button.disabled=!addresses.length;
    note.textContent=addresses.length?'未验证公网可达性；地址变化时建议用 DDNS。':d.address_available?'未找到与该监听匹配的推荐公网地址。可手动填写地址或 DDNS。':'无法读取接口地址，可手动填写。';
  } catch(e) { if(serial===remoteShareSerial) note.textContent=e.message; }
}
function useRemoteWanAddress() {
  const selected=remoteValue('remote-share-wan-choice');
  if(!selected) return;
  $('remote-share-host').value=selected;
  renderRemoteShare();
}

function openRemoteShare(id,binding) {
  const p=remoteFind(id);
  if(!p) return;
  const st=remoteInboundUsage[p.id]||{};
  const reason=remoteInboundReason(p,(st.up??p.imported_up??0)+(st.down??p.imported_down??0));
  if(reason) {toast('此入站暂不可分享：'+reason);return;}
  const clients=p.clients.filter(c=>c.enabled&&!remoteAccountLimit(c.account_id));
  if(binding&&!clients.some(c=>c.id===binding)) {toast('此客户端暂不可分享：'+(remoteAccountLimit(p.clients.find(c=>c.id===binding)?.account_id)||'绑定停用'));return;}
  remoteShareId=id;
  const chosen=clients.find(c=>c.id===binding)||clients[0];
  $('remote-share-host').value=p.scope==='lan'?remoteLanAddress:remoteAccount(chosen.account_id)?.host||'';
  $('remote-share-user').innerHTML=clients.map(c=>`<option value="${esc(c.id)}" ${c.id===chosen.id?'selected':''}>${esc(remoteAccount(c.account_id)?.name||c.name)}</option>`).join('');
  renderRemoteShare();
  $('remote-share').showModal();
  loadRemoteShareAddresses(p);
}
function renderRemoteShare() {
  const p=remoteFind(remoteShareId),c=p?.clients.find(c=>c.id===remoteValue('remote-share-user'));
  const host=remoteValue('remote-share-host'),field=$('remote-share-link'),qr=$('remote-share-qr');
  qr.hidden=true;qr.removeAttribute('src');field.value='';
  if(!c||!validRemoteHost(host)) return;
  const link=remoteLink(p,c,host);
  if(!link) {field.value='此传输 / 安全组合无法生成兼容链接，或缺少 Reality 公钥。';return;}
  field.value=link;
  try {
    const code=qrcode(0,'M');code.addData(link);code.make();qr.src=code.createDataURL(4,16);qr.hidden=false;
  } catch { /* The selectable link remains available. */ }
}
$('remote-share').addEventListener('close',()=>{
  if($('remote-share').open) return;
  remoteShareId='';renderRemoteShare();
});
renderRemoteList();
