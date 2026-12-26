// Detached WKWebView test. No live pasteboard, accessibility or microphone calls.
const q=s=>document.querySelector(s), ok=(v,label)=>{if(!v)throw Error(label)}, click=s=>{ok(q(s),s);q(s).click()}, next=()=>new Promise(r=>setTimeout(r,60))
const prefs={asr:{provider:'none',endpoint:'',model:'',allowRemote:false},text:{provider:'none',endpoint:'',model:'',allowRemote:false},locale:'zh-CN',targetLanguages:['English'],translationTarget:'English',microphone:'auto',preferBuiltIn:true,sound:false,theme:'light',showDock:true,audioRetention:'discard',useDictionary:false,learnStyle:true,shortcuts:{dictation:['Fn'],translation:['Fn + Left Shift'],ask:['Fn + Space'],command:['Cmd + Shift + K']}}
const r={items:[{id:'one',scope:'应用',where:'Codex',eligible:true,title:'按步骤分行',before:'先检查权限。再测试录音。',after:'1. 先检查权限。\n2. 再测试录音。',count:6,reversed:0}],observeOnly:true,total:10,learned:2,changed:4,hint:2,matched:1,watched:5,reversed:0,recent:[{date:Date.now(),reason:'已跳过 <b>sample</b>'}],skips:{'已跳过':8}}
state={expression:r,preferences:prefs,records:[],terms:[],devices:[],phase:'idle',current:null,message:'',permissions:{},shortcutsEnabled:false,appleSpeech:{},credentials:{},connections:{},version:'test',dataDirectory:'isolated'}
window.webkit={messageHandlers:{native:{postMessage:async m=>{
 if(m.action==='expressionControl'){
 const a=m.args.action
 if(a==='apply'||a==='observe')r.observeOnly=a==='observe'
 if(a==='forget')r.items=[]
 if(a==='disable'||a==='resume')r.items[0].disabled=a==='disable'
 }
 return state
}}}}
render()
click('.style-report-link')
const hit=async (a,v)=>{click('[data-memory="'+a+'"]'+(v?'[data-value="'+v+'"]':''));await next()}
const fits=()=>{const x=q('#settingsScroll');ok(x.scrollWidth<=x.clientWidth+1,'width')}
const has=t=>q('#styleReport').innerText.includes(t)
ok(has('仅观察'),'default shadow');fits()
r.shadowBuild=true;r.provisional=1;r.predicted=0;r.hits=0
await hit('tab','2')
ok(!q('[data-memory="apply"]')&&has('后续修改预测命中率')&&has('—')&&has('50%'),'locked')
r.predicted=3;r.hits=2
await hit('tab','0');await hit('tab','2');ok(has('66.7%'),'rate');fits()
const base={changed:29,learned:12,pending:4,skipped:13,hits:0,predicted:0,conflicts:0}
r.audit={threshold:30,lifetime:base}
await hit('tab','2');ok(has('还差 1 次')&&q('.em-audit progress').value===29,'progress');fits()
r.audit.first={...base,changed:30,skipped:14,predicted:4,hits:3}
r.audit.assessment='继续观察 <b>test</b>'
r.audit.completedAt=Date.now()/1000
r.audit.lifetime={...base,changed:49,skipped:33}
await hit('tab','2');ok(has('前 30 条')&&has('累计核实修改 49 次')&&has('75%')&&has('<b>test</b>')&&!q('.em-audit progress'),'stable report');fits()
document.body.classList.add('dark');fits();document.body.classList.remove('dark')
delete r.audit
r.shadowBuild=false;await hit('tab','0')
await hit('apply');ok(has('可应用'),'enable')
await hit('filter','场景');ok(has('暂时没有'),'empty')
await hit('filter','全部');await hit('pick');await hit('disable');ok(has('已停用'),'paused')
await hit('resume');ok(has('可应用'),'resume')
await hit('tab','1');ok(has('<b>sample</b>'),'escape');fits()
await hit('tab','2');ok(has('50%')&&has('暂不可核实'),'denominators');fits()
await hit('tab','3');click('#styleResetAsk');click('#styleResetCancel');ok(r.items.length===1,'cancel')
await hit('tab','0');await hit('ask');await hit('cancel');ok(r.items.length===1,'keep')
await hit('ask');await hit('forget');ok(has('暂时没有'),'forget')
document.body.classList.add('dark');fits()
return 'PASS'
