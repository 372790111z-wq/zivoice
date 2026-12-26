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
 if(args.op==='login')a.email=args.email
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
test(document.querySelectorAll('.zv-choice').length===4,'login choices')
await press('stayLocal')
test($('#settingsModal').hidden,'stay local')
settingsOpen('账户')
for(const id of ['apple','google','github']){
 await pick('startSocial',id);await press('methodBack')
}
test(!calls.length,'no call on cancel')
await pick('startSocial','github');await press('social');await wait()
await press('methods');await wait()
test($('#settingsBody').innerText.includes('本次登录')&&!$('.zv-method i')&&!$('[data-sync="askUnlink"]'),'escaped and last protected')
await pick('askBind','apple');await press('methodBack')
test(!calls.includes('bind'),'cancel link')
await pick('askBind','email')
test($('#zvPass').minLength===8,'password limit')
$('#zvPass').value='simulated';await submit()
await pick('askBind','google');await submit()
await pick('askUnlink','google')
test(!$('#zvAuth [type=submit]'),'must choose retained')
await pick('keep','email')
$('#zvPass').value='simulated';await submit()
test(!$('[data-sync="askUnlink"][data-id="google"]'),'unlink')
test(calls.join()==='social,methods,bind,bind,unlink','no implicit merge')
await press('askLogout');await press('logout');await wait()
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
test(!$('#zvPass')&&calls.join()==='signup,cancel,cancel,login','no auto upload')
$('#zv-words').click()
await press('preview')
test(!$('#settingsBody').innerText.includes('32 个'),'disabled words')
await press('apply');test(!!$('[data-sync="sync"]'),'active')
$('#zv-words').click();await new Promise(r=>setTimeout(r,25))
test(calls.at(-1)==='disable'&&!$('#zv-words').checked,'immediate disable')
$('#zv-words').click();await new Promise(r=>setTimeout(r,25))
test(calls.at(-1)==='preview'&&!!$('[data-sync="apply"]'),'enable needs review')
await press('apply')
fake.account.devices=[{current:false,id:'peer',name:'<i>hello</i>',seen:5}]
renderSettings()
test(!$('.zv-account i'),'escape peer')
await press('askRemove');await press('back')
await press('askLogout');await press('logout')
await press('showEmail');test(!!$('#zvMail')&&!$('#zvPass').value,'cleared')
test(!errors.length,errors.join(','))
fake.account={...fake.account,email:'test@example.com',devices:[{current:false,name:'Mac M6',id:'other',seen:1}]}
renderSettings()
return 'PASS UI '+innerWidth+' width, checks '+n
