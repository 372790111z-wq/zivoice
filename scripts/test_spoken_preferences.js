// Detached WKWebView test. No live pasteboard, accessibility or microphone calls.
const q=s=>document.querySelector(s), ok=(v,label)=>{if(!v)throw Error(label)}, click=s=>{ok(q(s),s);q(s).click()}, next=()=>new Promise(r=>setTimeout(r,60))
const prefs={asr:{provider:'none',endpoint:'',model:'',allowRemote:false},text:{provider:'none',endpoint:'',model:'',allowRemote:false},locale:'zh-CN',targetLanguages:['English'],translationTarget:'English',microphone:'auto',preferBuiltIn:true,sound:false,theme:'light',showDock:true,audioRetention:'discard',useDictionary:false,learnStyle:true,shortcuts:{dictation:['Fn'],translation:['Fn + Left Shift'],ask:['Fn + Space'],command:['Cmd + Shift + K']}}
const r={items:[{id:'one',scope:'应用',where:'Codex',eligible:true,title:'按步骤分行',before:'先检查权限。再测试录音。',after:'1. 先检查权限。\n2. 再测试录音。',count:6,reversed:0}],observeOnly:true,total:10,learned:2,changed:4,hint:2,matched:1,watched:5,reversed:0,recent:[{date:Date.now(),reason:'已跳过 <b>sample</b>'}],skips:{'已跳过':8}}
state={expression:r,preferences:prefs,records:[],terms:[],devices:[],phase:'idle',current:null,message:'',permissions:{},shortcutsEnabled:false,appleSpeech:{},credentials:{},connections:{},version:'test',dataDirectory:'isolated'}
r.spokenCount=12
r.spoken=[{id:'polite',title:'礼貌开头（请帮我）',before:'请整理资料。',after:'请帮我整理资料。',count:3,approved:false,ready:true},
          {id:'look',title:'看看',before:'帮我看一下文档。',after:'帮我看看文档。',count:2,approved:false,ready:false}]
const writes=[]
r.shadowBuild=true
r.audit={threshold:30,lifetime:{changed:0,learned:0,pending:0,skipped:0,hits:0,predicted:0,conflicts:0}}
window.webkit={messageHandlers:{native:{postMessage:async ({action,args})=>{
 ok(action==='spokenControl','separate from shadow controls')
 const x=r.spoken.find(x=>x.id===args.id);ok(x,'known choice');writes.push(args.action)
 if(args.action==='forget')r.spoken=r.spoken.filter(z=>z!==x)
 else x.approved=args.action==='approve'
 return state
}}}}
render()
click('.style-report-link');await next()
const panel=()=>q('.zv-spoken')
const button=(a,id='polite')=>'[data-spoken="'+a+'"][data-id="'+id+'"]'
const hit=async a=>{click(button(a));await next()}
const fits=()=>{const el=q('#settingsScroll');ok(el.scrollWidth<=el.clientWidth+1,'overflow')}
ok(panel()&&panel().innerText.includes('12 次口述'),'home routes to spoken progress')
ok(!q(button('approve','look'))&&panel().innerText.includes('再有 1 条'),'early')
ok(panel().innerText.includes('请帮我整理资料。')&&!writes.length,'preview without write')
fits()
await hit('approve');ok(q(button('pause'))&&panel().innerText.includes('已启用'),'approved')
await hit('pause');ok(q(button('approve')),'pause')
await hit('ask');await hit('cancel');ok(writes.length===2,'cancel')
await hit('ask');await hit('forget');ok(!q(button('approve'))&&writes.join()==='approve,pause,forget','delete only selected')
r.spoken=[];renderSettings()
ok(panel().innerText.includes('三件不同的事'),'empty coaching')
document.body.classList.add('dark');fits()
return 'PASS'
