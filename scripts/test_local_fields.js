// Execute only in an isolated, never-shown WKWebView loaded with the bundled
// index.html. Simulate key-window focus; use actual DOM controls and events.
(() => {
  let count=0, focused=true
  function check(ok,label){if(!ok)throw Error(label);count++}
  const previous=Object.getOwnPropertyDescriptor(document,'hasFocus')
  Object.defineProperty(document,'hasFocus',{configurable:true,value:()=>focused})
  try {
    $('#boot').hidden=true
    state={terms:[],records:[],preferences:{},retryableRecordIDs:[]}
    state.preferences.shortcuts={}
    state.phase='idle'
    const sample={mode:'dictation',duration:1,createdAt:new Date().toISOString(),deleted:false,rawText:'',finalText:''}
    state.records=[{...sample,id:'older',status:'failed',rawText:'旧记录'}]
    state.retryableRecordIDs=['older']
    navigate('history')
    const older=$('[data-history-id="older"]'),menu=older.querySelector('details')
    menu.open=true
    state.asrDiagnosticArmed=true
    const advance=phase=>window.ZiVoiceNativeEvent({asrDiagnosticArmed:false,type:'progress',phase,current:{...sample,id:'latest',status:phase},message:''})
    advance('starting')
    check(state.asrDiagnosticArmed===false,'progress-diagnostic-consumed')
    const latest=$('[data-history-id="latest"]')
    advance('recording');advance('processing_asr')
    check(older===$('[data-history-id="older"]') && menu.open,'progress-preserves-history-menu')
    check(latest && latest===$('[data-history-id="latest"]') && latest.querySelector('.record-status').textContent==='正在识别','only-current-status')
    check(older.querySelector('[data-retry]').disabled && latest.querySelector('[data-copy]').disabled,'busy-protection')
    $('#historySearch').value='旧记录';renderHistory();advance('processing_text')
    check(!$('#historyList [data-history-id="latest"]'),'progress-respects-history-filter')
    $('#historySearch').value='';state.records=[];state.retryableRecordIDs=[];state.phase='idle';state.current=null
    navigate('home');renderHistory()
    openTerm()
    const term=$('#term'),aliases=$('#termAliases')
    const arm=()=>localDictation.arm('fixture')
    const send=(text='示例。')=>localDictation.insert('fixture',text)
    state.preferences.shortcuts={}
    state.nativeRecordingHUD=true
    aliases.focus()
    const progress=phase=>window.ZiVoiceNativeEvent({type:'progress',phase,current:{id:'one',status:phase},message:''})
    progress('starting');progress('recording')
    check(document.activeElement===aliases && !$('#termModal').hidden,'progress-keeps-focus')
    check(state.records.length===1 && state.records[0].status==='recording' && !$('#stopRecord').disabled,'progress-recording')
    progress('processing_asr');progress('processing_text');progress('delivering')
    check(state.records.length===1 && $('#stopRecord').disabled && state.phase==='delivering','progress-no-duplicates')
    state.records=[];state.phase='idle';state.current=null
    term.focus()
    let edits=0
    aliases.addEventListener('input',()=>edits++)
    check(arm() && send('Composer。')==='inserted' && term.value==='Composer','term')
    aliases.focus()
    check(arm() && send()==='inserted' && aliases.value==='示例' && edits===1,'alias')
    check(send()==='blocked' && edits===1,'single use')
    check(term.value==='Composer' && state.terms.length===0 && !$('#termModal').hidden,'no save')
    aliases.value='甲乙';aliases.setSelectionRange(1,1)
    check(arm() && send('🚀')==='inserted' && aliases.value==='甲🚀乙' && aliases.selectionStart===3,'middle')
    for(const change of [
      ()=>term.focus(),()=>{term.focus();aliases.focus()},()=>aliases.setSelectionRange(0,1),
      ()=>aliases.setSelectionRange(1,1),()=>{aliases.value='输入中'},
      ()=>{aliases.readOnly=true},()=>{aliases.disabled=true},()=>{aliases.hidden=true},
      ()=>{aliases.inert=true},()=>{focused=false},()=>window.dispatchEvent(new Event('blur')),
      ()=>aliases.dispatchEvent(new CompositionEvent('compositionstart',{bubbles:true})),
      ()=>aliases.dispatchEvent(new Event('input',{bubbles:true})),
      ()=>{termDialogGeneration++},()=>{$('#addTerm').disabled=true},()=>close('#termModal')
    ]) {
      focused=true;aliases.disabled=aliases.readOnly=aliases.hidden=aliases.inert=$('#addTerm').disabled=false
      aliases.dispatchEvent(new CompositionEvent('compositionend',{bubbles:true}))
      aliases.value='甲乙';aliases.focus();aliases.setSelectionRange(0,0)
      check(arm(),'rearm '+String(change));change()
      const text=aliases.value
      check(send()==='blocked' && aliases.value===text,'unsafe '+String(change))
    }
    openTerm()
    term.value='甲乙';term.focus();term.select()
    check(!arm() && send()==='blocked' && term.value==='甲乙','selection')
    term.setSelectionRange(0,0)
    check(arm() && send('不\n提交')==='blocked','newline')
    check(arm() && localDictation.insert('other','拒绝')==='blocked','stale ticket')
    close('#termModal')
    for(const page of ['dictionary','history']){
      const section=$('#'+page);section.hidden=false
      const field=$('#'+page+'Search')
      let input=0;field.addEventListener('input',()=>input++)
      field.focus()
      check(arm() && send('a.b。')==='inserted' && field.value==='a.b' && input===1,page)
      section.hidden=true
    }
    for(const type of ['text','password','search']){
      const input=document.createElement('input');input.type=type;document.body.append(input);input.focus()
      check(!arm() && send()==='blocked' && input.value==='',type)
      input.remove()
    }
    openTerm()
    term.type='password';term.focus()
    check(!arm() && send()==='blocked','masked')
    return count
  } finally {
    if(previous)Object.defineProperty(document,'hasFocus',previous)
    else delete document.hasFocus
  }
})()
