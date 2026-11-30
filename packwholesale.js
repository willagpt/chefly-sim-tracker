/* WHOLESALE ORDERS ON THE PACK PLAN
   Wholesale clients order by email, per venue. Those meals are added here, by hand,
   ON TOP of the website orders for a pack date — website numbers are never changed.

   The meal is the same meal, so the kitchen and the line work to the total. What
   differs is the finish: website meals are sleeved, wholesale meals go out unsleeved
   in trays/boxes. So every dish carries wholesale_qty (the unsleeved part of its
   planned_qty) and the pack screen shows the split.

   All writes go through RPCs (sim_pack_wholesale_add / _cancel), which also work on a
   locked day — the order rows themselves are the audit trail. This file only renders
   the card and the form; packing.js calls pwLoad() and pwCard() if they exist, so the
   packing screen keeps working without it. */

let pwOrders=[], pwReady=false, pwOpen=false, pwBusy=false
let pwMenu=null, pwMenuDate=null, pwNames={clients:[],venues:[]}
let pwDraft={client:'',venue:'',reference:'',note:'',filter:'',qty:{}}
let pwPackDate=null   // when the viewed day has no pack list: the date that does (where orders belong)
let pwSort='name'   // dish list order in the form: 'name' (A-Z) or 'sku' (numeric)

window.pwLoad=async function(d){
  try{
    const q=await sb.from('sim_pack_wholesale_orders').select('*').eq('plan_date',d).is('cancelled_at',null).order('created_at')
    if(q.error){pwReady=false;pwOrders=[];return}
    pwReady=true; pwOrders=q.data||[]
    pwPackDate=null
    if(!packRuns.length){
      // Orders belong on the pack-list date, not on a production day. Find it to point there.
      const n=await sb.from('sim_pack_shifts').select('shift_date').gt('shift_date',d).not('locked_at','is',null).order('shift_date').limit(1)
      pwPackDate=(n.data&&n.data[0]&&n.data[0].shift_date)||(packNextStaged&&packNextStaged.date)||null
    }
  }catch(e){pwReady=false;pwOrders=[]}
}

function _pwDate(){return (packShift&&packShift.shift_date)||null}
function _pwDateLabel(d){return new Date(d+'T12:00:00').toLocaleDateString('en-GB',{weekday:'long',day:'numeric',month:'long'})}
function _pwCanEdit(){
  const d=_pwDate(), today=new Date().toISOString().slice(0,10)
  return !!d && d>=today && typeof isManagerUp==='function' && isManagerUp()
}
// Adding needs a pack list on the viewed day; removing a misplaced order does not.
function _pwCanAdd(){return _pwCanEdit()&&packRuns.length>0}
function _pwDraftTotals(){
  let dishes=0, meals=0
  Object.keys(pwDraft.qty).forEach(k=>{const n=Number(pwDraft.qty[k])||0; if(n>0){dishes++;meals+=n}})
  return {dishes,meals}
}

window.pwCard=function(){
  if(!pwReady) return ''
  const canEdit=_pwCanEdit()
  if(!pwOrders.length&&!canEdit) return ''
  const d=_pwDate()
  const meals=pwOrders.reduce((s,o)=>s+(Number(o.qty)||0),0)
  const groups=[], byId={}
  pwOrders.forEach(o=>{ if(!byId[o.order_id]){byId[o.order_id]={id:o.order_id,first:o,lines:[]};groups.push(byId[o.order_id])} byId[o.order_id].lines.push(o) })

  let h=`<div class="card"><div style="display:flex;justify-content:space-between;align-items:center;gap:8px;flex-wrap:wrap">
    <h2 style="margin:0">Wholesale orders <span class="muted" style="font-size:12px;font-weight:400">· unsleeved · added on top of the website</span></h2>
    ${_pwCanAdd()&&!pwOpen?`<button class="ghost sm" onclick="pwOpenForm()">+ Add wholesale order</button>`:''}
  </div>`
  if(!packRuns.length){
    h+=`<div style="margin-top:10px;padding:10px 12px;border-radius:10px;background:rgba(245,158,11,.12);border:1px solid rgba(245,158,11,.4);font-size:13px">
      <b style="color:#fcd34d">This day has no pack list, so wholesale orders are not added or shown here.</b>
      <span class="muted">They live on the pack-list date${pwPackDate?' — '+esc(_pwDateLabel(pwPackDate)):''}.</span>
      ${pwPackDate&&typeof packViewHistory==='function'?`<div style="margin-top:8px"><button class="green sm" onclick="packViewHistory('${pwPackDate}')">Open ${esc(_pwDateLabel(pwPackDate))} →</button></div>`:''}
    </div>`
    if(!groups.length){h+='</div>';return h}
    h+=`<p style="color:#fca5a5;font-size:13px;margin:10px 0 0">⚠ The order below was entered on this day by mistake. Remove it and add it on the pack-list date instead.</p>`
  }

  if(!groups.length){
    h+=`<p class="muted" style="margin:8px 0 0">No wholesale orders on this day's plan.</p>`
  } else {
    h+=`<p class="muted" style="margin:8px 0 6px"><b style="color:var(--txt)">${groups.length}</b> order${groups.length===1?'':'s'} · <b style="color:var(--txt)">${meals.toLocaleString()}</b> meals to pack unsleeved. Already included in the dish list and the kitchen's numbers.</p>`
    groups.forEach(g=>{
      const f=g.first, gm=g.lines.reduce((s,l)=>s+(Number(l.qty)||0),0)
      const when=f.created_at?new Date(f.created_at).toLocaleString('en-GB',{weekday:'short',hour:'2-digit',minute:'2-digit'}):''
      h+=`<div class="task-item" style="flex-direction:column;align-items:stretch;gap:4px">
        <div style="display:flex;justify-content:space-between;align-items:center;gap:8px;flex-wrap:wrap">
          <span><b style="font-size:15px">${esc(f.client)}</b>${f.venue?` <span class="muted">— ${esc(f.venue)}</span>`:''}${f.reference?` <span class="pill off">${esc(f.reference)}</span>`:''}</span>
          <span style="display:flex;gap:10px;align-items:center"><b>${gm}</b><span class="muted" style="font-size:12px">meals</span>${canEdit?`<a class="link" style="font-size:12px" onclick="pwCancel('${g.id}','')">Remove order</a>`:''}</span>
        </div>
        ${g.lines.map(l=>`<div style="display:flex;justify-content:space-between;gap:8px;font-size:13px"><span style="flex:1;min-width:0"><span class="muted">SKU ${esc(l.sku)}</span> ${esc(l.dish_name)}</span><span style="flex-shrink:0;display:flex;gap:10px;align-items:center"><b>${l.qty}</b>${canEdit&&g.lines.length>1?`<a class="link" style="font-size:12px" onclick="pwCancel('${g.id}','${l.id}')">remove</a>`:''}</span></div>`).join('')}
        <div class="muted" style="font-size:11px">Added${f.created_by_name?' by '+esc(f.created_by_name):''}${when?' · '+esc(when):''}${f.note?' · '+esc(f.note):''}</div>
      </div>`
    })
  }

  if(pwOpen&&_pwCanAdd()) h+=_pwForm(d)
  h+='</div>'
  return h
}

function _pwForm(d){
  const noList=!packRuns.length
  const menu=(pwMenuDate===d&&pwMenu)||null
  const f=(pwDraft.filter||'').trim().toLowerCase()
  const tot=_pwDraftTotals()
  let h=`<div style="margin-top:12px;padding:12px;border:1px dashed var(--line);border-radius:10px">
    <div style="display:flex;justify-content:space-between;align-items:center;gap:8px"><b>New wholesale order — pack list for ${esc(_pwDateLabel(d))}</b><a class="link" style="font-size:13px" onclick="pwCloseForm()">✕ Close</a></div>`
  if(noList) h+=`<p style="color:#fcd34d;font-size:13px;margin:8px 0 0">⚠ No dish list is loaded on this day. Wholesale orders belong on the pack-list date — pick it with “View / prep day” above before adding.</p>`
  h+=`<div style="display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:8px;margin-top:10px">
      <input id="pwClient" list="pwClientList" placeholder="Client (e.g. the group)" value="${esc(pwDraft.client)}" oninput="pwDraft.client=this.value" />
      <input id="pwVenue" list="pwVenueList" placeholder="Venue / location" value="${esc(pwDraft.venue)}" oninput="pwDraft.venue=this.value" />
      <input id="pwRef" placeholder="Reference / PO (optional)" value="${esc(pwDraft.reference)}" oninput="pwDraft.reference=this.value" />
      <input id="pwNote" placeholder="Note (optional)" value="${esc(pwDraft.note)}" oninput="pwDraft.note=this.value" />
    </div>
    <datalist id="pwClientList">${pwNames.clients.map(c=>`<option value="${esc(c)}"></option>`).join('')}</datalist>
    <datalist id="pwVenueList">${pwNames.venues.map(c=>`<option value="${esc(c)}"></option>`).join('')}</datalist>`
  if(!menu){
    h+=`<p class="muted" style="margin-top:10px">Loading the live menu…</p></div>`
    return h
  }
  h+=`<input id="pwFilter" placeholder="Find a dish or SKU…" value="${esc(pwDraft.filter)}" oninput="pwFilterRows(this.value)" style="margin-top:10px;width:100%" />
    <div style="display:flex;justify-content:space-between;gap:8px;margin-top:8px;font-size:11px;color:var(--muted)"><span style="flex:1">LIVE MENU — type the wholesale quantity against each dish ordered · sort: <a class="link" style="font-size:11px;${pwSort==='sku'?'font-weight:800;text-decoration:underline':''}" onclick="pwSetSort('sku')">SKU</a> · <a class="link" style="font-size:11px;${pwSort==='name'?'font-weight:800;text-decoration:underline':''}" onclick="pwSetSort('name')">Name</a></span><span style="min-width:70px;text-align:right">WEBSITE</span><span style="min-width:84px;text-align:right">WHOLESALE</span></div>
    <div id="pwRows" style="max-height:340px;overflow-y:auto;border-top:1px solid var(--line)">`
  const _skuN=x=>{const n=Number(x.sku);return isNaN(n)?Infinity:n}
  const sorted=[...menu].sort((a,b)=>pwSort==='sku'?((_skuN(a)-_skuN(b))||String(a.sku).localeCompare(String(b.sku))):String(a.dish_name||'').localeCompare(String(b.dish_name||'')))
  sorted.forEach(m=>{
    const hay=(String(m.sku)+' '+String(m.dish_name||'')).toLowerCase()
    const hide=f&&hay.indexOf(f)<0
    const v=pwDraft.qty[m.sku]!=null?pwDraft.qty[m.sku]:''
    h+=`<div class="pw-row" data-hay="${esc(hay)}" style="display:${hide?'none':'flex'};align-items:center;gap:8px;padding:5px 0;border-bottom:1px solid var(--line);font-size:14px">
      <span style="flex:0 0 auto;min-width:34px;font-weight:900;color:var(--accent)">${esc(m.sku)}</span>
      <span style="flex:1;min-width:0">${esc(m.dish_name)}${m.on_menu?'':' <span class="muted" style="font-size:11px">(on plan, not on live menu)</span>'}${m.wholesale_qty?` <span class="muted" style="font-size:11px">· ${m.wholesale_qty} wholesale already</span>`:''}</span>
      <span class="muted" style="min-width:70px;text-align:right;font-size:13px">${m.website_qty||0}</span>
      <input type="number" inputmode="numeric" min="0" step="1" data-sku="${esc(m.sku)}" value="${esc(v)}" placeholder="0" oninput="pwSetQty(this)" style="width:84px;text-align:center" />
    </div>`
  })
  h+=`</div>
    <div style="display:flex;justify-content:space-between;align-items:center;gap:10px;flex-wrap:wrap;margin-top:10px">
      <span id="pwTotals" class="muted" style="font-size:13px">${_pwTotalsText(tot)}</span>
      <button class="green sm" id="pwSaveBtn" onclick="pwSave()" ${pwBusy?'disabled':''}>Add to this day's plan</button>
    </div>
    <div id="pwMsg" class="msg"></div>
  </div>`
  return h
}
function _pwTotalsText(t){return t.meals?`<b style="color:var(--txt)">${t.meals.toLocaleString()}</b> wholesale meals across <b style="color:var(--txt)">${t.dishes}</b> dish${t.dishes===1?'':'es'} — packed unsleeved`:'Nothing entered yet.'}

/* In-app confirmation, styled like the rest of the tracker (the browser's own popup
   ignores the theme). Resolves true on confirm, false on cancel / Esc / backdrop. */
function _pwConfirm(o){
  return new Promise(res=>{
    const old=document.getElementById('pwConfirmModal'); if(old)old.remove()
    const m=document.createElement('div'); m.id='pwConfirmModal'
    m.style.cssText='position:fixed;inset:0;background:rgba(0,0,0,.65);z-index:1100;overflow-y:auto;padding:60px 12px 20px'
    const rows=(o.rows||[]).map(r=>`<div style="display:flex;justify-content:space-between;gap:12px;padding:7px 0;border-bottom:1px solid var(--line);font-size:14px"><span class="muted">${esc(r[0])}</span><b style="text-align:right">${esc(r[1])}</b></div>`).join('')
    m.innerHTML=`<div class="card" style="max-width:440px;margin:0 auto">
      <h2 style="margin:0 0 4px">${esc(o.title)}</h2>
      ${o.big?`<div style="text-align:center;margin:12px 0 6px"><div style="font-size:34px;font-weight:900;line-height:1;color:${o.danger?'#fca5a5':'#7dd3fc'}">${esc(o.big)}</div><div class="muted" style="font-size:12px;margin-top:4px">${esc(o.bigLabel||'')}</div></div>`:''}
      ${rows}
      ${o.note?`<p class="muted" style="font-size:13px;margin:10px 0 0">${esc(o.note)}</p>`:''}
      <div style="display:flex;gap:10px;margin-top:14px">
        <button class="ghost" id="pwCfNo" style="flex:1">Cancel</button>
        <button class="${o.danger?'red':'green'}" id="pwCfYes" style="flex:1">${esc(o.ok||'Confirm')}</button>
      </div></div>`
    const done=v=>{document.removeEventListener('keydown',onKey);m.remove();res(v)}
    const onKey=e=>{if(e.key==='Escape')done(false)}
    document.addEventListener('keydown',onKey)
    m.onclick=e=>{if(e.target===m)done(false)}
    document.body.appendChild(m)
    document.getElementById('pwCfNo').onclick=()=>done(false)
    const y=document.getElementById('pwCfYes'); y.onclick=()=>done(true); if(y.focus)y.focus()
  })
}
window.pwSetQty=function(el){
  const sku=el.getAttribute('data-sku'), n=Math.floor(Number(el.value))
  if(el.value===''||!(n>0)) delete pwDraft.qty[sku]; else pwDraft.qty[sku]=n
  const t=$('pwTotals'); if(t)t.innerHTML=_pwTotalsText(_pwDraftTotals())
}
window.pwSetSort=function(k){pwSort=(k==='sku')?'sku':'name';renderPacking()}
window.pwFilterRows=function(v){
  pwDraft.filter=v
  const f=(v||'').trim().toLowerCase()
  document.querySelectorAll('#pwRows .pw-row').forEach(r=>{r.style.display=(!f||r.getAttribute('data-hay').indexOf(f)>=0)?'flex':'none'})
}
window.pwOpenForm=async function(){
  if(!_pwCanAdd())return
  pwOpen=true
  const d=_pwDate()
  renderPacking()
  const [mq,nq]=await Promise.all([
    sb.rpc('sim_pack_wholesale_menu',{p_date:d}),
    sb.from('sim_pack_wholesale_orders').select('client,venue').order('created_at',{ascending:false}).limit(400)
  ])
  if(mq.error){pwOpen=false;renderPacking();alert(mq.error.message);return}
  pwMenu=mq.data||[]; pwMenuDate=d
  const rows=(nq&&nq.data)||[]
  pwNames={clients:[...new Set(rows.map(r=>r.client).filter(Boolean))],venues:[...new Set(rows.map(r=>r.venue).filter(Boolean))]}
  renderPacking()
  const c=$('pwClient'); if(c&&!pwDraft.client)c.focus()
}
window.pwCloseForm=function(){pwOpen=false;renderPacking()}

window.pwSave=async function(){
  if(pwBusy)return
  const d=_pwDate(), mel=$('pwMsg')
  const client=(pwDraft.client||'').trim()
  if(!client){msg(mel,'Enter the client name.',false);return}
  const lines=Object.keys(pwDraft.qty).map(k=>({sku:k,qty:Math.floor(Number(pwDraft.qty[k]))})).filter(l=>l.qty>0)
  if(!lines.length){msg(mel,'Type a quantity against at least one dish.',false);return}
  const meals=lines.reduce((s,l)=>s+l.qty,0)
  const venue=(pwDraft.venue||'').trim()
  if(!await _pwConfirm({title:'Add this wholesale order?',big:'+'+meals.toLocaleString(),bigLabel:'MEALS · PACKED UNSLEEVED',
    rows:[['Client',client]].concat(venue?[['Venue',venue]]:[]).concat([['Pack list',_pwDateLabel(d)],['Dishes',String(lines.length)]]),
    note:'Added on top of the website orders. The kitchen and pack numbers go up by '+meals.toLocaleString()+'.',ok:'Add to plan'}))return
  if(pwBusy)return
  pwBusy=true; const b=$('pwSaveBtn'); if(b)b.disabled=true
  const {error}=await sb.rpc('sim_pack_wholesale_add',{p_date:d,p_client:client,p_venue:pwDraft.venue||null,p_reference:pwDraft.reference||null,p_lines:lines,p_note:pwDraft.note||null})
  pwBusy=false
  if(error){const b2=$('pwSaveBtn'); if(b2)b2.disabled=false; msg($('pwMsg'),error.message,false);return}
  pwDraft={client:pwDraft.client,venue:'',reference:'',note:'',filter:'',qty:{}}
  pwOpen=false; pwMenu=null
  await loadPacking()
}

window.pwCancel=async function(orderId,lineId){
  if(!_pwCanEdit())return
  const g=pwOrders.filter(o=>o.order_id===orderId&&(!lineId||o.id===lineId))
  if(!g.length)return
  const meals=g.reduce((s,o)=>s+(Number(o.qty)||0),0)
  if(!await _pwConfirm({title:lineId?'Remove this dish from the order?':'Remove this wholesale order?',big:'−'+meals.toLocaleString(),bigLabel:'MEALS OFF THE PLAN',danger:true,
    rows:[['Client',g[0].client]].concat(g[0].venue?[['Venue',g[0].venue]]:[]).concat(lineId?[['Dish',g[0].dish_name]]:[['Dishes',String(g.length)]]),
    note:'The kitchen and pack numbers go down by '+meals.toLocaleString()+'. Dishes already started or packed cannot be reduced.',ok:'Remove'}))return
  const {error}=await sb.rpc('sim_pack_wholesale_cancel',{p_order_id:orderId,p_line_id:lineId||null})
  if(error){alert(error.message);return}
  pwMenu=null
  await loadPacking()
}
