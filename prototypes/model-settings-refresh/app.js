'use strict';
const $=s=>document.querySelector(s), $$=s=>[...document.querySelectorAll(s)];
const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const paths={user:'<circle cx="12" cy="8" r="3"/><path d="M5 21v-3a7 7 0 0 1 14 0v3"/>',settings:'<circle cx="12" cy="12" r="3"/><path d="m9 3 6 0 1 3 3 1 2 5-2 5-3 1-1 3H9l-1-3-3-1-2-5 2-5 3-1z"/>',layers:'<path d="m3 8 9-5 9 5-9 5zM3 12l9 5 9-5M3 16l9 5 9-5"/>',audio:'<path d="M4 10v4m4-8v12m4-15v18m4-15v12m4-8v4"/>',pen:'<path d="m4 16 12-12 4 4L8 20H4zM13 7l4 4"/>',info:'<circle cx="12" cy="12" r="9"/><path d="M12 11v6m0-10v.1"/>',help:'<circle cx="12" cy="12" r="9"/><path d="M9.5 9a2.5 2.5 0 1 1 4 2c-1 .6-1.5 1-1.5 2m0 3v.1"/>',mic:'<rect x="9" y="3" width="6" height="12" rx="3"/><path d="M5 10v2a7 7 0 0 0 14 0v-2M12 19v3m-4 0h8"/>',lock:'<rect x="5" y="10" width="14" height="11" rx="3"/><path d="M8 10V7a4 4 0 0 1 8 0v3m-4 5v2"/>',chevron:'<path d="m9 5 7 7-7 7"/>',chip:'<rect x="6" y="6" width="12" height="12" rx="3"/><path d="M9 2v4m6-4v4M9 18v4m6-4v4M2 9h4m-4 6h4m12-6h4m-4 6h4"/>',shield:'<path d="m12 2 8 3v6c0 5-8 11-8 11S4 16 4 11V5zM8 12l3 3 5-6"/>',spark:'<path d="m12 2 3 7 7 3-7 3-3 7-3-7-7-3 7-3z"/>',activity:'<path d="M2 12h4l3-8 6 16 3-8h4"/>',x:'<path d="m6 6 12 12M6 18 18 6"/>'};
function icons(){ $$('[data-icon]').forEach(n=>n.innerHTML='<svg viewBox="0 0 24 24" aria-hidden="true">'+(paths[n.dataset.icon]||paths.info)+'</svg>'); }
const initial={degree:'natural',localDictation:true,asrProvider:'qwen3',asrEndpoint:'/本机模型目录/Qwen3-ASR-0.6B-8bit',asrModel:'Qwen3-ASR-0.6B 8bit (MLX)',asrConsent:false,locale:'zh-CN',textProvider:'remote',textEndpoint:'https://open.bigmodel.cn/api/coding/paas/v4',textModel:'glm-5.3-flash',textConsent:true};
let saved=structuredClone(initial),draft=structuredClone(initial),data=null,compare=false,scenario='ready',saving=false,lastFocus=null,toastTimer=null;
const providerNames={qwen3:'Qwen3-ASR · 本机',apple:'Apple Speech · 仅设备端',whisper:'Whisper.cpp · 本机',remote:'自定义远程识别',none:'未配置识别引擎'};
const inputIDs=Object.keys(initial).filter(k=>k!=='degree');
function changed(){return JSON.stringify(saved)!==JSON.stringify(draft);}
function levelName(id){return data?.levels.find(l=>l.id===id)?.name||id;}
function setStatus(id,text,tone=''){const el=$(id);el.textContent=text;el.className='status '+tone+(id==='#textReady'?' compact':'');}
function message(text){$('#toast').textContent=text;$('#toast').hidden=false;clearTimeout(toastTimer);toastTimer=setTimeout(()=>$('#toast').hidden=true,3200);}
function modelUI(){
  const asrRemote=draft.asrProvider==='remote';
  $('#asrRemote').hidden=!asrRemote;$('#asrFields').hidden=['apple','none'].includes(draft.asrProvider);
  $('#asrEndpointLabel').textContent=asrRemote?'服务根地址':draft.asrProvider==='whisper'?'GGML 模型文件路径':'本机模型目录';
  $('#asrHint').textContent=draft.asrProvider==='apple'?'仅使用设备端识别；不支持时明确报错，不自动联网回退。':asrRemote?'远程识别需要向上面配置的服务发送音频，保存前请确认地址及授权。':'完整语音识别在本机运行，音频不上传。';
  $('#asrSummary').textContent=draft.asrProvider==='none'?'未配置识别模型':draft.asrModel||'尚未填写模型';
  $('#asrLocation').textContent=draft.asrProvider==='none'?'未启用':asrRemote?'云端 · 远程 API':'本机';
  $('#textFields').hidden=draft.textProvider==='off';$('#textRemote').hidden=draft.textProvider!=='remote';
  $('#remoteSummary').textContent=draft.textProvider==='off'?'未使用文本服务':draft.textModel||'尚未填写模型';
  $('#remoteSummary').nextElementSibling.textContent=draft.textProvider==='remote'?'云端 · 远程 API':draft.textProvider==='local'?'本机 · 兼容 API':'翻译、问答和改写暂不可用';
  $('#textModelSummary').textContent=draft.localDictation?'Qwen2.5-1.5B-Instruct Q4_K_M':draft.textProvider==='off'?'未配置整理模型':draft.textModel||'尚未填写模型';
  $('#refinementLocation').textContent=draft.localDictation?'本机':draft.textProvider==='off'?'未启用':(draft.textProvider==='remote'?'云端':'本机')+' · 复用下方文本模型';
  const selected=data?.levels.find(l=>l.id===draft.degree);$('#degreeDescription').textContent=selected?selected.name+'：'+selected.summary:'';
}
function refresh(){
  modelUI();const busy=scenario==='busy',dirty=changed(),unready=scenario==='unready';
  const serviceAvailable=draft.localDictation?!unready:draft.textProvider!=='off';
  $$('#degreeChoices input').forEach(n=>{n.disabled=busy||saving||!serviceAvailable;n.checked=n.value===draft.degree;});
  inputIDs.forEach(id=>$('#'+id).disabled=busy||saving);
  $('#save').disabled=busy||saving||!dirty;$('#saveLeave').disabled=busy||saving;$('#cancel').disabled=saving;$('#closeSettings').disabled=saving;
  $('#save').textContent=saving?'正在保存…':'保存设置';
  $('#keepEditing').disabled=saving;$('#discard').disabled=saving;
  $('#saveState').textContent=busy?'录音正在进行':dirty?'有未保存的更改':'设置已保存 · '+levelName(saved.degree);
  $('#saveHint').textContent=busy?'当前任务使用录音开始时的设置。':dirty?'已保存：'+levelName(saved.degree)+'；更改用于下一次任务。':'修改后用于下一次任务。';
  const lock=busy?'录音结束后可调整设置，当前选择会保留。':!serviceAvailable?'整理服务尚未就绪或未配置；档位选择已保留，服务可用后再调整。':!draft.localDictation?'普通口述将使用下方文本服务，保存后生效。':'';
  $('#refinementLock').hidden=!lock;$('#refinementLock').textContent=lock;
  const asrDirty=['asrProvider','asrEndpoint','asrModel'].some(k=>saved[k]!==draft[k]);
  setStatus('#asrReady',asrDirty?'未保存':unready?'准备中':scenario==='failure'?'需检查':draft.asrProvider==='none'?'未配置':draft.asrProvider==='remote'?'已配置':'已就绪',asrDirty||draft.asrProvider==='none'||draft.asrProvider==='remote'?'neutral':unready||scenario==='failure'?'warning':'');
  const refinementModelDirty=saved.localDictation!==draft.localDictation||!draft.localDictation&&['textProvider','textEndpoint','textModel'].some(k=>saved[k]!==draft[k]);
  setStatus('#textReady',refinementModelDirty?'未保存':!serviceAvailable?'未就绪':draft.localDictation?'已就绪':'使用文本服务',refinementModelDirty?'neutral':!serviceAvailable?'warning':draft.localDictation?'':'neutral');
  setStatus('#remoteReady',draft.textProvider==='off'?'未启用':['textProvider','textEndpoint','textModel','textConsent'].some(k=>saved[k]!==draft[k])?'未保存':'已配置','neutral');
  $('#asrAlert').hidden=!['unready','failure'].includes(scenario);
  $('#asrAlert').textContent=unready?'本机模型正在准备，完成后即可录入。可在下方查看本机资源。':'最近一次识别服务未响应。当前配置保留，请到“诊断与本机资源”检查已保存配置。';
  $('#diagASR').textContent=providerNames[saved.asrProvider]+(unready?' · 正在准备':' · 已保存配置');
  $('#diagText').textContent=saved.localDictation?'Qwen2.5-1.5B Q4_K_M · '+(unready?'尚未就绪':'已就绪'):'使用已保存的文本服务';
  $('#diagLast').textContent=scenario==='empty'?'未检测到人声 · 没有文字，未调用整理；模型仍已就绪':scenario==='failure'?'调用失败 · 识别服务未响应；打开检查可重试':'成功 · 最近一次调用不等于持续连接状态';
  $('#diagRemote').textContent=saved.textProvider==='off'?'未启用':'已配置，连接尚未核验';
  $('#draftDiagnosticNote').hidden=!dirty;
  $$('#diagnostics button').forEach(n=>n.disabled=busy||saving);
  $('#checkResources').textContent='检查本机资源';
}
function populate(){
  for(const id of inputIDs){const el=$('#'+id);if(el.type==='checkbox')el.checked=draft[id];else el.value=draft[id];}
  refresh();renderPreview();
}
function dirtyInput(e){const id=e.target.id;if(!inputIDs.includes(id))return;draft[id]=e.target.type==='checkbox'?e.target.checked:e.target.value;
  if(id==='asrProvider'){
    draft.asrConsent=false;
    if(draft.asrProvider==='qwen3'){draft.asrEndpoint=initial.asrEndpoint;draft.asrModel=initial.asrModel;}
    else if(draft.asrProvider==='whisper'){draft.asrEndpoint='/本机模型目录/ggml-large-v3-turbo.bin';draft.asrModel='Whisper large-v3-turbo';}
    else if(draft.asrProvider==='remote'){draft.asrEndpoint='';draft.asrModel='';}
    else{draft.asrEndpoint='';draft.asrModel=draft.asrProvider==='apple'?'Apple Speech':'';}
    $('#asrEndpoint').value=draft.asrEndpoint;$('#asrModel').value=draft.asrModel;$('#asrConsent').checked=false;
  }
  if(id==='asrEndpoint'){draft.asrConsent=false;$('#asrConsent').checked=false;}
  if(['textEndpoint','textProvider'].includes(id)){draft.textConsent=false;$('#textConsent').checked=false;}
  $('#saveError').hidden=true;refresh();
}
function toggle(button,panel){const open=!$('#'+panel).hidden;$('#'+panel).hidden=open;$('#'+button).setAttribute('aria-expanded',String(!open));}
function renderPreview(){if(!data)return;const ex=data.examples.find(x=>x.id===$('#exampleSelect').value)||data.examples[0];const levels=compare?data.levels:data.levels.filter(l=>l.id===draft.degree);
  $('#examplePreview').innerHTML='<div class="example-block"><h4>识别原文</h4><p>'+esc(ex.source)+'</p></div>'+levels.map(l=>'<div class="example-block output"><h4>'+esc(l.name)+' · 规则示例</h4><p>'+esc(ex.outputs[l.id])+'</p></div>').join('');
  $('#rulesNote').innerHTML='<p>'+esc(ex.note)+'</p><p>须保留：'+esc(ex.facts.join('；'))+'</p>';
}
function validate(){
  if(draft.textProvider==='local'){
    let url;try{url=new URL(draft.textEndpoint);}catch{}
    if(!url||!['http:','https:'].includes(url.protocol)||!['localhost','127.0.0.1','[::1]'].includes(url.hostname))return {message:'本机服务请填写 localhost 或 127.0.0.1 的地址。',stage:'text',field:'textEndpoint'};
    if(!draft.textModel.trim())return {message:'请填写本机模型名称 / ID。',stage:'text',field:'textModel'};
  }
  for(const stage of ['asr','text'])if(draft[stage+'Provider']==='remote'){
    let url;try{url=new URL(draft[stage+'Endpoint']);}catch{}
    if(!url||!['http:','https:'].includes(url.protocol))return {message:'请填写有效的'+(stage==='asr'?'识别':'文本')+'服务地址。',stage,field:stage+'Endpoint'};
    if(!draft[stage+'Model'].trim())return {message:'请填写模型名称 / ID。',stage,field:stage+'Model'};
    if(!draft[stage+'Consent'])return {message:'服务地址或类型已改变，请重新确认向该服务发送内容的授权。',stage,field:stage+'Consent'};
  }
  return null;
}
async function save(andClose=false){
  if(saving||scenario==='busy')return false;
  const problem=validate();
  if(problem){const panel=problem.stage==='asr'?'asrConfig':'remoteConfig',button=problem.stage==='asr'?'toggleASR':'toggleRemote';$('#'+panel).hidden=false;$('#'+button).setAttribute('aria-expanded','true');showSaveError(problem.message);if(!$('#discardDialog').open)$('#'+problem.field).focus();return false;}
  const submitted=structuredClone(draft),fail=scenario==='savefail';
  saving=true;refresh();await new Promise(r=>setTimeout(r,450));saving=false;
  if(fail){showSaveError('未能保存，请重试。你的更改仍保留。');refresh();return false;}
  saved=submitted;$('#saveError').hidden=true;$('#dialogError').hidden=true;refresh();
  if(andClose){if($('#discardDialog').open)$('#discardDialog').close();closeWindow();}else message('演示：设置已保存，用于下一次任务。');return true;
}
function showSaveError(text){$('#saveError').textContent=text;$('#saveError').hidden=false;if($('#discardDialog').open){$('#dialogError').textContent=text;$('#dialogError').hidden=false;}}
function requestClose(){if(saving)return;if(!changed()){closeWindow();return;}lastFocus=document.activeElement;$('#dialogError').hidden=true;$('#discardDialog').showModal();$('#keepEditing').focus();}
function closeWindow(){$('#settingsWindow').hidden=true;$('#closedScreen').hidden=false;$('#reopen').focus();}
function continueEditing(){ $('#discardDialog').close();lastFocus?.focus(); }
async function check(label){$('#diagnosticResult').hidden=false;$('#diagnosticResult').textContent='演示：正在'+label+'…';await new Promise(r=>setTimeout(r,420));$('#diagnosticResult').textContent=scenario==='failure'?'演示检查：识别服务仍未响应。配置保留，可重新检查或调整已保存配置。':'演示检查完成。这里只呈现交互反馈，没有真实模型、网络或资源检查。';}
inputIDs.forEach(id=>$('#'+id).addEventListener('input',dirtyInput));
$('#toggleASR').onclick=()=>toggle('toggleASR','asrConfig');$('#toggleRefinement').onclick=()=>toggle('toggleRefinement','refinementConfig');$('#toggleRemote').onclick=()=>toggle('toggleRemote','remoteConfig');$('#toggleDiagnostics').onclick=()=>toggle('toggleDiagnostics','diagnostics');
$('#scenario').onchange=e=>{scenario=e.target.value;refresh();if(['empty','failure'].includes(scenario)){$('#diagnostics').hidden=false;$('#toggleDiagnostics').setAttribute('aria-expanded','true');}};
$('#exampleSelect').onchange=renderPreview;$('#compare').onclick=()=>{compare=!compare;$('#compare').textContent=compare?'收起四档对比':'四档对比';$('#compare').setAttribute('aria-pressed',String(compare));renderPreview();};
$('#save').onclick=()=>save();$('#cancel').onclick=requestClose;$('#closeSettings').onclick=requestClose;
$('#keepEditing').onclick=continueEditing;$('#discard').onclick=()=>{draft=structuredClone(saved);populate();$('#discardDialog').close();closeWindow();};$('#saveLeave').onclick=()=>save(true);
$('#discardDialog').addEventListener('cancel',e=>{e.preventDefault();if(!saving)continueEditing();});
document.addEventListener('keydown',e=>{if(e.key==='Escape'&&!$('#discardDialog').open&&!$('#settingsWindow').hidden){e.preventDefault();requestClose();}});
$('#reopen').onclick=()=>{$('#closedScreen').hidden=true;$('#settingsWindow').hidden=false;populate();$('#closeSettings').focus();};
$('#checkResources').onclick=()=>check('检查本机资源');$('#checkASR').onclick=()=>check('检查已保存识别配置');$('#checkRemote').onclick=()=>check('检查已保存文本配置');
let compareArmed=false;$('#armCompare').onclick=()=>{compareArmed=!compareArmed;$('#armCompare').textContent=compareArmed?'取消下一次对照':'对照下一次录音';$('#diagnosticResult').hidden=false;$('#diagnosticResult').textContent=compareArmed?'演示：已为下一次口述启用引擎对照，不会自动开始录音。':'演示：已取消下一次对照。';};
icons();
fetch('../refinement-levels/rules-data.json').then(r=>{if(!r.ok)throw Error();return r.json();}).then(d=>{
  data=d;const captions={punct:'只补标点',light:'清理卡顿',natural:'理顺表达',written:'更正式简洁'};
  $('#degreeGrid').innerHTML=data.levels.map(l=>'<label class="degree-card"><input type="radio" name="degree" value="'+esc(l.id)+'" aria-label="'+esc(l.name)+'"><span class="radio-mark" aria-hidden="true"></span><span><b>'+esc(l.name)+(l.id==='natural'?'<em>推荐</em>':'')+'</b><small>'+captions[l.id]+'</small></span></label>').join('');
  $$('input[name=degree]').forEach(el=>el.onchange=()=>{draft.degree=el.value;$('#saveError').hidden=true;refresh();renderPreview();});
  $('#exampleSelect').innerHTML=data.examples.map(ex=>'<option value="'+esc(ex.id)+'">'+esc(ex.title)+'</option>').join('');$('#exampleSelect').value='repetition';populate();
  $('#policyList').innerHTML=data.rules.map(r=>'<li><b>'+esc(r.title)+'</b><p>'+esc(r.body)+'</p></li>').join('');
}).catch(()=>{$('#degreeGrid').textContent='示例资源未能加载，请通过本地预览地址重新打开。';$('#saveState').textContent='需求稿资源未加载';$('#save').disabled=true;});
// Inspectable demo state only. Nothing is persisted or sent to the native app.
window.ZiVoiceSettingsDemo={state:()=>({saved:structuredClone(saved),draft:structuredClone(draft),scenario,dirty:changed(),saving})};
