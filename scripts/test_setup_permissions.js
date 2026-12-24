// WKWebView.callAsyncJavaScript on the bundled index, without any OS permission requests.
const setup = window.ZiVoiceSetupEvent, calls = [];
const q = s => document.querySelector(s), control = k => q('[data-setup-action="'+k+'"]');
const sample = {visible:true,phase:'permissions',modelsReady:true,permissions:{microphone:true,accessibility:false,inputMonitoring:false}};
let count = 0, fail = true, current = sample;
function check(ok,label){if(!ok)throw Error(label);count++}
window.webkit = {messageHandlers:{native:{postMessage:async m=>{
  calls.push(m);
  if(m.action==='permissions'&&fail)throw Error('open failure');
  if(m.action==='setupComplete')current={...current,visible:false};
  return {setup:current};
}}}};
async function click(k){
  control(k).click();
  control(k)?.click();
  await Promise.resolve();await Promise.resolve();
}
setup(current);
check(document.querySelectorAll('[data-annotation-id="zv-setup-permissions"]').length===1,'annotation');
check(control('microphone').hidden,'already allowed');
for(const k of ['accessibility','inputMonitoring']){
  const b=control(k);
  check(!b.hidden && !b.disabled && b.textContent==='打开系统设置','label '+k);
  check(b.offsetWidth>0 && b.getBoundingClientRect().right<=innerWidth && b.scrollWidth<=b.clientWidth,'width '+k);
}
await click('accessibility');
check(calls.length===1 && calls[0].args.kind==='accessibility','double click');
setup(current);
check(!q('#setupError').hidden&&q('#setupError').textContent==='open failure','error survives refresh');
fail=false;
await click('inputMonitoring');
check(calls.at(-1).args.kind==='inputMonitoring'&&q('#setupError').hidden,'retry');
check(!control('complete') && !control('inputMonitoring').hidden,'never claim permission on open');
current={...sample,permissions:{...sample.permissions,accessibility:true}};
setup(current);
check(control('accessibility').hidden&&!control('inputMonitoring').hidden,'partial grant');
current={...sample,phase:'ready',permissions:{microphone:true,accessibility:true,inputMonitoring:true}};
await click('refresh');
check(!!control('complete')&&!!q('[data-annotation-id="zv-setup-ready"]'),'ready');
setup(sample);
check(!control('complete')&&!control('accessibility').hidden,'revoked');
for(const undetermined of [true,false]){
  setup({...sample,permissions:{...sample.permissions,microphone:false},microphoneUndetermined:undetermined});
  check(control('microphone').textContent===(undetermined?'允许麦克风':'打开系统设置'),'mic');
}
setup(sample);
await new Promise(r=>setTimeout(r,2400));
check(calls.at(-1).action==='setupRefresh'&&!!control('complete'),'automatic readback');
await click('complete');
check(q('#firstRunSetup').hidden,'finished');
check(!calls.some(m=>m.action==='setupStart'),'no download');
return count;
