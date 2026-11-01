'use strict';
const $=s=>document.querySelector(s), $$=s=>[...document.querySelectorAll(s)],esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const mic='<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="9" y="2" width="6" height="13" rx="3"/><path d="M5 10v2a7 7 0 0 0 14 0v-2M12 19v3"/></svg>',copyIcon='<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="8" y="8" width="12" height="13" rx="2"/><path d="M16 8V3H3v13h5"/></svg>';
const records=[
 {id:'saved',app:'Codex',time:'15:04',mode:'dictation',duration:'8.4',delivery:'card',raw:'今天下午开会，三点开会吧。哎，不对，下午四点开会，请不要转账。',final:'今天下午四点开会，请不要转账。'},
 {id:'uncertain',app:'Codex',time:'15:03',mode:'dictation',duration:'7.3',delivery:'unconfirmed',raw:'预算是一千零八元零六分，呃，请不要转账。',final:'预算是一千零八元零六分，请不要转账。'},
 {id:'inserted',app:'文本编辑',time:'15:02',mode:'dictation',duration:'6.2',delivery:'inserted',raw:'编号是零零七零零八，下午两点零五分开会。',final:'编号是零零七零零八，下午两点零五分开会。'},
 {id:'raw-only',app:'Codex',time:'15:01',mode:'dictation',duration:'5.1',delivery:'failed',raw:'今天先评审方案，评审完再提交。',final:''},
 {id:'answer',app:'ZiVoice',time:'15:00',mode:'ask',duration:'3.2',delivery:'answer',raw:'把这句话译成英文：明天下午四点开会。',final:'The meeting is tomorrow at 4 p.m.'},
 {id:'no-speech',app:'Codex',time:'14:59',mode:'dictation',duration:'1.9',delivery:'empty',raw:'',final:''}
];
let tab='all',lastCopied=null,focusBeforeDetail=null;const copyTimers=new Map();
const labels={card:['已处理 · 未自动输入','saved'],unconfirmed:['已处理 · 输入待确认','uncertain'],inserted:['已输入',''],failed:['整理失败 · 原文已保留','uncertain'],answer:['回答已生成',''],empty:['未检测到人声','saved']};
function textFor(r){return r.final||r.raw;}
function copyButton(r){const text=textFor(r);return '<button class="record-copy" data-copy="'+r.id+'" '+(!text?'disabled':'')+' title="'+(r.final?'复制整理后的完整文字':r.raw?'复制完整识别原文':'没有可复制的文字')+'">'+copyIcon+'<span>'+(r.final?'复制':r.raw?'复制原文':'无文字')+'</span></button>';}
function render(){const query=$('#historySearch').value.trim().toLowerCase();const filtered=records.filter(r=>(tab==='all'||r.mode===tab)&&[r.raw,r.final,r.app].join(' ').toLowerCase().includes(query));$('#empty').hidden=filtered.length>0;$('#cards').innerHTML=filtered.map(r=>{const label=labels[r.delivery];return '<article class="record-card" data-record="'+r.id+'"><div class="record-head"><span class="record-avatar">'+mic+'</span><span>'+esc(r.app)+'</span><time>'+r.time+'</time><span class="delivery-label '+label[1]+'">'+label[0]+'</span></div><p class="record-body '+(!textFor(r)?'empty-content':'')+'">'+esc(textFor(r)||'没有识别到有效语音，没有文字可复制。')+'</p><div class="record-footer"><div><span>'+(r.mode==='ask'?'问答':'口述')+' · '+r.duration+' 秒</span><span>·</span><button class="detail-button" data-detail="'+r.id+'">查看详情</button></div>'+copyButton(r)+'</div><p class="copy-feedback" data-feedback="'+r.id+'" role="status" hidden></p></article>';}).join('');}
async function copyRecord(id,button){const r=records.find(x=>x.id===id);if(!r||!textFor(r))return;button.disabled=true;button.querySelector('span').textContent='复制中…';const feedback=button.closest('article,dialog').querySelector('[data-feedback="'+id+'"]');await new Promise(resolve=>setTimeout(resolve,220));
  const fail=$('#copyMode').value==='failure';if(!fail)lastCopied={id,text:textFor(r),source:r.final?'final':'raw'};
  if(feedback){feedback.hidden=false;feedback.classList.toggle('error',fail);feedback.textContent=fail?'演示：复制失败，文字仍保留，可再次点击重试。':'演示：已复制完整'+(r.final?'结果':'识别原文')+'。';}
  button.disabled=false;button.querySelector('span').textContent=fail?'重试复制':'已复制';clearTimeout(copyTimers.get(button));copyTimers.set(button,setTimeout(()=>{button.querySelector('span').textContent=r.final?'复制':'复制原文';},1800));
}
function openDetail(id){const r=records.find(x=>x.id===id);if(!r)return;focusBeforeDetail=document.activeElement;$('#detailContent').innerHTML='<p class="detail-status">'+labels[r.delivery][0]+' · '+esc(r.app)+'</p><h3>最终结果</h3><p>'+esc(r.final||'没有生成整理结果')+'</p><h3>识别原文</h3><p>'+esc(r.raw||'没有有效语音')+'</p>'+copyButton(r)+'<p class="copy-feedback" role="status" data-feedback="'+r.id+'" hidden></p>';$('#recordDetail').showModal();$('#closeDetail').focus();}
document.addEventListener('click',e=>{const b=e.target.closest('button');if(!b)return;if(b.dataset.copy){e.stopPropagation();copyRecord(b.dataset.copy,b);}if(b.dataset.detail)openDetail(b.dataset.detail);if(b.dataset.tab){tab=b.dataset.tab;$$('[data-tab]').forEach(x=>{x.classList.toggle('active',x===b);x.setAttribute('aria-pressed',String(x===b));});render();}});
$('#historySearch').oninput=render;$('#closeDetail').onclick=()=>{$('#recordDetail').close();focusBeforeDetail?.focus();};$('#recordDetail').addEventListener('close',()=>focusBeforeDetail?.focus());render();
window.ZiVoiceHistoryDemo={lastCopied:()=>lastCopied,records:()=>structuredClone(records)};
