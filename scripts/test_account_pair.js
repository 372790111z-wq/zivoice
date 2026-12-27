// WKWebView fixture. No real accounts, network, or consent UI.
const a={owner:'01234567-ABCD',email:'a@example.com',active:true,style:true,words:true,available:true,device:'Mac',currentMethod:'github',methods:[{method:'github',label:'a@example.com'}]}
const fake={preferences:{asr:{provider:'none'},text:{provider:'none'},shortcuts:{},targetLanguages:['English'],theme:innerHeight===650?'dark':'light'},terms:[],devices:[],records:[],phase:'idle',permissions:{},connections:{},credentials:{},appleSpeech:{},account:a}
let n=0,commits=0,flows=0
const check=(ok,k)=>{if(!ok)throw Error(k);n++}
window.webkit={messageHandlers:{native:{postMessage:async ({action,args})=>{
 check(action==='account'&&args.owner===a.owner,'bound owner')
 let d=a.pairFlow
 const {op,id}=args
 if(d)check(args.flow===d.id,'flow')
 if(op==='pairStart'){check(args.first==='github'&&id==='google','methods');a.pairFlow={id:'x'+(++flows),split:!!a.partner,first:'github',second:'google',emails:['',''],verified:[false,false],choices:{}}}
 if(op==='bind'){
   check(id==='google'&&args.confirmed,'one google authorization')
   d=a.pairFlow={id:'x'+(++flows),split:false,first:'github',second:'google',emails:['a@example.com','b@example.com'],verified:[true,true],reuse:true,choices:{}}
 }
 if(op==='pairStart'){a.pairFlow.reuse=true;a.pairFlow.verified[0]=true}
 if(op==='pairCancel')delete a.pairFlow
 if(op==='pairVerify'){d.verified[+id]=true;d.emails[+id]='user'+id+'@example.com'}
 if(op==='pairPreview'||op==='bind'){check(d.verified.every(Boolean),'both');Object.assign(d,{counts:[[5,1,3,10],[4,0,4,10],[7,1,5,18]],devices:[1,1,2],peer:'09876543-ABCD',created:1798360900,issues:d.split?[]:[{key:'one',title:'词典写法',first:'<em>Zero</em>',second:'zero'},{key:'two',title:'表达习惯',first:'A',second:'B'}]})}
 if(op==='pairChoose'){check(typeof args.second==='boolean','boolean');d.choices[id]=args.second}
 if(op==='pairCommit'){
  check(args.confirmed&&d.issues.every(x=>x.key in d.choices),'explicit')
  commits++
  a.partner=d.split?null:d.peer;a.principal=a.owner;a.partnerMethods=d.split?[]:['google','email']
  a.pairResult=d.split?'split':'merge';delete a.pairFlow
 }
 if(op==='pairDone')delete a.pairResult
 return fake
}}}}
state=fake;render();settingsOpen('账户')
const find=(op,id)=>document.querySelector('[data-sync="'+op+'"]'+(id!==undefined?'[data-id="'+id+'"]':''))
const hit=async(op,id)=>{
 const el=find(op,id)
 check(el&&!el.disabled,op+' '+id)
 el.click();for(let j=0;j<16;j++)await Promise.resolve()
 const scroll=document.querySelector('#settingsScroll')
 check(scroll.scrollWidth<=scroll.clientWidth+1,'width '+op)
}
await hit('methods');await hit('bindProvider','google')
check(!find('pairVerify','0')&&!find('pairVerify','1')&&!!find('pairLeave'),'preview immediately')
await hit('pairLeave');await hit('pairStay')
check(!!document.querySelector('.pairContent table'),'preview')
await hit('pairNext')
check(!document.querySelector('.pairPane em')&&!find('pairNext'),'escape')
await hit('pairChoose','0');await hit('pairNext');await hit('pairChoose','1');await hit('pairNext')
check(find('pairCommit').disabled,'consent')
await hit('pairPrev');await hit('pairNext')
document.querySelector('#pairAgree').click();await hit('pairCommit');check(commits===1,'one')
await hit('pairDone','copies');check(zvView.tab==='backups'&&!zvView.readError,'backup page');zsNavigate('home');await hit('methods');check(!!find('pairStart','email'),'split from either side');await hit('pairStart')
check(!find('pairVerify','0'),'current retained');await hit('pairVerify','1');await hit('pairNext');await hit('pairNext')
check(find('pairCommit').disabled,'fresh split consent')
document.querySelector('#pairAgree').click();await hit('pairCommit')
check(commits===2&&!a.partner,'split')
await hit('pairDone','');await hit('methods');await hit('bindProvider','google')
await hit('pairLeave');await hit('pairCancel');await hit('methods');await hit('bindProvider','google')
await new Promise(resolve=>setTimeout(resolve,30))
check(!!find('pairNext')&&!find('pairVerify','0')&&!document.body.innerText.includes('刷新失败'),'restart')
return 'PASS '+innerWidth+' '+fake.preferences.theme+' checks '+n
