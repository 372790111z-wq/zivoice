const defaults={dictation:['Fn'],translation:['Fn + Left Shift'],ask:['Fn + Space'],command:['Cmd + Shift + K']}
state={preferences:{shortcuts:structuredClone(defaults),asr:{provider:'none'},text:{provider:'none'},targetLanguages:['en'],theme:'light',locale:'zh-CN'},phase:'idle',shortcutDefaults:defaults,permissions:{microphone:3,inputMonitoring:true,accessibility:true},devices:[],credentials:{},connections:{},terms:[],records:[],loginItem:{status:'disabled'},version:'0.1.17'}
let openCount=0
window.webkit={messageHandlers:{native:{postMessage:async({action})=>{
 if(action!=='manageUpdate')throw Error(action)
 openCount++
 return true
}}}}
function expect(ok,msg){if(!ok)throw Error(msg)}
const update=release=>window.ZiVoiceNativeEvent({type:'release',release})
settingsOpen('关于')
expect(!document.querySelector('[data-manage-update]'),'disabled')
const base={available:true,previous:'0.1.15',phase:'download',details:'2.5 MB/s',notes:'文本 <b id="bad">示例</b>'}
update({...base,percent:1,title:'正在下载更新 1%'})
settingsOpen('关于')
const button=document.querySelector('[data-manage-update]')
button.click()
expect(openCount===1,'one open')
for(const percent of [1,5,68,99,100]){
 update({...base,percent,title:'正在下载更新 '+percent+'%'})
 const detail=document.querySelector('#releaseDetails')
 expect(detail.querySelector('progress').value===percent && detail.innerText.includes(percent+'%'),'percent')
 expect(!document.querySelector('#bad')&&detail.innerText.includes(base.details),'escaped')
 expect(button===document.querySelector('[data-manage-update]')&&detail.scrollWidth<=detail.clientWidth+1,'stable layout')
}
for(const title of ['正在校验安装包…','更新已就绪','网络连接中断，请重试']){
 update({...base,phase:'other',title})
 expect(document.querySelector('#releaseDetails').innerText.includes(title)&&!document.querySelector('#releaseDetails progress'),'phase')
}
settingsOpen('设置')
update({...base,title:'收起后',percent:42})
settingsOpen('关于')
expect(document.querySelector('#releaseDetails progress').value===42,'reopen')
return 'PASS update about'
