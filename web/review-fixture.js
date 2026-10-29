// Test-only UI fixture. Not referenced by the shipped index.html.
(async()=>{
const text=await (await fetch('index.html')).text(),parsed=new DOMParser().parseFromString(text,'text/html');
for(const node of [...parsed.body.children])if(node.tagName!=='SCRIPT')document.body.append(node.cloneNode(true));
const prefs={asr:{provider:'none',endpoint:'',model:'',allowRemote:false},text:{provider:'none',endpoint:'',model:'',allowRemote:false},locale:'zh-CN',targetLanguages:['English'],translationTarget:'English',microphone:'auto',preferBuiltIn:true,sound:false,muteWhileRecording:false,theme:'light',showDock:true,audioRetention:'discard',useDictionary:false,shortcuts:{dictation:['Fn'],translation:['Fn + Left Shift'],ask:['Fn + Space'],command:['Cmd + Shift + K']}};
const state={preferences:prefs,records:[],terms:[],devices:[],phase:'idle',current:null,message:'',permissions:{microphone:0,accessibility:false,inputMonitoring:false},shortcutsEnabled:false,appleSpeech:{supported:false,available:false},credentials:{asr:false,text:false},connections:{},version:'UI fixture',dataDirectory:'fixture-only'};
window.webkit={messageHandlers:{native:{postMessage:async message=>{if(message.action==='state')return state;throw Error('开发标注页不执行业务操作，请使用原生应用。')}}}};
const script=document.createElement('script');script.src='app.js';document.body.append(script);
})();
