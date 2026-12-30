// Detached WKWebView test. No live pasteboard, accessibility or microphone calls.
const q=s=>document.querySelector(s), ok=(v,label)=>{if(!v)throw Error(label)}, click=s=>{ok(q(s),s);q(s).click()}, next=()=>new Promise(r=>setTimeout(r,60))
const prefs={asr:{provider:'none',endpoint:'',model:'',allowRemote:false},text:{provider:'none',endpoint:'',model:'',allowRemote:false},locale:'zh-CN',targetLanguages:['English'],translationTarget:'English',microphone:'auto',preferBuiltIn:true,sound:false,theme:'light',showDock:true,audioRetention:'discard',useDictionary:false,learnStyle:true,shortcuts:{dictation:['Fn'],translation:['Fn + Left Shift'],ask:['Fn + Space'],command:['Cmd + Shift + K']}}
const r={items:[{id:'one',scope:'应用',where:'Codex',eligible:true,title:'按步骤分行',before:'先检查权限。再测试录音。',after:'1. 先检查权限。\n2. 再测试录音。',count:6,reversed:0}],observeOnly:true,total:10,learned:2,changed:4,hint:2,matched:1,watched:5,reversed:0,recent:[{date:Date.now(),reason:'已跳过 <b>sample</b>'}],skips:{'已跳过':8}}
state={expression:r,preferences:prefs,records:[],terms:[],devices:[],phase:'idle',current:null,message:'',permissions:{},shortcutsEnabled:false,appleSpeech:{},credentials:{},connections:{},version:'test',dataDirectory:'isolated'}
const base={dynamic:true,approved:false,paused:false,conflict:false,ready:true,count:3,speechCount:3,editCount:0,uses:0,lastUsed:0,reason:''}
r.spokenCount=18
r.shadowBuild=true
r.spoken=[
 {...base,id:'d1',kind:'edit',scope:'工作聊天 · 句首',title:'省去开头的「然后」',before:'然后',after:'',speechCount:0,editCount:4,count:4,reason:'你在相同位置多次删掉了这个连接词。'},
 {...base,id:'d2',kind:'restore',scope:'文档 · 句尾',title:'保留「再过一遍」',before:'再检查一次',after:'再过一遍',approved:true,speechCount:5,count:5,uses:2,lastUsed:Date.now()-3600000},
 {...base,id:'d3',kind:'phrase',scope:'通用 · 句中',title:'顺手带上',before:'',after:'顺手带上',ready:false,reason:'只记录出现频次。'},
 {...base,id:'d4',kind:'edit',scope:'邮件 · 句首',title:'开场白',before:'您好',after:'你好',conflict:true,approved:true,editCount:3,reason:'观察到相反的修改。'},
 {...base,id:'d5',kind:'edit',scope:'文档 · 段尾',title:'保留原格式',before:'以上',after:'以上。',paused:true,editCount:4},
 {...base,id:'d6',kind:'edit',scope:'聊天 · 句尾',title:'<b>测试</b>',before:'<a>',after:'<em>',ready:false,editCount:1,reason:'<i>尚需观察</i>'},
 {id:'fixed',title:'常用「帮我看看」',before:'帮我看一下资料。',after:'帮我看看资料。',ready:false,count:2,approved:false}
]
const writes=[]
window.webkit={messageHandlers:{native:{postMessage:async ({action,args})=>{
 ok(action==='spokenControl','wrong command')
 const x=r.spoken.find(y=>y.id===args.id)
 ok(x&&Object.keys(args).sort().join()==='action,id','unexpected payload')
 writes.push(args.action+':'+x.id)
 if(args.action==='forget')r.spoken=r.spoken.filter(y=>y!==x)
 else {x.approved=args.action==='approve';x.paused=!x.approved}
 return state
}}}}
const control=(id,a)=>'[data-id="'+id+'"][data-spoken="'+a+'"]'
const hit=async(id,a)=>{click(control(id,a));await next()}
const tab=async i=>{click('[data-memory="tab"][data-value="'+i+'"]');await next()}
const panel=()=>q('.zv-spoken')
const home=()=>[...q('#homeStyleCard').querySelectorAll('.em-stats b')].map(b=>b.textContent).join('/')
const card=id=>q(control(id,'ask')).closest('.em-sample')
const fits=()=>{for(const node of document.querySelectorAll('#settingsScroll,.zv-spoken .em-sample,.spoken-evidence,.spoken-source'))ok(node.scrollWidth<=node.clientWidth+1,'overflow '+node.className)}
render()
ok(home()==='18/1/1','home must exclude disabled, conflict, discovery and legacy edit counters')
click('.style-report-link');await next()
fits()
ok(card('d1').innerText.includes('删除这段文字')&&card('d1').innerText.includes('核实修改 4 次'),'verified deletion')
ok(card('d2').innerText.includes('已应用 2 次')&&card('d2').innerText.includes('上次应用')&&card('d2').innerText.includes('文档 · 句尾')&&card('d2').innerText.includes('再过一遍'),'scope and uses')
ok(!card('d3').querySelector('.em-compare')&&!q(control('d3','approve'))&&!q(control('d3','pause')),'phrase is discovery only')
ok(!q(control('d4','approve'))&&!q(control('d4','pause'))&&card('d4').innerText.includes('有冲突'),'conflict cannot apply')
ok(card('d5').innerText.includes('已停用')&&q(control('d5','approve')),'pause allows re-enable')
ok(card('d6').textContent.includes('<b>测试</b>')&&card('d6').textContent.includes('<i>尚需观察</i>')&&!card('d6').querySelector('a,i,em'),'HTML escaped')
ok(card('fixed').textContent.includes('再有 1 条')&&!writes.length,'legacy progress')
if(kind==='settings'||kind==='narrow'||kind==='dark'){
 if(kind==='dark')document.body.classList.add('dark')
 q('#styleReport').scrollIntoView({block:'start'})
 await next();fits()
 return 'PASS '+kind
}
await hit('d1','approve')
ok(home()==='18/0/2'&&q(control('d1','pause')),'enable')
await hit('d1','pause');ok(home()==='18/0/1','pause excludes pending')
await hit('d5','approve')
await hit('d3','ask');await hit('d3','cancel')
ok(writes.length===3,'cancel forget')
await hit('d3','ask');await hit('d3','forget')
ok(!q(control('d3','ask'))&&writes.join()==='approve:d1,pause:d1,approve:d5,forget:d3','forget just one')
prefs.learnStyle=false;renderHomeStyle();renderSettings()
ok(!q('[data-spoken="approve"]')&&home()==='18/0/0','global pause')
await tab(2)
ok(q('#styleReport').innerText.includes('不代表常用表达的应用次数'),'legacy audit separate')
await tab(3)
for(const label of ['带盐指纹','短片段','不回溯历史','不会另存原句副本'])ok(q('#styleReport').innerText.includes(label),label)
await tab(0)
r.spoken=[];renderSettings()
ok(panel().textContent.includes('已暂停'),'disabled coaching')
prefs.learnStyle=true;renderSettings()
ok(panel().textContent.includes('三件不同的事')&&panel().textContent.includes('原输入框'),'empty guidance')
document.body.classList.add('dark');fits()
return 'PASS open expression'
