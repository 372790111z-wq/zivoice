// Offscreen WKWebView only. Native bridge is replaced before any interactions.
const prefs={asr:{provider:'none'},text:{provider:'none'},shortcuts:{},targetLanguages:['English'],theme:'light'}
const fake={preferences:prefs,terms:[],devices:[],records:[],phase:'idle',permissions:{},connections:{},credentials:{},appleSpeech:{},account:{available:true,style:true,words:true,editsCount:18,wordsCount:27,email:'',device:'Mac M5'}}
let calls=[],errors=[]
const inbox=async ({action,args})=>{
 if(action!=='account')throw Error('unexpected bridge action')
 const a=fake.account
 calls.push(args.op)
 if(args.op==='signup')a.stage='verify'
 if(args.op==='cancel'){a.stage='login';if(args.password)throw Error('unexpected password')}
 if(['login','social'].includes(args.op)){
   test(args.automatic===true,'automatic login')
   Object.assign(a,{owner:uid,email:args.email||a.email,active:true,bound:true,generation:'rev1'})
 }
 if(args.op==='enable')a[args.id]=true
 if(args.op==='inspectBackup')a.selectedCopy={id:'copy',words:1,changes:2,issues:0,difference:1}
 if(args.op==='restore'){test(args.confirmed&&args.owner===uid,'confirmed');a.active=false;a.restored=true}
 if(args.op==='resolve')test(args.generation==='rev1'&&args.owner===uid&&args.aliases.length===1&&args.name==='GitHub','manual merge')
 if(args.op==='disable')a[args.id]=false
 if(args.op==='preview')a.review={words:args.words,style:args.style,editsTotal:30,wordsTotal:32,remoteWords:12,remoteEdits:12}
 if(args.op==='apply'){delete a.review;a.active=true;a.bound=true}
 if(args.op==='logout'){a.email='';a.active=false}
 return fake
}
window.webkit={messageHandlers:{native:{postMessage:inbox}}}
window.addEventListener('error',e=>errors.push(e.message))
state=fake;render();settingsOpen('账户')
let n=0
const test=(condition,msg)=>{if(!condition)throw Error(msg);n++}
const press=async op=>{
 const button=document.querySelector('[data-sync="'+op+'"]')
 test(!!button,'missing '+op);button.click();await wait()
 test($('#settingsScroll').scrollWidth<=$('#settingsScroll').clientWidth+1,'overflow '+op)
}
const uid='5E2BA877-58B7-4D65-9CBB-787A1872F450'
const base=window.webkit.messageHandlers.native
base.postMessage=async msg=>{
 const {op,id,owner,confirmed,keep}=msg.args
 const a=fake.account
 if(op==='social'){
   a.email='tester@example.com';a.owner=uid;a.verifiedEmail=true;a.currentMethod=id
   a.methods=[{method:id,label:'<i>tester</i>'}]
 }
 if(['methods','bind','unlink'].includes(op))test(owner===uid,'owner')
 if(op==='bind'){test(confirmed===true,'bind confirmed');a.methods.push({method:id,label:'Example'})}
 if(op==='unlink'){test(confirmed && keep==='email' && !!msg.args.password,'verify retained');a.methods=a.methods.filter(x=>x.method!==id)}
 if(op==='logout'){delete a.owner;delete a.methods}
 return inbox(msg)
}
const wait=async()=>{for(let tick=0;tick<8;tick++)await Promise.resolve()}
const pick=async (op,id)=>{
 const b=document.querySelector('[data-sync="'+op+'"][data-id="'+id+'"]')
 test(b&&!b.disabled,'missing '+op+' '+id)
 b.click();await wait()
 test($('#settingsScroll').scrollWidth<=$('#settingsScroll').clientWidth+1,'layout '+op)
}
const submit=async()=>{$('#zvAuth').requestSubmit();await wait()}
fake.account.restoring=true;renderSettings()
test(!$('.zv-choice')&&!$('[data-sync="stayLocal"]')&&$('#settingsBody').innerText.includes('正在恢复登录'),'no stale local-mode action')
fake.account.restoring=false;renderSettings()
test(document.querySelectorAll('.zv-choice').length===3,'login choices')
test([...document.querySelectorAll('.zv-choice')].map(b=>b.dataset.id||b.dataset.sync).join()==='google,github,showEmail','exact methods')
test(!$('#settingsBody').innerText.includes('Apple'),'no Apple entry')
await accountAction('startSocial','apple')
test(!document.querySelector('[data-sync="social"]')&&!calls.length,'stale action ignored')
await press('stayLocal')
test($('#settingsModal').hidden,'stay local')
settingsOpen('账户')
for(const id of ['google','github']){
 await pick('startSocial',id);await press('methodBack')
}
test(!calls.length,'no call on cancel')
await pick('startSocial','github');await press('social');await wait()
await press('methods');await wait()
test($('#settingsBody').innerText.includes('本次登录')&&!$('.zv-method i')&&!$('[data-sync="askUnlink"]'),'escaped and last protected')
fake.account.methods.push({method:'apple',label:'not visible'})
renderSettings()
test($$('.zv-method').length===3&&!$('[data-id="apple"]')&&!$('[data-sync="askUnlink"]'),'no stale identity or false fallback')
await accountAction('askBind','apple');test(!$('#zvAuth'),'unsupported bind')
fake.account.methods.pop()
await pick('askBind','email');await press('methodBack')
test(!calls.includes('bind'),'cancel link')
await pick('askBind','email')
test($('#zvPass').minLength===8,'password limit')
$('#zvPass').value='simulated';await submit()
await pick('bindProvider','google');test(!$('#zvAuth'),'one click provider')
await pick('askUnlink','google')
test(!$('#zvAuth [type=submit]'),'must choose retained')
await pick('keep','email')
$('#zvPass').value='simulated';await submit()
test(!$('[data-sync="askUnlink"][data-id="google"]'),'unlink')
test(calls.join()==='social,methods,bind,bind,unlink','no implicit merge')
await pick('askUnlink','github');await pick('keep','email')
const previous=$('#zvPass')
previous.value='simulated';previous.focus()
fake.account.email='';delete fake.account.owner;delete fake.account.methods
render()
test(!previous.value&&!previous.isConnected&&!methodOwner&&!methodView,'expiration clears focused verification field')
test(!!$('[data-sync="showEmail"]'),'expired session can log in again')
calls=[]
await press('showEmail');await press('goSignup');test($('#zvPass').minLength===8,'minimum')
$('#zvMail').value='test@example.com'
$('#zvPass').value='simulated'
$('#zvAuth').requestSubmit()
await new Promise(r=>setTimeout(r,25))
test(!$('#zvPass')&&$('#settingsBody').innerText.includes('检查邮箱'),'pending link')
await press('cancel');await press('goRecover');test(!$('#zvPass'),'forgot')
await press('cancel')
$('#zvMail').value='test@example.com'
$('#zvPass').value='simulated'
$('#zvAuth').requestSubmit()
await new Promise(r=>setTimeout(r,25))
test(!$('#zvPass')&&calls.join()==='signup,cancel,cancel,login','single request')
test(!!$('[data-sync="sync"]'),'active')
$('#zv-words').click();await wait()
test(calls.at(-1)==='disable'&&!$('#zv-words').checked,'immediate disable')
$('#zv-words').click();await wait()
test(calls.at(-1)==='enable','enable')
fake.account.devices=[{current:false,id:'peer',name:'<i>hello</i>',seen:5},...Array.from({length:6},(_,i)=>({current:!i,id:'mac'+i,name:'Mac '+i,seen:4}))]
fake.account.issues=[{local:{text:'GitHub',aliases:['github']},remote:{id:'w',text:'Git Hub',aliases:['github']}}]
fake.account.backups=[{kind:'manual',id:'copy',words:1,changes:2}]
renderSettings()
test(!$('.zv-account i'),'escape peer')
await press('morePeers');test($$('.zs-fleet button').length===7,'all peers')
await pick('syncTab','devices');await pick('peer','mac0')
test(!$('[data-sync="askRemove"]'),'protect self')
await pick('peer','peer');await press('rename')
$('#zsSearch').value='hello';zvFilter();test($$('.zs-peer:not([hidden])').length===1,'search')
await pick('peer','peer')
await press('askRemove');await press('back')
await pick('syncTab','issues');await pick('pick','edit');await press('resolve')
await press('defer');await press('showSolved')
await pick('syncTab','backups');await press('backup');await press('inspectBackup')
await press('closeCopy');test(!calls.includes('restore'),'cancel restore')
await press('inspectBackup');await press('restore');await pick('syncTab','home')
test($('#settingsBody').innerText.includes('已恢复本机备份'),'paused')
await press('askLogout');await press('logout')
await press('showEmail');test(!!$('#zvMail')&&!$('#zvPass').value,'cleared')
test(!errors.length,errors.join(','))
fake.account={...fake.account,email:'test@example.com',devices:[{current:false,name:'Mac M6',id:'other',seen:1}]}
renderSettings()
return 'PASS UI '+innerWidth+' width, checks '+n
