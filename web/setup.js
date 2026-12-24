'use strict';
(()=>{
  let current=null,busy=false,key='',focusBefore=null;
  let actionError='',errorKind='',checking=false,revision=0;
  const kinds=['microphone','accessibility','inputMonitoring'];
  const root=document.createElement('section');root.id='firstRunSetup';root.hidden=true;root.setAttribute('aria-label','ZiVoice 首次准备');root.dataset.annotationId='zv-setup-root';
  root.innerHTML=`<aside class="setup-aside"><div class="setup-brand"><img src="ZiVoice.svg" alt="">ZiVoice</div><p>第一次准备好，<br>以后打开就能说。</p><ol><li>准备本机资源</li><li>允许系统授权</li><li>开始使用</li></ol><small>● 识别与完整整理在本机完成<br>普通口述无需账号或 API Key。</small></aside><div class="setup-content"><p class="setup-eyebrow">ZIVOICE · 首次准备</p><h1 tabindex="-1" id="setupTitle"></h1><p id="setupMessage" role="status" data-annotation-id="zv-setup-status"></p><div id="setupDetails"></div><div id="setupError" role="alert" hidden></div><footer><span>关闭窗口可在后台继续。<br>退出应用保留已下载内容。</span><div id="setupActions" data-annotation-id="zv-setup-recovery"></div></footer></div>`;
  document.body.append(root);
  const q=s=>root.querySelector(s),safe=x=>String(x??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const size=x=>(Number(x)/1e9).toFixed(2)+' GB';
  const resources=`<div class="setup-models" data-annotation-id="zv-setup-models"><div><b>Qwen3-ASR · 本机识别</b><small>中文、数字、金额与时间</small></div><div><b>Qwen3 4B · B3 整理</b><small>保留原意、数字与否定</small></div><div><b>语音活动检测</b><small>空录不输出文字</small></div></div>`;
  const button=(action,text,primary=false)=>`<button data-setup-action="${action}" class="${primary?'setup-primary':''}">${text}</button>`;
  function render(s){
    if(!s)return;
    revision++;
    current=s;
    if(!s.visible||s.phase==='ready'||(errorKind&&s.permissions?.[errorKind]))actionError='';
    const opening=root.hidden&&s.visible;root.hidden=!s.visible;
    if(typeof window.syncModals==='function')window.syncModals();else document.querySelector('.shell').inert=!!s.visible;
    document.querySelector('.shell').setAttribute('aria-hidden',String(!!s.visible));
    if(!s.visible){if(focusBefore?.isConnected)focusBefore.focus();focusBefore=null;return}
    if(opening)focusBefore=document.activeElement;
    const stage=['permissions','ready'].includes(s.phase)?s.phase:['error','paused','warming'].includes(s.phase)?s.phase:'progress';
    const next=stage+':'+(s.running?'busy':'idle');
    if(key!==next){
      key=next;
      const titles={progress:'让 ZiVoice 准备好。',warming:'还差一步。',permissions:'开启系统权限',ready:'准备好了。',paused:'已暂停准备。',error:'准备暂时中断。'};
      q('#setupTitle').textContent=titles[stage];
      let details=resources,actions='';
      if(stage==='progress'){
        details=`<div data-annotation-id="zv-setup-download"><div class="setup-meterhead"><strong id="setupPercent"></strong><span id="setupBytes"></span></div><div class="setup-track" role="progressbar" aria-label="模型下载进度" aria-valuemin="0" aria-valuemax="100"><i></i></div><small id="setupFile"></small></div>`+resources;
        if(['checking','downloading','verifying'].includes(s.phase))actions=button('pause','暂停下载');
      }else if(stage==='warming'){details='<div class="setup-spinner" aria-label="正在加载"></div>'+resources}
      else if(stage==='permissions'){
        details='<div id="setupPermissions" data-annotation-id="zv-setup-permissions"></div><p class="setup-note">在「隐私与安全性」中打开 ZiVoice 的开关。列表里没有 ZiVoice 时，点「＋」从应用程序中添加。若系统提示重新打开，请重启 ZiVoice。</p>';
        actions=button('refresh','重新检查');
      }else if(stage==='ready'){
        details=`<div class="setup-success">✓</div><p class="setup-readycopy">${s.shortcut?`点击目标应用的输入框，再按 <kbd>${safe(s.shortcut)}</kbd> 开始和结束录音。`:'语音输入快捷键未设置。可在首页点击口述，或在设置中添加快捷键。'}</p>${resources}<p class="setup-note">首次试一句：“明天中午十二点十五分开会，预算是一千零八元零六分，请不要转账。”</p>`;
        actions=button('complete','开始使用',true);
      }else actions=button('start',s.running?'正在停止…':stage==='paused'?'继续准备':'重试',true);
      q('#setupDetails').innerHTML=details;if(stage==='ready')q('#setupDetails').dataset.annotationId='zv-setup-ready';else delete q('#setupDetails').dataset.annotationId;q('#setupActions').innerHTML=actions;
    }
    q('#setupMessage').textContent=s.message;
    const errorText=actionError||(s.phase==='error'?'原有配置与文件已保留。错误类型：'+s.errorCode:'');
    q('#setupError').textContent=errorText;
    q('#setupError').hidden=!errorText;
    if(q('#setupPercent')){const pct=Math.floor(Math.max(0,Math.min(1,s.downloaded/s.total))*100);q('#setupPercent').textContent=pct+'%';q('#setupBytes').textContent=size(s.downloaded)+' / '+size(s.total);q('.setup-track').setAttribute('aria-valuenow',String(pct));q('.setup-track i').style.width=pct+'%';q('#setupFile').textContent=s.file||'校验运行环境与已有资源…'}
    if(q('#setupPermissions')){
      const rows=[['microphone','麦克风','用于录制你的口述'],['accessibility','辅助功能','把文字输入到当前应用'],['inputMonitoring','输入监控','在其他应用响应录音快捷键']];
      for(const [kind,title,desc] of rows){
        let row=q('[data-permission-row="'+kind+'"]');
        if(!row){
          row=document.createElement('div');
          row.className='setup-permission';
          row.dataset.permissionRow=kind;
          row.innerHTML=`<div><b>${title}</b><small>${desc}</small></div><span></span>${button(kind,'')}`;
          q('#setupPermissions').append(row);
        }
        const allowed=s.permissions?.[kind]===true;
        const status=row.querySelector('span'),control=row.querySelector('button');
        status.textContent=allowed?'已允许':'尚未允许';
        status.className=allowed?'setup-allowed':'';
        const request=kind==='microphone'&&s.microphoneUndetermined;
        control.textContent=request?'允许麦克风':'打开系统设置';
        control.setAttribute('aria-label',request?'允许麦克风':'打开系统设置 · '+title);
        control.hidden=allowed;
      }
    }
    const step=stage==='ready'?2:stage==='permissions'?1:0;root.querySelectorAll('ol li').forEach((el,i)=>el.classList.toggle('active',i===step));
    root.querySelectorAll('button').forEach(el=>el.disabled=busy||(el.dataset.setupAction==='start'&&s.running)||(el.dataset.setupAction==='pause'&&!['downloading','verifying'].includes(s.phase)));
    if(opening)q('#setupTitle').focus();
  }
  const post=(action,args={})=>window.webkit.messageHandlers.native.postMessage({action,args});
  root.addEventListener('click',async e=>{
    const target=e.target.closest('[data-setup-action]');
    const action=target?.dataset.setupAction;
    if(!action||busy||target.hidden||target.disabled||root.hidden)return;
    const map={start:'setupStart',pause:'setupPause',refresh:'setupRefresh',complete:'setupComplete'};
    const permission=kinds.includes(action);
    if(!permission&&!Object.hasOwn(map,action))return;
    busy=true;actionError='';errorKind=permission?action:'';
    render(current);
    try{
      const result=permission?await post('permissions',{kind:action}):await post(map[action]);
      render(result.setup);
    }catch(error){
      actionError=String(error?.message||error||'操作失败，请重试。');
    }finally{
      busy=false;render(current);
    }
  });
  async function refresh(){
    if(busy||checking||!current?.visible||!['permissions','ready'].includes(current.phase))return;
    const before=revision;
    checking=true;
    try{
      const result=await post('setupRefresh');
      // A newer native event or a user action takes priority over a delayed poll.
      if(before===revision)render(result.setup);
    }catch{}finally{checking=false}
  }
  setInterval(refresh,2000);
  window.ZiVoiceSetupEvent=render;
})();
