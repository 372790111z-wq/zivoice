'use strict';
(async()=>{
 const $=s=>document.querySelector(s),$$=s=>[...document.querySelectorAll(s)],store='zivoice.refinement-levels.prototype.v1';
 let data,saved='punct',draft='punct',compare=false,taskLevel='punct',toastTimer;
 const returns=new Map();
 const level=id=>data.levels.find(x=>x.id===id),example=()=>data.examples.find(x=>x.id===$('#exampleSelect').value)||data.examples[0];
 const dirty=()=>draft!==saved,locked=()=>$('#busyDemo').checked||$('#noModelDemo').checked;
 function toast(text){clearTimeout(toastTimer);$('#toast').textContent=text;$('#toast').hidden=false;toastTimer=setTimeout(()=>$('#toast').hidden=true,3500)}
 function openDialog(id,opener=document.activeElement){returns.set(id,opener);$(id).showModal()}
 function closeDialog(dialog){dialog.close()}
 function renderOutcome(){
  const mode=$('#outcomeSelect').value,box=$('#outcomeMessage');box.className='outcomebox'+(['unsafe','timeout'].includes(mode)?' error':'');box.replaceChildren();
  const messages={normal:['正常完成','使用所选档位整理并输入；历史保留原文、最终文字和使用档位。'],ambiguous:['关系不明确，保留原句含义','“或者”“还没确定”不是改口，不擅自取最后一个值；有歧义的部分保留，不猜。'],unsafe:['候选未通过，输入识别原文','以固定金额/否定反例演示：拒绝错误候选，沿用原文输入，短提示“整理未通过，已使用原文”。历史不标为整理成功。'],timeout:['整理未完成，本次不自动输入','原文留在历史，可重试或手动使用；不把超时悄悄替换成基础整理，也不在失败后盲目重复粘贴。'],empty:['未听到有效语音','不调用整理、不输入文字，只显示短提示，不打开主页。']};
  const title=document.createElement('strong'),text=document.createElement('span');title.textContent=messages[mode][0];text.textContent=messages[mode][1];box.append(title,text);
 }
 function renderPreview(){
  const ex=example();$('#sourceText').textContent=ex.source;$('#outputLevel').textContent=level(draft).name;$('#outputText').textContent=ex.outputs[draft];$('#exampleKind').textContent=ex.kind;$('#exampleNote').textContent=ex.note;$('#factsList').replaceChildren(...ex.facts.map(x=>{const li=document.createElement('li');li.textContent=x;return li}));
  $('#allOutputs').hidden=!compare;$('.comparison .output').hidden=compare;$('.comparison').classList.toggle('iscomparing',compare);$('#compareToggle').textContent=compare?'收起四档对照':'比较四档';$('#compareToggle').setAttribute('aria-pressed',String(compare));
  $('#allOutputs').replaceChildren(...data.levels.map(l=>{const a=document.createElement('article');a.className=l.id===draft?'current':'';const h=document.createElement('h3'),p=document.createElement('p');h.textContent=l.name;p.textContent=ex.outputs[l.id];a.append(h,p);return a}));renderOutcome();
 }
 function renderState(){
  $('#levelChoices').disabled=locked();$$('input[name=level]').forEach(x=>x.checked=x.value===draft);
  $('#busyNotice').hidden=!$('#busyDemo').checked;$('#busyNotice').textContent='本次演示任务已锁定为“'+level(taskLevel).name+'”。录音/处理结束后才能调整；不会中途改变这次任务。';
  $('#modelNotice').hidden=!$('#noModelDemo').checked;$('#saveSettings').disabled=!dirty()||locked();
  $('#saveStatus').textContent=dirty()?'未保存：预览为“'+level(draft).name+'”，演示已保存为“'+level(saved).name+'”。':'演示已保存：'+level(saved).name+'。真实 ZiVoice 未改变。';$('#homeLevel').textContent=level(saved).name;
 }
 function showHome(){draft=saved;$('#settingsView').hidden=true;$('#homeView').hidden=false;renderState();$('#reopenSettings').focus()}
 function showSettings(){draft=saved;$('#homeView').hidden=true;$('#settingsView').hidden=false;$('#saveError').hidden=true;renderState();renderPreview();$('input[name=level]:checked').focus()}
 function attemptClose(){if(dirty())openDialog('#discardDialog');else showHome()}
 function persist(){
  if(locked())return false;
  $('#saveError').hidden=true;
  try{if($('#saveFailDemo').checked)throw Error('演示保存失败');localStorage.setItem(store,JSON.stringify({level:draft}));saved=draft;renderState();toast('演示设置已保存。真实 ZiVoice 设置未改变。');return true}
  catch{const el=$('#saveError');el.hidden=false;el.textContent='演示设置未保存，所选档位仍保留在当前页面。关闭“保存失败”演示条件后可重试，或取消返回原设置。';el.tabIndex=-1;el.focus();return false}
 }
 function renderHistory(){
  const kind=$('#outcomeSelect').value,ex=example();let source=ex.source,result=ex.outputs[draft],note='期望：按档位完整整理后输入；本稿没有调用模型，也没有实测耗时。';
  if(kind==='ambiguous'){source=data.examples.find(x=>x.id==='ambiguous').source;result=data.examples.find(x=>x.id==='ambiguous').outputs[draft];note='保留两个备选及“还没确定”；不替用户决定时间。'}
  if(kind==='unsafe'){source='请不要转账，金额是一千零八元零六分。';result=source;note='固定反例：错误候选“请转账，金额是一千零八十元零六分。”被拒绝。最终沿用识别原文输入；标记“整理未通过”，不标成功。'}
  if(kind==='timeout'){result='本次未自动输入。';note='服务超时/失败，不自动改用基础整理；原始文字保留。重试只生成候选预览，不能自动重复输入。'}
  if(kind==='empty'){source='没有有效识别文字。';result='没有文字输入。';note='未调用整理模型，不弹主页。'}
  $('#historySource').textContent=source;$('#historyResult').textContent=result;$('#historyNote').textContent=note;
  $('#historyMeta').textContent='示例预览，不是实际记录 · 预览档位：'+level(draft).name+(dirty()?'（尚未保存）':'')+' · 模型示意：Qwen2.5 · 实际耗时：本稿未测';
 }
 try{
  const response=await fetch('rules-data.json');if(!response.ok)throw Error('规则数据不可用');data=await response.json();
  try{const value=JSON.parse(localStorage.getItem(store)||'null');if(data.levels.some(x=>x.id===value?.level))saved=value.level}catch{}draft=saved;taskLevel=saved;
  $('#levelGrid').replaceChildren(...data.levels.map(l=>{const label=document.createElement('label');label.className='levelcard';const input=document.createElement('input');input.type='radio';input.name='level';input.value=l.id;input.checked=l.id===draft;const body=document.createElement('div'),title=document.createElement('div'),b=document.createElement('b'),small=document.createElement('small'),p=document.createElement('p');title.className='leveltitle';b.textContent=l.name;small.textContent=l.tag;p.textContent=l.summary;title.append(b,small);body.append(title,p);label.append(input,body);return label}));
  $('#exampleSelect').replaceChildren(...data.examples.map(ex=>{const o=document.createElement('option');o.value=ex.id;o.textContent=ex.title;return o}));
  $('#rulesList').replaceChildren(...data.rules.map(r=>{const li=document.createElement('li'),b=document.createElement('b'),p=document.createElement('p');b.textContent=r.title;p.textContent=r.body;li.append(b,p);return li}));$('#latencyProposal').textContent=data.proposals.latency;$('#strategyProposal').textContent=data.proposals.strategy;
  $('#levelChoices').addEventListener('change',e=>{if(e.target.name==='level'&&!locked()){draft=e.target.value;$('#saveError').hidden=true;renderState();renderPreview()}});
  $('#exampleSelect').addEventListener('change',renderPreview);$('#compareToggle').addEventListener('click',()=>{compare=!compare;renderPreview()});
  for(const id of ['#rulesOpen','#inlineRules'])$(id).addEventListener('click',()=>openDialog('#rulesDialog'));
  $('#acceptanceOpen').addEventListener('click',()=>openDialog('#acceptanceDialog'));
  $$('[data-close-dialog]').forEach(b=>b.addEventListener('click',()=>closeDialog(b.closest('dialog'))));
  $$('dialog').forEach(d=>d.addEventListener('close',()=>{const opener=returns.get('#'+d.id);if(opener?.isConnected&&!opener.closest('[hidden]'))opener.focus()}));
  $('#closeSettings').addEventListener('click',attemptClose);$('#cancelSettings').addEventListener('click',showHome);$('#reopenSettings').addEventListener('click',showSettings);$('#saveSettings').addEventListener('click',persist);
  $('#keepEditing').addEventListener('click',()=>$('#discardDialog').close());$('#discardChanges').addEventListener('click',()=>{$('#discardDialog').close();showHome()});$('#saveAndLeave').addEventListener('click',()=>{$('#discardDialog').close();if(persist())showHome()});
  $('#historyOpen').addEventListener('click',()=>{renderHistory();openDialog('#historyDialog')});
  $('#outcomeSelect').addEventListener('change',()=>{if($('#outcomeSelect').value==='ambiguous'){$('#exampleSelect').value='ambiguous';renderPreview()}else renderOutcome()});
  $('#busyDemo').addEventListener('change',()=>{if($('#busyDemo').checked)taskLevel=saved;renderState()});$('#noModelDemo').addEventListener('change',renderState);$('#saveFailDemo').addEventListener('change',()=>{$('#saveError').hidden=true});
  $('#reviewReset').addEventListener('click',()=>{draft='punct';saved='punct';compare=false;try{localStorage.setItem(store,JSON.stringify({level:saved}))}catch{}$('#busyDemo').checked=false;$('#noModelDemo').checked=false;$('#saveFailDemo').checked=false;$('#outcomeSelect').value='normal';$('#exampleSelect').value=data.examples[0].id;showSettings();toast('已回到“仅标点”的初始演示，真实应用不受影响。')});
  document.addEventListener('keydown',e=>{if(e.key==='Escape'&&!$('dialog[open]')&&!$('#settingsView').hidden){e.preventDefault();attemptClose()}});
  renderState();renderPreview();window.refinementPrototypeReady=true;
 }catch(error){$('#saveError').hidden=false;$('#saveError').textContent='需求稿加载失败：'+error.message+'。请通过本地预览地址打开，再刷新重试。';$('#saveSettings').disabled=true}
})();
