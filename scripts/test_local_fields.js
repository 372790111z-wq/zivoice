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
    openTerm()
    const term=$('#term'),aliases=$('#termAliases')
    const arm=()=>localDictation.arm('fixture')
    const send=(text='示例。')=>localDictation.insert('fixture',text)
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
