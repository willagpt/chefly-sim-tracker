/* BOOT: runs last, after every other script has defined its functions.
   Decides the first screen and resumes an existing session. */

/* "Show password" under every password box (login, create account, first admin, set
   new password). On a shared tablet people could not see what they were typing. The
   box goes back to hidden whenever the tick is cleared; the kiosk PIN is left masked. */
;(function(){
  ['bPass','password','suPass','np1','np2'].forEach(function(id){
    var inp=document.getElementById(id); if(!inp||inp.dataset.showToggle)return
    inp.dataset.showToggle='1'
    var lab=document.createElement('label')
    lab.style.cssText='display:flex;align-items:center;gap:8px;margin:6px 0 10px;font-size:14px;color:var(--muted);cursor:pointer;user-select:none'
    var cb=document.createElement('input'); cb.type='checkbox'
    cb.style.cssText='width:20px;height:20px;margin:0;padding:0;flex:0 0 auto'
    cb.onchange=function(){inp.type=cb.checked?'text':'password'}
    lab.appendChild(cb); lab.appendChild(document.createTextNode('Show password'))
    inp.insertAdjacentElement('afterend',lab)
  })
})()
;(async()=>{
  try{ const {data:needs}=await sb.rpc('sim_needs_bootstrap'); if(needs){ setAuthView('bootstrap') } else { setAuthView('login') } }
  catch(e){ setAuthView('login') }
  const {data}=await sb.auth.getSession()
  if(data.session){ me=data.session.user; await afterAuth() }
})()
sb.auth.onAuthStateChange((event)=>{ if(event==='SIGNED_OUT'){ me=null } })
