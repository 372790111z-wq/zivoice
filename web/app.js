'use strict';
const iconPaths={
search:'<circle cx="10.5" cy="10.5" r="6.5"/><path d="m16 16 5 5"/>',plus:'<path d="M12 5v14M5 12h14"/>',chevron:'<path d="m9 5 7 7-7 7"/>',keyboard:'<rect x="2" y="5" width="20" height="14" rx="2"/><path d="M6 9h.01M10 9h.01M14 9h.01M18 9h.01M6 13h.01M10 13h.01M14 13h.01M18 13h.01M8 16h8"/>',globe:'<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3a17 17 0 0 0 0 18 17 17 0 0 0 0-18"/>',voice:'<path d="M3 10v4m4-8v12m5-16v20m5-16v12m4-8v4"/>',home:'<path d="m3 10 9-7 9 7v11h-7v-7h-4v7H3z"/>',history:'<path d="M3 11a9 9 0 1 1 3 8M3 4v7h7m2-4v5l3 2"/>',book:'<path d="M5 3h14v18H5a3 3 0 0 1 0-6h14M5 3a2 2 0 0 0-2 2v13"/>',user:'<circle cx="12" cy="12" r="9"/><circle cx="12" cy="9" r="3"/><path d="M6 19v-2a6 4 0 0 1 12 0v2"/>',inbox:'<path d="M4 4h16l2 12v5H2v-5zm-2 12h6l2 3h4l2-3h6"/>',settings:'<path d="m9 3-1 3-3 1-2 4 2 2v3l3 2 1 3h6l1-3 3-2v-3l2-2-2-4-3-1-1-3z"/><circle cx="12" cy="12" r="3"/>',help:'<circle cx="12" cy="12" r="9"/><path d="M9 9a3 3 0 1 1 5 2c-2 1-2 2-2 3m0 3h.01"/>',layers:'<path d="m2 7 10-5 10 5-10 5zm0 5 10 5 10-5M2 17l10 5 10-5"/>',audio:'<path d="M9 18V4l11-2v14M9 8l11-2"/><ellipse cx="6" cy="18" rx="3" ry="2"/><ellipse cx="17" cy="16" rx="3" ry="2"/>',pen:'<path d="m15 3 6 6-12 12H3v-6zm-2 2 6 6"/>',info:'<circle cx="12" cy="12" r="9"/><path d="M12 11v6m0-10h.01"/>',check:'<path d="m5 12 4 4L20 5"/>',mic:'<rect x="8" y="2" width="8" height="13" rx="4"/><path d="M5 10v2a7 7 0 0 0 14 0v-2m-7 9v3m-4 0h8"/>'};
const icon=n=>'<svg class="icon" viewBox="0 0 24 24" aria-hidden="true">'+(iconPaths[n]||iconPaths.info)+'</svg>';
iconPaths.copy='<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h2"/>';
iconPaths.retry='<path d="M4 11a8 8 0 1 1 2.1 6.5M4 5v6h6"/>';
iconPaths.chat='<path d="M21 11.5a8.5 8.5 0 0 1-12.5 7.5L3 20.5l1.5-5A8.5 8.5 0 1 1 21 11.5z"/>';
iconPaths.mail='<rect x="3" y="5" width="18" height="14" rx="2"/><path d="m3 7 9 6 9-6"/>';
iconPaths.document='<path d="M14 3H6a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V9z"/><path d="M14 3v6h6M8 13h8M8 17h5"/>';
iconPaths.assistant='<path d="M12 3l2.2 5.8L20 11l-5.8 2.2L12 19l-2.2-5.8L4 11l5.8-2.2z"/>';
iconPaths.developer='<path d="m8 9-4 3 4 3M16 9l4 3-4 3M13 6l-2 12"/>';
function renderIcons(root=document){root.querySelectorAll('[data-icon]').forEach(e=>e.innerHTML=icon(e.dataset.icon))}

const $=s=>document.querySelector(s), $$=s=>[...document.querySelectorAll(s)], esc=s=>String(s??'').replace(/[&<>"']/g,x=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[x]));
let settingsSaving=false;
let styleResetConfirm=false, styleResetPending=false;
let historyRetryPending=null;
let state=null, route='home', settingsTab='设置', editing=false, toastTimer, selectedRecord=null,shortcutEdit=null,termEditID=null,historyTab='all',termDialogGeneration=0,shortcutCaptureActive=false,captureRequest=0;

const refinementNames={punct:'仅标点',light:'轻度清理',natural:'自然整理',written:'书面表达'}
const modalStack=[];
const modalReturnFocus=new Map();
const keyCaps=s=>s.split(/\s*\+\s*/).filter(Boolean).map(k=>'<span class="key">'+esc(k)+'</span>').join('');
const modes={dictation:'口述',translation:'翻译',ask:'问答',command:'改写'};
const phases={idle:'就绪',starting:'正在启动',recording:'正在录音',processing_asr:'正在识别',processing_text:'正在处理文字',delivering:'正在交付'};
async function call(action,args={}){if(!window.webkit?.messageHandlers?.native)throw Error('请在 ZiVoice 桌面应用中使用此功能。浏览器预览不连接麦克风或模型。');return window.webkit.messageHandlers.native.postMessage({action,args})}
function toast(text){clearTimeout(toastTimer);$('#toast').textContent=text;$('#toast').hidden=false;toastTimer=setTimeout(()=>$('#toast').hidden=true,5500)}
async function act(action,args={}){try{const result=await call(action,args);if(result?.preferences){state=result;render()}return result}catch(e){toast(e.message||String(e));return null}}
function syncModals(){const top=modalStack.at(-1),preparing=document.querySelector('#firstRunSetup')?.hidden===false;if(top||preparing)hideHeatmapTooltip();$('.shell').inert=!!top||preparing;$$('.modal').forEach(x=>x.inert=preparing||(!x.hidden&&'#'+x.id!==top))}
function show(id,opener=document.activeElement){modalReturnFocus.set(id,opener);const old=modalStack.indexOf(id);if(old>=0)modalStack.splice(old,1);modalStack.push(id);$(id).hidden=false;syncModals();$(id).querySelector('button,input,select')?.focus();if(id==='#settingsModal')refreshRefinementLock()}
function close(id){$(id).hidden=true;const index=modalStack.indexOf(id);if(index>=0)modalStack.splice(index,1);if(id==='#termModal')termDialogGeneration++;if(id==='#settingsModal'){leaveSettings()}syncModals();const back=modalReturnFocus.get(id);if(back?.isConnected&&!back.closest('[inert]')&&back.getClientRects().length)back.focus();else{const fallback=modalStack.length?$(modalStack.at(-1)).querySelector('button,input,select'):route==='dictionary'?$('#newWord'):$('#nav button.active');fallback?.focus()}}
function dismissModals(){for(const id of [...modalStack].reverse())close(id)}
function navigate(page){hideHeatmapTooltip();dismissModals();route=page;$$('.shell>main>section').forEach(x=>x.hidden=x.id!==page);$$('#nav [data-page]').forEach(b=>b.classList.toggle('active',b.dataset.page===page));if(page==='history')renderHistory();if(page==='dictionary')renderTerms()}
function serviceName(config){if(config.provider==='apple')return 'Apple Speech · 设备端';if(['none','off'].includes(config.provider))return config.provider==='off'?'关闭':'未配置';return config.model||'未配置模型'}
function latestRun(stage){return state.records.find(x=>x[stage+'Run']&&(stage!=='text'||x.mode!=='dictation'))?.[stage+'Run']}
function runDescription(run){if(!run)return '无真实调用记录';return (run.status==='success'?'成功':'失败')+' · 请求 '+esc(run.requestedModel||'系统识别')+' · 服务回报 '+esc(run.reportedModel||'未回报')+(Number.isFinite(run.elapsedMs)?' · '+(run.elapsedMs/1000).toFixed(2)+' 秒':'')}
// Compare local calendar dates as ordinal days, including across DST changes.
function localDay(date) {
  return Date.UTC(date.getFullYear(), date.getMonth(), date.getDate()) / 86400000;
}
const typingUnitsPerMinute = 40;
function transcriptionUnits(text) {
  return ((text || '').match(/\p{Script=Han}|(?:(?!\p{Script=Han})[\p{L}\p{N}])+/gu) || []).length;
}
function deliveryBucket(record) {
  const code = record.delivery;
  if (record.deliveryRun?.status && record.deliveryRun.status !== code) return 'unknown';
  if (code === 'inserted') return record.deliveryRun?.status === 'inserted' ? 'confirmed' : 'legacy';
  return ['dispatched','displayed','unconfirmed','card'].includes(code) ? code : 'unknown';
}
const deliveryLabels = {confirmed:'回读确认', dispatched:'已发送粘贴', displayed:'仅确认显示',
  unconfirmed:'未能核验', card:'结果卡片', legacy:'旧版输入标记', unknown:'状态未知'};
function deliverySummary(s) {
  const parts = Object.entries(deliveryLabels)
    .filter(([key]) => s.delivery[key] || !['unknown','legacy'].includes(key))
    .map(([key,label]) => label + ' ' + s.delivery[key] + ' 次');
  return ['已处理 ' + s.sessions + ' 次', ...parts].join(' · ');
}
function homeInsights(records, now = new Date()) {
  const today = localDay(now), activity = new Map(), dailyUnits = new Map();
  const delivery = Object.fromEntries(Object.keys(deliveryLabels).map(key => [key,0]));
  let units = 0, seconds = 0, sessions = 0, inserted = 0, cards = 0;
  for (const record of records) {
    if (record.deleted || record.status !== 'completed') continue;
    const day = localDay(new Date(record.createdAt));
    if (!Number.isFinite(day) || day > today) continue;
    activity.set(day, (activity.get(day) || 0) + 1);
    const words = transcriptionUnits(record.rawText);
    units += words;
    dailyUnits.set(day, (dailyUnits.get(day) || 0) + words);
    seconds += Math.max(0, Number(record.duration) || 0);
    sessions++;
    delivery[deliveryBucket(record)]++;
    if (record.delivery === 'inserted') inserted++;
    if (record.delivery === 'card') cards++;
  }
  let longest = 0, run = 0, previous;
  for (const day of [...activity.keys()].sort((a,b) => a-b)) {
    run = day === previous + 1 ? run + 1 : 1;
    longest = Math.max(longest, run);
    previous = day;
  }
  const current = previous >= today - 1 ? run : 0;
  const savedMinutes = Math.max(0, Math.round(units / typingUnitsPerMinute - seconds / 60));
  return {today, activity, dailyUnits, units, seconds, sessions, delivery, inserted, cards, current, longest, savedMinutes};
}
function homeHeatmap(today) {
  const start = today - new Date(today * 86400000).getUTCDay() - 25 * 7;
  const months = [];
  for (let day = start; day <= today; day++) {
    const date = new Date(day * 86400000);
    if (day !== start && date.getUTCDate() !== 1) continue;
    const column = Math.floor((day - start) / 7) + 1;
    const month = date.getUTCMonth() + 1;
    const previous = months.at(-1);
    // The clipped first month and the next month can share the first week.
    if (previous?.column === column) previous.label = previous.label.replace(/月$/, '') + ' / ' + month + '月';
    else months.push({column, label:month + '月'});
  }
  return {start, months};
}
function minutesLabel(minutes) {
  if (minutes < 60) return minutes + '<em>分钟</em>';
  return Math.floor(minutes / 60) + '<em>小时</em>' + (minutes % 60 ? minutes % 60 + '<em>分钟</em>' : '');
}
function stats() {
  hideHeatmapTooltip();
  const s = homeInsights(state.records);
  const card = (value, label, hint = '') => '<div class="stat"><div class="num">' + value + '</div><p>' + label + '</p>' + (hint ? '<small>' + hint + '</small>' : '') + '</div>';
  $('#stats').innerHTML = card(s.units.toLocaleString(), '口述字数') +
    card(minutesLabel(s.savedMinutes), '预计节省时间', '按打字每分钟 ' + typingUnitsPerMinute + ' 字／词估算，已扣除口述时间') +
    card((s.seconds ? Math.round(s.units * 60 / s.seconds) : 0) + '<em>字／词每分钟</em>', '平均口述速度') +
    card(minutesLabel(Math.round(s.seconds / 60)), '总口述时间');
  $('#activityHead').innerHTML = [[s.activity.size,'活跃天数'],[s.current,'当前连续天数'],[s.longest,'最长连续天数']].map(([n,label]) =>
    '<div><strong>' + n + ' <small>天</small></strong>' + label + '</div>').join('');
  const {start, months} = homeHeatmap(s.today);
  $('#heatMonths').innerHTML = months.map((month,i) => '<span style="grid-column:' + month.column + ' / ' + (months[i+1]?.column || 27) + '">' + month.label + '</span>').join('');
  const dateLabel = new Intl.DateTimeFormat('zh-CN',{year:'numeric',month:'long',day:'numeric',timeZone:'UTC'});
  $('#heat').innerHTML = Array.from({length:182}, (_,i) => {
    const day = start + i;
    if (day > s.today) return '<span class="heat-future" aria-hidden="true"></span>';
    const count = s.activity.get(day) || 0;
    const words = s.dailyUnits.get(day) || 0;
    const level = count >= 8 ? 4 : count >= 4 ? 3 : count >= 2 ? 2 : count;
    const today = day === s.today;
    const date = (today ? '今天 · ' : '') + dateLabel.format(day * 86400000);
    const label = date + ' · ' + words.toLocaleString() + ' 字 · ' + count + ' 次录入';
    return '<button type="button" class="heat-cell freq-' + level + '" data-day="' + day + '" data-date="' + esc(date) + '" data-words="' + words + '" data-count="' + count + '" tabindex="' + (today ? '0' : '-1') + '"' + (today ? ' aria-current="date"' : '') + ' aria-label="' + esc(label) + '"></button>';
  }).join('');
  $('#sessionSummary').textContent = deliverySummary(s);
  $('#sessionSummary').title = '每次只计一项。已发送粘贴只表示发出了指令。旧版输入标记没有回读记录。';
}
let activeHeatmapCell = null;
function hideHeatmapTooltip() {
  const tooltip = $('#heatTooltip');
  if (tooltip) tooltip.hidden = true;
  if (activeHeatmapCell) {
    activeHeatmapCell.classList.remove('showing');
    activeHeatmapCell.removeAttribute('aria-describedby');
    activeHeatmapCell = null;
  }
}
function showHeatmapTooltip(cell) {
  if (!cell || !cell.isConnected || $('#home').hidden || $('.shell').inert) return;
  hideHeatmapTooltip();
  activeHeatmapCell = cell;
  cell.classList.add('showing');
  cell.setAttribute('aria-describedby','heatTooltip');
  const tooltip = $('#heatTooltip');
  tooltip.querySelector('.heat-tip-date').textContent = cell.dataset.date;
  tooltip.querySelector('.heat-tip-number').textContent = Number(cell.dataset.words).toLocaleString();
  tooltip.querySelector('.heat-tip-meta').textContent = Number(cell.dataset.count) ? cell.dataset.count + ' 次录入' : '当天未录入';
  tooltip.hidden = false;
  const anchor = cell.getBoundingClientRect(), box = tooltip.getBoundingClientRect();
  const left = Math.max(8,Math.min(innerWidth-box.width-8,anchor.left+anchor.width/2-box.width/2));
  const above = anchor.top-box.height-12, below = anchor.bottom+12;
  const monthBottom = $('#heatMonths').getBoundingClientRect().bottom;
  // Keep the requested month labels visible when either placement fits.
  const top = above >= Math.max(8,monthBottom+8) ? above : below+box.height <= innerHeight-8 ? below : above >= 8 ? above : innerHeight-box.height-8;
  tooltip.style.left = left + 'px';
  tooltip.style.top = Math.max(8,top) + 'px';
}
const heatmap = $('#heat');
const heatCell = event => event.target.closest?.('#heat .heat-cell');
heatmap.addEventListener('pointerover',event => showHeatmapTooltip(heatCell(event)));
heatmap.addEventListener('pointerout',hideHeatmapTooltip);
heatmap.addEventListener('click',event => showHeatmapTooltip(heatCell(event)));
heatmap.addEventListener('focusin',event => {
  const cell = heatCell(event);
  if (!cell) return;
  heatmap.querySelector('[tabindex="0"]')?.setAttribute('tabindex','-1');
  cell.tabIndex = 0;
  showHeatmapTooltip(cell);
});
heatmap.addEventListener('focusout',hideHeatmapTooltip);
heatmap.addEventListener('keydown',event => {
  if (event.key === 'Escape') { hideHeatmapTooltip(); return; }
  const cell = heatCell(event), steps = {ArrowLeft:-7,ArrowRight:7,ArrowUp:-1,ArrowDown:1};
  if (!cell || (!(event.key in steps) && event.key !== 'Home' && event.key !== 'End')) return;
  event.preventDefault();
  const cells = [...heatmap.querySelectorAll('.heat-cell')], index = cells.indexOf(cell);
  const next = event.key === 'Home' ? 0 : event.key === 'End' ? cells.length-1 : Math.max(0,Math.min(cells.length-1,index+steps[event.key]));
  cells[next].focus();
});
window.addEventListener('resize',hideHeatmapTooltip);
window.addEventListener('scroll',hideHeatmapTooltip,true);
window.addEventListener('blur',hideHeatmapTooltip);
document.addEventListener('visibilitychange',hideHeatmapTooltip);
function refreshAtMidnight() {
  const now = new Date();
  const midnight = new Date(now.getFullYear(), now.getMonth(), now.getDate()+1);
  setTimeout(() => { if (state) stats(); refreshAtMidnight(); }, midnight - now + 50);
}
refreshAtMidnight();
function styleReportData(){
 const enabled=state?.preferences?.learnStyle===true;
 if(state?.styleReport)return {...state.styleReport,enabled,activePreferenceCount:enabled?(state.styleReport.activePreferenceCount||0):0};
 const defs=[['chat','聊天','微信、飞书等即时聊天应用'],['mail','邮件','邮件客户端'],['document','文档','文档与笔记编辑器'],['assistant','AI 助手','AI 助手客户端'],['developer','开发工具','Codex、T3 Code、WorkBuddy、Antigravity 等']];
 return {enabled,recordedScenarioCount:0,totalCorrections:0,activePreferenceCount:0,overallProgress:null,overallProgressText:'—',scenarios:defs.map(([id,title,summary])=>({id,title,summary,hasData:false,corrections:0,progress:null,progressText:'—',activePreferences:[],learningDirections:[],dimensions:[['brevity','请求精简'],['wording','查看用词'],['request_tone','请求开头'],['trailing_period','陈述句末句号'],['sentence_line_break','相邻句换行']].map(([id,title])=>({id,title,totalCorrections:0,windowCount:0,majorityCount:0,threshold:3,tied:false,progress:0,progressText:'—'}))}))};
}
function styleRingSVG(progress,size=56){
 const r=(size-8)/2, c=2*Math.PI*r, hasValue=Number.isFinite(progress);
 const pct=hasValue?Math.max(0,Math.min(100,progress)):0;
 const offset=c*(1-pct/100);
 return '<svg class="style-ring" width="'+size+'" height="'+size+'" viewBox="0 0 '+size+' '+size+'" aria-hidden="true">'
  +'<circle class="style-ring-track" cx="'+(size/2)+'" cy="'+(size/2)+'" r="'+r.toFixed(1)+'" stroke-width="5"'+(hasValue?'':' stroke-dasharray="3 3"')+'/>'
  +(hasValue?'<circle class="style-ring-fill" cx="'+(size/2)+'" cy="'+(size/2)+'" r="'+r.toFixed(1)+'" stroke-width="5" stroke-dasharray="'+c.toFixed(2)+'" stroke-dashoffset="'+offset.toFixed(2)+'" transform="rotate(-90 '+(size/2)+' '+(size/2)+')"/>':'')
  +'</svg>';
}
function styleFeedbackText(){
 if(!state?.preferences?.learnStyle)return '';
 const recent=state.styleFeedback?'最近一次口述 · '+state.styleFeedback:'修改后停留约 2 秒，系统会核对本次调整。'
 const sent=state.styleHintsSent||[]
 return sent.length?recent+' · 已向 B3 提示「'+sent.join('、')+'」':recent;
}
let memoryTab=0,memoryFilter='全部',memorySelected='',forgetPending='',memoryBusy=false
const memoryButton=(action,label,value='',active=false)=>'<button type="button" class="pill'+(active?' em-selected':'')+'" data-memory="'+action+'" data-value="'+esc(value)+'">'+esc(label)+'</button>'
const memoryRate=(n,d)=>d?Math.round(1000*n/d)/10+'%':'—'
function learningReview(a){
 if(!a?.lifetime)return ''
 const c=a.lifetime, f=a.first, limit=a.threshold
 const rates=t=>'<div class="em-stats"><span><b>'+t.learned+' / '+t.changed+'</b>记入证据 · '+memoryRate(t.learned,t.changed)+'</span><span><b>'+t.hits+' / '+t.predicted+'</b>预测命中 · '+memoryRate(t.hits,t.predicted)+'</span><span><b>'+t.conflicts+'</b>同类改法冲突</span></div>'+
  '<p>待验证 '+t.pending+' 次，跳过 '+t.skipped+' 次。待验证的修改暂不计入有效学习。</p>'
 let text='<div class="em-audit" data-annotation-id="zv-learning-audit">'
 if(f){
  text+='<div class="em-sample"><div class="em-line"><b>首次学习质量审查</b><span>前 '+limit+' 条</span></div><p>'+esc(new Date(a.completedAt*1000).toLocaleDateString())+' · '+esc(a.assessment)+'</p>'+rates(f)+'</div>'
 }else{
  text+='<div class="em-sample"><div class="em-line"><b>首次学习质量审查</b><span>'+c.changed+' / '+limit+' 条</span></div><progress aria-label="首轮真实修改" value="'+c.changed+'" max="'+limit+'"></progress><p>还差 '+(limit-c.changed)+' 次已核实的修改。到达后自动审查并提醒一次。</p></div>'
 }
 text+='<h4>累计核实修改 '+c.changed+' 次</h4>'+rates(c)+'<p>每次普通口述最多计一次修改。累计统计跨周保留，清空学习数据后重新计数。</p></div>'
 return text
}
let pendingSpokenForget=''
// Dynamic findings share the legacy controls, but only a verified change
// or a restoration can be enabled. Plain recurring phrases are read-only.
function spokenStatus(x,enabled){
 const discovery=x.dynamic&&x.kind!=='restore'&&x.kind!=='edit'
 const usable=!discovery&&!x.conflict
 const approved=usable&&x.approved&&!x.paused
 const pending=usable&&x.ready&&!x.approved&&!x.paused
 const label=x.conflict?'有冲突 · 不应用':discovery?'仅发现':x.paused?'已停用':
  approved?(enabled?'已启用':'已暂停'):pending?'待确认':'收集中'
 return {discovery,approved,pending,label,canApprove:usable&&x.ready&&!approved&&enabled}
}
function spokenEvidence(x,discovery){
 const edit=x.kind==='edit'
 const kind=discovery?'反复说过':edit?'已核实的修改':'保留口述原话'
 const scope=esc(x.scope||'范围待核实')
 let out='<div class="spoken-source">'+kind+'<span>'+scope+'</span></div>'
 if(!discovery){
  const prior=edit?'修改前':'应用条件'
  const target=edit?'你改成的写法':'保留原话'
  const after=edit&&x.after===''?'<em>删除这段文字</em>':esc(x.after)
  out+='<div class="em-compare"><div>'+prior+'<p>'+esc(x.before)+'</p></div><div>'+target+'<p>'+after+'</p></div></div>'
 }
 const latest=Number(x.lastUsed)>0?new Date(x.lastUsed):null
 const date=latest&&Number.isFinite(+latest)?'上次应用 '+latest.toLocaleString('zh-CN',{month:'numeric',day:'numeric',hour:'2-digit',minute:'2-digit'}):''
 const evidence=['口述 '+Number(x.speechCount)+' 次','核实修改 '+Number(x.editCount)+' 次']
 if(!discovery)evidence.push('已应用 '+Number(x.uses)+' 次')
 if(!discovery&&date)evidence.push(date)
 out+='<div class="spoken-evidence">'+evidence.map(s=>'<span>'+esc(s)+'</span>').join('')+'</div>'
 if(x.reason)out+='<p>'+esc(x.reason)+'</p>'
 if(discovery)out+='<p>仅记录出现频次，不会改写口述。</p>'
 else if(!edit)out+='<p>只在你说过这段原话、整理时却被改掉的情况下恢复。</p>'
 return out
}
function spokenPanel(r,enabled){
 const rows=r.spoken
 const reviewed=Number(r.spokenCount||0)
 let out='<section class="zv-spoken" data-annotation-id="zv-spoken-preferences"><div class="em-line"><b>常用表达</b><small>本机已分析 '+reviewed+' 次口述</small></div>'
 if(!rows.length){
  out+='<div class="em-sample"><b>'+(enabled?'还没有发现重复的表达':'个性化学习已暂停')+'</b><p>'+
    (enabled?'像平时一样口述三件不同的事。常说的短语会显示在这里。在原输入框里修改文字，也能提供学习依据。':'开启后，从新的普通口述和已核实的修改开始学习。')+
    '</p><p>只分析新口述，不回溯历史。可用的写法需逐项确认。</p></div>'
 }
 const open=rows.filter(x=>x.dynamic)
 const fixed=rows.filter(x=>!x.dynamic)
 for(const x of [...open,...fixed]){
  if(open.length&&x===fixed[0])out+='<h4>固定句式</h4>'
  const {discovery,approved,label,canApprove}=spokenStatus(x,enabled)
  const button=(action,text)=>'<button type="button" class="pill" data-spoken="'+action+'" data-id="'+esc(x.id)+'">'+text+'</button>'
  out+='<article class="em-sample"><div class="em-line"><b>'+esc(x.title)+'</b><span>'+label+(x.dynamic?'':' · '+Number(x.count)+' 条不同口述')+'</span></div>'
  if(x.dynamic)out+=spokenEvidence(x,discovery)
  else out+='<div class="em-compare"><div>原写法<p>'+esc(x.before)+'</p></div><div>确认后使用的写法<p>'+esc(x.after)+'</p></div></div>'
  out+='<div class="em-nav">'
  if(pendingSpokenForget===x.id)out+='忘记这项表达和相关样本？'+button('cancel','取消')+button('forget','确认忘记')
  else{
   if(approved)out+=button('pause','停用')
   else if(canApprove)out+=button('approve',x.paused?'重新启用':'确认使用')
   else if(!x.dynamic&&!x.ready)out+='<small>再有 '+Math.max(0,3-x.count)+' 条不同口述即可确认</small>'
   else if(!enabled&&!discovery&&!x.conflict&&x.ready)out+='<small>开启学习后可确认</small>'
   out+=button('ask','忘记')
  }
  out+='</div></article>'
 }
 if(fixed.length)out+='<p class="hint">固定句式使用示例句，统计近 45 天的不同原句。同组写法只启用一种。</p>'
 return out+'</section>'
}
async function handleSpoken(b){
 if(memoryBusy||settingsSaving||styleResetPending)return
 const {spoken:action,id}=b.dataset
 const item=state.expression?.spoken?.find(x=>x.id===id)
 if(!item)return
 const {approved,canApprove}=spokenStatus(item,state.preferences.learnStyle===true)
 if((action==='approve'&&!canApprove)||(action==='pause'&&!approved))return
 if(action==='ask'||action==='cancel')pendingSpokenForget=action==='ask'?id:''
 else{
  if(action==='forget'&&pendingSpokenForget!==id)return
  memoryBusy=true
  try{
   state=await call('spokenControl',{action,id})
   pendingSpokenForget=''
   renderHomeStyle()
   toast(action==='approve'?'已启用，符合条件的口述会使用这项表达':action==='pause'?'这项表达已停用':'已忘记这项表达')
  }catch(e){toast(e.message||'保存失败，请重试')}
  finally{memoryBusy=false}
 }
 if(!$('#settingsModal').hidden&&settingsTab==='个性化')renderSettings()
}
function memorySummary(r,p){
 if(Array.isArray(r.spoken)){
  const enabled=p.learnStyle===true
  const statuses=r.spoken.map(x=>spokenStatus(x,enabled))
  const approved=statuses.filter(x=>x.approved).length
  const pending=statuses.filter(x=>x.pending).length
  const found=statuses.filter(x=>x.discovery).length
  const note=!enabled?'开启后，从新口述和已核实的修改中学习。':pending?'有 '+pending+' 项表达等你确认。':approved?'已确认的写法只在适用范围内使用。':found?'发现 '+found+' 项常说的短语，仅记录频次。':'从新口述和已核实的修改中学习，写法由你确认。'
  return '<div class="style-home-head"><div class="style-home-title"><h3>个性化学习</h3><span class="style-pill '+(enabled?'is-on':'is-off')+'">'+(enabled?'已开启':'已暂停')+'</span></div><button type="button" class="pill style-report-link" data-settings="个性化" data-settings-focus="zv-style-report">查看表达</button></div>'+
   '<div class="em-stats"><span><b>'+Number(r.spokenCount||0)+'</b>已分析口述</span><span><b>'+pending+'</b>待确认</span><span><b>'+(enabled?approved:0)+'</b>使用中</span></div><p class="hint">'+note+'</p>'
 }
 const enabled=p.learnStyle===true
 const audit=r.audit
 const badge=audit?.first?'首次审查已完成':audit?'首次审查 · '+audit.lifetime.changed+' / '+audit.threshold+' 条':''
 const active=enabled&&!r.observeOnly?r.items.filter(h=>h.eligible).length:0
 return '<div class="style-home-head"><div class="style-home-title"><h3>个性化学习</h3><span class="style-pill '+(enabled?'is-on':'is-off')+'">'+(!enabled?'已暂停':r.observeOnly?'只观察':'学习并应用')+'</span></div><button class="pill style-report-link" data-settings="个性化" data-settings-focus="zv-style-report">查看报告</button></div>'+
 '<div class="em-stats"><span><b>'+r.items.length+'</b>表达习惯</span><span><b>'+active+'</b>可应用</span><span><b>'+r.learned+'</b>近 7 天记下修改</span></div>'+(badge?'<b class="em-review-status">'+esc(badge)+'</b>':'')+'<p class="hint" data-style-note>'+esc(state.styleFeedback||r.recent[0]?.reason||'在原输入框修改普通口述后，系统会尝试核实修改。')+'</p>'
}
function expressionReport(r,p,resetBlock){
 const enabled=p.learnStyle===true
 const label=h=>h.disabled?'已停用':h.review?'待复核':!enabled?'已暂停':spoken?'仅观察':h.provisional?'待验证':!h.eligible?'观察中':r.observeOnly?'仅观察':'可应用'
 const spoken=Array.isArray(r.spoken)
 const names=[spoken?'常用表达':'我的表达习惯','学习记录','效果报告','隐私与数据']
 let out='<div class="style-learning-control" data-annotation-id="zv-style-learning">'+checkbox('learnStyle','个性化学习',spoken?'从新口述和已核实的修改中学习。仅发现的短语不会改写文字，其他写法逐项确认后才使用。关闭后暂停收集和使用。':'只观察时继续积累证据，不改变口述。关闭后暂停学习和应用，保留已有习惯。',enabled)
 +'<div class="em-nav">'+(spoken?'':r.shadowBuild?'<small>本机影子版 · B3 保持直出</small>':enabled?memoryButton('observe','只观察','',r.observeOnly)+memoryButton('apply','学习并应用','',!r.observeOnly):'')+'</div></div>'
 +'<section id="styleReport" class="style-report em-report" data-annotation-id="zv-style-report"><div class="em-nav">'+names.map((s,i)=>memoryButton('tab',s,i,i===memoryTab)).join('')+'</div>'
 if(memoryTab===0){
   if(spoken)out+=spokenPanel(r,enabled)+'<h4>风格观察</h4><p>以下是单独统计的格式和语气习惯，不计入上方常用表达。</p>'
   const scopes=['全部','通用','场景','应用','观察']
   const items=r.items.filter(h=>memoryFilter==='全部'||h.scope===memoryFilter)
   const h=items.find(x=>x.id===memorySelected)||items[0]
   if(h){
    out+='<div class="em-sample"><div class="em-line"><b>'+esc(h.title)+'</b><span>'+label(h)+'</span></div><div class="em-compare"><div>默认整理<p>'+esc(h.before)+'</p></div><div>偏好写法示例<p>'+esc(h.after)+'</p></div></div>'
      +'<p>固定例句 · '+esc(h.where||'范围核实中')+' · '+h.count+' 次近期独立证据，'+h.reversed+' 次改回</p>'
      +'<p>'+esc(r.shadowBuild?(h.provisional?'仅记录结构，未做模型复核，不计入有效学习。':'仅用后续独立修改验证，不改变口述。'):h.review?'出现相反修改，已暂停提示。':h.eligible?'独立修改方向稳定，只对适用内容提示，B3 直接输出。':'证据不足或已过期，不改变输出。')+'</p>'
      +'<div class="em-nav">'+(forgetPending===h.id?'确认忘记这条习惯和关联记录？'+memoryButton('cancel','取消')+memoryButton('forget','确认忘记',h.id):memoryButton(h.disabled?'resume':'disable',h.disabled?(r.shadowBuild?'恢复观察':'恢复使用'):'停用这条习惯',h.id)+memoryButton('ask','忘记',h.id))+'</div></div>'
   }
   out+='<div class="em-nav">'+scopes.map(s=>memoryButton('filter',s,s,s===memoryFilter)).join('')+'</div>'
   out+=items.map(x=>'<button class="em-line" data-memory="pick" data-value="'+esc(x.id)+'"><span>'+esc(x.title)+'<small>'+esc(x.where||x.scope)+' · '+x.count+' 次</small></span><span>'+label(x)+' ›</span></button>').join('')||'<p>暂时没有这类习惯。只记录能核实的风格修改。</p>'
 }else if(memoryTab===1){
  out+='<p>近 7 天，最多显示最近 24 条。未确认发送的口述不会算作直接发送。</p>'
  out+=r.recent.map(x=>'<div class="em-line"><span>'+esc(x.reason)+'</span><small>'+esc(new Date(x.date).toLocaleString())+'</small></div>').join('')||'<p>暂无学习记录</p>'
 }else if(memoryTab===2){
  if(spoken)out+='<h4>风格观察的学习效果</h4><p>这里只统计输入框修改的风格观察，不代表常用表达的应用次数。各项实际应用次数见「常用表达」。</p>'
  out+=learningReview(r.audit)
  out+='<h4>近 7 天</h4>'
  out+='<p>最近 7 天 · 最多 1200 条。回车或输入框清空无法证明发送成功，直接发送率、发送前二次修改率和误学习率暂不可核实。</p>'
  if(r.shadowBuild)out+='<p>输入框修改只用于观察。已核实的修改中，独立且通过校验的修改计入学习。另有 '+r.provisional+' 次候选仅记录结构，未做模型复核。</p><p>用已有习惯预测后来的独立修改，包含待验证的结构。预测命中不代表 B3 已应用，也无法证明节省了修改。</p>'
  for(const [title,n,d] of r.shadowBuild?[['观察覆盖率',r.watched,r.total],['有效学习率',r.learned,r.changed],['后续修改预测命中率',r.hits,r.predicted]]:[['观察覆盖率',r.watched,r.total],['有效学习率',r.learned,r.changed],['B3 提示后输出符合率',r.matched,r.hint],['已观察到的偏好改回占比',r.reversed,r.matched]]){
   out+='<div class="em-line"><div>'+title+'<small>'+n+' / '+d+' 次</small></div><b>'+memoryRate(n,d)+'</b></div>'
  }
  out+='<h4>未计入学习的原因</h4>'+Object.entries(r.skips).map(([msg,n])=>'<div class="em-line">'+esc(msg)+'<span>'+n+' 次</span></div>').join('')
 }else{
  if(spoken)out+='<h4>常用表达 · 仅保存在本机</h4><p>只分析新口述和已核实的修改，不回溯历史记录。保留短片段、出现位置与场景、用于去重的带盐指纹，以及次数、时间和确认状态。不会另存原句副本，也不会同步这组表达。</p><p>可逐项忘记，清空学习数据也会清除常用表达。</p><h4>风格观察与同步</h4>'
  out+='<p>在同一输入框短时核实修改。不另存输入框正文。开启学习同步时，抽象习惯、场景标识和去重统计会同步到同一账户。忘记单条习惯会删除相关明细，匿名累计次数保留。清空学习数据会一并清除累计次数和首次审查。</p><button class="pill" id="styleResetAsk">清空学习数据</button>'+resetBlock
 }
 return out+'</section>'
}
async function handleMemory(b){
 const action=b.dataset.memory,id=b.dataset.value
 if(memoryBusy||settingsSaving||styleResetPending)return
 forgetPending='';styleResetConfirm=false
 if(action==='tab'){memoryTab=Number(id);pendingSpokenForget=''}
 else if(action==='pick')memorySelected=id
 else if(action==='filter')memoryFilter=id
 else if(action==='ask')forgetPending=id
 else if(action!=='cancel'){
  memoryBusy=true
  try{state=await call('expressionControl',{action,id});renderHomeStyle()}
  catch(err){settingsFailure=err.message||String(err);toast('未生效，'+settingsFailure)}
  finally{memoryBusy=false}
 }
 if(!$('#settingsModal').hidden&&settingsTab==='个性化'){
  renderSettings()
  if(action==='pick')$('#styleReport')?.scrollIntoView({block:'start'})
 }
}

function renderHomeStyle(){
 const card=$('#homeStyleCard');
 if(!card||!state)return;
 if(state.expression){card.innerHTML=memorySummary(state.expression,state.preferences);return}
 const r=styleReportData();
 const hasSamples=r.recordedScenarioCount>0;
 const learnedCount=r.scenarios.reduce((n,s)=>n+(s.activePreferences?.length||0),0);
 const statusLabel=r.enabled?'已开启':(hasSamples?'已暂停':'未开启');
 const statusClass=r.enabled?'is-on':'is-off';
 const active=r.enabled?r.activePreferenceCount:0
 const meta=r.enabled?(hasSamples?'已覆盖 '+r.recordedScenarioCount+' 个场景':'在原输入框里修改一次句号、换行或请求用词，即可开始学习。'):(hasSamples?'暂停期间保留已有记录':'可在个性化中开启本机学习')
 const counts='<div class="style-counts"><div><strong>'+esc(r.totalCorrections)+'</strong><span>有效修改</span></div><div><strong>'+esc(active)+'</strong><span>生效偏好</span></div></div>'
 const tiles=r.scenarios.map(s=>{
  const pct=Number.isFinite(s.progress)?Math.max(0,Math.min(100,s.progress)):0;
  return '<div class="style-home-cat'+(s.hasData?' has-data':'')+'">'
   +'<div class="style-home-cat-top"><span class="style-cat-icon">'+icon(s.id)+'</span><span class="style-cat-name">'+esc(s.title)+'</span><span class="style-cat-val">'+esc(s.hasData?s.progressText:'—')+'</span></div>'
   +'<div class="style-bar" aria-hidden="true"><i style="width:'+pct.toFixed(1)+'%"></i></div>'
   +'</div>';
 }).join('');
 card.innerHTML='<div class="style-home-head">'
  +'<div class="style-home-title"><h3>个性化风格学习</h3><span class="style-pill '+statusClass+'">'+esc(statusLabel)+'</span></div>'
  +'<button type="button" class="pill style-report-link" data-settings="个性化" data-settings-focus="zv-style-report">查看报告</button>'
  +'</div>'
  +'<div class="style-home-body">'
  +'<div class="style-home-metric">'+counts+'<div class="style-progress">'+styleRingSVG(r.overallProgress,42)+'<div><div class="style-home-num">'+esc(hasSamples?r.overallProgressText:'—')+'</div><div class="style-home-sub">学习进度</div></div></div></div>'
  +'<div class="style-activity"><span>'+esc(meta)+'</span><small data-style-note role="status">'+esc(styleFeedbackText())+'</small></div>'
  +'<div class="style-home-cats" aria-label="各场景学习进度">'+tiles+'</div>'
  +'</div>';
}
function styleSettingsSection(p){
 const r=styleReportData();
 const hasSamples=r.recordedScenarioCount>0;
 const learnedCount=r.scenarios.reduce((n,s)=>n+(s.activePreferences?.length||0),0);
 const statusLabel=r.enabled?'已开启':(hasSamples?'已暂停':'未开启');
 const statusClass=r.enabled?'is-on':'is-off';
 const summaryLine=hasSamples
  ?(r.enabled
    ?('已记录 '+r.recordedScenarioCount+' 个场景 · 共 '+r.totalCorrections+' 次有效纠正 · '+r.activePreferenceCount+' 项已学会')
    :('已暂停 · 已记录 '+r.recordedScenarioCount+' 个场景 · 共 '+r.totalCorrections+' 次有效纠正'+(learnedCount?' · 已学习 '+learnedCount+' 项偏好（重新开启后恢复应用）':'')))
  :(r.enabled?'已记录 0 次有效纠正':'未开启 · 开启后修正普通口述结果即可累计');
 const resetBlock=styleResetConfirm
  ?'<div class="style-reset-confirm" role="region" aria-label="确认清空学习数据"><p>确认清空本机学习数据、累计次数和首次审查？这会暂停学习同步，保留云端副本。重新合并可能恢复已同步的统计。</p><div class="style-reset-actions"><button type="button" id="styleResetCancel" '+(styleResetPending?'disabled':'')+'>取消</button><button type="button" id="styleResetConfirm" class="danger" '+(styleResetPending?'disabled':'')+'>'+(styleResetPending?'正在清空…':'确认清空')+'</button></div></div>'
  :'';
 if(state.expression)return expressionReport(state.expression,p,resetBlock)
 const prefLabel=r.enabled?'已学会的偏好':'已学习偏好（已暂停）';
 const prefEmpty=r.enabled?'暂无已学会的偏好':'暂无已学习偏好';
 const prefTagClass=r.enabled?'active':'paused';
 const trendLabel=r.enabled?'正在学习':'已记录倾向（已暂停）';
 const trendTagClass=r.enabled?'learning':'paused';
 const scenarioCards=r.scenarios.map(s=>{
  const pct=Number.isFinite(s.progress)?Math.max(0,Math.min(100,s.progress)):0;
  const activeHtml=s.activePreferences.length
   ?s.activePreferences.map(item=>'<span class="style-tag '+prefTagClass+'">'+esc(item)+'</span>').join('')
   :'<span class="hint">'+prefEmpty+'</span>';
  const learningHtml=s.learningDirections.length
   ?s.learningDirections.map(item=>'<span class="style-tag '+trendTagClass+'">'+esc(item)+'</span>').join('')
   :'<span class="hint">'+(s.hasData?'暂无待确认方向':'数据不足')+'</span>';
  const dimRows=(s.dimensions||[]).map(d=>{
   const hasDimData=(d.totalCorrections||0)>0||(d.windowCount||0)>0;
   const dp=hasDimData&&Number.isFinite(d.progress)?Math.max(0,Math.min(100,d.progress)):0;
   const pctText=hasDimData?(d.progressText||dp.toFixed(1)+'%'):'—';
   const note=d.activeTitle?((r.enabled?'已学会：':'已学习（已暂停）：')+d.activeTitle):d.tied?'方向拉平（0.0%）':d.learningTitle?('倾向'+d.learningTitle+'（'+d.majorityCount+'/'+d.threshold+'）'):'暂无样本';
   return '<div class="style-dim-row">'
    +'<div class="style-dim-head"><span>'+esc(d.title)+'</span><span class="style-dim-pct">'+esc(pctText)+'</span></div>'
    +'<div class="style-bar thin" aria-hidden="true"><i style="width:'+dp.toFixed(1)+'%"></i></div>'
    +'<div class="style-dim-note">'+esc(note)+'</div>'
    +'</div>';
  }).join('');
  return '<article class="style-scenario-card'+(s.hasData?' has-data':'')+'" data-style-scenario="'+esc(s.id)+'">'
   +'<div class="style-scenario-head">'
   +'<div class="style-scenario-id"><span class="style-cat-icon">'+icon(s.id)+'</span><div><b>'+esc(s.title)+'</b><small>'+esc(s.summary)+'</small></div></div>'
   +'<div class="style-scenario-score"><strong>'+esc(s.hasData?s.progressText:'数据不足')+'</strong><small>'+(s.hasData?'有效纠正 '+s.corrections+' 次':'暂无有效纠正')+'</small></div>'
   +'</div>'
   +'<div class="style-bar" aria-hidden="true"><i style="width:'+pct.toFixed(1)+'%"></i></div>'
   +'<div class="style-scenario-tags"><div><span class="style-tag-label">'+prefLabel+'</span><div class="style-tag-list">'+activeHtml+'</div></div>'
   +'<div><span class="style-tag-label">'+trendLabel+'</span><div class="style-tag-list">'+learningHtml+'</div></div></div>'
   +'<div class="style-dim-grid">'+dimRows+'</div>'
   +'</article>';
 }).join('');
 return '<h3 class="settingtitle">写作风格学习</h3>'
  +'<div class="style-learning-control" data-annotation-id="zv-style-learning">'
  +checkbox('learnStyle','自动学习个人表达习惯','普通口述上屏后，在原输入框内修改并停留约 2 秒。最多观察 30 秒，切换输入框或再次录音会结束观察。B3 保留模型直出。关闭后暂停学习，已有统计保留。学习同步可在账户中单独关闭。',p.learnStyle===true)
  +'<div class="row style-reset-row"><label><b>学习数据管理</b><p>清空全部场景统计并终止在途观察，不影响历史记录与词典。</p></label><button type="button" id="styleResetAsk" class="pill" '+(styleResetPending?'disabled':'')+'>清空学习数据</button></div>'
  +resetBlock
  +'</div>'
  +'<div class="style-report" id="styleReport" data-annotation-id="zv-style-report">'
  +'<div class="style-report-summary">'
  +'<div class="style-report-overview">'+styleRingSVG(r.overallProgress,62)+'<div>'
  +'<div class="style-report-title-row"><b>个性化学习报告</b><span class="style-pill '+statusClass+'">'+esc(statusLabel)+'</span></div>'
  +'<div class="style-report-value"><strong>'+esc(hasSamples?r.overallProgressText:'—')+'</strong><span>整体学习进度（非识别准确率）</span></div>'
  +'<p class="hint">'+esc(summaryLine)+'</p><p class="hint" data-style-note>'+esc(styleFeedbackText())+'</p>'
  +'</div></div>'
  +'</div>'
  +'<div class="style-scenario-list">'+scenarioCards+'</div>'
  +'<div class="style-report-notes">'
  +'<p><b>学习范围</b>　请求开头、精简程度、查看用词、句末句号和相邻句换行。例如把「帮我看一下」改成「帮我看看」。仅统计在原输入框中核实的单项风格修改。没有修改、只纠正事实或改变多项内容时不计数。</p>'
  +'<p><b>生效条件</b>　按场景和习惯分别计算，最近 5 次有效修改中至少 3 次方向相同才生效。各项进度取多数次数除以 3，平票为零。进度按五项及有记录的场景分别取平均。生效代表可作为提示，模型可能不采纳。</p>'
  +'<p><b>数据范围</b>　支持中文、中英混说及长段落。涉及金额、否定等内容时只学习可独立核对的安全句子。保护内容不加风格提示。未知应用及通用浏览器跳过。学习档案仅存场景、类别、方向和计数，不存正文或窗口信息。</p>'
  +'</div>'
  +'</div>';
}
function renderRecordingControls(){
 const p=state.preferences;
$$('#modeButtons [data-start]').forEach(b=>{const m=b.dataset.start;if(state.audioTrial){b.hidden=m!=='dictation';b.textContent=state.phase==='recording'?'结束口述并预览':'开始口述';b.disabled=!['idle','recording'].includes(state.phase);return}b.innerHTML=esc({dictation:'口述',translation:'翻译',ask:'问任何问题',command:'选中文字后改写'}[m])+'<span class="keys">'+((p.shortcuts?.[m]||[]).map(keyCaps).join('</span><span class="keys">')||'<small>未设置</small>')+'</span>';b.disabled=!['idle','recording'].includes(state.phase)});
$('#recordBar').hidden=state.phase==='idle'||state.nativeRecordingHUD===true;$('#phaseLabel').textContent=phases[state.phase]||state.phase;$('#recordDuration').textContent=state.current?.duration?state.current.duration.toFixed(1)+'s':'';$('#stopRecord').disabled=state.phase!=='recording';
}
function recordingProgress(e){
 if(!state)return;
 Object.assign(state,{asrDiagnosticArmed:e.asrDiagnosticArmed,phase:e.phase,current:e.current,message:e.message,temporaryMute:e.temporaryMute,audioProcessingStatus:e.audioProcessingStatus});
 renderRecordingControls();
 let row;
 if(e.current){
   const i=state.records.findIndex(x=>x.id===e.current.id);
   if(i<0)state.records.unshift(e.current);
   else if(!state.records[i].deleted&&!retryableRecord(state.records[i]))state.records[i]=e.current;
   row=state.records[i<0?0:i];
 }
 refreshHistoryProgress(row);
 if(!$('#settingsModal').hidden&&!editing&&!settingsSaving&&!zvEditing()&&!$('#zvAuth')?.contains(document.activeElement))renderSettings();else refreshSettingsReadOnly();
 if(state.message&&state.message!==render.lastMessage){toast(state.message);render.lastMessage=state.message}
}
function renderSetupNotice(){
 const p=state.preferences
 const hasBindings=Object.values(p.shortcuts||{}).some(values=>values.length)
 const message=state.shortcutsEnabled===false
   ? (state.permissions?.inputMonitoring===false?'请在系统设置中允许 ZiVoice 进行输入监控，才能使用全局快捷键。':'正在恢复全局快捷键，暂时可用窗口按钮录入。')
   : state.fnFallback?'部分键盘的 Fn 快捷键可能暂时无响应，正在重试。':''
 $('#setupNotice').innerHTML=state.audioTrial?'<div class="notice-line">音乐保护试用版。点击下方「开始口述」，结果只在本窗口预览。 <button class="textbutton" data-settings="音频">音频设置</button></div>':p.asr.provider==='none'?'<div class="notice-line">先在“模型与服务”选择 Apple 设备端识别或填写可用服务，再开始真实录入。 <button class="textbutton" data-settings="模型与服务">设置模型</button></div>':hasBindings&&message&&!shortcutCaptureActive?'<div class="notice-line">'+message+'</div>':''
}
function render(){if(!state)return;resetExpiredMethods(state.account);document.body.classList.toggle('dark',state.preferences.theme==='dark');$('#boot').hidden=true;stats();renderHomeStyle();const p=state.preferences;
$('#homeModels').innerHTML='<b>语音识别</b><br>'+esc(serviceName(p.asr))+(p.localDictation?'<br><b>口述整理（本机）</b><br>'+esc(state.localText?.model||'Qwen3-4B-Instruct-2507 Q4_K_M · B3')+'<br><b>翻译、问答和改写</b>':'<br><b>文本处理</b>')+'<br>'+esc(serviceName(p.text));
renderSetupNotice()
renderRecordingControls();
renderHistory();renderTerms();if(!$('#settingsModal').hidden&&!editing&&!settingsSaving&&!zvEditing()&&!$('#zvAuth')?.contains(document.activeElement))renderSettings();else refreshSettingsReadOnly();if(selectedRecord&&!$('#resultModal').hidden)renderResult(selectedRecord);
if(state.message&&state.message!==render.lastMessage){toast(state.message);render.lastMessage=state.message}renderIcons()}
const statusLabels={completed:'已完成',failed:'处理失败',cancelled:'已取消',interrupted:'已中断',starting:'正在启动',recording:'正在录音',processing_asr:'正在识别',processing_text:'正在处理文字',delivering:'正在交付'};
function recordDate(value){const date=new Date(value);if(Number.isNaN(date.getTime()))return {day:'日期未知',time:''};const today=new Date(),yesterday=new Date();yesterday.setDate(today.getDate()-1);return {day:date.toDateString()===today.toDateString()?'今天':date.toDateString()===yesterday.toDateString()?'昨天':date.toLocaleDateString('zh-CN',{year:'numeric',month:'long',day:'numeric'}),time:date.toLocaleTimeString('zh-CN',{hour:'2-digit',minute:'2-digit',hour12:false})}}
function copyableRecord(x){return !x.deleted&&!['starting','recording','processing_asr','processing_text','delivering'].includes(x.status)&&!!(x.finalText?.trim()||x.rawText?.trim())}
function retryableRecord(x){return !x.deleted&&state.retryableRecordIDs?.includes(x.id)}
function retryInProgress(x){return historyRetryPending===x.id||(retryableRecord(x)&&state.phase!=='idle'&&state.current?.id===x.id)}
function historyCopyButton(x, inCard=false){
 const label=x.finalText?.trim()?'复制':'复制原文';
 return '<button type="button" class="history-action'+(inCard?' history-copy':'')+'" data-annotation-id="zv-history-copy" data-copy="'+esc(x.id)+'" title="'+label+'" aria-label="'+label+'" '+(!copyableRecord(x)||retryInProgress(x)?'disabled':'')+'>'+icon('copy')+'</button>';
}
function historyRetryButton(x){
 if(!retryableRecord(x))return '';
 const label=retryInProgress(x)?'正在重试':'重试';
 return '<button type="button" class="history-retry history-action" data-annotation-id="zv-recovery" data-retry="'+esc(x.id)+'" title="'+label+'" aria-label="'+label+'" '+(historyRetryPending||state.phase!=='idle'?'disabled':'')+'>'+icon('retry')+'</button>';
}
async function retryHistoryRecord(id){
 const record=state.records.find(x=>x.id===id);
 if(historyRetryPending||state.phase!=='idle'||!record||!retryableRecord(record))return;
 historyRetryPending=id;
 renderHistory();if(selectedRecord&&!$('#resultModal').hidden)renderResult(selectedRecord);
 try{if(!await act('retry',{id}))await act('state')}
 finally{
  historyRetryPending=null;
  renderHistory();if(selectedRecord&&!$('#resultModal').hidden)renderResult(selectedRecord);
 }
}
function processingDescription(x){if(x.asrRun?.status==='review')return '识别待核对 · 未自动输入';if(x.refinement?.status==='model_direct')return 'B3 模型直出';if(x.refinement?.status==='no_content')return '清理后无有效内容';if(!x.rawText&&!x.finalText&&x.error==='未听到有效语音，请重试。')return '无有效语音';if(x.refinement?.status==='partial')return '部分保留原文';if(x.refinement?.status==='rejected_raw')return '已保留原始转写';if(x.refinement?.status==='success')return '整理成功';if(x.status==='completed')return x.mode==='ask'?'回答已生成':'已处理';return statusLabels[x.status]||'状态未记录'}
function deliveryDescription(x){const r=x.deliveryRun;if(x.status==='completed' && deliveryBucket(x)==='unknown')return deliveryLabels.unknown;if(x.delivery==='dispatched')return '已发送粘贴 · 可复制最近转写';if(x.delivery==='inserted')return r?.status==='inserted'?'已输入 · 回读确认':'旧版输入标记 · 未记录回读';if(x.delivery==='displayed')return '文字已显示 · 原内容变化未核验';if(x.delivery==='unconfirmed')return '已尝试输入 · 未能核验';if(x.mode==='ask'&&r?.reason==='answer_card')return '答案保存在历史';if(r?.status==='card'){const why={focus_changed:'焦点已变化',focus_unavailable:'目标暂不可读',not_editable:'目标不可编辑',selection_changed:'选区已变化',clipboard_unavailable:'剪贴板不可用',replacement_selection_changed:'选中文字已变化',no_target:'没有安全输入目标'};return '未自动输入'+(why[r.reason]?' · '+why[r.reason]:'')}if(x.mode==='ask')return '答案保存在历史';if(x.delivery==='card')return '未自动输入';return '未记录输入确认'}
function historyCard(x,deleted,date){
 const text=x.finalText||x.rawText||x.error||(x.status==='cancelled'?'转录已被取消。':'尚无文字结果'),safeID=esc(x.id);return '<article class="history-card" data-history-id="'+safeID+'"><div class="history-meta"><span class="record-avatar">'+icon(x.mode==='ask'?'help':'mic')+'</span><span>'+esc(x.targetApplication||'ZiVoice')+'</span><time>'+esc(date.time)+'</time><span class="record-status status-'+esc(x.status)+'">'+esc(retryInProgress(x)?'正在重试':processingDescription(x))+'</span>'+historyRetryButton(x)+historyCopyButton(x,true)+'<details class="record-menu"><summary aria-label="记录操作">···</summary><div>'+(deleted?'<button data-restore="'+safeID+'">恢复记录</button>':'<button data-delete="'+safeID+'" class="danger">删除记录</button>')+'</div></details></div><button class="history-content" data-open="'+safeID+'"><p>'+esc(text)+'</p><span class="record-footer">'+esc(modes[x.mode]||x.mode)+' · '+(Number.isFinite(x.duration)?x.duration.toFixed(1):'0.0')+' 秒'+' · '+esc(deliveryDescription(x))+(x.mode==='ask'?' · 查看答案':' · 查看详情')+'</span></button></article>'
}
function refreshHistoryProgress(x){
 // Keep unrelated cards, open menus, caret and scroll position intact.
 if(state.phase!=='idle')for(const button of $$('[data-retry]:not(:disabled)'))button.disabled=true;
 if(route!=='history'||!x||x.deleted||$('#showDeleted').checked)return;
 const list=$('#historyList');
 const card=list.querySelector('[data-history-id="'+CSS.escape(x.id)+'"]');
 if(card){
   const status=card.querySelector('.record-status');
   const retry=retryInProgress(x);
   status.textContent=retry?'正在重试':processingDescription(x);
   if(retry){
     card.querySelector('[data-copy]').disabled=true;
     return;
   }
   status.className='record-status status-'+x.status;
   card.querySelector('.history-content p').textContent=x.finalText||x.rawText||x.error||'尚无文字结果';
   card.querySelector('.record-footer').textContent=(modes[x.mode]||x.mode)+' · '+(x.duration||0).toFixed(1)+' 秒 · '+deliveryDescription(x)+(x.mode==='ask'?' · 查看答案':' · 查看详情');
   return;
 }
 const mode=$('#historyMode').value;
 const query=$('#historySearch').value.trim().normalize('NFC').toLowerCase();
 if(retryableRecord(x)||(mode!=='all'&&mode!==x.mode)||
    (historyTab!=='all'&&(historyTab==='ask')!==(x.mode==='ask'))||
    !(x.rawText+' '+x.finalText).normalize('NFC').toLowerCase().includes(query))return;
 const date=recordDate(x.createdAt),first=list.querySelector('.history-date');
 list.querySelector('.page-empty')?.remove();
 const html=historyCard(x,false,date);
 if(first?.textContent===date.day)first.insertAdjacentHTML('afterend',html);
 else list.insertAdjacentHTML('afterbegin','<h2 class="history-date">'+esc(date.day)+'</h2>'+html);
}
function renderHistory(){if(!state)return;const q=$('#historySearch').value.trim().normalize('NFC').toLowerCase(),mode=$('#historyMode').value,deleted=$('#showDeleted').checked;
const records=state.records.filter(x=>x.deleted===deleted&&(mode==='all'||x.mode===mode)&&(historyTab==='all'||(historyTab==='ask'?x.mode==='ask':x.mode!=='ask'))&&((x.rawText+' '+x.finalText).normalize('NFC').toLowerCase().includes(q))).slice().sort((a,b)=>new Date(b.createdAt)-new Date(a.createdAt));
$$('[data-history-tab]').forEach(b=>{const active=b.dataset.historyTab===historyTab;b.classList.toggle('active',active);b.setAttribute('aria-pressed',String(active))});
let day='';$('#historyList').innerHTML=records.map(x=>{const date=recordDate(x.createdAt),header=day===date.day?'':'<h2 class="history-date">'+esc(date.day)+'</h2>';day=date.day;return header+historyCard(x,deleted,date)}).join('')||'<div class="empty page-empty"><strong>'+(q||mode!=='all'||historyTab!=='all'?'没有符合条件的记录':deleted?'没有已删除的记录':'尚无口述')+'</strong><p>'+(q?'试试其他搜索词。':'完成一次录入后，记录将出现在这里。')+'</p></div>';renderIcons($('#historyList'))}
let termSource='all',selectedTerms=new Set(),pendingTermDelete=[],dictionaryOptionsPending=false;
function dictionaryCapability(){return 'Qwen 与 Apple 支持词条提示（最多64条、800字）；词条作为提示，不保证识别采纳。已确认的纠正写法在普通口述整理前本机应用，引文保留原话。Whisper暂不接入识别提示。'}
function visibleTerms(){const q=$('#dictionarySearch').value.trim().normalize('NFC').toLowerCase(),deleted=$('#showDeletedTerms').checked;return state.terms.filter(x=>x.deleted===deleted&&(termSource==='all'||(x.source||'manual')===termSource)&&x.text.normalize('NFC').toLowerCase().includes(q))}
function renderDictionaryFeedback(){
 const el=$('#lastDictionaryFeedback')
 const value=state?.preferences?.useDictionary&&state.preferences.learnDictionary&&state.dictionaryFeedback
 el.hidden=!value
 el.textContent=value?'最近一次口述 · '+value:''
}
function renderTerms(){if(!state)return;renderDictionaryFeedback();const terms=visibleTerms(),deleted=$('#showDeletedTerms').checked;selectedTerms=new Set([...selectedTerms].filter(id=>terms.some(t=>t.id===id)));const selecting=selectedTerms.size>0;
$$('[data-term-source]').forEach(b=>{b.classList.toggle('active',b.dataset.termSource===termSource);b.setAttribute('aria-pressed',String(b.dataset.termSource===termSource))});
$('#dictionaryEnabled').checked=state.preferences.useDictionary;$('#dictionaryLearning').checked=state.preferences.learnDictionary===true;$('#dictionaryLearning').disabled=!state.preferences.useDictionary||state.phase!=='idle'||dictionaryOptionsPending;$('#dictionaryEnabled').disabled=state.phase!=='idle'||dictionaryOptionsPending;
$('#termSelection').hidden=!selecting;$('#selectedTermsCount').textContent='已选择 '+selectedTerms.size+' 个词';$('#selectVisibleTerms').checked=selecting&&selectedTerms.size===terms.length;$('#selectVisibleTerms').indeterminate=selecting&&selectedTerms.size<terms.length;$('#deleteSelectedTerms').textContent=deleted?'恢复':'删除';
$('#dictionaryList').className=terms.length?'dictionary-grid'+(selecting?' selecting':''):'';
$('#dictionaryList').innerHTML=terms.map(x=>'<article class="word-card'+(selectedTerms.has(x.id)?' selected':'')+'"><span class="word-origin '+(x.source==='auto'?'automatic':'manual')+'" title="'+(x.source==='auto'?'自动添加':'手动添加')+'">'+icon(x.source==='auto'?'voice':'pen')+'</span><button class="word-title" data-edit-term="'+esc(x.id)+'" '+(deleted?'disabled':'')+' title="'+esc(x.text)+'">'+esc(x.text)+'</button><details class="word-menu"><summary aria-label="词汇操作">···</summary><div>'+(deleted?'<button data-restore-term="'+esc(x.id)+'">恢复词汇</button>':'<button data-edit-term="'+esc(x.id)+'">编辑词汇</button><button data-remove-term="'+esc(x.id)+'" class="danger">删除词汇</button>')+'</div></details><input class="word-select" type="checkbox" aria-label="选择 '+esc(x.text)+'" data-select-term="'+esc(x.id)+'" '+(selectedTerms.has(x.id)?'checked':'')+'></article>').join('')||'<div class="empty page-empty"><strong>没有匹配的词条</strong><p>添加常用名称，或调整搜索和来源筛选。</p></div>';$('#dictionaryCapability').textContent=dictionaryCapability();}
function askTermDelete(ids,opener){pendingTermDelete=ids.slice();$('#termDeleteSummary').textContent='将删除 '+ids.length+' 个词条。';show('#termDeleteModal',opener)}
document.addEventListener('change',async e=>{if(e.target.dataset.selectTerm){const id=e.target.dataset.selectTerm;e.target.checked?selectedTerms.add(id):selectedTerms.delete(id);renderTerms()}if(e.target.id==='selectVisibleTerms'){selectedTerms=e.target.checked?new Set(visibleTerms().map(t=>t.id)):new Set();renderTerms()}if(['dictionaryEnabled','dictionaryLearning'].includes(e.target.id)){dictionaryOptionsPending=true;const args={useDictionary:$('#dictionaryEnabled').checked,learnDictionary:$('#dictionaryLearning').checked};renderTerms();try{await act('dictionaryOptions',args)}finally{dictionaryOptionsPending=false;renderTerms()}}});
let historyCorrection=null
function openTerm(id=null,opener=document.activeElement,correction=null){
 termDialogGeneration++;termEditID=id
 historyCorrection=correction===null?null:{recordID:selectedRecord,confirm:null}
 const term=state.terms.find(x=>x.id===id)
 $('#termTitle').textContent=historyCorrection?'补录到词典':id?'编辑词汇':'添加到词典'
 $('#term').placeholder=historyCorrection?'填写正确写法':'添加新词'
 $('#term').value=term?.text||''
 $('#termAliases').value=correction??(term?.aliases||[]).join('\n')
 $('#addTerm').textContent=historyCorrection?'保存到词典':id?'保存':'添加词汇'
 $('#termError').hidden=true
 show('#termModal',opener);$('#term').focus()
}
function canRecordCorrection(x){return x?.mode==='dictation'&&x.status==='completed'&&!x.deleted}
function selectedMisrecognition(){
 const selection=window.getSelection()
 if(!selection||selection.rangeCount!==1||selection.isCollapsed)return ''
 const range=selection.getRangeAt(0)
 if(!$$('#resultBody [data-correction-text]').some(el=>el.contains(range.startContainer)&&el.contains(range.endContainer)))return ''
 const snippet=range.toString().trim()
 return /[\r\n]/.test(snippet)||Array.from(snippet).length>40?'':snippet
}
async function saveTerm(){
 const button=$('#addTerm'),ticket=termDialogGeneration,manual=historyCorrection
 button.disabled=true
 try{
  let id=termEditID,text=$('#term').value,aliases=$('#termAliases').value.split('\n').map(x=>x.trim()).filter(Boolean)
  if(manual){
   if(!canRecordCorrection(state.records.find(x=>x.id===manual.recordID)))throw Error('这条口述已变化，请返回历史记录核对。')
   const matches=state.terms.filter(x=>x.text.localeCompare(text.trim(),'en',{sensitivity:'base'})===0)
   const existing=matches.find(x=>!x.deleted)
   if(!existing&&matches.length)throw Error('该词已删除，请先在词典中恢复。')
   if(!existing&&manual.confirm)throw Error('原词条已变化，请取消后重新补录。')
   if(existing){
    const previous=existing.aliases||[]
    const added=[...new Set(aliases)].filter(a=>!previous.includes(a))
    if(!added.length)throw Error('词典中已有「'+existing.text+'」，请填写新的常见误识别。')
    const key=JSON.stringify([existing.id,existing.text,previous,added])
    if(manual.confirm!==key){
     manual.confirm=key
     button.textContent='确认追加'
     throw Error('已有「'+existing.text+'」。将保留原有 '+previous.length+' 条写法，追加 '+added.length+' 条常见误识别。')
    }
    id=existing.id;text=existing.text;aliases=previous.concat(added)
   }
  }
  const options={id,text,aliases}
  if(manual){
   options.recordID=manual.recordID
   if(id)options.previousAliases=state.terms.find(x=>x.id===id)?.aliases||[]
  }
  const next=await call(id?'editTerm':'addTerm',options)
  state=next
  if(ticket===termDialogGeneration)close('#termModal')
  render()
  if(manual&&ticket+1===termDialogGeneration&&modalStack.at(-1)==='#resultModal'){
   $('#resultBody [data-record-correction]')?.focus({preventScroll:true})
   toast('已保存到词典。')
  }
 }catch(error){
  if(ticket===termDialogGeneration){$('#termError').hidden=false;$('#termError').textContent=error.message||String(error)}
 }finally{button.disabled=false}
}
// Keep the selection intact on a mouse press until the click handler reads it.
$('#resultBody').addEventListener('mousedown',e=>{if(e.target.closest('[data-record-correction]'))e.preventDefault()})
function showInfo(kind,opener=document.activeElement){const p=state.preferences;const data={privacy:['数据与隐私说明','<p>本机保留文字历史、词典和偏好。登录后自动同步时，所选的词典、纠正写法、表达偏好和学习统计才会通过 Supabase 在同一账户的设备间同步。账户同步不包含录音或转录正文。API Key 保存在系统钥匙串，不会回显在页面中。</p><p>为兼容部分编辑器，自动输入可能临时使用剪贴板，随后恢复原内容；期间你新复制的内容优先保留。无法确认输入时会明确提示，避免重复插入。</p><p>Whisper 和 Apple 设备端识别在本机处理录音；本机文本模型开启后，普通口述也在本机整理。其他模式使用其配置的文本服务。选择远程服务并授权后，转写文字，以及该模式需要的选中文字和已启用的词典提示，会发送到你配置的服务。远程识别还会发送音频。第三方服务的数据政策应单独核对。</p><p>默认成功后删除音频；失败音频保留到本次退出供重试。文字历史与音频分开管理。删除历史和词条采用软删除，可恢复。</p>'],features:['探索功能','<ol class="guide-steps"><li><b>配置模型</b><p>语音识别：'+esc(serviceName(p.asr))+'。文本处理：'+esc(serviceName(p.text))+'。</p></li><li><b>开始口述</b><p>点击首页“口述”，说完后点“结束”。'+(p.shortcuts?.dictation?.length?'使用快捷键 '+keyCaps(p.shortcuts.dictation[0])+' 前需允许输入监控。':'语音输入快捷键未设置，可在设置中添加。')+'</p></li><li><b>整理文字与翻译</b><p>先配置文本模型。翻译、问答和选中文字后改写都需要文本服务。</p></li><li><b>查看与交付结果</b><p>在其他应用发起时会核验焦点后尝试输入；无法安全输入时保留结果卡片，可手动复制。历史中可查看原始转写、最终文字和真实模型记录。</p></li></ol>'],releases:['更新说明','<h3>ZiVoice '+esc(state.version)+'</h3><ul><li>本地 Whisper、Apple 设备端与兼容 API 适配。</li><li>历史日期分组、模式筛选、结果详情和可恢复删除。</li><li>词典添加、搜索、编辑及恢复。</li><li>模型配置与真实使用记录分开展示。</li><li>菜单栏、键帽编辑、界面比例和深浅色修正。</li></ul><p class="hint">此页记录本地构建内容。真实录音质量、全局快捷键和目标应用兼容性仍需实际验收。</p>']};const [title,html]=data[kind];$('#infoTitle').textContent=title;$('#infoBody').innerHTML=html;show('#infoModal',opener)}
function renderResult(id){const x=state.records.find(x=>x.id===id);if(!x)return;selectedRecord=id;
 const sourceText=(text,empty)=>text?'<span data-correction-text>'+esc(text)+'</span>':empty
 const manual=canRecordCorrection(x)?'<button type="button" class="primary" data-record-correction data-annotation-id="zv-result-manual-correction">补录到词典</button><span class="hint">可先选中误识别的词，再填写正确写法。</span>':''
$('#resultBody').innerHTML='<h2>'+modes[x.mode]+'结果</h2><p class="hint">'+esc(new Date(x.createdAt).toLocaleString())+' · '+x.duration.toFixed(1)+' 秒 · '+(x.status==='completed'?deliveryLabels[deliveryBucket(x)]:esc(x.status))+'</p>'+(deliveryBucket(x)==='displayed'?'<p class="hint">已在同一输入框读到本次完整结果；原内容变化未核验，未据此启动词典学习，也不会自动再次输入。</p>':'')+(deliveryBucket(x)==='unconfirmed'?'<p class="hint">已尝试输入，但无法回读确认；为避免重复，没有自动再次输入。文字保留在下方。</p>':'')+(deliveryBucket(x)==='legacy'?'<p class="hint">这是旧版的输入标记，未记录回读确认。</p>':'')+'<p class="hint" data-annotation-id="zv-result-delivery-status">处理：'+esc(processingDescription(x))+'；交付：'+esc(deliveryDescription(x))+'</p>'+(x.audioCapture?.temporaryMute?'<p class="hint">音乐静音：'+esc(x.audioCapture.temporaryMute.message)+'</p>':'')+(x.error?'<p class="error-box">'+esc(x.error)+'</p>':'')+refinementHistory(x)+(x.processingNote?'<p class="hint">'+esc(x.processingNote)+'</p>':'')+'<h3 data-annotation-id="zv-asr-result">原始转写</h3><div class="result-text">'+sourceText(x.asrSourceText||x.rawText,'尚无转写')+(x.asrSourceText?'<p class="hint">'+esc(x.recognitionNote||'金额单位整理')+'</p><div>'+sourceText(x.rawText,'')+'</div>':'')+'</div><h3 data-annotation-id="zv-text-processing">'+(x.asrRun?.status==='review'?'待核对稿':'最终结果')+'</h3><div class="result-text" data-annotation-id="zv-result-delivery">'+sourceText(x.finalText,'尚无处理结果')+'</div><div class="toolbar">'+historyRetryButton(x)+historyCopyButton(x)+manual+'</div><div class="run-table"><b>识别模型</b><br>'+runDescription(x.asrRun)+'<br><b>文本模型</b><br>'+runDescription(x.textRun)+(Number.isFinite(x.postStopElapsedMs)?'<br>结束录音到交付：'+(x.postStopElapsedMs/1000).toFixed(2)+' 秒':'')+(x.dictionaryCorrections?.length?'<br>词典纠正：'+x.dictionaryCorrections.map(c=>esc(c.original)+' → '+esc(c.replacement)).join('；'):'')+(x.recognitionAudioLabel?'<br>本次识别使用'+esc(x.recognitionAudioLabel):'')+'<br>词典提示：'+(x.dictionaryApplied?'已随本次请求提供（不保证模型采纳）':'未提供')+'<br>原始录音：'+(x.audioPath?'已保留':'未保留 / 已按策略删除')+'</div>'}
function releaseDetails(info){
 if(!info?.available)return '<p>当前构建不支持在线更新</p>'
 const value=Math.max(0,Math.min(100,Number(info.percent)||0))
 const downloading=info.phase==='download'
 return '<b>'+esc(info.title)+'</b>'+
   (downloading?'<progress aria-label="下载进度" max="100" value="'+value+'"></progress><small>'+esc(info.details)+'</small>':'')+
   (info.notes?'<p class="release-notes">'+esc(info.notes)+'</p>':'')+
   (info.previous?'<small>可在「管理更新」中回退到 '+esc(info.previous)+'</small>':'')
}
function updateSection(){
 const info=state.release
 return '<section class="software-update" data-annotation-id="zv-update-about"><div class="row"><label><b>ZiVoice '+esc(state.version)+'</b><p>本地开发构建</p></label>'+
   (info?.available?'<button class="pill" data-manage-update>管理更新</button>':'')+
   '</div><div id="releaseDetails">'+releaseDetails(info)+'</div></section>'
}
function settingsOpen(tab='设置'){pendingSpokenForget='';settingsFailure='';dismissModals();settingsTab=tab;editing=false;shortcutEdit=null;if($('#settingsScroll'))$('#settingsScroll').scrollTop=0;renderSettings();show('#settingsModal');refreshRefinementLock()}
const sections=[['账户','user'],['设置','settings'],['模型与服务','layers'],['音频','audio'],['个性化','pen'],['关于','info'],['帮助','help']];
function checkbox(id,label,desc,value,disabled=false){return '<div class="row"><label for="'+id+'"><b>'+label+'</b><p>'+desc+'</p></label><input class="switch" id="'+id+'" type="checkbox" '+(value?'checked':'')+' '+(disabled?'disabled':'')+'></div>'}
function selectOptions(values,current){if(current&&!values.some(([v])=>v===current))values=[...values,[current,'原有值（当前不可用）：'+current]];return values.map(([v,l])=>'<option value="'+esc(v)+'" '+(current===v?'selected':'')+'>'+esc(l)+'</option>').join('')}
function permissions(){return '<h3 class="settingtitle"><span data-icon="user"></span>系统权限</h3><div class="permissions"><button data-permission="microphone">麦克风：'+(state.permissions.microphone===3?'已授权':'检查授权')+'</button><button data-permission="accessibility">辅助功能：'+(state.permissions.accessibility?'已授权':'打开系统设置')+'</button><button data-permission="input">输入监控：'+(state.permissions.inputMonitoring?'已授权':'打开系统设置')+'</button><button id="refreshShortcuts">重新启用快捷键</button></div><p class="hint">在系统设置中为 ZiVoice 开启对应权限，返回后自动检查。如果快捷键仍未生效，点“重新启用快捷键”。</p>'}
function serviceProtocol(stage,provider,model){if(provider==='qwen3')return '完整语音模型在本机运行；音频不上传。本机识别：'+esc(state?.qwenASR?.status||'未启动')+'。首次启动需要预加载。';if(provider==='whisper')return '完整语音模型在本机运行；音频不上传。';if(stage==='asr'&&provider==='remote'&&model==='qwen-audio-3.1-asr-flash')return '百炼同步识别：POST 根地址/services/aigc/multimodal-generation/generation（JSON 音频）；根地址使用 /api/v1。';if(stage==='asr'&&provider==='remote'&&model==='glm-asr-2512')return '智谱标准语音 API：POST 根地址/audio/transcriptions；最长30秒，不使用 Coding 专用端点。';return '兼容协议：'+(stage==='asr'?'POST 根地址/audio/transcriptions（WAV multipart）':'POST 根地址/chat/completions（JSON）')}
function modelLocation(c){if(['apple','whisper','qwen3','local'].includes(c.provider))return '本机';if(c.provider==='remote'){try{if(['localhost','127.0.0.1','[::1]'].includes(new URL(c.endpoint).hostname))return '本机 · 环回API'}catch{}return '云端'}return '未配置'}
function modelSummary(stage,title,c){const asr=stage==='asr',live=asr&&c.provider==='qwen3'?state.qwenASR?.status:asr&&c.provider==='apple'?'仅设备端':state.connections[stage]||(['none','off'].includes(c.provider)?'尚未配置':'已配置 · 尚未验证');return '<div class="model-summary"><div class="purpose-icon">'+icon(asr?'mic':'globe')+'</div><div class="model-summary-name"><h3>'+title+'</h3><p>'+esc(serviceName(c))+'</p><small data-model-status="'+stage+'">'+esc(modelLocation(c))+' · '+esc(live)+'</small><small data-model-draft="'+stage+'" hidden>编辑中</small></div><button type="button" data-config-target="'+stage+'Config" aria-controls="'+stage+'Config" aria-expanded="false">配置</button></div>'}
function modelForm(stage,title){const c=state.preferences[stage],apple=c.provider==='apple',inactive=['none','off','apple'].includes(c.provider),localFile=['whisper','qwen3'].includes(c.provider),keyHidden=inactive||localFile;return '<section class="model-purpose" data-purpose="'+stage+'" data-annotation-id="'+(stage==='asr'?'zv-model-asr':'zv-model-transform')+'">'+modelSummary(stage,title,c)+'<div id="'+stage+'Config" class="model-config" hidden><div class="model-form" data-annotation-id="'+(stage==='asr'?'zv-model-services':'zv-text-service')+'"><div class="formgrid"><label for="'+stage+'Provider">服务类型</label><select id="'+stage+'Provider">'+selectOptions([['none','未配置'],...(stage==='asr'?[['apple','Apple Speech（仅设备端）'],['whisper','Whisper.cpp（本机完整权重）'],['qwen3','Qwen3-ASR（本机）']]:[['off','关闭文本处理']]),['local','本地兼容 API'],['remote','自定义远程兼容 API']],c.provider)+'</select><label for="'+stage+'Endpoint">'+(c.provider==='whisper'?'GGML 模型文件路径':c.provider==='qwen3'?'本机模型目录':'服务根地址')+'</label><input id="'+stage+'Endpoint" value="'+esc(c.endpoint)+'" '+(inactive?'disabled':'')+'><label for="'+stage+'Model">模型名称 / ID</label><input id="'+stage+'Model" value="'+esc(c.model)+'" '+(inactive?'disabled':'')+'><label data-key-field for="'+stage+'Key" '+(keyHidden?'hidden':'')+'>API 密钥</label><input data-key-field id="'+stage+'Key" type="password" autocomplete="off" placeholder="'+(state.credentials[stage]?'已存钥匙串；留空保持':'可选，保存到系统钥匙串')+'" '+(keyHidden?'disabled hidden':'')+'><div class="field-note">'+serviceProtocol(stage,c.provider,c.model)+'</div><label for="'+stage+'Consent">远程发送授权</label><label><input id="'+stage+'Consent" type="checkbox" '+(c.allowRemote?'checked':'')+' '+(c.provider!=='remote'?'disabled':'')+'>允许向上面明确配置的服务发送本模式所需音频或文字，以及已启用的词典提示。</label><label>已保存配置检查</label><span class="hint">'+(apple?'设备端支持：'+(state.appleSpeech.supported?'是':'否')+'；当前可用：'+(state.appleSpeech.available?'是':'否'):esc(state.connections[stage]||'尚未核验'))+'</span><label>最近实际调用</label><span class="hint">'+runDescription(latestRun(stage))+'</span></div><button type="button" data-probe="'+stage+'">检查已保存配置</button>'+(stage==='asr'?'<button type="button" data-asr-compare '+(state.phase!=='idle'||!['apple','whisper','qwen3'].includes(c.provider)?'disabled':'')+'>'+(state.asrDiagnosticArmed?'取消下一次识别对照':'对照下一次录音（本机）')+'</button><p class="hint">仅下一次20秒内口述；不自动替换结果，包含额外等待，音频按原策略清理。</p>':'')+'</div></div></section>'}
function localTextForm(){const c=state.localText||{},local=state.preferences.localDictation===true,config=state.preferences.text,run=state.records.find(x=>x.mode==='dictation'&&x.textRun)?.textRun;return '<section class="model-purpose" data-purpose="refinement" data-annotation-id="zv-model-refinement"><div class="model-summary"><div class="purpose-icon">'+icon('pen')+'</div><div class="model-summary-name"><h3>AI 整理 · 普通口述</h3><p id="refinementModelName">'+esc(local?c.model||'Qwen3-4B-Instruct-2507 Q4_K_M · B3':serviceName(config))+'</p><small id="refinementModelLocation">'+esc(local?'本机 · '+(c.status||'尚未启动'):modelLocation(config)+' · 复用翻译、问答和改写服务')+'</small><small id="refinementDraft" hidden></small></div><button type="button" data-config-target="localConfig" aria-controls="localConfig" aria-expanded="false">配置</button></div><div id="localConfig" class="model-config" hidden><div class="model-form" data-annotation-id="zv-local-dictation-service">'+checkbox('localDictation','使用本机文本模型整理','关闭后复用下方已保存文本服务；不会增加第四个模型。',local,!c.available&&!local)+'<p class="hint">'+esc(c.available?c.status||'未启动':'模型或运行时尚未就绪，保留已有选择')+'。保留完整模型整理；单次最多3000字，超限明确报错。配置缺失不自动联网回退。</p><div class="run-table"><b>最近普通口述实际使用</b><br>'+runDescription(run)+'</div></div></div>'+refinementForm()+'</section>'}

function shortcutRows(p){
 const descriptions={dictation:['语音输入','按下开始和停止语音输入。'],translation:['翻译','按下开始和停止翻译。'],ask:['随便问','按下开始和停止随便提问。'],command:['选中文字后改写','选中文字后，用语音描述修改要求。']}
 if(Object.keys(descriptions).some(mode=>!Array.isArray(p.shortcuts?.[mode])))return '<p role="alert">快捷键设置不完整，请重新打开设置。已保留原配置。</p>'
 const disabled=shortcutEdit||settingsSaving?' disabled':''
 return '<div data-annotation-id="zv-shortcuts-preferences">'+Object.entries(descriptions).map(([mode,[label,description]])=>{
   const values=p.shortcuts[mode],defaults=state.shortcutDefaults?.[mode]||[]
   const fnHint=state.fnFallback&&values.some(key=>key.startsWith('Fn'))?'部分键盘的 Fn 快捷键可能暂时无响应。':''
   const restore=defaults.filter(key=>!values.includes(key))
   const bindings=values.map((value,index)=>`
     <div class="shortcut-binding">
       <button class="shortcut-keys" data-edit-shortcut="${mode}" data-index="${index}" aria-label="修改${label}快捷键 ${esc(value)}"${disabled}>
         <span class="shortcut-caps">${keyCaps(value)}</span><span>修改</span>
       </button>
       <button class="shortcut-remove" data-remove-shortcut="${mode}" data-index="${index}" aria-label="删除${label}快捷键 ${esc(value)}"${disabled}>删除</button>
     </div>`).join('')
   const editor=shortcutEdit?.mode===mode?'<div class="shortcut-edit"><input id="shortcutValue" aria-label="快捷键组合" placeholder="例如 Cmd + Shift + K" value="'+esc(shortcutEdit.value??(shortcutEdit.index<values.length?values[shortcutEdit.index]:''))+'" '+(shortcutCaptureActive?'readonly':'')+'><p class="capture-hint">'+(shortcutCaptureActive?'短按并松开左或右 Cmd、Option、Ctrl、Shift，或按 Fn 和组合键。Esc 取消。':'可输入「右 Cmd」等单键或组合名称，也可点击按键录入。')+'</p><div><button data-shortcut-capture>'+ (shortcutCaptureActive?'手动输入':'按键录入')+'</button><button data-confirm-shortcut class="primary" '+(shortcutCaptureActive?'disabled':'')+'>确定</button><button data-cancel-shortcut>取消</button></div></div>':''
   return `<div class="row shortcut-row">
     <label><b>${label}</b><p>${description}</p>${fnHint?'<p class="hint fn-hint">'+fnHint+'</p>':''}</label>
     <div class="shortcut-editor">
       ${bindings||'<p class="shortcut-empty">未设置</p>'}
       <div class="shortcut-actions">
         <button class="add-shortcut" data-add-shortcut="${mode}"${disabled}>${values.length?'添加另一个':'添加快捷键'}</button>
         ${restore.length?`<button data-restore-shortcut="${mode}" title="添加 ${esc(restore.join('、'))}，保留已有快捷键"${disabled}>恢复默认键</button>`:''}
       </div>
       ${editor}
     </div></div>`
 }).join('')+'</div>'
}
function saveShortcut(mode,update){
 const next=structuredClone(state.preferences.shortcuts)
 update(next[mode])
 shortcutEdit=null
 syncEditing()
 saveChange({shortcuts:next})
 renderSettings()
}
function applyCapturedShortcut(value){
 const {mode,index}=shortcutEdit
 saveShortcut(mode,list=>{list[index]=value})
}
async function stopShortcutCapture(){captureRequest++;const wasActive=shortcutCaptureActive;shortcutCaptureActive=false;if(wasActive)try{await call('cancelShortcutCapture')}catch{}}
async function startShortcutCapture(){const ticket=++captureRequest;shortcutCaptureActive=true;editing=true;renderSettings();$('#shortcutValue')?.focus();try{await call('beginShortcutCapture',{requestID:String(ticket)})}catch{if(ticket!==captureRequest||!shortcutEdit)return;shortcutCaptureActive=false;renderSettings();$('#shortcutValue')?.focus()}}
function loginSettings(){const v=state.loginItem||{status:'unknown',eligible:false,message:'系统状态尚未读取'},labels={not_registered:'未启用',enabled:'系统已启用',requires_approval:'待系统批准',not_found:'服务不可用',unknown:'未知'};return '<section class="login-settings" data-annotation-id="zv-login-item"><div class="row"><label><b>登录时启动</b><p>跟随系统登录项状态。默认关闭。</p></label><span class="real-status">'+esc(labels[v.status]||'未知')+'</span></div><p class="hint">'+esc(v.message)+(v.error?'<br>'+esc(v.error):'')+'</p><div class="toolbar"><button data-login-enable="'+(['enabled','requires_approval'].includes(v.status)?'false':'true')+'" '+(!v.eligible?'disabled':'')+'>'+(['enabled','requires_approval'].includes(v.status)?'关闭登录启动':'启用登录启动')+'</button><button data-refresh-settings>刷新系统状态</button>'+(v.status==='requires_approval'?'<button data-login-settings>打开系统登录项</button>':'')+'</div></section>'}
function dailyAudioSettings(){const p=state.preferences,m=state.temporaryMute||{};return '<div data-annotation-id="zv-audio-settings"><h3 class="settingtitle">输入 / 输出设备</h3><div class="row"><label for="microphone"><b>麦克风</b><p>只选择本应用输入，不修改全系统默认输入。</p></label><select id="microphone" class="control">'+selectOptions([['auto',p.preferBuiltIn?'自动检测（优先内置麦克风）':'自动检测（系统默认）'],...state.devices.filter(d=>d.input).map(d=>[String(d.id),d.name])],p.microphone)+'</select></div><div class="row" data-annotation-id="zv-audio-routing"><label><b>音乐播放输出</b><p>跟随系统 · 只读，不切换其他应用路由。</p></label><span class="hint" id="musicOutputName">'+esc(state.devices.find(d=>d.isDefaultOutput)?.name||'未知设备')+'</span><button data-refresh-settings>刷新</button></div>'+checkbox('preferBuiltIn','自动优先内置麦克风','只在“自动检测”时生效；显式选择不会被覆盖。',p.preferBuiltIn,p.microphone!=='auto')+checkbox('sound','交互声音','开始和结束时播放系统提示音。',p.sound)+checkbox('muteWhileRecording','录音期间静音音乐','可选临时静音，不暂停播放器；只恢复应用持有的更改。默认关闭。',p.muteWhileRecording)+'<p class="hint effective-state" data-annotation-id="zv-audio-mute">已保存请求：'+(p.muteWhileRecording?'开启':'关闭')+'；最近实际效果：'+esc(m.message||'尚无记录')+'</p><div class="row"><label><b>输出音量保持</b><p>当前采集路径不主动修改系统输出音量；音乐听感与设备实测单独验收。</p></label><span class="real-status">采集策略</span></div><details class="unsupported-settings" data-annotation-id="zv-audio-future-capabilities"><summary>暂不支持的录音信号处理</summary><p class="hint">NS与数字AGC为P1；AEC、监听和系统音乐输出切换为P2。当前保持纯输入路径，不能启用。</p>'+checkbox('echo','回声消除（AEC）','尚无回放参考处理链路。',false,true)+checkbox('noise','降噪（NS）','当前未接入独立处理器。',false,true)+checkbox('agc','数字自动增益（AGC）','当前未接入，不写硬件输入增益。',false,true)+checkbox('monitor','麦克风监听','当前输入不连接扬声器回放。',false,true)+'</details></div>'}
function audioEffectStatus(){return state.audioProcessingStatus||'尚未处理录音'}
function audioSettings(){
 if(!state.audioTrial&&!state.musicProtection)return dailyAudioSettings()
 const p=state.preferences, local=p.asr?.provider==='qwen3'
 const devices=[['auto','自动选择安全输入'],...state.devices.filter(d=>d.input).map(d=>[String(d.id),d.name])]
 if(!devices.some(([id])=>id===p.microphone)) devices.push([p.microphone,'已选设备不可用，请重新选择'])
 return '<div data-annotation-id="zv-audio-settings"><h3 class="settingtitle">音乐保护</h3><p class="hint">只采集麦克风输入，不播放提示音，不切换音乐输出，也不改系统音量。</p>'
 +'<div class="row"><label for="microphone"><b>麦克风</b><p>仅限内置麦克风或系统识别为独立输入的 USB 设备。为避免蓝牙耳机切换通话模式，不使用蓝牙麦克风。</p></label><select id="microphone" class="control">'+selectOptions(devices,p.microphone)+'</select><button data-refresh-settings>刷新</button></div>'
 +checkbox('preferBuiltIn','优先内置麦克风','仅在自动选择时生效。',p.preferBuiltIn,p.microphone!=='auto')
 +'<h3 class="settingtitle">录音增强</h3><p class="hint">仅在本机 Qwen3-ASR 下生效。停录后处理识别副本，原录音按保留设置处理。</p>'
 +checkbox('audioNoiseSuppression','降噪','减弱稳定底噪。轻声被削弱时可关闭。',p.audioNoiseSuppression===true,!local)
 +checkbox('audioAutomaticGain','自动增益保护','只压低过响的部分，不放大轻声或背景声。',p.audioAutomaticGain===true,!local)
 +'<p class="hint effective-state" id="audioProcessingReadback" role="status">'+esc(audioEffectStatus())+'</p>'
 +'<h3 class="settingtitle">为保护音乐，以下功能已停用</h3><p class="hint">系统回声消除可能压低音乐。麦克风监听会向耳机混入人声。此版本不启用这两条输出路径。</p></div>'
}
function translationSettings(p){
 const mode=p.translationMode??(p.targetLanguages.length===1&&p.targetLanguages[0]==='English'&&p.translationTarget==='English'?'auto':'fixed')
 const languages=[['简体中文','简体中文'],['English','英语'],['日本語','日语'],['Français','法语'],['Deutsch','德语']]
 const choices=languages.map(([value,label])=>'<label class="language-choice"><input class="targetLanguage" type="checkbox" value="'+value+'" '+(p.targetLanguages.includes(value)?'checked':'')+'>'+label+'</label>').join('')
 const limits=p.asr.provider==='apple'?'Apple 设备端仍按已设识别语言听写，跨语言识别可能受限。':''
 return '<div class="row" data-annotation-id="zv-translation-mode"><label for="translationMode"><b>翻译模式</b><p id="translationHint"></p></label><select class="control" id="translationMode">'+selectOptions([['auto','中英自动互译'],['fixed','固定目标语言']],mode)+'</select></div>'+
 '<div id="translationFixed" data-annotation-id="zv-translation-target"><div class="row"><label for="translationTarget"><b>固定译为</b><p>无论说哪种语言，都使用此目标。</p></label><select class="control" id="translationTarget">'+selectOptions(languages,p.translationTarget)+'</select></div>'+
 '<div class="row"><label><b>常用目标</b><p>浮窗可切换，最多 3 种，包含固定目标。</p></label><div>'+choices+'</div></div></div>'+
 (limits?'<p class="hint">'+limits+'</p>':'')
}
function bindTranslationSettings(){
 const mode=$('#translationMode'),target=$('#translationTarget')
 if(!mode)return
 const update=()=>{
   const auto=mode.value==='auto'
   $('#translationFixed').hidden=auto
   $('#translationHint').textContent=auto?'中文 ⇄ 英语。中英混合按主要语言判断，方向不明时由你选择。':'使用下方选定的语言，不自动切换方向。'
 }
 mode.onchange=()=>{update();saveChange({translationMode:mode.value})}
 const choices=$$('.targetLanguage')
 const changed=()=>saveChange({translationTarget:target.value,targetLanguages:choices.filter(x=>x.checked).map(x=>x.value)})
 target.onchange=()=>{
   const option=choices.find(x=>x.value===target.value)
   if(!option.checked&&choices.filter(x=>x.checked).length>=3){
     target.value=target.dataset.previous
     toast('已选 3 种常用目标，请先取消一项再切换。')
     return
   }
   option.checked=true;target.dataset.previous=target.value;changed()
 }
 target.dataset.previous=target.value
 for(const option of choices)option.onchange=()=>{
   if(!option.checked&&option.value===target.value){option.checked=true;toast('请先更换固定目标语言。');return}
   if(choices.filter(x=>x.checked).length>3){option.checked=false;toast('常用目标最多选择 3 种。');return}
   changed()
 }
 update()
}
// All credentials are passed once to the native bridge. Never store them in
// settings drafts, report snapshots, DOM attributes, or browser storage.
let accountForm='chooser',accountEmail='',accountConfirm='',accountSending=false
const providerLogos={
 google:'<path fill="#4285F4" d="M22.6 12.25q0-1.18-.2-2.25H12v4.26h5.94a5.08 5.08 0 0 1-2.21 3.34v2.76h3.56c2.09-1.93 3.31-4.77 3.31-8.11Z"/><path fill="#34A853" d="M12 23c2.97 0 5.46-.99 7.29-2.64l-3.56-2.76c-.99.66-2.25 1.04-3.73 1.04a6.6 6.6 0 0 1-6.19-4.57H2.13v2.84A11 11 0 0 0 12 23Z"/><path fill="#FBBC05" d="M5.81 14.07a6.59 6.59 0 0 1 0-4.14V7.09H2.13a11 11 0 0 0 0 9.82Z"/><path fill="#EA4335" d="M12 5.36c1.61 0 3.05.56 4.19 1.64l3.15-3.15A10.54 10.54 0 0 0 12 1a11 11 0 0 0-9.87 6.09l3.68 2.84A6.6 6.6 0 0 1 12 5.36Z"/>',
 github:'<path fill="#171b22" d="M12 .8a11.45 11.45 0 0 0-3.62 22.31c.57.11.78-.25.78-.55v-2.13c-3.19.69-3.86-1.35-3.86-1.35-.52-1.32-1.27-1.68-1.27-1.68-1.04-.71.08-.7.08-.7 1.15.08 1.76 1.18 1.76 1.18 1.02 1.75 2.67 1.25 3.32.96.1-.74.4-1.25.73-1.54-2.54-.29-5.22-1.27-5.22-5.66 0-1.25.45-2.28 1.18-3.08-.12-.29-.51-1.45.11-3.03 0 0 .96-.31 3.15 1.17a10.8 10.8 0 0 1 5.73 0c2.19-1.48 3.15-1.17 3.15-1.17.62 1.58.23 2.74.11 3.03.74.8 1.18 1.83 1.18 3.08 0 4.4-2.68 5.37-5.23 5.65.41.36.78 1.06.78 2.13v3.14c0 .3.21.67.79.55A11.45 11.45 0 0 0 12 .8Z"/>'
}
const loginLogo=k=>'<span class="zv-logo">'+(k==='email'?'<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8"><rect x="2" y="5" width="20" height="14" rx="3"/><path d="M3 7l9 6 9-6"/></svg>' :'<svg viewBox="0 0 24 24" aria-hidden="true">'+providerLogos[k]+'</svg>')+'</span>'
function loginArt(){
 const bars=[6,11,8,19,28,14,10,16,39,51,26,15,32,19,10,15,6].map((h,i)=>`<rect x="${i*6+18}" y="${42-h/2}" width="3.4" height="${h}" rx="1.7" opacity="${.65+.35*Math.sin(i*Math.PI/16)}"/>`).join('')
 const laptop=(x,flip)=>`<g transform="translate(${x},30) scale(${flip},1)"><ellipse cx="69" cy="88" rx="78" ry="5" fill="#b9c7e6" opacity=".45" filter="url(#shadow)"/>
 <g transform="matrix(1,.047,0,1,0,-5)"><rect x="-.6" y="-.6" width="135.2" height="87" rx="7.5" fill="#a3b2c6"/><rect width="134" height="86" rx="7" fill="#243049"/><rect x="3.6" y="3.6" width="126.8" height="78" rx="4" fill="url(#sky${flip})"/><path d="M55 3h24v3q0 2-2 2H57q-2 0-2-2Z" fill="#243049"/><circle cx="67" cy="5" r="1" fill="#61778d"/><path fill="#fff" opacity=".28" d="M5 4h88L44 81H4V7Q4 4 5 4"/><g fill="url(#bars${flip})">${bars}</g><path d="M0 84h134l-8 4H-13Z" fill="#dce5ef"/><path d="M-13 88h139q-1 5-9 5H-6q-6 0-7-5" fill="url(#base)"/><path d="M44 88h27q0 2-3 2H47q-3 0-3-2" fill="#92a4bd"/></g></g>`
 return `<svg class="zv-art" viewBox="0 0 480 142" aria-hidden="true"><defs>
 <radialGradient id="glow"><stop stop-color="#dce9ff"/><stop offset="1" stop-color="#f2f6ff" stop-opacity="0"/></radialGradient>
 <linearGradient id="base" x2="0" y2="1"><stop stop-color="#c4d2e4"/><stop offset="1" stop-color="#8194aa"/></linearGradient>
 <linearGradient id="sky1" x2=".8" y2="1"><stop stop-color="#b6ccff"/><stop offset="1" stop-color="#ebf4ff"/></linearGradient>
 <linearGradient id="sky-1" x2=".5" y2="1"><stop stop-color="#a0e1ff"/><stop offset="1" stop-color="#e1f8ff"/></linearGradient>
 <linearGradient id="bars1" x2="0" y2="1"><stop stop-color="#668fff"/><stop offset="1" stop-color="#164adf"/></linearGradient>
 <linearGradient id="bars-1" x2="0" y2="1"><stop stop-color="#24bbd8"/><stop offset="1" stop-color="#0774c7"/></linearGradient>
 <filter id="shadow" x="-50%" y="-100%" width="200%" height="300%"><feGaussianBlur stdDeviation="3"/></filter></defs>
 <ellipse fill="url(#glow)" cx="240" cy="73" rx="235" ry="76"/>
 <g stroke="#95b9ff" stroke-width="2" fill="none" stroke-linecap="round" stroke-dasharray="1 6"><path d="M167 67C194 67 184 43 216 43M264 43C295 43 285 67 312 67M167 82C194 82 184 104 216 104H265C295 104 285 82 312 82"/></g>
 ${laptop(36,1)}${laptop(444,-1)}<g fill="#87aafa"><path d="m186 19 2 6 6 2-6 2-2 6-2-6-6-2 6-2zM289 102l1.8 5 5 1.8-5 1.8-1.8 5-1.8-5-5-1.8 5-1.8z"/><circle cx="295" cy="26" r="2.3"/><circle cx="185" cy="110" r="2"/></g>
 <rect x="213" y="37" width="54" height="55" rx="16" fill="#184ce2" opacity=".26" filter="url(#shadow)"/><rect x="211" y="29" width="58" height="58" rx="16" fill="url(#bars1)" stroke="#fff" stroke-width="1.8"/>
 <path d="M224 55v6m8-12v18m8-25v32m8-24v16m8-11v6" fill="none" stroke="white" stroke-width="4.5" stroke-linecap="round"/></svg>`
}
const loginNames=Object.freeze({google:'Google',github:'GitHub',email:'邮箱'})
let methodView='',methodTarget='',methodOwner='',methodKeep=''
function exitMethods(){methodView=methodTarget=methodOwner=methodKeep=''}
function resetExpiredMethods(a){
 if(!methodOwner || (a?.email && methodOwner===a.owner))return
 exitMethods()
 accountConfirm=accountEmail=''
 accountForm='chooser'
 const field=$('#zvAuth #zvPass')
 if(field){field.value='';field.blur()}
}
function methodNav(){if($('#settingsScroll'))$('#settingsScroll').scrollTop=0;renderSettings()}
function loginChooser(btn){
 const identity=k=>`<button type="button" data-sync="startSocial" data-id="${k}" class="zv-choice zv-${k}" ${accountSending?'disabled':''}>${loginLogo(k)}使用 ${loginNames[k]} 登录</button>`
 return `<div class="zv-login">${loginArt()}<h3>登录 ZiVoice</h3><p>登录后自动备份本机资料，合并并同步词典、纠正写法与学习进度。已暂停的项目保持暂停。录音和转录正文留在本机。</p>
 <div class="zv-choices">${Object.keys(loginNames).filter(k=>k!=='email').map(identity).join('')}<div class="zv-or">或</div>
 <button type="button" class="zv-choice" data-sync="showEmail">${loginLogo('email')}使用邮箱登录</button></div>
 <button class="zv-local" type="button" data-sync="stayLocal">继续在本机使用 ›</button></div>`
}
let pairUI={id:null,step:0,index:0,leave:false}
function pairEntry(a,btn){
 const linked=(a.methods||[]).map(x=>x.method).filter(k=>Object.hasOwn(loginNames,k))
 if(!linked.length)return ''
 const first=linked.includes(a.currentMethod)?a.currentMethod:linked.find(k=>k!=='email')||linked[0]
 if(!a.partner)return '<div class="zv-hero"><b>绑定后会怎样？</b><p>新身份会直接关联。若已有另一个 ZiVoice 账户，先查看合并预览，确认前资料不变。登录较久时优先用 Touch ID 确认。</p></div>'
 const other=(a.partnerMethods||[]).filter(k=>Object.hasOwn(loginNames,k))
 return `<div class="zv-hero zv-pair-entry"><b>恢复两个独立账户</b>
 <p>沿用当前登录。请验证另一个账户，核对原始备份后再决定是否拆分。</p>
 <input type="hidden" id="pairFirst" value="${first}">
 <div class="zv-actions">${other.map(k=>btn('pairStart','使用 '+loginNames[k]+' 验证另一账户',false,k)).join('')||'请刷新登录方式后再试。'}</div></div>`
}
function pairPage(a,btn){
 const d=a.pairFlow
 if(!d){
   const split=a.pairResult==='split'
   return `<div class="zv-hero"><h3>${split?'已恢复两个独立账户':'账户已合并'}</h3>
   <p>${split?'两个账户分别登录。本机同步已暂停。恢复前的资料已另行备份。':'两个登录身份共用一份词典和学习资料。离线设备更新后会先核对改动。'}</p>
   <p>当前词典 ${a.wordsCount} 条 · 累计修改 ${a.editsCount} 次</p>
   <div class="zv-actions">${btn('pairDone','查看备份',false,'copies')}${btn('pairDone','完成',true)}</div></div>`
 }
 if(pairUI.id!==d.id)pairUI={id:d.id,step:d.counts?1:0,index:0,leave:false}
 const v=pairUI, names=[d.first,d.second].map(k=>loginNames[k]),split=d.split
 const steps=split?['验证身份','核对备份','确认恢复']:['识别账户','合并预览','处理冲突','确认合并']
 const issues=d.issues||[],chosen=k=>Object.hasOwn(d.choices,k),pending=issues.filter(i=>!chosen(i.key))
 const back=btn('pairPrev','上一步'),cancel=btn('pairLeave','退出'),next=(text,ok=true)=>ok?btn('pairNext',text,true):'<button disabled class="pill zv-primary">'+esc(text)+'</button>'
 let body='',actions=''
 if(v.leave||d.expired)return `<div class="zv-hero"><b>${d.expired?'验证已过期':'退出本次操作？'}</b><p>已验证的身份与未提交的选择会清空，账户资料不变。</p><div class="zv-actions">${d.expired?'':btn('pairStay','继续操作')}${btn('pairCancel','确认退出',true)}</div></div>`
 if(!v.step){
   body=`<h3>${split?'恢复合并前的账户':'合并两个 ZiVoice 账户'}</h3><p>已沿用当前登录。请验证另一个账户，确认前不会${split?'拆分':'合并'}。若验证了错误账户，请退出重试。</p>
   <div class="pairSides">${names.map((name,i)=>`<div><div class="pairLabel">${loginLogo(i?d.second:d.first)}<b>${name}</b></div>
   <p>${i?'另一个账户':'当前账户'} · ${esc(d.emails[i]||(!i?a.email:'待验证'))}</p>
   ${d.verified[i]?'<b class="pairOK">✓ 已验证</b>':((i?d.second:d.first)==='email'?(i?'<input id="pairMail" type="email" placeholder="另一账户邮箱" autocomplete="off">':'')+'<input id="pairPassword'+i+'" placeholder="账户密码" type="password" autocomplete="off">':'')+btn('pairVerify','验证 '+name,!i||d.verified[0],String(i))}</div>`).join('')}</div>
   <p>授权由系统处理，验证限时 7 分钟。仅同步词典和学习资料。录音、转录正文及模型留在原设备。</p>`
   actions=next(split?'查看恢复预览':'查看合并预览',d.verified.every(Boolean))
 }else if(v.step===1){
   const totals=d.counts.map((a,i)=>[...a,d.devices[i]])
   body=`<h3>${split?'恢复预览':'发现另一个 ZiVoice 账户 · 合并预览'}</h3>
   <p>${names[0]} · ${esc(d.emails[0])} · ${esc(a.owner.slice(0,8))}　 /　${names[1]} · ${esc(d.emails[1])} · ${esc(d.peer.slice(0,8))}</p>
   <p>${split?'前两列是合并前的原始备份，恢复后各自登录。备份时间 '+zvDate(d.created):'保留当前主账户。相同修改按编号只计一次，冲突选择后重新计算。'}</p>
   <table><thead><tr><th>资料类型</th><th>${names[0]}</th><th>${names[1]}</th>${split?'':'<th>合并减少</th>'}<th>${split?'当前':'预计合并后'}</th></tr></thead><tbody>
   ${['个人词典','纠正写法','表达习惯','修改记录','在线会话设备'].map((label,i)=>`<tr><th>${label}</th><td>${totals[0][i]}</td><td>${totals[1][i]}</td>${split?'':'<td>'+Math.max(0,totals[0][i]+totals[1][i]-totals[2][i])+'</td>'}<td>${totals[2][i]}</td></tr>`).join('')}</tbody></table>
   <p>${split?'合并后的修改会另存快照，不自动分配给任一账户。':issues.length?'含 '+issues.length+' 项冲突，待选择 '+pending.length+' 项。预估以当前选择为准，未选项暂按第一列计算。':'没有需要手动处理的冲突。'}</p>`
   actions=(d.reuse&&!split?btn('pairLeave','暂不合并'):back)+next(issues.length?'处理冲突':split?'核对恢复范围':'核对合并内容')
 }else if(v.step===2&&!split){
   const i=issues[v.index]
   body=`<div class="zs-line"><b>第 ${v.index+1} / ${issues.length} 项 · ${esc(i.title)}</b><span>待选 ${pending.length} 项</span></div>
   <p>选择要保留的版本，另一个版本仍会保存在原始备份中。</p><div class="pairSides">${names.map((n,k)=>`<div class="${d.choices[i.key]===!!k?'pairSelected':''}"><b>${n}</b><p>${esc(k?i.second:i.first)}</p>${btn('pairChoose',d.choices[i.key]===!!k?'✓ 已选择':'保留此版本',d.choices[i.key]===!!k,String(k))}</div>`).join('')}</div>`
   actions=back+btn('pairLater','稍后处理')+next(v.index+1<issues.length?'下一项':'确认选择',chosen(i.key))
 }else{
   body=`<h3>${split?'确认恢复两个账户？':'确认合并？'}</h3><p>${esc(d.emails[0])} · ${esc(a.owner.slice(0,8))}　与　${esc(d.emails[1])} · ${esc(d.peer.slice(0,8))}</p>
   <div class="zv-hero">${split?'先备份当前合并资料，再还原两份原始资料。两边恢复独立登录并暂停同步。':'将同时备份原始资料。双方已有的所有登录方式都可以访问合并后的资料。请先在其他设备同步最新资料。旧版客户端在合并或拆分后需升级才能继续同步。'}<p>提交期间暂停同步写入。请不要关闭应用或开始口述。</p></div>
   ${split?'':'<p>合并后 · '+d.counts[2][0]+' 个词条 · '+d.counts[2][2]+' 条表达习惯 · '+d.counts[2][3]+' 次修改</p>'}
   ${issues.map(i=>'<p>'+esc(i.title)+' · '+esc(d.choices[i.key]?i.second:i.first)+'</p>').join('')}
   <label class="pairConsent"><input id="pairAgree" type="checkbox">我已核对两个账户和资料，确认${split?'恢复并拆分':'备份并合并'}。</label>`
   actions=back+btn('pairCommit',split?'确认恢复':'备份并合并',true).replace('<button ','<button disabled ')
 }
 return `<div class="pairPane"><div class="pairSteps">${steps.map((t,i)=>'<b class="'+(i===v.step?'on':'')+'">'+(i<v.step?'✓ ':i+1+' ')+t+'</b>').join('')}</div>
 <div class="pairContent">${body}</div><div class="pairBottom">${cancel}<div class="zv-actions">${actions}</div></div></div>`
}
function pairActionArgs(args,a){
 const {op,id}=args,d=a.pairFlow,v=pairUI
 args.owner=a.owner
 if(op==='pairStart'){
   args.first=$('#pairFirst')?.value;args.split=!!a.partner
   return !!args.first
 }
 if(op==='pairDone')return true
 if(!d||d.id!==v.id)return false
 args.flow=d.id
 if(op==='pairLeave')v.leave=true
 else if(op==='pairStay')v.leave=false
 else if(op==='pairCancel')return true
 else if(op==='pairVerify'){
   if((id==='0'?d.first:d.second)==='email'){if(id==='1')args.email=$('#pairMail').value.trim();const field=$('#pairPassword'+id);args.password=field.value;field.value=''}
   return true
 }else if(op==='pairChoose'){
   args.id=d.issues[v.index].key;args.second=id==='1';return true
 }else if(op==='pairNext'){
   if(v.step===0&&!d.counts){args.op='pairPreview';return d.verified.every(Boolean)}
   if(v.step===2&&!d.split&&v.index+1<d.issues.length)v.index++
   else v.step+=v.step===1&&!d.split&&!d.issues.length?2:1
 }else if(op==='pairPrev'){
   if(v.step===2&&!d.split&&v.index>0)v.index--
   else v.step-=v.step===3&&!d.issues.length?2:1
 }else if(op==='pairLater'){v.index=0;v.step=1}
 else if(op==='pairCommit'){args.confirmed=!!$('#pairAgree')?.checked;return args.confirmed}
 methodNav();return false
}
document.addEventListener('change',e=>{
 if(e.target.id==='pairAgree'){const b=$('[data-sync="pairCommit"]');if(b)b.disabled=!e.target.checked||accountSending||!!state.account.busy}
})

function identityView(a,btn){
 const methods=(a.methods||[]).filter(m=>Object.hasOwn(loginNames,m.method)),target=methodTarget,methodName=loginNames[target],name=esc(a.email)
 const id=esc(a.owner.slice(0,8).toUpperCase())
 const entry=k=>methods.find(m=>m.method===k)
 const back=btn('closeMethods','返回账户')
 const cancel=btn('methodBack','取消')
 const input=(label,mode)=>`<label>${label}<input id="zvPass" type="password" required minlength="${mode==='new'?8:1}" maxlength="256" autocomplete="${mode}-password"></label>`
 if(methodView==='list'){
   let html=`<div class="row"><b>管理登录方式</b>${back}</div><p>当前账户 · ${id}　${name}</p>`
   if(!a.methods)return html+btn('methods','重新获取')
   for(const [k,title] of Object.entries(loginNames)){
     const linked=entry(k)
     const shared=a.partner&&a.partnerMethods?.includes(k)
     const action=a.partner?'<small>'+(linked?'当前账户':shared?'已绑定':'')+'</small>':k==='email'&&!linked&&!a.verifiedEmail?'<small>需先验证邮箱</small>':linked?(methods.length===1?'<small>唯一登录方式</small>':btn('askUnlink','解绑',false,k)):k==='email'?btn('askBind','绑定',false,k):btn('bindProvider','绑定 '+title,true,k)
     html+=`<div class="row zv-method">${loginLogo(k)}<div><b>${title}${linked&&a.currentMethod===k?' · 本次登录':''}</b><small>${linked?esc(linked.label||'已绑定'):shared?'另一登录方式 · 共用资料':'尚未绑定'}</small></div>${action}</div>`
   }
   return html+pairEntry(a,btn)+`<p class="zv-note">更新后沿用有效登录。暂时离线时保留本机资料，联网后重试。</p><div class="zv-actions">${btn('methods','刷新登录方式')}</div>`
 }
 if(!methodName)return back
 if(methodView==='bind'){
    let detail=target==='email'?'使用已验证的当前邮箱设置登录密码，至少 8 位。':'请核对当前账户。授权成功即绑定，不会自动开启同步。'
    return `<div class="zv-hero"><b>将 ${methodName} 绑定到此账户？</b><p>${name} · ${id}</p><p>${detail}</p>
    <form id="zvAuth">${target==='email'?input('设置邮箱登录密码','new'):''}<div class="zv-actions">${cancel}<button type="submit" class="pill zv-primary">${target==='email'?'确认设置':'确认并前往授权'}</button></div></form></div>`
 }
 const others=methods.filter(m=>m.method!==target)
 if(!entry(target)||!others.length)return back
 const keep=others.find(m=>m.method===methodKeep)
 return `<div class="zv-hero"><b>解除 ${methodName} 绑定？</b><p>${esc(entry(target).label)} · 账户 ${id}</p>
  <p>原有资料会保留。请先验证一种仍可使用的登录方式。</p>
  <div class="zv-actions">${others.map(m=>btn('keep',loginNames[m.method],m.method===methodKeep,m.method)).join('')}</div>
  <form id="zvAuth">${keep?.method==='email'?input('验证 '+name+' 的密码','current'):''}<div class="zv-actions">${cancel}${keep?'<button type="submit" class="pill zv-primary">验证 '+loginNames[keep.method]+' 并解绑</button>':''}</div></form></div>`
}
function mergeCounts(a,r){
 const tr=(title,...values)=>'<tr><td>'+title+'</td>'+values.map(v=>'<td>'+(Number.isSafeInteger(v)?v:'—')+'</td>').join('')+'</tr>'
 return `<b>核对合并结果</b><table class="zv-counts"><thead><tr><th>同步内容</th><th>本机</th><th>云端</th><th>重复</th><th>合并后</th></tr></thead><tbody>${r.style?tr('学习记录',a.editsCount,r.remoteEdits,r.duplicateEdits,r.editsTotal):''}${r.words?tr('词典词条',a.wordsCount,r.remoteWords,r.duplicateWords,r.wordsTotal):''}</tbody></table><p>同一次修改只计一次。词典合并还会处理已删除的条目。</p>`
}

function zvHardware(m){
 const mini=m.model.includes('mini')||m.model.includes('Studio')
 return '<svg viewBox="0 0 64 46" class="mini" aria-hidden="true">'+(mini?'<rect x="10" y="13" width="44" height="26" rx="6" fill="#93a3bb"/><rect x="10" y="7" width="44" height="26" rx="6" fill="#ced8e8"/><circle cx="32" cy="20" r="4" fill="#657896"/><circle cx="48" cy="36" r="1.3" fill="white"/>':'<rect x="6" y="3" width="52" height="35" rx="4" fill="#344867"/><rect x="9" y="6" width="46" height="29" rx="2" fill="'+(m.id%2?'#b9dbf8':'#c0d1ff')+'"/><path d="M9 32Q27 9 39 20T55 13V35H9Z" fill="'+(m.id%2?'#44a7c9':'#7891ed')+'"/><path d="M9 31Q28 38 42 21L55 12V35H9Z" fill="'+(m.id%2?'#287ea9':'#4264c3')+'"/><path d="M1 38H63L59 42H5Z" fill="#95a7c1"/><path d="M26 38H38" stroke="#526e91" stroke-width="2"/>')+'</svg>'
}

let zvView={}

const zsTabs={home:'账户同步',devices:'设备管理',issues:'冲突处理',backups:'备份恢复'}
let zsReading=null
const zsRemote=tab=>tab==='devices'||tab==='backups'
function zsNavigate(tab,peer){
 const v=zvView
 if(!state.account?.owner||!Object.hasOwn(zsTabs,tab)||accountSending)return
 if(v.tab===tab&&!peer){if(v.readError&&zsRemote(tab)&&!zsReading)void zsRefresh(v,tab);return}
 if($('#zsBody'))v.offsets[v.tab]=$('#zsBody').scrollTop
 v.readError=''
 v.tab=tab
 v.peer=peer
 v.copy=v.pick=v.issue=v.query=v.filter=v.solved=undefined
 accountConfirm=''
 if(zsRemote(tab)&&!zsReading)void zsRefresh(v,tab)
 else renderSettings()
}
async function zsRefresh(v,tab){
 // The native bridge serializes account operations. Only fetch the latest
 // visible destination when the current read finishes, never queue every click.
 const owner=v.owner
 zsReading={v,tab}
 v.readError=''
 renderSettings()
 try{
   const next=await call('account',{op:tab,owner,id:''})
   if(state.account?.owner!==owner||zvView!==v)return
   const a=next.account
   if(!a?.email&&!a?.owner&&a?.available){state.account=a;return}
   if(a?.owner!==owner)throw Error('Account changed')
   if(v.tab!==tab)return
   if(a.busy)v.readError='正在同步，暂时无法刷新。请稍后重试。'
   else if(a.error)v.readError=a.error
   else state.account[tab]=a[tab]||[]
 }catch{
   if(v.tab===tab)v.readError='刷新失败，已保留原有内容。'
 }finally{
   zsReading=null
   if(settingsTab==='账户'&&!$('#settingsModal').hidden){
     if(v===zvView&&owner===state.account?.owner&&v.tab!==tab&&zsRemote(v.tab)){
       void zsRefresh(v,v.tab)
     }else renderSettings()
   }else if(v===zvView&&v.tab!==tab&&zsRemote(v.tab)){
     // A hidden destination was never loaded. Reopen at the overview.
     v.tab='home';v.peer=v.copy=null;v.readError=''
   }
 }
}
// Keep the account heading, tab buttons and scroll container mounted, including
// during a native broadcast or a late read. Only the active pane can scroll.
function zsPatch(){
 const old=$('#zsPanel')
 if(!old||settingsTab!=='账户'||old.dataset.owner!==state.account?.owner||methodView||accountConfirm)return false
 const template=document.createElement('template')
 template.innerHTML=accountPage(state.account)
 const next=template.content.querySelector('#zsPanel')
 if(!next)return false
 const from=old.querySelector('#zsBody'),to=next.querySelector('#zsBody')
 const changed=from.getAttribute('aria-labelledby')!==to.getAttribute('aria-labelledby')
 if(!changed)zvView.offsets[zvView.tab]=from.scrollTop
 for(const button of old.querySelectorAll('[role="tab"]')){
   const selected=button.dataset.id===zvView.tab
   button.setAttribute('aria-selected',String(selected))
   button.tabIndex=selected?0:-1
   button.disabled=accountSending
 }
 const head=$('.zs-head'),incoming=template.content.querySelector('.zs-head')
 if(head.innerHTML!==incoming.innerHTML)head.replaceChildren(...incoming.childNodes)
 from.setAttribute('aria-labelledby',to.getAttribute('aria-labelledby'))
 if(changed||from.innerHTML!==to.innerHTML){
   const field=from.querySelector('#zsName[data-peer]')
   const search=from.querySelector('#zsSearch:focus')
   const replacement=field&&to.querySelector('#'+field.id)
   const keep=field&&replacement&&field.dataset.peer===replacement.dataset.peer
   const focused=keep&&document.activeElement===field
   const range=focused?[field.selectionStart,field.selectionEnd]:null
   if(keep&&field.value!==field.defaultValue)replacement.value=field.value
   from.replaceChildren(...to.childNodes)
   renderIcons(from)
   if(search&&from.querySelector('#zsSearch')){
     const input=from.querySelector('#zsSearch')
     input.focus({preventScroll:true})
     input.setSelectionRange(search.selectionStart,search.selectionEnd)
   }else if(focused){
     replacement.focus({preventScroll:true})
     replacement.setSelectionRange(...range)
   }
 }
 zvFilter()
 from.scrollTop=zvView.offsets[zvView.tab]||0
 return true
}
document.addEventListener('keydown',e=>{
 const button=e.target.closest?.('.zs-tabs [role="tab"]')
 if(!button||e.altKey||e.ctrlKey||e.metaKey)return
 const all=$$('.zs-tabs [role="tab"]'),i=all.indexOf(button)
 const index={ArrowLeft:(i+all.length-1)%all.length,ArrowRight:(i+1)%all.length,Home:0,End:all.length-1}[e.key]
 if(!Number.isInteger(index))return
 e.preventDefault()
 all[index].click()
 all[index].focus({preventScroll:true})
})


const zvDate=value=>value?new Date(typeof value==='number'?value*1000:value).toLocaleString('zh-CN',{hour12:false}):'未记录'
function zvSyncPanel(a,btn,status,home,footer){
 const v=zvView,peers=(a.devices||[]).slice().sort((x,y)=>Number(y.current)-Number(x.current)||y.seen-x.seen)
 const issues=a.issues||[],history=a.resolved||[],copies=a.backups||[]
 const device=id=>peers.find(p=>p.id===id)
 const group=(text,actions='')=>`<div class="zs-line"><div>${text}</div><div class="zv-actions">${actions}</div></div>`
 const info=(label,text)=>`<b>${esc(label)}</b><p>${esc(text)}</p>`
 const hero=content=>'<div class="zv-hero">'+content+'</div>'
 const nav='<div class="zs-tabs" role="tablist" aria-label="账户功能">'+Object.entries(zsTabs).map(([key,label])=>
   `<button type="button" role="tab" id="zsTab-${key}" aria-selected="${key===v.tab}" aria-controls="zsBody" tabindex="${key===v.tab?0:-1}" data-sync="syncTab" data-id="${key}" ${accountSending?'disabled':''}>${label}</button>`).join('')+'</div>'
 let html=status
 if(v.readError&&zsRemote(v.tab)&&!zsReading)html+='<div class="zv-actions">'+btn('retryRead','重新加载')+'</div>'
 if(v.tab==='home'){
   html+=home
   if(issues.length)html+=hero(group(info(issues.length+' 个词条需要确认','其他资料继续合并，待处理的词条保留各自写法。'),btn('syncTab','查看冲突详情',true,'issues')))
   if(a.restored)html+=hero(info('已恢复本机备份','同步已暂停。恢复同步后，本机会重新与云端合并。'))
   const t=a.totals||[]
   html+=`<div class="zs-stats"><div>本机学习记录<b>${a.editsCount} 次</b></div><div>本机词典词条<b>${a.wordsCount} 条</b></div></div>`
   if(t.length===8)html+='<details><summary>首次合并详情</summary>'+mergeCounts({...a,editsCount:t[0],wordsCount:t[4]},{style:true,words:true,remoteEdits:t[1],duplicateEdits:t[2],editsTotal:t[3],remoteWords:t[5],duplicateWords:t[6],wordsTotal:t[7]})+'</details>'
   for(const [key,label,text] of [['style','表达习惯与学习进度','同一次修改只计一次，偏好有分歧时继续观察。'],['words','个人词典与纠正写法','合并相同词条，写法冲突时单独处理。']]){
     html+=`<label class="zv-scope"><span>${label}<small>${text}</small></span><input type="checkbox" id="zv-${key}" role="switch" data-scope="${key}" ${a[key]?'checked':''} ${a.busy||accountSending||zsReading||!a.bound?'disabled':''}></label>`
   }
   html+=group('上次同步 · '+zvDate(a.last),a.active?btn('pause','暂停全部')+btn('sync','立即同步',true):!a.bound?btn('begin','重试自动合并',true):a.words||a.style?btn('resume','恢复同步',true):'请先选择同步范围')
   html+=group('<b>已连接设备</b>',btn('syncTab','管理设备',false,'devices'))
   html+='<div class="zs-fleet">'+peers.slice(0,v.more?undefined:3).map(p=>`<button type="button" data-sync="openPeer" data-id="${esc(p.id)}">${zvHardware({model:p.model||p.name,id:+p.current})}<b>${esc(p.name)}</b><small>${p.current?'本机':zvDate(p.seen)}</small></button>`).join('')+'</div>'
   if(peers.length>3)html+=btn('morePeers',v.more?'收起设备':'查看全部 '+peers.length+' 台设备')
   html+='<div class="zv-actions"><button class="pill" data-settings-tab="个性化">查看学习报告</button><button class="pill" data-page="dictionary">个人词典</button></div>'
 }else if(v.tab==='devices'){
   html+=group(info('已连接设备 · '+peers.length,'显示最近一次连接时上报的状态。移除设备不会删除已下载的资料。'),btn('devices',zsReading?'刷新中…':'刷新设备'))
   html+=`<div class="zs-filter"><input type="search" id="zsSearch" placeholder="搜索设备名称或机型" aria-label="搜索设备" value="${esc(v.query||'')}"><select id="zsFilter" aria-label="筛选设备">${['全部','本机','其他设备','已暂停','待处理'].map(k=>'<option '+(v.filter===k?'selected':'')+'>'+k+'</option>').join('')}</select></div>`
   for(const p of peers){
     const r=p.report,open=v.peer===p.id
     html+=`<div class="zs-peer" data-key="${esc(p.name+' '+(p.model||''))}" data-tags="${p.current?'本机':'其他设备'} ${r?.paused?'已暂停':''} ${r?.issues?'待处理':''}">`
     html+=group(info(p.name+(p.current?' · 本机':''),(r?(r.paused?'已暂停':r.issues?r.issues+' 个冲突':'同步已开启'):'未上报')+' · 最近连接 '+zvDate(p.seen)),btn('peer',open?'收起':'详情',false,p.id))
     if(open)html+=hero(info(p.model||'机型未记录','设备编号 '+p.id.slice(0,8)+' · '+(r?'词典 '+(r.words?r.items+' 条':'已关闭')+' · 学习 '+(r.style?r.changes+' 次':'已关闭'):'未记录同步范围'))+
       `<label>设备名称<input id="zsName" data-peer="${esc(p.id)}" maxlength="30" value="${esc(p.name)}"></label>`+group('',btn('rename','保存名称',true,p.id)+(p.current?'':btn('askRemove','移除设备',false,p.id))))
     html+='</div>'
   }
   html+='<p id="zsEmpty" hidden>没有匹配的设备。</p>'
 }else if(v.tab==='issues'){
   html+=group(info('词条冲突','按设备比较写法与误识别。保存前自动备份，结果会同步到其他设备。'),btn('showSolved',v.solved?'待处理 · '+issues.length:'已处理 · '+history.length))
   const list=v.solved?history:issues
   if(!list.length)html+=hero(v.solved?'暂无已处理记录。':'没有待处理的冲突。')
   if(!a.active||!a.words)html+='<p>请先在账户同步中恢复词典同步。</p>'
   const side=(title,w,other)=>`<div><small>${title} · ${esc(device(w.origin)?.name||'来源设备未记录')}</small><b>${w.deleted?'已删除 · ':''}${esc(w.text)}</b><p>常见误识别</p>${(w.aliases||[]).map(x=>other.aliases?.includes(x)?esc(x):'<mark>'+esc(x)+'</mark>').join('、')||'无'}<p>${w.source==='manual'?'手动':w.source==='auto'?'自动':'来源未记录'} · ${zvDate(w.modified)}</p></div>`
   for(const [i,item] of list.entries()){
     const {local:l,remote:r,result}=item,id=r.id,open=v.issue===undefined?i===0:v.issue===String(i)
     html+=group(info(l.text+' ⇄ '+r.text,result?'已处理 · '+(result.deleted?'删除':'保留 '+result.text):(item.deferred?'稍后处理 · ':'')+(l.deleted!==r.deleted?'删除与修改冲突':l.text!==r.text?'词条写法不同':'误识别写法不同')),btn('detail',open?'收起':'查看详情',false,String(i)))
     if(!open)continue
     html+='<div class="zs-diff">'+side('本机',l,r)+side('云端',r,l)+'</div>'
     if(result){html+='<p>最终误识别写法 · '+esc(result.aliases?.join('、')||'无')+'</p>';continue}
     if(!a.active||!a.words)continue
     html+='<div class="zv-actions">'+btn('pick','保留本机',v.pick==='local','local')+btn('pick','保留云端',v.pick==='remote','remote')+btn('pick','手动合并',v.pick==='edit','edit')+'</div>'
     if(v.pick==='edit')html+=`<label>最终词条<input id="zsName" maxlength="40" value="${esc(l.text)}"></label><label>常见误识别，每行一个，最多 8 行<textarea rows="3" id="zsAliases">${esc([...new Set([...(l.aliases||[]),...(r.aliases||[])])].join('\n'))}</textarea></label>`
     const choice=v.pick==='local'?l:v.pick==='remote'?r:null
     html+=group(choice?(choice.deleted?'将同步删除 · ':'将保留 · ')+esc(choice.text):'',btn('defer','稍后处理',false,id)+(v.pick?btn('resolve','确认并同步',true,id):''))
   }
 }else{
   if(a.partner)html+=hero(group(info('账户合并前备份','沿用当前登录，验证另一账户后可核对原始备份。'),btn('methods','验证并恢复',true)))
   html+=group(info('本机备份','仅保存在这台 Mac，包含词典和学习资料。恢复前会再保存一份当前资料。'),btn('backup',zsReading?'读取中…':'立即备份',true))
   const labels={beforePair:'账户合并前',beforeSplit:'账户拆分前',transition:'账户变化前',first:'首次合并前',legacy:'旧版合并前',manual:'手动备份',restore:'恢复前',conflict:'处理冲突前',scope:'重新同步前'}
   for(const c of copies){
     const s=a.selectedCopy?.id===c.id&&v.copy===c.id?a.selectedCopy:null
     html+=group(info(labels[c.kind]||'本机备份',zvDate(c.date)+(c.words!=null?' · '+c.words+' 个词条 · '+c.changes+' 次修改':'')),s?btn('closeCopy','收起'):btn('inspectBackup','查看备份',false,c.id))
     if(s)html+=hero(info('仅恢复到这台 Mac','词条 '+a.wordsCount+' → '+s.words+'，学习记录 '+a.editsCount+' → '+s.changes+'，不同词条名 '+s.difference+' 个，备份中有 '+s.issues+' 个冲突。')+'<p>本机词典和学习资料将回到该版本，自动同步将暂停。云端和其他设备不变。</p>'+group('',btn('closeCopy','取消')+btn('restore','确认恢复到本机',true,c.id)))
   }
   if(!copies.length&&!zsReading&&!v.readError&&!a.error)html+='<p>暂无本机备份。</p>'
 }
 return `<div id="zsPanel" data-owner="${esc(a.owner||'')}">${nav}<div id="zsBody" role="tabpanel" tabindex="0" aria-labelledby="zsTab-${v.tab}">${html}${v.tab==='home'?footer:''}</div></div>`
}
function zvFilter(){
 const input=$('#zsSearch')
 if(!input)return
 const key=input.value.trim().toLowerCase(),filter=$('#zsFilter').value
 zvView.query=input.value;zvView.filter=filter
 let count=0
 for(const row of $$('.zs-peer')){
   row.hidden=!row.dataset.key.toLowerCase().includes(key)||(filter!=='全部'&&!row.dataset.tags.includes(filter))
   if(!row.hidden)count++
 }
 $('#zsEmpty').hidden=!!count
}
document.addEventListener('input',e=>{if(e.target.id==='zsSearch')zvFilter()})
document.addEventListener('change',e=>{if(e.target.id==='zsFilter')zvFilter()})
function zvEditing(){
 return $('#zsPanel')?.dataset.owner===state.account?.owner && ['zsSearch','zsName','zsAliases'].includes(document.activeElement?.id)
}

function accountPage(a){
 if(zvView.owner!==a?.owner||!a?.email){zvView={owner:a?.owner,tab:'home',offsets:{}};accountConfirm=''}
 if(zvView.generation!==a?.generation){zvView.issue=zvView.pick=undefined;zvView.generation=a?.generation}

 resetExpiredMethods(a)
 const btn=(op,label,primary=false,id='')=>`<button type="button" class="pill ${primary?'zv-primary':''}" data-sync="${op}" data-id="${esc(id)}" ${a?.busy||accountSending||zsReading?'disabled':''}>${esc(label)}</button>`
 const note='<p class="zv-note">账户同步不传录音、转录正文、模型文件、快捷键或音频设置。B3 仍直接输出模型原稿。</p>'
 const local='<div class="row"><label><b>本地数据</b><p>历史和设备设置保存在这台 Mac。</p></label><button id="openData" class="pill">打开目录</button></div>'
 if(!a?.available)return '<div class="local-account">'+icon('user')+'<div><b>本机用户</b><p>此构建尚未配置同步服务。仍可离线口述。</p></div></div>'+local
 const section='<section class="zv-account" data-annotation-id="zv-account-sync">'
 const feedback='<div role="status" aria-live="polite" id="zvStatus" class="'+(a.error||zvView.readError?'zv-warning':'')+'">'+esc(zvView.readError||a.error||a.notice||'')+'</div>'
 let html=section+feedback
 if(a.email&&(a.pairFlow||a.pairResult))return html+pairPage(a,btn)+"</section>"
 if(a.restoring)return html+'<div class="zv-hero" role="status"><b>正在恢复登录状态…</b><p>本机口述可以正常使用。</p></div></section>'
 if(!a.email){
   const mode=['verify','reset'].includes(a.stage)?a.stage:accountForm
   if(mode==='chooser'){
     if(methodView==='social'&&Object.hasOwn(loginNames,methodTarget))return html+`<div class="zv-hero"><b>使用 ${loginNames[methodTarget]} 继续？</b><p>${a.bound?'这台 Mac 保留着原账户资料，请使用已绑定的登录方式。':''}首次授权可能创建新账户，已验证的相同邮箱可能自动关联。已有其他登录方式时，建议先登录原账户，再到「管理登录方式」绑定。</p><p>登录后自动备份本机资料，合并并同步词典、纠正写法与学习进度。已暂停的项目保持暂停。录音和转录正文留在本机。</p><div class="zv-actions">${btn('methodBack','取消')}${btn('social','继续授权',true,methodTarget)}</div></div></section>`
     return html+loginChooser(btn)+'</section>'
   }
   const heading={login:'邮箱登录',signup:'注册账户',verify:'检查邮箱',recover:'找回密码',reset:'设置新密码'}[mode]
   html+=`<div class="zv-hero"><b>多台 Mac，共用一份表达习惯</b><p>无需登录也能使用。登录后自动备份本机资料，合并并同步词典、纠正写法与学习进度。已暂停的项目保持暂停。录音和转录正文留在本机。</p></div>`
   if(mode==='verify')html+='<h3>检查邮箱</h3><p>请保持 ZiVoice 运行，在这台 Mac 打开最新的验证邮件。返回登录会取消本次验证。</p>'
   if(mode!=='verify')html+=`<form id="zvAuth" autocomplete="off"><h3>${heading}</h3>
   ${mode==='reset'?'':'<label>邮箱<input id="zvMail" type="email" required maxlength="254" value="'+esc(accountEmail)+'" placeholder="name@example.com"></label>'}
   ${mode==='recover'?'':'<label>'+(mode==='reset'?'新密码':'密码')+'<input id="zvPass" type="password" maxlength="256" required minlength="'+(mode==='login'?1:8)+'" autocomplete="'+(mode==='login'?'current-password':'new-password')+'"></label>'}
   ${['signup','recover'].includes(mode)?'<p>当前仅支持 Supabase 项目团队成员邮箱。请在本机点击邮件链接完成验证。</p>':''}
   <button class="pill zv-primary" type="submit" ${accountSending?'disabled':''}>${mode==='recover'?'发送重置链接':heading}</button></form>`
   html+='<div class="zv-actions">'+(mode==='login'?btn('goSignup','注册账户')+btn('goRecover','忘记密码')+btn('showChooser','其他登录方式'):btn('cancel','返回登录'))+'</div>'
   return html+local+note+'</section>'
 }
 const peers=a.devices||[]
 const status=a.busy?'同步中':a.error?'需要处理':!a.active?(a.bound?'已暂停':'未开启'):a.pending?'待同步':a.issues?.length?'有冲突':'已同步'
 const heading=`<div class="row zs-head"><label><b>${esc(a.email)}</b><p>${status} ${a.last?' · 上次同步 '+esc(new Date(a.last*1000).toLocaleString()):''}</p></label>${btn('askLogout','退出登录')}</div>`
 html+=heading
 if(!accountConfirm && methodView && methodOwner===a.owner && methodOwner)return html+identityView(a,btn)+'</section>'
 const home=!a.owner?'':'<div class="row"><label><b>登录方式</b><p>ZiVoice · '+esc(a.owner.slice(0,8).toUpperCase())+(a.partner?' · 已合并，主账户 '+esc(a.principal.slice(0,8)):' · 多种方式共用一份资料')+'</p></label>'+btn('methods','管理登录方式')+'</div>'
 if(accountConfirm){
   const out=accountConfirm==='logout'
   return html+`<div class="zv-hero"><b>${out?'退出当前账户？':'移除 '+esc(peers.find(p=>p.id===accountConfirm)?.name||'这台设备')+'？'}</b><p>${out?'本机暂停同步，原账户词典与学习资料单独保留。退出后仍可离线口述，重新登录原账户即可恢复。':'移除后此会话无法继续同步。已下载的数据和云端副本保留，重新登录可重新关联。'}</p>
   <div class="zv-actions">${btn('back','取消')}${btn(out?'logout':'remove',out?'确认退出':'确认移除',true,accountConfirm)}</div></div></section>`
 }
 return section+heading+zvSyncPanel(a,btn,feedback,home,note+local)+'</section>'
}
async function accountAction(op,id=''){
 if(op==='syncTab'||op==='openPeer'){
   zsNavigate(op==='openPeer'?'devices':id,op==='openPeer'?id:null)
   return
 }
 if(accountSending||zsReading)return
 if(op==='retryRead'&&zsRemote(zvView.tab)&&state.account?.owner)return zsRefresh(zvView,zvView.tab)
 if(op==='devices'&&state.account?.owner)return zsRefresh(zvView,'devices')
 const args={op,id}
 const account=state.account
 if(op.startsWith('pair')&&!pairActionArgs(args,account))return

 const v=zvView
 v.readError=''
 if(['social','login','signup'].includes(op))args.automatic=true
 if(account.owner){
   args.owner=account.owner
   if(['peer','detail','pick','morePeers','showSolved','closeCopy'].includes(op)){
     if(op==='peer')v.peer=v.peer===id?null:id
     if(op==='detail'){v.issue=(v.issue??'0')===id?null:id;v.pick=null}
     if(op==='pick')v.pick=id
     if(op==='morePeers')v.more=!v.more
     if(op==='showSolved'){v.solved=!v.solved;v.issue=v.pick=undefined}
     if(op==='closeCopy')v.copy=null
     renderSettings();return
   }
   if(op==='remove')args.confirmed=accountConfirm===id
   if(op==='restore')args.confirmed=v.copy===id&&account.selectedCopy?.id===id
   if(op==='inspectBackup')v.copy=id
   if(op==='resolve'||op==='defer')args.generation=v.generation
   if(op==='resolve'){
      args.pick=v.pick
      args.aliases=[...new Set(($('#zsAliases')?.value||'').split(/\n/).map(x=>x.trim()).filter(Boolean))]
   }
   if(op==='rename'||op==='resolve')args.name=$('#zsName')?.value.trim()||''
 }

 if(op==='stayLocal'){close('#settingsModal');return}
 if(op==='showChooser'||op==='showEmail'){
   exitMethods();accountForm=op==='showChooser'?'chooser':'login';account.error='';account.notice='';methodNav();return
 }
 if(op==='startSocial'){
   if(!Object.hasOwn(loginNames,id)||id==='email')return
   methodView='social';methodTarget=id;account.error='';methodNav();return
 }
 if(op==='closeMethods'||op==='methodBack'){
   const keepList=op==='methodBack'&&account.email&&account.owner===methodOwner
   exitMethods()
   if(keepList){methodView='list';methodOwner=account.owner}
   account.error='';account.notice='';methodNav();return
 }
 if(op==='askBind'||op==='askUnlink'||op==='keep'){
   if(!Object.hasOwn(loginNames,id)||methodOwner!==account.owner)return
   if(op==='keep')methodKeep=id
   else{methodView=op==='askBind'?'bind':'unlink';methodTarget=id;methodKeep=''}
   account.error='';account.notice='';methodNav();return
 }
 if(op==='methods'){
   methodView='list';methodOwner=account.owner;args.owner=methodOwner;accountConfirm=''
 }
 if(op==='bindProvider'){
   if(methodView!=='list'||methodOwner!==account.owner||!['google','github'].includes(id)||account.busy||account.partner||account.methods?.some(m=>m.method===id))return
   args.op='bind';args.confirmed=true
 }
 if(op==='bind'||op==='unlink'){
   if(methodView!==op||methodOwner!==account.owner||account.busy)return
   args.owner=methodOwner;args.confirmed=true;args.keep=methodKeep;args.id=methodTarget
   if($('#zvPass')){args.password=$('#zvPass').value;$('#zvPass').value=''}
 }
 if(op==='social'&&(methodView!=='social'||id!==methodTarget||!Object.hasOwn(loginNames,id)||id==='email'))return
 accountEmail=$('#zvMail')?.value.trim()||accountEmail
 if(['goLogin','goSignup','goRecover','askLogout','askRemove','back'].includes(op)){
    accountConfirm=op==='askLogout'?'logout':op==='askRemove'?id:''
    if(op.startsWith('go'))accountForm=op.slice(2).toLowerCase()
    state.account.error='';state.account.notice='';renderSettings();return
 }
 if(op==='preview'){
    args.style=$('#zv-style').checked;args.words=$('#zv-words').checked
    if(!args.words&&!args.style){$('#zvStatus').textContent='请至少选择一类数据，或暂停全部同步。';return}
 }
 if(op==='pickLocal'||op==='pickRemote'){args.op='choose';args.remote=op==='pickRemote'}
 if(!state.account.email&&['login','signup','recover','reset'].includes(op)){
    args.email=accountEmail;args.password=$('#zvPass')?.value||''
    if($('#zvPass'))$('#zvPass').value=''
 }
 accountSending=true;accountConfirm=''
 for(const field of $$('.zv-account input,.zv-account button'))field.disabled=true
 const status=$('#zvStatus')
 if(status)status.textContent=op==='pairCommit'?'正在备份并提交，请稍候…':op==='bindProvider'?'正在核对登录方式…':op==='pairVerify'?'等待身份验证…':'正在处理…'
 try{
    const next=await call('account',args)
    if(!next.account.error){
      if(op==='restore'||op==='backup')v.copy=null
      if(op==='resolve'||op==='defer')v.issue=v.pick=undefined
      if(op==='remove'||op==='rename')v.peer=null
    }
    if(args.op==='bind'||op==='unlink'||op==='pairCancel'){
      methodView='list';methodOwner=account.owner;methodTarget=methodKeep=''
    }else if(op!=='methods')exitMethods()
    if(op==='social'||op==='logout')accountForm='chooser'
    else if(!next.account.error)accountForm=next.account.stage||'login'
    if(['bindProvider','bind','unlink','methods','social','login','logout','preview'].includes(op))$('#settingsScroll').scrollTop=0
    if(next.account.email||op==='logout')accountEmail=''
    if(args.op==='pairPreview'&&next.account.pairFlow?.counts)pairUI.step=1
    if(op.startsWith('pair')&&op!=='pairChoose'&&$('#settingsScroll'))$('#settingsScroll').scrollTop=0
    if(op==='pairCommit'&&next.account.pairResult){v.tab='home';v.copy=null;v.issue=null}
    state=next
    if(op==='pairDone'&&id==='copies'&&!next.account.error&&v===zvView&&next.account.owner===args.owner){
      accountSending=false;zsNavigate('backups')
    }
 }catch{state.account.error='操作未完成，请稍后重试。'}
 finally{accountSending=false;$('#zsPanel')?.querySelector(':focus')?.blur();$('#zvAuth')?.querySelector(':focus')?.blur();render()}
}
document.addEventListener('change',e=>{
 const key=e.target.dataset.scope
 if(!key)return
 if(e.target.checked){
    void accountAction('enable',key)
    e.target.checked=false
 }else void accountAction('disable',key)
})
document.addEventListener('submit',e=>{if(e.target.id==='zvAuth'){e.preventDefault();void accountAction(state.account?.email&&methodOwner===state.account.owner&&['bind','unlink'].includes(methodView)?methodView:state.account?.stage==='reset'?'reset':accountForm)}})
document.addEventListener('click',e=>{
 const b=e.target.closest('[data-sync]')
 if(b&&!b.disabled)void accountAction(b.dataset.sync,b.dataset.id)
})


function renderSettings(){if(!state||zsPatch())return;$('#settingsNav').innerHTML=sections.map(([t,i])=>'<button data-settings-tab="'+t+'" class="'+(settingsTab===t?'active':'')+'">'+icon(i)+esc(t)+'</button>').join('');const openConfigs=$$('.model-config:not([hidden])').map(x=>x.id),scrollTop=$('#settingsScroll')?.scrollTop||0;let h='<h2>'+(settingsTab==='账户'?'账户与同步':settingsTab)+'</h2>';const p=state.preferences;
if(!state.audioTrial&&settingsTab==='模型与服务'&&state.setup?.phase)h+='<button data-setup-open>检查本机资源</button>';
if(state.audioTrial&&settingsTab==='设置')h+='<h3 class="settingtitle">本机口述</h3><p class="hint">使用窗口按钮开始或结束。试用版不注册全局快捷键，也不向其他应用输入。</p><button data-permission="microphone">'+(state.permissions.microphone===3?'麦克风已授权':'检查麦克风权限')+'</button>'
else if(state.audioTrial&&settingsTab==='模型与服务')h+='<h3 class="settingtitle">本机模型</h3><p class="hint">Qwen3-ASR 0.6B 识别，Qwen3 4B B3 本地整理。</p><p class="hint">'+esc(state.setup?.message||'正在准备模型')+'</p><button data-setup-open>重新检查</button>'
else if(settingsTab==='模型与服务')h+='<p class="hint model-page-intro">各项设置自动保存。模型配置通过校验后，从下一次使用开始生效。</p>'+modelForm('asr','语音识别 · ASR')+localTextForm()+modelForm('text','翻译、问答和改写')+'<div class="row"><label for="locale"><b>识别语言</b></label><select id="locale">'+selectOptions([['zh-CN','简体中文'],['en-US','English (US)'],['ja-JP','日本語']],p.locale)+'</select></div>';
else if(settingsTab==='音频')h+=audioSettings();
else if(settingsTab==='设置')h+='<h3 class="settingtitle"><span data-icon="keyboard"></span>快捷键</h3>'+shortcutRows(p)+'<h3 class="settingtitle"><span data-icon="globe"></span>语言</h3>'+translationSettings(p)+'<h3 class="settingtitle"><span data-icon="settings"></span>常规</h3><div class="row"><label><b>外观</b></label><select id="theme" class="control">'+selectOptions([['light','明亮'],['dark','黑暗']],p.theme)+'</select></div>'+checkbox('showDock','主窗口关闭后仍在 Dock 中显示','主窗口打开或最小化时，可用 ⌘Tab 切回。',p.showDock)+loginSettings()+permissions();
else if(settingsTab==='个性化')h+='<h3 class="settingtitle">词典提示</h3>'+checkbox('useDictionary','使用词典提示','仅向支持的识别/文本服务提供词条作为拼写提示，不代表已训练模型。',p.useDictionary)+'<p class="hint">'+esc(dictionaryCapability())+'</p><button class="pill" data-page="dictionary" data-close-settings>管理词典</button>'+styleSettingsSection(p)+'<h3 class="settingtitle">音频与数据</h3><div class="row"><label><b>录音保留</b><p>每次录音遵守开始时的保留策略，文字历史独立保存。</p></label><select id="audioRetention">'+selectOptions([['discard','成功后删除；失败保留到退出'],['keep','保留音频，直到手动清理']],p.audioRetention)+'</select></div>';
else if(settingsTab==='账户')h+=accountPage(state.account);
else if(settingsTab==='关于')h+=updateSection()+'<button class="settings-entry" data-info="privacy"><b>数据与隐私说明</b>'+icon('chevron')+'</button><div class="row"><label><b>服务条款</b><p>当前本地开发构建尚未发布服务条款。</p></label><span class="real-status">未发布</span></div><p class="hint path-note">数据位置：'+esc(state.dataDirectory)+'</p>';
else if(state.audioTrial)h+='<h3 class="settingtitle">音乐保护试用版</h3><p class="hint">只需麦克风权限。选内置麦克风或独立 USB 输入，点击开始口述，结束后手动复制。蓝牙耳机可以听音乐，请勿选作录音输入。降噪和强音保护只处理识别副本。</p><button data-settings="音频">音频设置</button>';
else h+='<div class="row"><label><b>探索功能</b><p>了解口述、翻译、问答和语音改写。</p></label><button class="pill" data-info="features">开始</button></div><details class="help-faq"><summary>帮助中心 '+icon('chevron')+'</summary><div><h3>为什么不能录入？</h3><p>先选择可用的语音模型，并在系统设置允许麦克风。未配置文本模型时，口述可只转写，翻译、问答和改写不可用。</p><button data-settings="模型与服务">模型与服务</button><h3>为什么快捷键或自动输入没生效？</h3><p>全局快捷键需要输入监控，向其他应用输入需要辅助功能。授权后可在设置重新启用快捷键。</p><button data-settings="设置">打开设置</button><h3>如何恢复记录或词条？</h3><p>进入历史或词典，勾选“显示已删除”，在对应条目中选择恢复。音频是否仍可用取决于录制时的保留策略。</p></div></details><button class="settings-entry" data-info="releases"><b>更新说明</b>'+icon('chevron')+'</button>'+permissions();
const editable=['设置','音频','个性化','模型与服务'].includes(settingsTab);
$('#settingsBody').innerHTML='<div id="settingsScroll">'+h+'</div>'+(editable?'<div class="save-feedback" data-annotation-id="zv-settings-save-state"><p id="settingsDraftState" role="status" aria-live="polite"></p><p id="settingsError" class="error-box" role="alert" hidden></p></div>':'')
 zvFilter()
for(const id of openConfigs){const x=$('#'+id);if(x){x.hidden=false;const b=$('[data-config-target="'+id+'"]');if(b)b.setAttribute('aria-expanded','true')}}
$('#settingsScroll').scrollTop=scrollTop;renderIcons()
bindInstantSettings()}

// Changes are serialized, but each write touches only the fields that changed.
// A model draft never travels with an unrelated switch or menu selection.
let saves = Promise.resolve(), pendingWrites = 0, settingsFailure = ''
const serviceDrafts = new Map()
function syncEditing(){
 editing=!!shortcutEdit || serviceDrafts.size>0
 refreshRefinementLock()
}
function leaveSettings(){
 accountConfirm='';accountEmail='';exitMethods();accountForm=state?.account?.stage==='login'?'chooser':state?.account?.stage||'chooser'
 if(shortcutCaptureActive)void stopShortcutCapture()
 shortcutEdit=null;styleResetConfirm=false;forgetPending=''
 if([...serviceDrafts.values()].some(d=>d.error))toast('未完成的模型配置未生效，已保留原设置。')
 serviceDrafts.clear();editing=false
 for(const field of $$('#settingsBody input[type=password]'))field.value=''
}
function saveChange(changes,stage=null,draft=null){
 pendingWrites++;settingsSaving=true;settingsFailure=''
 refreshRefinementLock()
 const write=async()=>{
   try{
     const reply=await call('preferenceChanges',changes)
     state.preferences=reply.preferences
     for(const key of ['shortcutsEnabled','fnFallback','credentials','connections','asrDiagnosticArmed','appleSpeech','styleReport','expression','styleFeedback','styleHintsSent'])if(reply[key]!=null)state[key]=reply[key]
     renderHomeStyle()
     renderSetupNotice()
     if(stage && serviceDrafts.get(stage)===draft)serviceDrafts.delete(stage)
     return true
   }catch(e){
     settingsFailure=e.message||String(e)
     if(stage && serviceDrafts.get(stage)===draft)draft.error=settingsFailure
     toast('设置未生效，'+settingsFailure)
     return false
   }finally{
     settingsSaving=--pendingWrites>0
     syncEditing()
     if(!settingsSaving){
       if(!$('#settingsModal').hidden&&!shortcutEdit){
         const field=document.activeElement
         const preserve=field?.closest('.model-form') && field.matches('input:not([type=checkbox])')
         const focus=preserve?[field.id,field.selectionStart,field.selectionEnd]:null
         renderSettings()
         if(focus){
           const current=document.getElementById(focus[0])
           current?.focus({preventScroll:true})
           if(current&&focus[1]!=null)current.setSelectionRange(focus[1],focus[2])
         }
       }
       refreshSettingsReadOnly()
     }
   }
 }
 saves=saves.then(write,write)
 return saves
}
function serviceFields(stage){
 const get=key=>$('#'+stage+key)
 return {provider:get('Provider'),endpoint:get('Endpoint'),model:get('Model'),key:get('Key'),consent:get('Consent')}
}
function bindService(stage){
 const f=serviceFields(stage)
 if(!f.provider)return
 const form=f.provider.closest('.model-form')
 function configure(){
   const provider=f.provider.value
   const simple=['none','off','apple'].includes(provider)
   const noKey=simple||['whisper','qwen3'].includes(provider)
   f.endpoint.disabled=f.model.disabled=simple||provider==='qwen3'
   f.key.disabled=noKey;f.consent.disabled=provider!=='remote'
   for(const el of form.querySelectorAll('[data-key-field]'))el.hidden=noKey
   form.querySelector('[for="'+stage+'Endpoint"]').textContent=provider==='whisper'?'GGML 模型文件路径':provider==='qwen3'?'本机模型目录':'服务根地址'
   form.querySelector('.field-note').textContent=serviceProtocol(stage,provider,f.model.value)
 }
 const existing=serviceDrafts.get(stage)
 if(existing)for(const [key,field] of Object.entries(f)){
   if(key==='consent')field.checked=existing[key]
   else field.value=existing[key]
 }
 configure()
 function change(event){
   const provider=f.provider.value,changed=event.target
   if(changed===f.provider){
     const saved=state.preferences[stage]
     const same=provider===saved.provider
     f.key.value=''
     f.endpoint.value=provider==='qwen3'?state.qwenASR?.directory||'':same?saved.endpoint:''
     f.model.value=provider==='qwen3'?state.qwenASR?.name||'Qwen3-ASR-0.6B 8bit (MLX)':provider==='apple'?'Apple Speech':same?saved.model:''
   }
   if([f.provider,f.endpoint,f.model].includes(changed))f.consent.checked=false
   if(changed===f.endpoint)f.key.value=''
   configure()
   const entry={provider,model:f.model.value,endpoint:f.endpoint.value,consent:f.consent.checked,key:f.key.value}
   if(event.type==='input')entry.pendingField=changed.id
   serviceDrafts.set(stage,entry)
   const config={provider,model:entry.model.trim(),endpoint:entry.endpoint.trim(),allowRemote:entry.consent&&provider==='remote'}
   const inactive=['none','off','apple'].includes(provider)
   if(inactive){config.endpoint='';config.model=provider==='apple'?'Apple Speech':''}
   const revoke=changed===f.consent&&!entry.consent&&state.preferences[stage].allowRemote
   if(revoke){
     // Turn off the saved remote provider without sending a probe or deleting its key.
     saveChange({[stage]:{provider:'none',model:'',endpoint:'',allowRemote:false}},stage,entry)
     return
   }
   if(!inactive&&(!config.endpoint||(!config.model&&provider!=='whisper')))entry.error='请补全模型配置'
   else if(provider==='remote'&&!config.allowRemote)entry.error='请确认远程发送范围，当前仍使用原配置'
   else if(event.type==='input')entry.error='编辑完成后自动校验'
   syncEditing()
   if(entry.error)return
   const patch={[stage]:config}
   if(entry.key&&!f.key.disabled)patch._credentialUpdates={[stage]:entry.key}
   saveChange(patch,stage,entry)
 }
 for(const field of Object.values(f)){
   field.onchange=change
   if(field.tagName==='INPUT'&&field.type!=='checkbox'){
     field.oninput=change
     // If another write redraws this field mid-edit, WebKit may omit
     // 'change' on blur because the restored value already matches.
     field.onblur=()=>{
       const active=serviceDrafts.get(stage)
       if(field.isConnected&&active?.pendingField===field.id)change({target:field,type:'change'})
     }
     field.onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing)field.blur()}
   }
 }
}
function bindInstantSettings(){
 bindService('asr');bindService('text')
 for(const key of ['locale','microphone','theme','audioRetention','preferBuiltIn','sound','muteWhileRecording','audioNoiseSuppression','audioAutomaticGain','audioEchoCancellation','audioMicrophoneMonitoring','useDictionary','learnStyle','showDock','localDictation']){
   const field=$('#'+key)
   if(field)field.onchange=()=>saveChange({[key]:field.type==='checkbox'?field.checked:field.value})
 }
 const smart=$('#smartDictation')
 if(smart)smart.onchange=()=>saveChange({refinementLevel:smart.checked?'natural':'punct'})
 bindTranslationSettings()
 refreshRefinementLock()
}
function refinementForm(){
 const level=state.preferences.refinementLevel
 const on=level==='written'||level==='natural'
 const hint=level==='light'?'当前沿用轻度清理。开启后将自动分段列点。':!level?'当前沿用原有设置。开启后将自动分段列点。':'开启后清理口头禅和重复，按内容分段、列点。关闭后只整理标点。'
 return '<div data-annotation-id="zv-refinement-levels">'+checkbox('smartDictation','智能整理',hint,on)+'<p class="hint" id="refinementLock" role="status" hidden></p></div>'
}
function refreshRefinementLock(){
 if(!state||$('#settingsModal').hidden)return
 const readback=$('#audioProcessingReadback'); if(readback)readback.textContent=audioEffectStatus()
 const busy=state.phase!=='idle'
 for(const field of $$('#settingsBody input,#settingsBody select,#settingsBody textarea,#settingsBody button')){
   if(busy){if(!field.hasAttribute('data-lock-before'))field.dataset.lockBefore=String(field.disabled);field.disabled=true}
   else if(field.hasAttribute('data-lock-before')){field.disabled=field.dataset.lockBefore==='true';delete field.dataset.lockBefore}
 }
 if($('#preferBuiltIn'))$('#preferBuiltIn').disabled=busy||$('#microphone')?.value!=='auto'
 if($('#localDictation'))$('#localDictation').disabled=busy||(!state.localText?.available&&!$('#localDictation').checked)
 const smart=$('#smartDictation')
 if(smart){
   const p=state.preferences,ready=p.localDictation?state.localText?.available:!['none','off'].includes(p.text.provider)
   smart.disabled=busy||!ready
   const lock=$('#refinementLock')
   lock.hidden=!!ready
   lock.textContent=ready?'':'整理服务未启用。请先配置文本服务或开启本机整理。'
 }
 for(const stage of ['asr','text']){
   const field=$('[data-model-draft="'+stage+'"]'),entry=serviceDrafts.get(stage)
   if(field){field.hidden=!entry;field.textContent=entry?.error||'正在校验配置…'}
 }
 const error=$('#settingsError')
 if(error){error.hidden=!settingsFailure;error.textContent=settingsFailure?'设置未生效，'+settingsFailure:''}
 const status=$('#settingsDraftState')
 if(status)status.textContent=busy?'任务进行中，暂时无法更改设置':styleResetPending?'正在清空学习数据…':settingsSaving?'正在保存…':''
}

document.addEventListener('click',async e=>{const b=e.target.closest('button');if(!b||b.disabled)return;
if(b.dataset.configTarget){const x=$('#'+b.dataset.configTarget);x.hidden=!x.hidden;b.setAttribute('aria-expanded',String(!x.hidden))}

if(b.hasAttribute('data-refresh-settings')){const r=await call('refreshSettings').catch(e=>{toast(e.message);return null});if(r){state=r;if(editing){refreshSettingsReadOnly();toast('状态已刷新，草稿保留。')}else renderSettings()}}
if(b.hasAttribute('data-login-enable')){b.disabled=true;try{state=await call('loginItem',{enabled:b.dataset.loginEnable==='true'});refreshLoginState();toast(state.loginItem.message)}catch(e){toast(e.message)}finally{if(b.isConnected)b.disabled=state.phase!=='idle'}}
if(b.hasAttribute('data-login-settings'))await act('loginSettings');
if(b.dataset.page)navigate(b.dataset.page)
if(b.hasAttribute('data-settings')){
 if(b.dataset.settingsFocus==='zv-style-report')memoryTab=state?.expression?.spoken?0:state?.expression?.audit?2:0
 settingsOpen(b.dataset.settings);
 if(b.dataset.settingsFocus){const el=$('[data-annotation-id="'+b.dataset.settingsFocus+'"]');el?.scrollIntoView({block:'start'})}
}
if(b.dataset.spoken){await handleSpoken(b);return}
if(b.dataset.memory){await handleMemory(b);return}
if(b.id==='styleResetAsk'){styleResetConfirm=true;settingsFailure='';renderSettings();$('#styleResetCancel')?.focus()}
if(b.id==='styleResetCancel'){styleResetConfirm=false;renderSettings();$('#styleResetAsk')?.focus()}
if(b.id==='styleResetConfirm'){
 styleResetPending=true;settingsFailure='';renderSettings();
 try{
  const reply=await call('resetStyleProfile');
  if(reply?.preferences){state=reply}
  styleResetConfirm=false;
  render();
  toast('已清空本机写作风格学习数据。');
 }catch(err){
  settingsFailure=err.message||String(err);
  toast('清空失败，'+settingsFailure);
 }finally{
  styleResetPending=false;
  if(!$('#settingsModal').hidden)renderSettings();
 }
}
if(b.dataset.settingsTab){
 if(shortcutCaptureActive)await stopShortcutCapture()
 shortcutEdit=null;settingsFailure='';styleResetConfirm=false
 settingsTab=b.dataset.settingsTab;syncEditing()
 if($('#settingsScroll'))$('#settingsScroll').scrollTop=0
 renderSettings()
}
if(b.hasAttribute('data-close'))close('#'+b.closest('.modal').id);
if(b.dataset.start)await act('toggle',{mode:b.dataset.start});if(b.id==='stopRecord')await act('stop');if(b.id==='cancelRecord')await act('cancel');
if(b.closest('[data-annotation-id="zv-shortcuts-preferences"]')&&
   (state.phase!=='idle'||settingsSaving&&!shortcutEdit||shortcutEdit&&!b.closest('.shortcut-edit')))return
if(b.dataset.editShortcut||b.dataset.addShortcut){const mode=b.dataset.editShortcut||b.dataset.addShortcut;if(shortcutCaptureActive)void stopShortcutCapture();shortcutEdit={mode,index:b.dataset.addShortcut?state.preferences.shortcuts[mode].length:Number(b.dataset.index)};renderSettings();await startShortcutCapture()}
if(b.hasAttribute('data-cancel-shortcut')){await stopShortcutCapture();shortcutEdit=null;syncEditing();renderSettings()}
if(b.hasAttribute('data-shortcut-capture')){if(shortcutCaptureActive){await stopShortcutCapture();renderSettings();$('#shortcutValue').focus()}else await startShortcutCapture()}
if(b.hasAttribute('data-confirm-shortcut')){const edit=shortcutEdit,value=$('#shortcutValue').value.trim();await stopShortcutCapture();if(!edit||shortcutEdit!==edit)return;if(!value)return toast('请输入快捷键组合。');applyCapturedShortcut(value)}
if(b.dataset.removeShortcut)saveShortcut(b.dataset.removeShortcut,list=>list.splice(Number(b.dataset.index),1))
if(b.dataset.restoreShortcut){
 const mode=b.dataset.restoreShortcut
 saveShortcut(mode,list=>list.push(...state.shortcutDefaults[mode].filter(key=>!list.includes(key))))
}
if(b.id==='refreshShortcuts')await act('refreshShortcuts');if(b.dataset.permission)await act('permissions',{kind:b.dataset.permission});
if(b.hasAttribute('data-setup-open')){close('#settingsModal');await act('setupStart')}
if(b.hasAttribute('data-asr-compare')){if(editing||settingsSaving)return toast('请先补全模型配置或等待校验。');await act('prepareASRComparison')}
if(b.dataset.probe){if(editing||settingsSaving)return toast('请先补全模型配置或等待校验。');const r=await act('probe',{stage:b.dataset.probe});if(r&&!r.preferences)toast(r.supported?'此语言支持设备端识别；真实识别仍需你授权并录音验证。':'当前不支持设备端识别。')}
if(b.dataset.termSource){termSource=b.dataset.termSource;selectedTerms.clear();renderTerms()}
if(b.id==='cancelTermSelection'){selectedTerms.clear();renderTerms()}
if(b.id==='deleteSelectedTerms'){if($('#showDeletedTerms').checked){await act('termsState',{ids:[...selectedTerms],deleted:false});selectedTerms.clear();renderTerms()}else askTermDelete([...selectedTerms],b)}
if(b.id==='confirmTermDelete'){b.disabled=true;try{if(await act('termsState',{ids:pendingTermDelete,deleted:true})){selectedTerms.clear();close('#termDeleteModal');renderTerms()}}finally{b.disabled=false}}
if(b.hasAttribute('data-record-correction')&&modalStack.at(-1)==='#resultModal'&&canRecordCorrection(state.records.find(x=>x.id===selectedRecord))){
 openTerm(null,b,selectedMisrecognition())
 return
}
if(b.id==='addTerm')await saveTerm();if(b.id==='newWord'||b.hasAttribute('data-new-word'))openTerm(null,b);if(b.dataset.editTerm)openTerm(b.dataset.editTerm,b);if(b.dataset.info)showInfo(b.dataset.info,b);if(b.hasAttribute('data-manage-update'))await act('manageUpdate');if(b.hasAttribute('data-check-updates'))await act('checkUpdates');if(b.dataset.historyTab){historyTab=b.dataset.historyTab;$('#historyMode').value='all';renderHistory()}
if(b.dataset.restoreTerm)await act('termState',{id:b.dataset.restoreTerm,deleted:false});if(b.dataset.removeTerm)askTermDelete([b.dataset.removeTerm],b);if(b.dataset.delete)await act('recordState',{id:b.dataset.delete,deleted:true});if(b.dataset.restore)await act('recordState',{id:b.dataset.restore,deleted:false});
if(b.dataset.open){renderResult(b.dataset.open);show('#resultModal')}if(b.dataset.copy){const id=b.dataset.copy;b.disabled=true;try{const r=await call('copy',{id});if(!r?.success)throw Error('剪贴板写入失败，请重试。');toast(r.source==='raw'?'已复制识别原文。':'已复制完整结果。')}catch(e){toast(e.message||'复制失败，文字保留在历史中。')}finally{if(b.isConnected)b.disabled=false}}
if(b.dataset.retry)await retryHistoryRecord(b.dataset.retry);if(b.id==='openData')await act('openData');
});
$$('.modal').forEach(m=>m.addEventListener('click',e=>{if(e.target===m)close('#'+m.id)}));
$('#historySearch').oninput=renderHistory;$('#historyMode').onchange=()=>{historyTab='all';renderHistory()};$('#dictionarySearch').oninput=()=>{selectedTerms.clear();renderTerms()};$('#showDeleted').onchange=renderHistory;$('#showDeletedTerms').onchange=()=>{selectedTerms.clear();renderTerms()};$('#term').onkeydown=e=>{if(e.key==='Enter')$('#addTerm').click()};
window.ZiVoiceNativeEvent=e=>{if(e.type==='release'){
 if(!state)return
 state.release=e.release
 const slot=$('#releaseDetails')
 if(slot)slot.innerHTML=releaseDetails(e.release)
}else if(e.type==='dictionaryFeedback'){
 if(state){state.dictionaryFeedback=e.message;renderDictionaryFeedback()}
}else if(e.type==='expression'){
 if(state?.preferences?.learnStyle){
  state.expression=e.expression;state.styleFeedback=e.message;renderHomeStyle()
  if(!$('#settingsModal').hidden&&settingsTab==='个性化'&&!settingsSaving&&!styleResetPending)renderSettings()
 }
}else if(e.type==='styleFeedback'){
 if(state?.preferences?.learnStyle){state.styleFeedback=e.message;$$('[data-style-note]').forEach(el=>el.textContent=styleFeedbackText())}
}else if(e.type==='progress'){recordingProgress(e)}else if(e.type==='state'){state=e.state;if(accountForm==='verify'||accountForm==='reset')accountForm=state.account?.stage||'login';render();window.ZiVoiceSetupEvent?.(state.setup)}else if(e.type==='level')$('#meter i').style.width=(e.value*100)+'%';else if(e.type==='navigate')navigate(e.page);else if(e.type==='settings')settingsOpen(e.tab);else if(e.type==='shortcutCaptured'){if(e.requestID!==String(captureRequest))return;captureRequest++;shortcutCaptureActive=false;if(shortcutEdit){if(typeof e.value==='string')applyCapturedShortcut(e.value);else{shortcutEdit=null;syncEditing();renderSettings()}}}else if(e.type==='addTerm'){openTerm()}else if(e.type==='result'){renderResult(e.id);show('#resultModal')}};

function refreshSettingsReadOnly(){if(!state||$('#settingsModal').hidden)return;if(settingsTab==='设置')refreshLoginState();
if($('#musicOutputName'))$('#musicOutputName').textContent=state.devices.find(d=>d.isDefaultOutput)?.name||'未知设备';
const mute=$('[data-annotation-id="zv-audio-mute"]');if(mute)mute.textContent='已保存请求：'+(state.preferences.muteWhileRecording?'开启':'关闭')+'；最近实际效果：'+(state.temporaryMute?.message||'尚无记录');
for(const stage of ['asr','text']){const node=$('[data-model-status="'+stage+'"]');if(node){const c=state.preferences[stage];const status=stage==='asr'&&c.provider==='qwen3'?state.qwenASR?.status:state.connections[stage]||'尚未验证';node.textContent=modelLocation(c)+' · '+status}}
if($('#refinementModelLocation')&&state.preferences.localDictation===true)$('#refinementModelLocation').textContent='本机 · '+(state.localText?.status||'尚未启动');refreshRefinementLock()}
function refreshLoginState(){const section=$('.login-settings');if(section)section.outerHTML=loginSettings();refreshRefinementLock()}

function refinementHistory(x){if(x.mode!=='dictation')return '';const level=x.refinement?.ruleVersion==='smart-dictation-v1'?'智能整理':refinementNames[x.refinement?.level||x.refinementLevel],status={model_direct:'B3 模型直出',success:'整理成功',partial:'已整理，部分保留原文',rejected_raw:'已保留原始转写',failed:'整理未完成',timeout:'整理超时，未自动输入',cancelled:'已取消',no_content:'清理后无有效内容'};return '<div class="run-table" data-annotation-id="zv-refinement-history"><b>本次整理</b><p data-annotation-id="zv-refinement-outcome">程度：'+esc(level||(x.refinementLevel?'未知档位':'未记录 / 原有整理逻辑'))+'<br>结果：'+esc((x.refinement?.status==='success'&&x.rawText===x.finalText?'保留原文':status[x.refinement?.status])||'未记录 / 未启用')+(Number.isFinite(x.refinement?.validationMs)?'<br>内容校验：'+x.refinement.validationMs+' 毫秒':'')+'</p>'+(x.refinement?.corrections?.length?'<details><summary>明确改口依据</summary>'+x.refinement.corrections.map(c=>'<p>'+esc(c.original)+' → '+esc(c.replacement)+'<br>'+esc(c.basis)+'</p>').join('')+'</details>':'')+'</div>'}

(async()=>{renderIcons();try{state=await call('state');render();window.ZiVoiceSetupEvent?.(state.setup)}catch(e){$('#boot').textContent=e.message}})();

document.addEventListener('keydown',event=>{const modal=modalStack.length?$(modalStack.at(-1)):null;if(!modal)return;if(event.key==='Escape'){event.preventDefault();if(shortcutEdit){if(shortcutCaptureActive)void stopShortcutCapture();shortcutEdit=null;syncEditing();renderSettings()}else close('#'+modal.id)}if(event.key==='Enter'&&event.target.id==='shortcutValue'){event.preventDefault();$('[data-confirm-shortcut]')?.click()}if(event.key==='Tab'){const nodes=[...modal.querySelectorAll('button:not(:disabled),input:not(:disabled),select:not(:disabled),textarea:not(:disabled),[tabindex="0"]')].filter(x=>x.getClientRects().length);const first=nodes[0],last=nodes[nodes.length-1];if(event.shiftKey&&(document.activeElement===first||!modal.contains(document.activeElement))){event.preventDefault();last?.focus()}else if(!event.shiftKey&&(document.activeElement===last||!modal.contains(document.activeElement))){event.preventDefault();first?.focus()}}});

document.addEventListener('toggle',event=>{if(event.target.matches('.record-menu,.word-menu')&&event.target.open)$$('.record-menu[open],.word-menu[open]').filter(x=>x!==event.target).forEach(x=>x.open=false)},true);

// Local dictation never simulates a paste. Keep field state inside this page.
// The one-use token binds a result to the original control and insertion point.
const localDictation = (() => {
  let pending = null, composing = false
  const clear = () => { pending = null }
  window.addEventListener('blur', clear)
  document.addEventListener('focusout', () => { clear(); composing = false }, true)
  document.addEventListener('compositionstart', () => { composing = true; clear() }, true)
  document.addEventListener('compositionend', () => { composing = false }, true)
  document.addEventListener('input', clear, true)
  document.addEventListener('selectionchange', () => {
    if (pending && (pending.node.selectionStart !== pending.pos || pending.node.selectionEnd !== pending.pos)) clear()
  })
  function field() {
    const node = document.activeElement
    if (!document.hasFocus() || composing || !node || !node.isConnected ||
        node.matches(':disabled') || node.readOnly || node.closest('[inert],[hidden],[aria-hidden="true"]') ||
        !node.getClientRects().length || getComputedStyle(node).visibility !== 'visible' ||
        node.selectionStart == null || node.selectionStart !== node.selectionEnd) return null
    const id = node.id
    if (document.getElementById(id) !== node) return null
    if (id === 'term' || id === 'termAliases') {
      if (modalStack.at(-1) !== '#termModal' || !node.closest('#termModal') || $('#addTerm').disabled ||
          (id === 'term' ? node.type !== 'text' : node.type !== 'textarea')) return null
    } else if (modalStack.length || !['historySearch','dictionarySearch'].includes(id) || node.type !== 'search') return null
    return node
  }
  function arm(token) {
    clear()
    const node = field()
    if (!node) return false
    pending = {token, node, id:node.id, value:node.value, pos:node.selectionStart, generation:termDialogGeneration}
    return true
  }
  function insert(token, text) {
    const saved = pending
    clear()
    if (!saved || token !== saved.token || typeof text !== 'string' || !text.trim() ||
        /[\u0000-\u0009\u000b-\u001f\u007f]/u.test(text)) return 'blocked'
    const node = field()
    if (!node || node !== saved.node || node.id !== saved.id || node.value !== saved.value ||
        node.selectionStart !== saved.pos || saved.generation !== termDialogGeneration) return 'blocked'
    if (node.type !== 'textarea' && /[\n\u2028\u2029]/u.test(text)) return 'blocked'
    // Drop only the dictated terminal full stop for a standalone lookup/term.
    // Neither history nor the transcript is rewritten.
    const left = saved.value.slice(0,saved.pos), right = saved.value.slice(saved.pos)
    if ((!left || left.endsWith('\n')) && (!right || right.startsWith('\n')) &&
        /^[\p{L}\p{N} ._+·-]+。$/u.test(text)) text = text.slice(0,-1)
    const expected = left + text + right
    if (node.maxLength >= 0 && expected.length > node.maxLength) return 'blocked'
    node.setRangeText(text,saved.pos,saved.pos,'end')
    node.dispatchEvent(new InputEvent('input',{bubbles:true,inputType:'insertText',data:text}))
    return node.value === expected && node.selectionStart === saved.pos + text.length &&
      node.selectionEnd === node.selectionStart ? 'inserted' : 'uncertain'
  }
  return Object.freeze({arm,insert})
})()
