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
 test(!!button,'missing '+op);button.click();await Promise.resolve();await Promise.resolve()
 test($('#settingsScroll').scrollWidth<=$('#settingsScroll').clientWidth+1,'overflow '+op)
}
await press('goSignup');test($('#zvPass').minLength===8,'minimum')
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
test(!!$('#zvMail')&&!$('#zvPass').value,'cleared')
test(!errors.length,errors.join(','))
fake.account={...fake.account,email:'test@example.com',devices:[{current:false,name:'Mac M6',id:'other',seen:1}]}
renderSettings()
return 'PASS UI '+innerWidth+' width, checks '+n
