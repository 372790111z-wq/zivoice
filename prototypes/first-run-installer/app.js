'use strict';
const key='zivoice-first-run-prototype-v1';
const fresh=()=>({phase:'checking',progress:0,scene:'normal',resolved:false,permissions:{mic:'unknown',accessibility:'unknown',input:'unknown'},background:false});
let state;try{state=JSON.parse(localStorage.getItem(key))||fresh()}catch{state=fresh()}
const $=s=>document.querySelector(s),persist=()=>localStorage.setItem(key,JSON.stringify(state));
const permissionInfo={mic:['麦克风','录下你主动开始的口述。','允许麦克风'],accessibility:['辅助功能','把整理后的文字输入你当前使用的应用。','打开系统设置'],input:['输入监控','在其他应用中响应你的录音快捷键。','打开系统设置']};
let dialogTarget=null,phaseAt=Date.now();
function change(phase){state.phase=phase;phaseAt=Date.now();persist();render()}
function resources(){return '<div class="resources"><div class="resource"><span class="glyph">声</span><div><b>语音识别</b><p>Qwen3-ASR · 0.6B 8bit</p></div><small>约 1.01 GB</small></div><div class="resource"><span class="glyph">文</span><div><b>完整文字整理</b><p>Qwen2.5 · 1.5B Q4_K_M</p></div><small>约 1.12 GB</small></div><div class="resource"><span class="glyph">✓</span><div><b>语音检测与配置</b><p>随模型一并校验</p></div><small>约 1 MB</small></div></div>'}
const intro=(n,t,d)=>'<p class="eyebrow">'+n+'</p><h1>'+t+'</h1><p class="lead">'+d+'</p>';
const footer=(left,right)=>'<div class="actions">'+left+right+'</div>';
function render(){
 const focused=document.activeElement?.dataset.action;
 const stage=['checking','downloading','paused','verifying','warming','error'].includes(state.phase)?0:state.phase==='permissions'?1:2;
 $('#steps').innerHTML=['自动准备','系统授权','开始使用'].map((t,i)=>'<li class="'+(i===stage?'active':i<stage?'done':'')+'"><i>'+(i<stage?'✓':i+1)+'</i>'+t+'</li>').join('');
 $('.window').hidden=state.background;$('#backgroundView').hidden=!state.background;$('#scenario').value=state.scene;
 $('#backgroundView h2').textContent=state.phase==='paused'?'下载已暂停':state.phase==='permissions'?'等待系统授权':state.phase==='error'?'准备暂时中断':['ready','home','resources'].includes(state.phase)?'ZiVoice 已就绪':'正在后台准备';
 $('#backgroundStatus').textContent=state.phase==='permissions'?'本机资源已准备好，等待你完成系统授权。':state.phase==='paused'?'已下载的部分已保留，返回后可以继续下载。':state.phase==='error'?'已保留当前进度，返回后查看恢复方法。':'你可以随时查看当前进度。';
 let html='';
 if(state.phase==='checking')html=intro('01 / 自动准备','正在检查这台 Mac','ZiVoice 会为你准备本机识别和完整整理。无需填写模型路径。')+'<span class="spinner" aria-label="正在检查"></span><p class="hint">检查系统、可用空间和已有模型…</p>'+footer('<p class="hint">首次需要下载约 2.13 GB。</p>','<button data-action="background" class="text">稍后继续</button>');
 if(['downloading','paused'].includes(state.phase))html=intro('01 / 自动准备',state.phase==='paused'?'下载已暂停':'正在准备你的本机模型',state.phase==='paused'?'已下载的部分已保留，继续时从这里接着下载。':'只需准备一次。下载完成后，口述识别与文字整理都在本机进行。')+'<div class="meterhead"><strong id="percent"></strong><span id="bytes"></span></div><div class="track" role="progressbar" aria-label="模型下载进度" aria-valuemin="0" aria-valuemax="100"><i id="fill"></i></div><div class="downloadnote"><span id="transferState"></span><span>支持中断续传</span></div>'+resources()+footer('<button data-action="background" class="text">'+(state.phase==='paused'?'稍后继续':'后台继续')+'</button>','<button data-action="pause">'+(state.phase==='paused'?'继续下载':'暂停下载')+'</button>');
 if(state.phase==='verifying')html=intro('01 / 自动准备','正在检查模型完整性','逐个核对下载文件，确认本机模型完整且版本正确。')+'<span class="spinner" aria-label="正在校验"></span>'+resources()+'<p class="hint">已有完整模型会直接复用。</p>';
 if(state.phase==='warming')html=intro('01 / 自动准备','马上就好','正在初始化应用自带的运行环境，并首次加载识别与整理模型。')+'<span class="spinner" aria-label="正在加载"></span><div class="summaryline"><span>模型文件</span><strong>已校验</strong></div><div class="summaryline"><span>本机运行环境</span><strong>随应用提供</strong></div><p class="hint">无需安装额外软件。</p>';
 if(state.phase==='error'){
  const errors={offline:['下载暂时中断','网络连接已断开','已下载 '+(state.progress*2.13/100).toFixed(2)+' GB；恢复连接后会从这里继续。','重试连接'],space:['还需要一些可用空间','可用空间不足','演示场景：需要 8 GB 可用空间，当前仅 2 GB。请释放空间后重新检查。','重新检查空间'],integrity:['有一个文件需要重新下载','模型完整性校验未通过','其他已校验文件会保留，只重新获取有问题的文件。','重试这个文件'],runtime:['应用资源不完整','本机运行环境无法验证','请重新安装可信来源的 ZiVoice 安装包。模型、历史和词典会保留。','重新安装后检查'],unsupported:['这台 Mac 暂时无法运行','系统或芯片不符合要求','当前方案面向 Apple Silicon 与 macOS 27。此状态不会开始下载。','']};
  const e=errors[state.scene]||errors.offline;
  html=intro('01 / 自动准备',e[0],'当前进度已保留。')+'<div class="errorbox" role="alert"><b>'+e[1]+'</b><p>'+e[2]+'</p></div><p class="hint" id="retryHint"></p>'+footer('<button data-action="background" class="text">稍后处理</button>',e[3]?'<button data-action="retry" class="primary">'+e[3]+'</button>':'');
 }
 if(state.phase==='permissions'){
  const all=Object.values(state.permissions).every(v=>v==='granted');
  html=intro('02 / 系统授权','最后，允许这三个权限','模型已经准备好。以下授权由你在 macOS 系统窗口中亲自确认。')+'<div class="permissions">'+Object.entries(permissionInfo).map(([id,[title,desc,label]])=>'<div class="permission"><div><b>'+title+'</b><p>'+desc+'</p>'+(state.permissions[id]==='denied'?'<span class="permissionstate denied">尚未允许，返回系统设置后可以重新开启。</span>':'')+'</div>'+(state.permissions[id]==='granted'?'<span class="permissionstate">已授权 ✓</span>':'<button data-permission="'+id+'">'+label+'</button>')+'</div>').join('')+'</div><p class="hint">返回 ZiVoice 后自动检查授权状态。你可以暂时离开，已完成的步骤会保留。</p>'+footer('<button data-action="background" class="text">稍后授权</button>','<button data-action="ready" class="primary" '+(all?'':'disabled')+'>继续</button>');
 }
 if(state.phase==='ready')html='<span class="successmark">✓</span>'+intro('03 / 开始使用','准备好了。','本机识别、完整整理和系统权限都已就绪。')+'<p class="readycopy">按 <kbd class="key">Fn</kbd> 开始，再按一次结束。</p><div class="summaryline"><span>语音识别与完整整理</span><strong>本机处理</strong></div><div class="summaryline"><span>模型与运行环境</span><strong>已自动配置</strong></div><p class="hint">可以在设置中修改快捷键。翻译、问答等远程功能可稍后再配置。</p>'+footer('<span></span>','<button data-action="home" class="primary">开始使用 ZiVoice</button>');
 if(state.phase==='home')html=intro('ZIVOICE','说话，不要打字','以后打开 ZiVoice，会直接使用已经准备好的本机模型。')+'<div class="homecall"><b>你的第一句口述，从这里开始。</b><p>在任意可输入文字的应用里，按 Fn 开始口述。</p></div><p class="homecopy">当前没有口述记录。</p>'+footer('<button data-action="resources" class="text">管理本机资源</button>','<span class="permissionstate">本机模型已就绪</span>');
 if(state.phase==='resources')html=intro('模型与服务','本机资源','这里可以再次查看准备状态，无需手动选择目录。')+resources()+'<p class="hint" id="resourceHint">运行环境随应用提供；本机识别与完整整理默认启用。</p>'+footer('<button data-action="home" class="text">返回 ZiVoice</button>','<button data-action="rescan">重新检查</button>');
 $('#content').innerHTML=html;updateProgress();if(focused)document.querySelector('[data-action="'+focused+'"]')?.focus();persist();
}
function updateProgress(){if(state.background&&state.phase==='downloading')$('#backgroundStatus').textContent='模型已下载 '+Math.floor(state.progress)+'%，准备会继续进行。';if(!$('#percent'))return;$('#percent').textContent=Math.floor(state.progress)+'%';$('#bytes').textContent=(state.progress*2.13/100).toFixed(2)+' / 2.13 GB';$('#fill').style.width=state.progress+'%';$('.track').setAttribute('aria-valuenow',String(Math.floor(state.progress)));$('#transferState').textContent=state.phase==='paused'?'已暂停':state.progress<47?'正在下载语音识别模型':'正在下载完整整理模型'}
function applyScene(scene){state=fresh();state.scene=scene;phaseAt=Date.now();$('#reviewMessage').textContent='已切换演示场景';persist();render()}
$('#reviewToggle').onclick=()=>{const open=$('#reviewControls').hidden;$('#reviewControls').hidden=!open;$('#reviewToggle').setAttribute('aria-expanded',String(open))};
$('#scenario').onchange=e=>applyScene(e.target.value);
$('#reset').onclick=()=>{localStorage.removeItem(key);applyScene('normal')};
$('#resolve').onclick=()=>{state.resolved=true;persist();$('#reviewMessage').textContent='已模拟修复外部条件，请在应用中重试。'};
document.addEventListener('click',e=>{
 const permission=e.target.closest('[data-permission]');if(permission){dialogTarget=permission.dataset.permission;$('#permissionTitle').textContent=permissionInfo[dialogTarget][0];$('#permissionDescription').textContent=permissionInfo[dialogTarget][1];$('#permissionDialog').showModal();return}
 const action=e.target.closest('[data-action]')?.dataset.action;if(!action)return;
 if(action==='background'){state.background=true;render()}
 if(action==='foreground'){state.background=false;render()}
 if(action==='pause'){change(state.phase==='paused'?'downloading':'paused')}
 if(action==='ready'&&Object.values(state.permissions).every(v=>v==='granted'))change('ready');
 if(action==='home')change('home');if(action==='resources')change('resources');
 if(action==='rescan'){$('#resourceHint').textContent='检查完成：模型与运行环境完整，无需重复下载。'}
 if(action==='retry'){
  if(!state.resolved){$('#retryHint').textContent='问题仍未解决。请完成上方提示中的操作后，再次尝试。';return}
  if(state.scene==='integrity')state.progress=53;
  change(['space','runtime'].includes(state.scene)?'checking':'downloading');
 }
});
function result(granted){if(!dialogTarget)return;const id=dialogTarget;state.permissions[id]=granted?'granted':'denied';$('#permissionDialog').close();dialogTarget=null;render();document.querySelector('[data-permission="'+id+'"]')?.focus();if(Object.values(state.permissions).every(v=>v==='granted'))document.querySelector('[data-action="ready"]')?.focus()}
$('#grant').onclick=()=>result(true);$('#deny').onclick=()=>result(false);
$('#permissionDialog').addEventListener('cancel',()=>{dialogTarget=null});
setInterval(()=>{
 const age=Date.now()-phaseAt;
 if(state.phase==='checking'&&age>850){if(['space','runtime','unsupported'].includes(state.scene)&&!state.resolved){change('error');return}if(state.scene==='cached'){state.progress=100;change('verifying')}else change('downloading');return}
 if(state.phase==='downloading'){
  state.progress=Math.min(100,state.progress+2);
  if(state.scene==='offline'&&!state.resolved&&state.progress>=30){change('error');return}
  updateProgress();persist();
  if(state.progress===100)change('verifying');
 }
 if(state.phase==='verifying'&&age>1000){change(state.scene==='integrity'&&!state.resolved?'error':'warming')}
 if(state.phase==='warming'&&age>1000)change('permissions');
},180);
render();
