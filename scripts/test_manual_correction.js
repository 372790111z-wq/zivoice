// Detached WKWebView test. No live pasteboard, accessibility or microphone calls.
const q=s=>document.querySelector(s), ok=(v,label)=>{if(!v)throw Error(label)}, click=s=>{ok(q(s),s);q(s).click()}, next=()=>new Promise(r=>setTimeout(r,60))
const prefs={asr:{provider:'none',endpoint:'',model:'',allowRemote:false},text:{provider:'none',endpoint:'',model:'',allowRemote:false},locale:'zh-CN',targetLanguages:['English'],translationTarget:'English',microphone:'auto',preferBuiltIn:true,sound:false,theme:'light',showDock:true,audioRetention:'discard',useDictionary:false,learnStyle:true,shortcuts:{dictation:['Fn'],translation:['Fn + Left Shift'],ask:['Fn + Space'],command:['Cmd + Shift + K']}}
const r={items:[{id:'one',scope:'应用',where:'Codex',eligible:true,title:'按步骤分行',before:'先检查权限。再测试录音。',after:'1. 先检查权限。\n2. 再测试录音。',count:6,reversed:0}],observeOnly:true,total:10,learned:2,changed:4,hint:2,matched:1,watched:5,reversed:0,recent:[{date:Date.now(),reason:'已跳过 <b>sample</b>'}],skips:{'已跳过':8}}
state={expression:r,preferences:prefs,records:[],terms:[],devices:[],phase:'idle',current:null,message:'',permissions:{},shortcutsEnabled:false,appleSpeech:{},credentials:{},connections:{},version:'test',dataDirectory:'isolated'}
const sample={id:'demo',mode:'dictation',createdAt:new Date().toISOString(),duration:3,status:'completed',deleted:false,
  rawText:'请用Coddex查看日志',finalText:'请用Coddex查看日志。',delivery:'dispatched'}
state.records=[sample]
state.terms=[{id:'known',text:'Codex',aliases:['扣得克斯'],deleted:false}]
const writes=[]
window.webkit={messageHandlers:{native:{postMessage:async ({action,args})=>{
 if(['addTerm','editTerm'].includes(action)){
  if(!args.text.trim())throw Error('请填写词汇')
  writes.push({action,args})
 }
 return state
}}}}
render()
navigate('history')
click('[data-open="demo"]')
const entry='#resultBody [data-record-correction]'
const select=el=>{
 const range=document.createRange()
 range.setStart(el.firstChild,2)
 range.setEnd(el.firstChild,8)
 const s=window.getSelection()
 s.removeAllRanges()
 s.addRange(range)
}
const save=async()=>{click('#addTerm');await next()}
click(entry)
ok(!q('#term').value&&!q('#termAliases').value,'no implicit text')
await save()
ok(!q('#termError').hidden&&!writes.length,'validation')
click('#termModal .compact-actions [data-close]')
ok(q('#termModal').hidden&&!q('#resultModal').hidden,'cancel')
select(q('#resultBody [data-correction-text]'))
click(entry)
ok(q('#termAliases').value==='Coddex'&&!q('#term').value,'only selected raw fragment')
q('#term').value='codex'
await save()
ok(!writes.length&&q('#addTerm').innerText==='确认追加','require explicit merge')
state.terms[0].aliases.push('寇戴克斯')
await save()
ok(!writes.length,'reconfirm changes')
await save()
ok(writes.length===1&&writes[0].action==='editTerm'&&writes[0].args.id==='known'&&writes[0].args.text==='Codex'&&writes[0].args.aliases.join('|')==='扣得克斯|寇戴克斯|Coddex','append only')
select(q('[data-annotation-id="zv-result-delivery"] [data-correction-text]'))
click(entry)
ok(q('#termAliases').value==='Coddex','selected output')
q('#term').value='NewCodex'
await save()
ok(writes.length===2&&writes[1].action==='addTerm'&&writes[1].args.aliases.join()==='Coddex','explicit add')
for(const change of [{deleted:true},{status:'failed'},{mode:'translation'},{mode:'ask'},{mode:'command'}]){
 state.records=[{...sample,...change}]
 renderResult('demo')
 ok(!q(entry),'ineligible '+JSON.stringify(change))
}
close('#resultModal')
openTerm('known')
ok(q('#termTitle').innerText==='编辑词汇'&&q('#termAliases').value.includes('扣得克斯'),'dictionary unchanged')
return 'PASS'
