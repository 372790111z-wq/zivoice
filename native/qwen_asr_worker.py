"""ZiVoice-owned local ASR child. Anonymous pipes only; no microphone/network."""
from pathlib import Path
import os,sys,struct,json,time,threading,subprocess,hashlib,contextlib,importlib.metadata,re
PROTOCOL='qwen3-asr-mlx-0.6.3-v4'
MODEL_HASHES = {'chat_template.json': '75a8cfca24f00de72d796fbfed6858fc9614ef3dabd8696684cc3bc03a9c58ff', 'config.json': '5d104a945fed08728ab010f12bf3ce5ab4d0794bba276d81bff5bd83ae9d2be0', 'generation_config.json': '1da527824d81e07118facff437e03f2e24a23311e3bdeb2368973fe77e5f275c', 'merges.txt': '8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5', 'model.safetensors': 'b5bfe4abc1b4c6e58b633096682ec2b6297298add1527119936107d211adf0e8', 'model.safetensors.index.json': 'caa32ece76c395ba241533eb4aceb0efbc72488ef3d8d2fd3c677ce068dad57d', 'preprocessor_config.json': '45e120a4eda2c20c5d7f2ea9354e63536bf35e27aa573fb7cdf78017b378770d', 'tokenizer_config.json': '4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c', 'vocab.json': 'ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910'}

def read_hotwords(stream,options):
    if not options&8:return []
    size=struct.unpack('!I',exact(stream,4))[0]
    if not 0<size<=16384:raise ValueError('invalid glossary size')
    words=json.loads(exact(stream,size))
    if not isinstance(words,list) or len(words)>64 or not all(isinstance(w,str) and 0<len(w)<=40 and not any(ord(c)<32 for c in w) for w in words) or sum(map(len,words))>800:raise ValueError('invalid glossary')
    return words

def frame(value):
    payload=json.dumps(value,ensure_ascii=False,separators=(',',':')).encode('utf-8')
    sys.stdout.buffer.write(struct.pack('!I',len(payload))+payload);sys.stdout.buffer.flush()
def exact(file,count):
    data=bytearray()
    while len(data)<count:
        chunk=file.read(count-len(data))
        if not chunk:raise EOFError()
        data.extend(chunk)
    return bytes(data)
def read_frame(file):
    count=struct.unpack('!I',exact(file,4))[0]
    if not 0<count<=1048576:raise ValueError('invalid response length')
    return json.loads(exact(file,count))
def offline(event,args):
    if event=='socket.connect':raise RuntimeError('network_forbidden')

def input_profile(language,numeric_context):
    # One fixed half-mel-hop alignment, validated for the pinned 0.6B Chinese
    # path only. Never select an offset from the transcript or a desired answer.
    if numeric_context:return (0,'qwen3-asr-0.6b-8bit-numeric-context-diagnostic-v1')
    if language==1:return (80,'qwen3-asr-0.6b-8bit-silero-vad-half-hop-guard-v3')
    return (0,'qwen3-asr-0.6b-8bit-silero-vad-v1')

def aligned_audio(pcm,prefix_samples,np):
    # Preserve every original sample; neither the recording nor VAD input is
    # changed. The extra 5 ms exists only in this inference request's memory.
    if prefix_samples==0:return pcm
    if prefix_samples!=80:raise ValueError('unsupported audio alignment')
    return np.pad(pcm,(prefix_samples,0))

NUMBER_CHARS='零〇一二两三四五六七八九十百千万亿0123456789'
def split_quantity_boundary(text):
    # Detect syntax risks, not a desired number/operation. Do not repair words.
    money=bool(re.search(r'金额|预算|实付|退款|转账|[¥￥]|['+NUMBER_CHARS+r']+[元圆块]',text))
    unit=money and bool(re.search(r'['+NUMBER_CHARS+r'][,，、]\s*[元圆块角分](?=['+NUMBER_CHARS+r']|[,，。.;；!?！？\s]|$)',text))
    arithmetic=sum(text.count(op) for op in '加减乘除')>=2 or any(s in text for s in ['不是','等于','计算','算式'])
    operator=arithmetic and bool(re.search(r'['+NUMBER_CHARS+r'][,，、]\s*[加减乘除]\s*[负+-]?['+NUMBER_CHARS+r']',text))
    return unit or operator

def comma_skeleton(text):
    # Commas between numbers/identifier pieces remain significant. In
    # particular, never equate a list "一，二" or "1,23" with "一二" / "123".
    protected=set(NUMBER_CHARS+'兩abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_')
    def protected_char(c):return bool(c) and (c in protected or c.isnumeric())
    result=[]
    for i,c in enumerate(text):
        if c in ',，、':
            left=text[:i].rstrip();right=text[i+1:].lstrip()
            if left.endswith(('.', '．')):left=left[:-1].rstrip()
            if right.startswith(('+','-','−','－','＋','负','負')):right=right[1:].lstrip()
            if right.startswith(('.', '．')):right=right[1:]
            if not (left and right and protected_char(left[-1]) and protected_char(right[0])):continue
        result.append(c)
    return ''.join(result)

def boundary_replay_choice(primary,original):
    if primary==original:return 'primary'
    if not split_quantity_boundary(original) and comma_skeleton(primary)==comma_skeleton(original):return 'original'
    return 'unconfirmed'

def output_complete(tokens,segments,duration,limit=8192):
    if not isinstance(tokens,int) or tokens<0 or tokens>=limit or not segments:return False
    previous=0.0
    for segment in segments:
        start=segment.get('start',-1);end=segment.get('end',-1)
        if not isinstance(start,(int,float)) or not isinstance(end,(int,float)):return False
        if abs(start-previous)>.05 or not start<=end<=duration+.05:return False
        previous=end
    return previous>=duration-.05

def main():
    if len(sys.argv)!=5:return 2
    try:parent=int(sys.argv[1])
    except ValueError:return 2
    model_path=Path(sys.argv[2]);gate_path=Path(sys.argv[3]);vad=Path(sys.argv[4])
    expected=Path(os.environ['ZIVOICE_VALIDATION_MODEL_ROOT']) if os.environ.get('ZIVOICE_VALIDATION_MODEL_ROOT') else Path.home()/'Library/Application Support/ZiVoice/Models/Qwen3-ASR-0.6B-8bit'
    if parent<=1 or os.getppid()!=parent or model_path.resolve()!=expected.resolve():return 2
    def monitor():
        while os.getppid()==parent:time.sleep(.25)
        os._exit(0)
    threading.Thread(target=monitor,daemon=True).start();sys.addaudithook(offline)
    gate=None
    try:
        allowed=set(MODEL_HASHES)|{'README.md'}
        for path in model_path.iterdir():
            if path.is_file() and path.suffix in {'.json','.safetensors','.npz','.py','.txt','.model','.jinja'} and path.name not in allowed:
                frame({'status':'error','code':'model_layout'});return 3
        for name,digest in MODEL_HASHES.items():
            h=hashlib.sha256()
            with open(model_path/name,'rb') as file:
                for data in iter(lambda:file.read(8*1024*1024),b''):h.update(data)
            if h.hexdigest()!=digest:frame({'status':'error','code':'model_integrity'});return 3
        for name in ['config.json','tokenizer_config.json']:
            if json.loads((model_path/name).read_text()).get('auto_map'):frame({'status':'error','code':'remote_code_refused'});return 3
        if vad.stat().st_size!=885098 or hashlib.sha256(vad.read_bytes()).hexdigest()!='2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987':frame({'status':'error','code':'vad_integrity'});return 3
        for name,version in [('mlx-audio','0.6.3'),('mlx','0.32.4'),('transformers','5.21.0')]:
            if importlib.metadata.version(name)!=version:frame({'status':'error','code':'dependency_version'});return 3
        gate=subprocess.Popen([str(gate_path),str(os.getpid()),'--vad-only',str(vad)],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,env={'HOME':str(Path.home()),'PATH':'/usr/bin:/bin','TMPDIR':os.environ.get('TMPDIR','/tmp')})
        ready=read_frame(gate.stdout)
        if ready.get('status')!='ready' or ready.get('mode')!='vad-only' or ready.get('version')!='1.9.1':frame({'status':'error','code':'vad_runtime'});return 3
        with contextlib.redirect_stdout(sys.stderr):
            import numpy as np
            import mlx.core as mx
            from transformers import AutoTokenizer,WhisperFeatureExtractor
            from mlx_audio.stt import load
            original_tokenizer=AutoTokenizer.from_pretrained;original_features=WhisperFeatureExtractor.from_pretrained
            def local_tokenizer(path,*args,**kwargs):
                if Path(path).resolve()!=model_path.resolve():raise ValueError('unexpected tokenizer path')
                kwargs.update(trust_remote_code=False,local_files_only=True)
                return original_tokenizer(path,*args,**kwargs)
            def local_features(path,*args,**kwargs):
                if Path(path).resolve()!=model_path.resolve():raise ValueError('unexpected feature path')
                kwargs.update(local_files_only=True)
                return original_features(path,*args,**kwargs)
            AutoTokenizer.from_pretrained=staticmethod(local_tokenizer);WhisperFeatureExtractor.from_pretrained=staticmethod(local_features)
            model=load(str(model_path),strict=True)
            # Compile first-use kernels with generated zero PCM, without a word
            # prompt, state/history entry or any emitted transcription.
            model.generate(np.zeros(16000,dtype=np.float32),language='Chinese',max_tokens=1,temperature=0,verbose=False)
        loaded='MLX-Audio 0.6.3 / '+type(model._model).__name__
        frame({'status':'ready','version':PROTOCOL,'modelType':loaded})
        while True:
            try:header=exact(sys.stdin.buffer,8)
            except EOFError:break
            count,options=struct.unpack('!II',header)
            if not 0<count<=16000*1800 or options>15:return 4
            language=options&3; numeric_context=bool(options&4)
            hotwords=read_hotwords(sys.stdin.buffer,options)
            if numeric_context:hotwords=list(dict.fromkeys(hotwords+['金额','实付','退款','转账','元','角','分','加','减','乘','除']))
            gate_header=struct.pack('!II',count,language)
            data=exact(sys.stdin.buffer,count*4);pcm=np.frombuffer(data,dtype='<f4')
            if not np.isfinite(pcm).all() or np.max(np.abs(pcm))>1.01:frame({'status':'error','code':'invalid_pcm'});continue
            started=time.monotonic();gate.stdin.write(gate_header+data);gate.stdin.flush();decision=read_frame(gate.stdout)
            if decision.get('status')=='no_speech':frame({'status':'no_speech'});continue
            if decision.get('status')!='speech':frame({'status':'error','code':'vad_runtime'});continue
            lang={0:None,1:'Chinese',2:'Japanese',3:'English'}[language]
            prefix_samples,profile=input_profile(language,numeric_context)
            asr_pcm=aligned_audio(pcm,prefix_samples,np)
            with contextlib.redirect_stdout(sys.stderr):
                result=model.generate(asr_pcm,language=lang,max_tokens=8192,temperature=0,verbose=False,chunk_duration=30,**({'hotwords':hotwords} if hotwords else {}))
            if not output_complete(result.generation_tokens,result.segments,len(asr_pcm)/16000):frame({'status':'error','code':'truncated'});continue
            text=result.text.strip()
            if not text:frame({'status':'no_speech'});continue
            attempts=1;selected_prefix=prefix_samples
            if prefix_samples and split_quantity_boundary(text):
                # Only the rare malformed quantity/operator boundary is replayed.
                # Keep baseline commas solely when every other character agrees;
                # conflicting numbers/negations never get a guessed winner.
                with contextlib.redirect_stdout(sys.stderr):
                    replay=model.generate(pcm,language=lang,max_tokens=8192,temperature=0,verbose=False,chunk_duration=30,**({'hotwords':hotwords} if hotwords else {}))
                if not output_complete(replay.generation_tokens,replay.segments,count/16000):frame({'status':'error','code':'truncated'});continue
                original=replay.text.strip();choice=boundary_replay_choice(text,original);attempts=2
                if choice=='unconfirmed':frame({'status':'error','code':'boundary_disagreement'});continue
                if choice=='original':text=original;selected_prefix=0
            frame({'status':'ok','text':text,'modelType':loaded,'inferenceMs':round((time.monotonic()-started)*1000),'vadMs':decision.get('vadMs'),'speechSegments':decision.get('speechSegments'),'audioPrefixSamples':prefix_samples,'selectedAudioPrefixSamples':selected_prefix,'asrAttempts':attempts,'recognitionProfile':profile})
        return 0
    except (EOFError,BrokenPipeError):return 0
    except Exception:
        try:frame({'status':'error','code':'runtime_error'})
        except Exception:pass
        return 3
    finally:
        if gate and gate.poll() is None:
            gate.terminate()
            try:gate.wait(timeout=1)
            except subprocess.TimeoutExpired:gate.kill();gate.wait()
if __name__=='__main__':raise SystemExit(main())
