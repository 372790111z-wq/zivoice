// Run as the body of callAsyncJavaScript in a detached WKWebView.
// Use a generated native report after 12 synthetic verified edits.
const q=s=>document.querySelector(s), all=s=>[...document.querySelectorAll(s)]
let count=0
function assert(ok,name){if(!ok)throw Error(name);count++}
const card=q('#homeStyleCard')
state.styleFeedback='未找到可独立学习的安全句子'
state.styleHintsSent=[]
renderHomeStyle()
assert(q('.style-counts strong').textContent==='12','count')
assert(all('.style-counts strong')[1].textContent==='2','active')
assert(card.innerText.includes('安全句子'),'skip')
assert(q('.style-home-num').innerText==='40.0%','average')
assert(all('.style-home-cat').length===5,'scenes')
assert(card.scrollWidth<=card.clientWidth+1,'home width')
state.styleHintsSent=['看看']
window.ZiVoiceNativeEvent({type:'styleFeedback',message:'已记录'})
assert(card.innerText.includes('已向 B3 提示「看看」'),'hint')
q('.style-report-link').click()
await Promise.resolve()
assert(!q('#settingsModal').hidden,'opened')
assert(all('[data-style-scenario]').length===5,'scenario report')
assert(all('.style-dim-row').length===25,'dimensions')
assert(q('#styleReport').innerText.includes('WorkBuddy'),'mapped')
assert(q('#styleReport').innerText.includes('T3 Code'),'developer')
assert(all('.style-scenario-card,.style-dim-grid,.style-dim-row,#settingsScroll').every(e=>e.scrollWidth<=e.clientWidth+1),'fit')
q('#styleResetAsk').click()
q('#styleResetCancel').click()
assert(state.styleReport.totalCorrections===12,'cancel')
state.preferences.learnStyle=false
renderHomeStyle()
assert(card.innerText.includes('已暂停')&&!card.innerText.includes('已向 B3'),'paused')
assert(all('.style-counts strong')[1].textContent==='0','paused active')
state.preferences.learnStyle=true
const saved=state.styleReport
state.styleReport=null;state.styleFeedback='';state.styleHintsSent=[]
renderHomeStyle()
assert(q('.style-home-num').innerText==='—'&&q('.style-counts strong').innerText==='0','empty')
state.styleReport=saved
state.styleFeedback='已记录本次用词调整'
renderHomeStyle()
close('#settingsModal')
card.scrollIntoView({block:'center'})
assert(q('#settingsModal').hidden&&card.getBoundingClientRect().right<=innerWidth+1,'return')
return 'PASS style '+count
