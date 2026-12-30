const defaults={dictation:['Fn'],translation:['Fn + Left Shift'],ask:['Fn + Space'],command:['Cmd + Shift + K']}
state={preferences:{shortcuts:structuredClone(defaults),asr:{provider:'none'},text:{provider:'none'},targetLanguages:['en'],theme:'light',locale:'zh-CN'},phase:'idle',shortcutDefaults:defaults,permissions:{microphone:3,inputMonitoring:true,accessibility:true},devices:[],credentials:{},connections:{},terms:[],records:[],loginItem:{status:'disabled'},version:'0.1.13'}
let writes=0,request,fail=false,release,delay=false
window.webkit={messageHandlers:{native:{postMessage:async({action,args})=>{
 if(action==='beginShortcutCapture'){request=args.requestID;return {capturing:true}}
 if(action==='cancelShortcutCapture')return {capturing:false}
 if(action!=='preferenceChanges')throw Error(action)
 writes++
 if(delay)await new Promise(r=>release=r)
 if(fail)throw Error('监听不可用')
 const seen=new Set()
 for(const v of Object.values(args.shortcuts).flat()){
  if(seen.has(v))throw Error('快捷键重复，Fn 已由「翻译」使用。')
  seen.add(v)
 }
 return {preferences:{...state.preferences,shortcuts:structuredClone(args.shortcuts)}}
}}}}
const q=s=>document.querySelector(s),all=s=>Array.from(document.querySelectorAll(s))
try{settingsOpen('设置')}catch(e){return 'ERROR '+e.message+' '+e.stack}
const checks=[]
function check(ok,name){if(!ok)throw Error(name);checks.push(name)}
async function flush(){await Promise.resolve();await saves;await Promise.resolve()}
const click=selector=>q(selector).click()
const send=value=>window.ZiVoiceNativeEvent({type:'shortcutCaptured',requestID:request,value})
const fits=()=>all('.shortcut-row,.shortcut-editor,.shortcut-binding,.shortcut-edit,.shortcut-actions').every(b=>b.scrollWidth<=b.clientWidth+1)
try{
 const notice=()=>{renderSetupNotice();return q('#setupNotice').textContent}
 state.preferences.asr.provider='apple'
 state.preferences.shortcuts.dictation=['Cmd + Shift + D']
 state.shortcutsEnabled=true;state.fnFallback=true
 renderSettings()
 check(notice().includes('Fn')&&!notice().includes('全局快捷键')&&!notice().includes('授权'),'mixed-notice')
 check(all('.shortcut-row').filter(row=>row.querySelector('.fn-hint')).map(row=>row.querySelector('b').textContent).join('/')==='翻译/随便问'&&fits(),'fn-rows-only')
 state.fnFallback=false;renderSettings()
 check(!notice()&&!q('.fn-hint'),'listener-recovered')
 state.shortcutsEnabled=false
 check(notice().includes('恢复')&&!notice().includes('系统设置'),'authorized-but-retrying')
 state.permissions.inputMonitoring=false
 check(notice().includes('输入监控'),'permission-needed')
 state.preferences.shortcuts={dictation:[],translation:[],ask:[],command:[]}
 check(!notice(),'unbound-no-warning')
 state.preferences.shortcuts=structuredClone(defaults)
 state.permissions.inputMonitoring=true;state.shortcutsEnabled=true
 state.preferences.asr.provider='none'
 check(notice().includes('模型'),'setup-priority')
 renderSettings()
 const buttons=all('[data-remove-shortcut]')
 check(buttons.length===4&&buttons.every(b=>!b.disabled&&getComputedStyle(b).opacity==='1'&&b.offsetWidth>20&&b.textContent==='删除'),'delete-visible')
 check(all('[data-edit-shortcut]').every(b=>b.textContent.includes('修改'))&&fits(),'edit-visible')
 delay=true
 buttons[0].click();buttons[0].click()
 await Promise.resolve()
 check(writes===1&&q('[data-remove-shortcut]').disabled,'double-click')
 delay=false;release();await flush()
 check(!state.preferences.shortcuts.dictation.length&&q('.shortcut-empty').textContent==='未设置','empty')
 click('[data-add-shortcut=translation]')
 check(q('#shortcutValue').readOnly&&fits(),'capture')
 send('Fn');await flush()
 check(state.preferences.shortcuts.translation.join('/')==='Fn + Left Shift/Fn','reuse')
 click('[data-restore-shortcut=dictation]');await flush()
 check(!state.preferences.shortcuts.dictation.length&&q('#settingsError').textContent.includes('翻译')&&!q('#settingsError').hidden,'restore-conflict')
 fail=true;click('[data-remove-shortcut=translation][data-index="1"]');await flush()
 check(all('[data-remove-shortcut=translation]').length===2&&q('#settingsError').textContent.includes('监听'),'rollback')
 fail=false;click('[data-remove-shortcut=translation][data-index="1"]');await flush()
 click('[data-restore-shortcut=dictation]');await flush()
 check(state.preferences.shortcuts.dictation[0]==='Fn','restore')
 click('[data-edit-shortcut=dictation]');const ticket=request
 check(q('[data-remove-shortcut=translation]').disabled,'locked')
 click('[data-cancel-shortcut]');await flush()
 send('Cmd + D');await flush()
 check(state.preferences.shortcuts.dictation[0]==='Fn'&&!q('#shortcutValue'),'cancel')
 click('[data-edit-shortcut=dictation]')
 window.ZiVoiceNativeEvent({type:'shortcutCaptured',requestID:ticket,value:'Cmd + F'})
 check(q('#shortcutValue').readOnly,'late')
 click('[data-shortcut-capture]');await flush()
 check(!q('#shortcutValue').readOnly,'manual')
 q('#shortcutValue').value='Cmd + Ctrl + Alt + Shift + Return'
 click('[data-confirm-shortcut]');await flush()
 check(state.preferences.shortcuts.dictation[0]==='Cmd + Ctrl + Alt + Shift + Return'&&fits(),'manual-save')
 click('[data-restore-shortcut=dictation]');await flush()
 check(state.preferences.shortcuts.dictation.length===2,'keep-custom')
 while(q('[data-remove-shortcut]')&&writes<18){click('[data-remove-shortcut]');await flush()}
 check(all('.shortcut-empty').length===4&&fits(),'all-empty')
 for(const mode of Object.keys(defaults)){click('[data-restore-shortcut='+mode+']');await flush()}
 check(JSON.stringify(state.preferences.shortcuts)===JSON.stringify(defaults),'all-restored')
 for(const name of ['Right Cmd','Left Cmd','Right Option','Left Option','Right Shift','Left Shift','Left Ctrl','Right Ctrl']){
  click('[data-add-shortcut=dictation]')
  send(name);await flush()
  check(state.preferences.shortcuts.dictation[1]===name && fits(),'single-'+name)
  click('[data-remove-shortcut=dictation][data-index="1"]');await flush()
  check(state.preferences.shortcuts.dictation.length===1,'removed-'+name)
 }
 click('[data-add-shortcut=ask]');send('Right Cmd');await flush()
 check(state.preferences.shortcuts.ask[1]==='Right Cmd'&&fits(),'reassigned')
 state.phase='recording';refreshRefinementLock()
 check(all('[data-remove-shortcut]').every(b=>b.disabled),'recording-locked')
 return 'PASS '+checks.length+' '+checks.join(' ')
}catch(e){return 'FAIL '+e.message+' '+e.stack+' '+checks.join(' ')}
