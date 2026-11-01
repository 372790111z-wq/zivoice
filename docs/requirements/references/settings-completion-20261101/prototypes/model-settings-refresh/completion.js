'use strict';
const $=id=>document.getElementById(id);
const fields={general:['theme','dock'],audio:['inputDevice','prefer','sounds','mute','ns','agc']};
let view='general',scenario='normal',login='off',pending=null;
const saved={general:{theme:'light',dock:true},audio:{inputDevice:'auto',prefer:true,sounds:false,mute:false,ns:false,agc:false}};
const read=key=>$(key).type==='checkbox'?$(key).checked:$(key).value;
const dirty=()=>fields[view].some(key=>read(key)!==saved[view][key]);
function feedback(message){$('feedback').textContent=message;}
function loginRender(){
  const states={off:['未启用','默认关闭。实际版本只允许稳定安装位置注册。'],approval:['待系统批准','已请求，但还没有生效。真实应用需用户亲自到系统设置批准。'],on:['已启用 · 模拟','演示系统状态已批准。取消偏好草稿不会撤销该即时操作。']};
  $('loginState').textContent=states[login][0];$('loginDescription').textContent=states[login][1];
  $('loginAction').textContent=login==='off'?'启用登录启动':'关闭登录启动';
  $('approveLogin').disabled=login!=='approval'||scenario==='busy';$('revokeLogin').disabled=login!=='on'||scenario==='busy';
  $('loginAction').disabled=scenario==='busy';$('refreshLogin').disabled=scenario==='busy';
}
function render(){
  const busy=scenario==='busy',supported=scenario==='p1';
  fields[view].forEach(key=>{$(key).disabled=busy||(['ns','agc'].includes(key)&&!supported)||(key==='prefer'&&$('inputDevice').value!=='auto');});
  $('save').disabled=!dirty()||busy;$('cancel').disabled=!dirty()||busy;
  $('saveState').textContent=busy?'录音中，偏好暂不可修改':dirty()?'有未保存修改':'偏好无未保存修改';
  $('muteState').textContent=scenario==='unsupported'?'当前设备不支持临时静音；即使保留静音偏好，也不能标为已生效。':`已保存：${saved.audio.mute?'开启':'关闭'}；本次效果：尚未录音。`;
  $('processorHelp').textContent=supported?'仅模拟P1处理器已具备：开关默认关闭，保存后仍需真实录音验证。':'尚未接入处理器。默认关闭，不提供假开启。';
  $('processorState').textContent=`已保存请求：NS${saved.audio.ns?'开':'关'} / AGC${saved.audio.agc?'开':'关'}；实际处理：${supported?'尚未录音，不能据保存判断生效':'未接入'}`;
  $('preferHelp').textContent=$('inputDevice').value==='auto'?'仅“自动检测”时生效。':'当前为显式选择，不被自动优先策略覆盖。';
  loginRender();
}
function applySaved(){fields[view].forEach(key=>{if($(key).type==='checkbox')$(key).checked=saved[view][key];else $(key).value=saved[view][key];});render();}
function save(){
  if(scenario==='busy'){feedback('录音中，不可保存。');return false;}
  if(scenario==='savefail'){feedback('保存失败，草稿保留，原生效值未改变。可切换测试状态后重试。');return false;}
  fields[view].forEach(key=>saved[view][key]=read(key));
  document.body.classList.toggle('is-dark',saved.general.theme==='dark');
  feedback('偏好已保存到演示内存；未操作系统，尚未验证录音实际效果。');render();return true;
}
function navigate(target){
  if(target.url){location.href=target.url;return;}
  view=target.view;document.querySelectorAll('button[data-view]').forEach(b=>b.classList.toggle('selected',b.dataset.view===view));
  $('general').hidden=view!=='general';$('audio').hidden=view!=='audio';$('heading').textContent=view==='general'?'常规':'音频';feedback('');applySaved();document.querySelector('.scroll-content').scrollTop=0;
}
function requestNavigate(target){if(dirty()){pending=target;$('dialogError').textContent='';$('dirtyDialog').showModal();}else navigate(target);}
Object.values(fields).flat().forEach(key=>$(key).addEventListener('change',render));
document.querySelectorAll('button[data-view]').forEach(b=>b.addEventListener('click',()=>{if(b.dataset.view!==view)requestNavigate({view:b.dataset.view});}));
document.querySelectorAll('a[href]').forEach(a=>a.addEventListener('click',e=>{e.preventDefault();requestNavigate({url:a.href});}));
$('save').onclick=save;$('cancel').onclick=()=>{applySaved();feedback('已取消本页偏好修改；登录项即时状态保留。');};
$('scenario').onchange=()=>{scenario=$('scenario').value;render();feedback('测试条件已切换；未改变已保存偏好或调用系统。');};
$('loginAction').onclick=()=>{login=login==='off'?'approval':'off';loginRender();feedback('仅演示系统状态变化，不操作真实登录项。');};
$('approveLogin').onclick=()=>{login='on';loginRender();};$('revokeLogin').onclick=()=>{login='approval';loginRender();};
$('refreshLogin').onclick=()=>{loginRender();feedback('已刷新演示状态；真实版本必须查询系统。');};
$('refreshOutput').onclick=()=>feedback('当前只显示演示设备；真实版本重新读取系统输出，不切换路由。');
$('keepEditing').onclick=()=>{$('dirtyDialog').close();pending=null;};
$('dirtyDialog').addEventListener('cancel',()=>{pending=null;});
$('discard').onclick=()=>{const target=pending;applySaved();$('dirtyDialog').close();pending=null;navigate(target);};
$('saveLeave').onclick=()=>{if(save()){const target=pending;$('dirtyDialog').close();pending=null;navigate(target);}else $('dialogError').textContent='保存未成功，草稿保留，请继续编辑或放弃。';};
window.addEventListener('beforeunload',event=>{if(dirty()){event.preventDefault();event.returnValue='';}});
render();
