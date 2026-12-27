const fake={preferences:{asr:{provider:'none'},text:{provider:'none'},shortcuts:{},targetLanguages:['English'],theme:innerHeight===782?'dark':'light'},terms:[],devices:[],records:[],phase:'idle',permissions:{},connections:{},credentials:{},appleSpeech:{},account:{available:true,style:true,words:true,editsCount:18,wordsCount:27,email:'demo@example.com',device:'Mac M5',active:true,owner:'example-owner',devices:Array.from({length:9},(_,i)=>({id:'device'+i,current:!i,name:'Mac M'+(5+i),seen:1798358910})),last:1798358910}}

let pending=[],requests=[],checks=0
const test=(ok,label)=>{if(!ok)throw Error(label);checks++}
const wait=()=>new Promise(r=>setTimeout(r,15))
window.webkit={messageHandlers:{native:{postMessage:({args})=>new Promise((resolve,reject)=>{requests.push(args.op);pending.push({resolve,reject})})}}}
state=fake;render();settingsOpen('账户')
await wait()
const tab=key=>document.querySelector('.zs-tabs [data-id="'+key+'"]')
const click=key=>tab(key).click()
const box=()=>Array.from(document.querySelectorAll('.zs-tabs [role="tab"]'),b=>{
 const r=b.getBoundingClientRect();return [r.x,r.y,r.width,r.height]
})
const initial=JSON.stringify(box()),tabs=document.querySelector('.zs-tabs')
const verify=(key,label)=>{
 const selected=document.querySelectorAll('.zs-tabs [aria-selected=true]')
 test(selected.length===1&&selected[0]===tab(key),'selection '+key)
 test(getComputedStyle(tab(key)).backgroundColor!==getComputedStyle(tab(key==='home'?'devices':'home')).backgroundColor,'selection visible')
 test(document.querySelector('#zsBody').textContent.includes(label),'content '+label)
 test(document.querySelector('#zsBody').getAttribute('aria-labelledby')===tab(key).id,'panel owner')
 test(document.querySelector('.zs-tabs')===tabs&&initial===JSON.stringify(box()),'stable positions '+JSON.stringify(box()))
 test(document.querySelector('#zsBody').scrollWidth<=document.querySelector('#zsBody').clientWidth+1,'overflow')
 test([...tabs.children].every(b=>!b.disabled),'navigation blocked')
}
verify('home','登录方式')
const pane=document.querySelector('#zsBody')
pane.scrollTop=67
test(pane.scrollTop===67,'home scroll')
click('devices')
verify('devices','已连接设备')
for(let j=0;j<6;j++){
 click('issues');verify('issues','词条冲突')
 click('home');verify('home','登录方式')
 test(pane.scrollTop===67,'restore home scroll')
 click('devices')
 click('backups');verify('backups','本机备份')
}
test(requests.join()==='devices'&&pending.length===1,'one outstanding read')
pending.shift().resolve({account:{...fake.account,notice:'obsolete',devices:[]}})
await wait()
test(requests.join()==='devices,backups'&&pending.length===1,'only latest read')
verify('backups','本机备份')
pending.shift().resolve({account:{...fake.account,backups:[{id:'b',date:1770311111,kind:'manual',words:1,changes:2}]}})
await wait();verify('backups','手动备份')
test(!pane.innerText.includes('obsolete'),'stale message')
click('devices');pending.shift().reject(Error('offline'))
await wait();verify('devices','刷新失败')
click('devices')
test(pending.length===1,'retry')
pending.shift().resolve({account:{...fake.account,devices:[...fake.account.devices,{id:'extra',name:'Office',seen:4}]}})
await wait();verify('devices','Office')
pane.scrollTop=113
test(pane.scrollTop===113,'device scroll')
render();verify('devices','Office')
test(pane.scrollTop===113,'keep position after broadcast')
tab('devices').dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight',bubbles:true}))
verify('issues','词条冲突')
test(document.activeElement===tab('issues'),'keyboard focus')
click('devices')
test(pane.scrollTop===113,'device scroll restored')
click('devices');test(pending.length===1,'no duplicate read')

click('home')
document.querySelector('[data-sync="openPeer"]').click()
const name=document.querySelector('#zsName')
name.focus();name.value='Living Room';name.setSelectionRange(2,6)
name.dispatchEvent(new Event('input',{bubbles:true}))
pending.shift().resolve({account:{...state.account,devices:state.account.devices.slice()}})
await wait()
const assertions=[]
assertions.push(document.querySelector('#zsName')?.value==='Living Room'&&document.activeElement===document.querySelector('#zsName')&&document.activeElement.selectionStart===2)
click('home')
click('devices');click('backups')
close('#settingsModal')
pending.shift().resolve({account:state.account})
await wait()
settingsOpen('账户');await wait()
click('backups')
assertions.push(pending.length===1)
if(!pending.length){click('home');click('backups')}
pending.shift().resolve({account:{...state.account,busy:true,backups:[]}})
await wait()
assertions.push(!document.querySelector('#zsBody').textContent.includes('暂无本机备份') && !!document.querySelector('[data-sync="retryRead"]') && state.account.backups.length===1)
test(assertions.every(Boolean),'rename, hidden queue, busy reply = '+assertions.join(','))
document.querySelector('[data-sync="retryRead"]').click()
test(pending.length===1,'retry busy backup')
pending.shift().resolve({account:{...state.account,backups:[{id:'old',kind:'restore',date:8123,words:4,changes:5}]}})
await wait()
test(document.querySelector('#zsBody').innerText.includes('恢复前'),'new backup visible')

click('devices')
const expired=state.account
state.account={...expired,email:'other@example.com',owner:'other',devices:[]}
render()
pending.shift().resolve({account:expired})
await wait()
test(state.account.owner==='other'&&state.account.devices.length===0,'stale owner ignored')
test(!document.querySelector('#zsBody').textContent.includes('Office')&&!!document.querySelector('[data-sync="methods"]:enabled'),'new owner unlocked')
click('backups')
pending.shift().resolve({account:{available:true,email:'',stage:'login'}})
await wait()
test(!document.querySelector('#zsPanel')&&!!document.querySelector('[data-sync="showEmail"]'),'expired session')
return 'PASS '+innerWidth+' '+fake.preferences.theme+' '+checks+' assertions'
