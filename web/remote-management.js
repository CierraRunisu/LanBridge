// Shared draft for the inbound, client and group pages.
const remoteSelected = new Set();
let remoteAccountEdit = '', remoteGroupEdit = '', remoteBulkMode = '';
const remoteGiB = 1073741824;

function remoteId(prefix) {
  return prefix+Array.from(crypto.getRandomValues(new Uint8Array(12)),x=>x.toString(16).padStart(2,'0')).join('');
}
function newRemoteAccount(name) {
  return {id:remoteId('a'),name,enabled:true,note:'',groups:[],quota:0,expires:0,host:''};
}
function remoteToken() { return remoteId('')+remoteId(''); }
function remoteAccount(id) { return remoteDraft.accounts.find(a=>a.id===id); }
function remoteGroup(id) { return remoteDraft.groups.find(g=>g.id===id); }
function accountBindings(id) { return remoteDraft.inbounds.filter(p=>p.clients.some(c=>c.account_id===id)); }
function manageRemoteDraft() {
  if(!remoteDraft.inbounds.some(p=>p.enabled)) $('remote-enabled').checked=false;
  remoteModified=true;
  renderRemoteList();
}
function remoteDate(seconds) {
  if(!seconds) return '';
  const d=new Date(seconds*1000);
  const iso=new Date(d.getTime()-d.getTimezoneOffset()*60000).toISOString();
  return iso.slice(0,d.getSeconds()?19:16);
}
function remoteDateValue(id) {
  const v=$(id).value;
  return v ? Math.floor(new Date(v).getTime()/1000) : 0;
}
function remoteQuota(id) { return Math.round(Number($(id).value||0)*remoteGiB); }
function remoteOptions(records, selected=[]) {
  return records.map(r=>`<option value="${esc(r.id)}" ${selected.includes(r.id)?'selected':''}>${esc(r.name)}</option>`).join('');
}
function visibleRemoteAccounts() {
  const filter=$('remote-account-filter').value;
  const query=$('remote-account-search').value.trim().toLowerCase();
  return remoteDraft.accounts.filter(a=>(!filter||a.groups.includes(filter)) && (!query||(a.name+' '+a.note).toLowerCase().includes(query)));
}
function remoteLimitReason(r,total,now=Math.floor(Date.now()/1000)) {
  if(!r.enabled) return '手动停用';
  if(r.expires && now>=r.expires) return '已到期';
  if(r.quota && total>=r.quota) return '配额已用完';
  return '';
}
function remoteInboundReason(p,total) {
  return remoteLimitReason(p,total)||(!$('remote-enabled').checked?'总开关关闭':
    !p.clients.some(c=>c.enabled&&!remoteAccountLimit(c.account_id))?'无可用客户端':'');
}
function remoteAccountLimit(id) {
  const a=remoteAccount(id),st=remoteUsage[id]||{};
  return a?remoteLimitReason(a,(st.up??a.imported_up??0)+(st.down??a.imported_down??0)):'客户端不存在';
}
function remoteUsageLabel(a) {
  const reason=remoteAccountLimit(a.id);
  if(reason) return reason;
  const bindings=accountBindings(a.id);
  if(!bindings.length) return '未绑定入站';
  const enabled=bindings.filter(p=>p.clients.some(c=>c.account_id===a.id&&c.enabled));
  if(!enabled.length) return '所有绑定均停用';
  const reasons=enabled.map(p=>{
    const st=remoteInboundUsage[p.id]||{};
    return remoteInboundReason(p,(st.up??p.imported_up??0)+(st.down??p.imported_down??0));
  });
  if(reasons.every(Boolean)) return '入站不可用：'+[...new Set(reasons)].join('、');
  return '已配置可用';
}
function remoteLastActive(st) {
  return st.last_active?`最近采样到流量：${esc(new Date(st.last_active*1000).toLocaleString())}`:'最近活跃：暂无采样记录';
}
function remoteLimitNotice(record,total) {
  const now=Math.floor(Date.now()/1000),notes=[];
  if(record.quota) {
    const remaining=Math.max(0,record.quota-total),percent=total/record.quota*100;
    notes.push(`剩余 ${fmtBytes(remaining)} / ${fmtBytes(record.quota)}`);
    if(percent>=80&&remaining>0) notes.push('配额用量 ≥ 80%');
    if(!remaining) notes.push('配额已用完');
  }
  if(record.expires) {
    const seconds=record.expires-now;
    notes.push(seconds<=0?'已到期':seconds<=604800?`将在 ${Math.ceil(seconds/86400)} 天内到期`:'到期：'+new Date(record.expires*1000).toLocaleString());
  }
  return esc(notes.join(' · '));
}
function renderRemoteManagement() {
  const filter=$('remote-account-filter');
  const old=filter.value;
  filter.innerHTML='<option value="">全部客户端</option>'+remoteOptions(remoteDraft.groups,[old]);
  $('remote-accounts-list').innerHTML=visibleRemoteAccounts().map(a=>{
    const data=remoteUsage[a.id] || {};
    const links=accountBindings(a.id).map(p=>p.name).join('、') || '未绑定入站';
    const groups=a.groups.map(id=>remoteGroup(id)?.name).filter(Boolean).join('、');
    const up=data.up ?? a.imported_up ?? 0,down=data.down ?? a.imported_down ?? 0;
    return `<div class="node"><span>
      <label><input type="checkbox" style="width:auto" data-select-remote="${esc(a.id)}" ${remoteSelected.has(a.id)?'checked':''}> <b>${esc(a.name)}</b></label> · ${remoteUsageLabel(a)}
      <br><small>${esc(links)}${groups?' · '+esc(groups):''}${a.note?' · '+esc(a.note):''}</small>
      <br><small>↑ ${fmtBytes(up)} · ↓ ${fmtBytes(down)}${a.quota||a.expires?' · '+remoteLimitNotice(a,up+down):' · 无配额与到期限制'}</small>
      <br><small>${remoteLastActive(data)}</small>
      </span><span class="ops"><button class="gray sm" data-edit-remote="${esc(a.id)}">编辑</button>
      ${a.token?`<button class="gray sm" data-sub-remote="${esc(a.id)}">订阅地址</button>`:''}
      <button class="gray sm" data-share-remote="${esc(a.id)}">导出链接</button></span></div>`;
  }).join('') || '<p class="muted">没有符合条件的客户端。</p>';
  $('remote-groups-list').innerHTML=remoteDraft.groups.map(g=>{
    const members=groupRemoteMembers(g.id);
    const bytes=members.reduce((sum,a)=>{
      const st=remoteUsage[a.id] || {};
      return sum+(st.up??a.imported_up??0)+(st.down??a.imported_down??0);
    },0);
    return `<div class="node"><span><b>${esc(g.name)}</b> · ${members.length} 人 · ${fmtBytes(bytes)}
      <br><small>${esc(g.note)}${g.host?' · '+esc(g.host):''}</small></span>
      <span class="ops"><button class="gray sm" data-edit-group="${esc(g.id)}">编辑成员</button>
      ${g.token?`<button class="gray sm" data-sub-group="${esc(g.id)}">订阅地址</button>`:''}
      <button class="gray sm" data-share-group="${esc(g.id)}">导出链接</button>
      <button class="gray sm" data-reset-group="${esc(g.id)}">重置流量</button>
      <button class="red sm" data-remove-group="${esc(g.id)}">删除</button></span></div>`;
  }).join('') || '<p class="muted">暂无分组。</p>';
  renderRemoteBulkTarget();
}
function groupRemoteMembers(id) { return remoteDraft.accounts.filter(a=>a.groups.includes(id)); }
function editRemoteAccount(id='') {
  const a=remoteAccount(id) || newRemoteAccount('');
  remoteAccountEdit=id;
  $('remote-account-title').textContent=id?'编辑客户端':'新增客户端';
  $('remote-account-name').value=a.name;
  $('remote-account-note').value=a.note;
  $('remote-account-quota').value=a.quota/remoteGiB;
  $('remote-account-expiry').value=remoteDate(a.expires);
  $('remote-account-enabled').checked=a.enabled;
  $('remote-account-host').value=a.host || '';
  $('remote-account-token').checked=Boolean(a.token);
  $('remote-account-groups').innerHTML=remoteOptions(remoteDraft.groups,a.groups);
  $('remote-account-dialog').showModal();
}
$('remote-account-form').addEventListener('submit',event=>{
  event.preventDefault();
  const a=remoteAccount(remoteAccountEdit) || newRemoteAccount('');
  const name=$('remote-account-name').value.trim();
  const host=$('remote-account-host').value.trim();
  if(!name) { toast('请填写客户端名称');return; }
  if(host && !validRemoteHost(host)) {toast('请输入域名、IPv4 或 IPv6');return;}
  const quota=remoteQuota('remote-account-quota');
  const expires=remoteValue('remote-account-expiry')===remoteDate(a.expires)?a.expires:remoteDateValue('remote-account-expiry');
  if(!Number.isSafeInteger(quota)||quota<0) {toast('流量配额超出有效范围');return;}
  if(!Number.isSafeInteger(expires)||expires<0||expires>253402300799) {toast('到期时间超出有效范围');return;}
  Object.assign(a,{name,note:$('remote-account-note').value.trim(),enabled:$('remote-account-enabled').checked,
    quota,expires,
    groups:[...$('remote-account-groups').selectedOptions].map(o=>o.value),host,
    token:$('remote-account-token').checked?(a.token||remoteToken()):''});
  if(!remoteAccountEdit) remoteDraft.accounts.push(a);
  for(const p of accountBindings(a.id)) for(const c of p.clients) if(c.account_id===a.id) c.name=name;
  $('remote-account-dialog').close();
  manageRemoteDraft();
});
function editRemoteGroup(id='') {
  remoteGroupEdit=id;
  const g=remoteGroup(id) || {name:'',note:'',host:''};
  $('remote-group-name').value=g.name;
  $('remote-group-note').value=g.note;
  $('remote-group-host').value=g.host;
  $('remote-group-token').checked=Boolean(g.token);
  $('remote-group-members').innerHTML=remoteOptions(remoteDraft.accounts,groupRemoteMembers(id).map(a=>a.id));
  $('remote-group-dialog').showModal();
}
$('remote-group-form').addEventListener('submit',event=>{
  event.preventDefault();
  const name=$('remote-group-name').value.trim();
  const host=$('remote-group-host').value.trim();
  if(!name || remoteDraft.groups.some(g=>g.name===name&&g.id!==remoteGroupEdit)) {toast('请填写独立的分组名称');return;}
  if(host && !validRemoteHost(host)) {toast('请输入域名、IPv4 或 IPv6');return;}
  const g=remoteGroup(remoteGroupEdit) || {id:remoteId('g')};
  Object.assign(g,{name,host,note:$('remote-group-note').value.trim(),
    token:$('remote-group-token').checked?(g.token||remoteToken()):''});
  if(!remoteGroupEdit) remoteDraft.groups.push(g);
  const selected=new Set([...$('remote-group-members').selectedOptions].map(o=>o.value));
  for(const a of remoteDraft.accounts) {
    if(selected.has(a.id) && !a.groups.includes(g.id)) a.groups.push(g.id);
    else if(!selected.has(a.id)) a.groups=a.groups.filter(id=>id!==g.id);
  }
  $('remote-group-dialog').close();
  manageRemoteDraft();
});
function deleteRemoteGroup(id) {
  if(!confirm('删除此分组并解除成员关系？客户端会保留。')) return;
  remoteDraft.groups=remoteDraft.groups.filter(g=>g.id!==id);
  for(const a of remoteDraft.accounts) a.groups=a.groups.filter(g=>g!==id);
  manageRemoteDraft();
}
function selectVisibleRemoteAccounts() {
  for(const a of visibleRemoteAccounts()) remoteSelected.add(a.id);
  renderRemoteManagement();
}
function renderRemoteBulkTarget() {
  const op=$('remote-account-operation').value;
  const label=$('remote-bulk-target-label');
  const target=$('remote-bulk-target');
  const old=target.value;
  const inbound=op==='attach'||op==='detach';
  const group=op==='group'||op==='ungroup';
  label.hidden=!inbound&&!group;
  $('remote-bulk-target-text').textContent=inbound?'入站':'分组';
  target.innerHTML='<option value="">选择目标</option>'+remoteOptions(inbound?remoteDraft.inbounds:group?remoteDraft.groups:[],[old]);
}
function removeAccountBinding(p, ids) {
  p.clients=p.clients.filter(c=>!ids.has(c.account_id));
  if(!p.clients.some(c=>c.enabled)) p.enabled=false;
}
function remoteUUID() {
  const bytes=crypto.getRandomValues(new Uint8Array(16));
  bytes[6]=(bytes[6]&15)|64;
  bytes[8]=(bytes[8]&63)|128;
  const chars=Array.from(bytes,x=>x.toString(16).padStart(2,'0')).join('');
  return [chars.slice(0,8),chars.slice(8,12),chars.slice(12,16),chars.slice(16,20),chars.slice(20)].join('-');
}
function attachRemoteAccounts(inbound,accounts) {
  const existing=new Set(inbound.clients.map(c=>c.account_id));
  const candidates=accounts.filter(a=>!existing.has(a.id));
  if(inbound.clients.length+candidates.length>128) {toast('每个入站最多绑定 128 人');return false;}
  for(const a of candidates) {
    inbound.clients.push(newRemoteBinding(inbound.protocol,inbound.method,a));
  }
  return true;
}
async function resetRemoteUsage(ids) {
  if(!ids.length) {toast('请选择已有客户端');return;}
  if(remoteModified) {toast('请先应用当前草稿，再重置流量');return;}
  if(!confirm('将选中 '+ids.length+' 个客户端的累计流量归零？')) return;
  try {
    const r=await api({action:'reset_remote_usage',data:JSON.stringify(ids)});
    await loadRemoteAccess();
    toast(r.msg);
  } catch(e) {toast(e.message);}
}
function applyRemoteBulk() {
  const accounts=remoteDraft.accounts.filter(a=>remoteSelected.has(a.id));
  if(!accounts.length) {toast('请先选择客户端');return;}
  const op=$('remote-account-operation').value;
  const target=$('remote-bulk-target').value;
  const ids=new Set(accounts.map(a=>a.id));
  if(op==='reset') {resetRemoteUsage([...ids]);return;}
  if(op==='renew') {openRemoteBulk('adjust');return;}
  if(op==='enable'||op==='disable') for(const a of accounts) a.enabled=op==='enable';
  if(op==='group'||op==='ungroup') {
    if(!remoteGroup(target)) {toast('请选择分组');return;}
    for(const a of accounts) {
      if(op==='group'&&!a.groups.includes(target)) a.groups.push(target);
      if(op==='ungroup') a.groups=a.groups.filter(g=>g!==target);
    }
  }
  if(op==='attach'||op==='detach') {
    const p=remoteDraft.inbounds.find(i=>i.id===target);
    if(!p) {toast('请选择入站');return;}
    if(op==='attach'&&!attachRemoteAccounts(p,accounts)) return;
    if(op==='detach') removeAccountBinding(p,ids);
  }
  if(op==='delete') {
    if(!confirm('从草稿删除 '+ids.size+' 个客户端及其入站绑定？')) return;
    for(const p of remoteDraft.inbounds) removeAccountBinding(p,ids);
    remoteDraft.accounts=remoteDraft.accounts.filter(a=>!ids.has(a.id));
    for(const id of ids) remoteSelected.delete(id);
  }
  manageRemoteDraft();
}
function bulkRemoteCreate() { openRemoteBulk('add'); }
function openRemoteBulk(mode) {
  remoteBulkMode=mode;
  $('remote-bulk-form').reset();
  $('remote-bulk-title').textContent=mode==='add'?'批量新增客户端':'批量调整选中客户端';
  $('remote-bulk-names-label').hidden=mode!=='add';
  $('remote-bulk-dialog').showModal();
}
$('remote-bulk-form').addEventListener('submit',event=>{
  event.preventDefault();
  const quota=$('remote-bulk-quota').value===''?null:remoteQuota('remote-bulk-quota');
  const expires=$('remote-bulk-clear-expiry').checked?0:$('remote-bulk-expiry').value?remoteDateValue('remote-bulk-expiry'):null;
  if(quota!==null&&(!Number.isSafeInteger(quota)||quota<0)) {toast('流量配额超出有效范围');return;}
  if(expires!==null&&(!Number.isSafeInteger(expires)||expires<0||expires>253402300799)) {toast('到期时间超出有效范围');return;}
  let accounts;
  if(remoteBulkMode==='add') {
    const names=$('remote-bulk-names').value.split(/\r?\n/).map(s=>s.trim()).filter(Boolean);
    if(!names.length||names.length>128) {toast('每次填写 1–128 个客户端名称');return;}
    accounts=names.map(newRemoteAccount);
    remoteDraft.accounts.push(...accounts);
    remoteSelected.clear();
    for(const a of accounts) remoteSelected.add(a.id);
  } else accounts=remoteDraft.accounts.filter(a=>remoteSelected.has(a.id));
  for(const a of accounts) {
    if(quota!==null) a.quota=quota;
    if(expires!==null) a.expires=expires;
  }
  $('remote-bulk-dialog').close();
  manageRemoteDraft();
});
function validRemoteHost(host) {
  if(/^[A-Za-z0-9][A-Za-z0-9.-]*$/.test(host)) return true;
  if(!/^(?:\[[0-9a-f:.]+\]|[0-9a-f:.]+)$/i.test(host)||!host.includes(':')) return false;
  try { new URL('http://'+remoteLinkHost(host));return true; } catch { return false; }
}
function remoteLinkHost(host) { return host.includes(':')&&!host.startsWith('[')?`[${host}]`:host; }
function remoteLink(p,c,host) {
  const name=p.name+' · '+(remoteAccount(c.account_id)?.name||c.name);
  const label=encodeURIComponent(name),address=`${remoteLinkHost(host)}:${p.port}`;
  const security=p.security||'none', opts=p.transport_options||{};
  const type=(p.transport==='raw'?'tcp':p.transport)||'tcp';
  if(p.protocol==='shadowsocks') {
    if(type!=='tcp'||security!=='none') return '';
    const password=p.method.startsWith('2022-')?`${p.password}:${c.credential}`:c.credential;
    const auth=p.method.startsWith('2022-')?`${p.method}:${encodeURIComponent(password)}`:remoteURLB64((c.ss_method||p.method)+':'+password);
    return `ss://${auth}@${address}#${label}`;
  }
  const query=new URLSearchParams({type,security});
  if(type==='ws'||type==='httpupgrade'||type==='xhttp') {
    if(opts.path) query.set('path',opts.path);
    if(opts.host||opts.headers?.Host) query.set('host',opts.host||opts.headers.Host);
    if(type==='xhttp'&&opts.mode) query.set('mode',opts.mode);
    if(type==='xhttp'&&opts.extra) query.set('extra',JSON.stringify(opts.extra));
  } else if(type==='grpc') {
    if(opts.serviceName) query.set('serviceName',opts.serviceName);
    if(opts.authority) query.set('authority',opts.authority);
    if(opts.multiMode) query.set('mode','multi');
  } else if(type==='tcp'&&opts.header?.type&&opts.header.type!=='none') return '';
  else if(type==='kcp') {
    if(opts.header?.type) query.set('headerType',opts.header.type);
    if(opts.seed) query.set('seed',opts.seed);
  }
  const share=p.share_options||{};
  if(security==='reality') {
    if(!p.public_key||!p.server_names?.length||p.protocol==='vmess') return '';
    query.set('pbk',p.public_key);query.set('sid',p.short_ids?.[0]||'');
    query.set('sni',share.serverName||p.server_names[0]);query.set('fp',share.fingerprint||'chrome');
    if(share.spiderX) query.set('spx',share.spiderX);
  } else if(security==='tls') {
    if(share.serverName||p.tls_server_name) query.set('sni',share.serverName||p.tls_server_name);
    if(share.fingerprint) query.set('fp',share.fingerprint);
  }
  if(p.protocol==='vless') {
    query.set('encryption','none');if(c.flow) query.set('flow',c.flow);
  } else if(p.protocol==='vmess') {
    if(!['tcp','ws','grpc','kcp'].includes(type)) return '';
    return 'vmess://'+remoteTextB64(JSON.stringify({v:'2',ps:name,add:host.replace(/^\[|\]$/g,''),port:String(p.port),
      id:c.credential,aid:'0',scy:c.vmess_security||'auto',net:type,type:query.get('headerType')||query.get('mode')||'none',
      host:query.get('host')||query.get('authority')||'',path:query.get('path')||query.get('serviceName')||query.get('seed')||'',
      tls:security==='tls'?'tls':'',sni:query.get('sni')||''}));
  }
  return `${p.protocol}://${encodeURIComponent(c.credential)}@${address}?${query}#${label}`;
}
function exportRemoteLinks(accounts, group) {
  const ids=new Set(accounts.map(a=>a.id));
  const available=remoteDraft.inbounds.filter(p=>{
    const st=remoteInboundUsage[p.id]||{};
    return !remoteInboundReason(p,(st.up??p.imported_up??0)+(st.down??p.imported_down??0))
      &&p.clients.some(c=>c.enabled&&ids.has(c.account_id)&&!remoteAccountLimit(c.account_id));
  });
  let host='';
  if(available.some(p=>p.scope==='wan')) {
    host=prompt('WAN 客户端连接地址（域名、IPv4 或 IPv6）',group?.host||accounts[0]?.host||'');
    if(host===null) return;
    host=host.trim();
    if(!validRemoteHost(host)) {toast('请填写有效的 WAN 连接地址');return;}
  }
  const links=[];
  for(const p of available) {
    for(const c of p.clients) if(c.enabled&&ids.has(c.account_id)&&!remoteAccountLimit(c.account_id)) {
      const address=p.scope==='lan'?remoteLanAddress:host;
      const link=address&&remoteLink(p,c,address);
      if(link) links.push(link);
    }
  }
  if(!links.length) {toast('没有可导出的已启用绑定');return;}
  const url=URL.createObjectURL(new Blob([links.join('\n')+'\n'],{type:'text/plain;charset=utf-8'}));
  const a=document.createElement('a');
  a.download=(group?.name||'远程客户端')+'-节点.txt';
  a.href=url;
  a.click();
  setTimeout(()=>URL.revokeObjectURL(url),1000);
}
function showRemoteSubscription(record) {
  if(!record?.token) {toast('请先为此记录启用订阅');return;}
  if(remoteModified) {toast('先校验并应用草稿，再复制订阅地址');return;}
  const url=new URL('cgi-bin/remote-sub.sh',location.href);
  url.searchParams.set('token',record.token);
  prompt('复制订阅地址。持有地址的人可以读取对应的节点凭据。',url.href);
}
$('remote-accounts-list').addEventListener('change',event=>{
  const id=event.target.dataset.selectRemote;
  if(id) { if(event.target.checked) remoteSelected.add(id);else remoteSelected.delete(id); }
});
$('remote-accounts-list').addEventListener('click',event=>{
  const d=event.target.dataset;
  if(d.editRemote) editRemoteAccount(d.editRemote);
  if(d.shareRemote) exportRemoteLinks([remoteAccount(d.shareRemote)]);
  if(d.subRemote) showRemoteSubscription(remoteAccount(d.subRemote));
});
$('remote-groups-list').addEventListener('click',event=>{
  const d=event.target.dataset;
  if(d.editGroup) editRemoteGroup(d.editGroup);
  if(d.shareGroup) exportRemoteLinks(groupRemoteMembers(d.shareGroup),remoteGroup(d.shareGroup));
  if(d.subGroup) showRemoteSubscription(remoteGroup(d.subGroup));
  if(d.resetGroup) resetRemoteUsage(groupRemoteMembers(d.resetGroup).map(a=>a.id));
  if(d.removeGroup) deleteRemoteGroup(d.removeGroup);
});
renderRemoteManagement();
