"""ZiVoice-owned local ASR child. Anonymous pipes only; no microphone/network."""
from pathlib import Path
import select
import os,sys,struct,json,time,threading,subprocess,hashlib,contextlib,importlib.metadata,re,unicodedata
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
        chunk=file.read(min(count-len(data), 65536))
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

def glossary_echo_spans(text,hotwords,all_lists=False):
    """A list-shaped hint run is evidence for replay, never permission to delete."""
    normalize=lambda value:unicodedata.normalize('NFKC',value).casefold()
    words=set(normalize(w.strip()) for w in hotwords if w.strip())
    if len(words)<2 or not isinstance(text,str):return []
    text=normalize(text)
    pattern=re.compile('|'.join(re.escape(w) for w in sorted(words,key=lambda w:(-len(w),w))))
    separators=set(',;、|/ \t\r\n')
    terminal=separators|set('.。!?！？:：')
    def ascii_word(c):return c.isascii() and (c.isalnum() or c=='_')
    groups=[];group=[]
    for match in pattern.finditer(text):
        word=match.group()
        if (ascii_word(word[0]) and match.start()>0 and ascii_word(text[match.start()-1]) or
            ascii_word(word[-1]) and match.end()<len(text) and ascii_word(text[match.end()])):continue
        gap=text[group[-1].end():match.start()] if group else ''
        if group and not (gap and all(c in separators for c in gap)):
            groups.append(group);group=[]
        group.append(match)
    if group:groups.append(group)
    spans=[]
    for group in groups:
        distinct={m.group() for m in group}
        if len(distinct)<2:continue
        tail=text[group[-1].end():]
        # A silent chunk may put an isolated hesitation after a partial hint
        # list. It is still evidence for an independent replay, not deletion.
        tail_is_terminal=all(c in terminal for c in tail) or bool(re.fullmatch(
            r'[\s,;、|/.。!?！？:：]+(?:嗯|呃|啊|um|uh)[\s,;、|/.。!?！？:：]*',tail))
        if all_lists or distinct==words or tail_is_terminal:
            spans.append((group[0].start(),group[-1].end()))
    return spans

def glossary_echo(text,hotwords):
    return bool(glossary_echo_spans(text,hotwords))

def recovery_preserves_source(source,recovered,hotwords):
    # Compare the actual transcription, retaining case, leading decimal
    # points, signs, list delimiters and identifier punctuation. Do not
    # apply the glossary detector's normalized offsets to a different string.
    source=source.strip()
    recovered=recovered.strip()
    if source==recovered:return True
    if unicodedata.normalize('NFKC',source).casefold()!=source:return False
    # Only an isolated, sentence-separated terminal prompt list can be
    # omitted by a fresh decode. A verb followed by a list is ambiguous.
    spans=glossary_echo_spans(source,hotwords,all_lists=True)
    if len(spans)!=1 or glossary_echo_spans(recovered,hotwords,all_lists=True):return False
    lo,hi=spans[0]
    lead=source[:lo].rstrip()
    if not lead or lead[-1] not in '。！？' or not any(c.isalnum() for c in lead):return False
    tail=source[hi:].strip(' ，、,。！？')
    if tail not in ('','嗯','呃','啊','um','uh'):return False
    # The independently heard prefix must match literally; only the final
    # Chinese sentence marker before the prompt is optional.
    return recovered in (lead,lead[:-1].rstrip())

def chunk_ranges(audio,np):
    """Partition original samples once. Never decode an isolated subsecond tail."""
    sr=16000
    start=0
    while len(audio)-start>35*sr:
        # A quiet 100 ms interval near 30 s. Leave at least five seconds
        # for the last part, even when all samples near the cut are silent.
        lo=start+25*sr
        hi=min(start+35*sr,len(audio)-5*sr)
        samples=audio[lo:hi]
        half=sr//20
        energy=np.cumsum(np.r_[0.,np.square(samples,dtype=np.float64)])
        cut=lo+half+int(np.argmin(energy[2*half:]-energy[:-2*half]))
        yield start,cut
        start=cut
    if start<len(audio):
        yield start,len(audio)

def install_short_decoder(model, mx):
    # The pinned MLX-Audio 0.6.3 path computes features a second time just
    # to count prompt tokens. Keep the outer chunking, hotwords, sampling,
    # EOS, output validation and final per-chunk cache clear unchanged.
    inner = model._model
    if type(inner).__name__ != 'Qwen3ASRModel':
        return
    original = inner._generate_single_chunk

    def decode(audio_chunk, **options):
        if len(audio_chunk) > 3 * 16000 or options.get('verbose'):
            return original(audio_chunk, **options)
        from mlx_audio.lm.generate import generate_step
        features, mask, length = inner._preprocess_audio(audio_chunk)
        ids = inner._build_prompt(length, options['language'], options['system_prompt'])
        end = inner._eos_token_ids()
        encoded = inner.get_audio_features(features, mask)
        mx.eval(encoded)
        del features, mask
        embeddings = inner._build_inputs_embeds(ids, encoded)
        mx.eval(embeddings)
        del encoded
        tokens = []
        for token, _ in generate_step(prompt=ids[0], input_embeddings=embeddings[0],
                                      model=inner, max_tokens=options['max_tokens'],
                                      sampler=options['sampler'], logits_processors=options['logits_processors'],
                                      prefill_step_size=options['prefill_step_size']):
            value = int(token)
            if value in end:
                break
            tokens.append(value)
        text = inner._tokenizer.decode(tokens, skip_special_tokens=True)
        return text, ids.shape[1] if tokens else 0, len(tokens)

    object.__setattr__(inner, '_generate_single_chunk', decode)


def recognize_pcm(model,pcm,language,numeric_context,hotwords,np,voice_check=None):
    prefix,profile=input_profile(language,numeric_context)
    aligned=aligned_audio(pcm,prefix,np)
    lang={0:None,1:'Chinese',2:'Japanese',3:'English'}[language]
    attempts=0
    hinted=False
    def generate(audio,hints):
        from types import SimpleNamespace
        nonlocal attempts,hinted
        attempts+=1
        parts=[]
        remaining=8192
        for start,end in chunk_ranges(audio,np):
            section=audio[start:end]
            # The full clip has already passed VAD. On a long clip recheck
            # each section before prompting; never trim quiet speech.
            words=hints if len(pcm)>=16000 and end-start>=16000 else ()
            multi=start>0 or end<len(audio)
            speech=bool(np.any(section)) and (not multi or voice_check is None or voice_check(section))
            if not speech:words=()
            hinted=hinted or bool(words)
            with contextlib.redirect_stdout(sys.stderr):
                piece=model.generate(section,language=lang,max_tokens=remaining,temperature=0,verbose=False,
                                     chunk_duration=36,hotwords=list(words),system_prompt=None)
            if not output_complete(piece.generation_tokens,piece.segments,len(section)/16000,remaining):
                return None,{'status':'error','code':'truncated'}
            if not isinstance(piece.text,str):return None,{'status':'error','code':'runtime_error'}
            if multi and speech and not piece.text.strip():
                return None,{'status':'error','code':'truncated'}
            remaining-=piece.generation_tokens
            parts.append(piece)
        if not parts:return None,{'status':'no_speech'}
        return SimpleNamespace(text=' '.join(p.text for p in parts),
            segments=[seg for p in parts for seg in p.segments]),None
    def echoed(result,hints):
        return bool(hints) and hinted and (glossary_echo(result.text,hints) or
            any(glossary_echo(s.get('text',''),hints) for s in result.segments))
    def round_once(hints):
        result,error=generate(aligned,hints)
        if error:return error
        if echoed(result,hints):return {'echo':True,'anchors':[result.text]}
        text=result.text.strip()
        if not text:return {'status':'no_speech'}
        selected=prefix;round_attempts=1
        if prefix and split_quantity_boundary(text):
            replay,error=generate(pcm,hints)
            if error:return error
            if echoed(replay,hints):return {'echo':True,'anchors':[text,replay.text]}
            original=replay.text.strip()
            if not original:return {'status':'error','code':'boundary_disagreement'}
            choice=boundary_replay_choice(text,original);round_attempts=2
            if choice=='unconfirmed':return {'status':'error','code':'boundary_disagreement'}
            if choice=='original':text=original;selected=0
        return {'status':'ok','text':text,'selectedAudioPrefixSamples':selected,
                'selectedRoundAttempts':round_attempts}
    try:
        reply=round_once(hotwords)
    except Exception:
        return {'status':'error','code':'runtime_error'}
    recovered=bool(reply.get('echo'))
    if recovered:
        anchors=reply['anchors']
        # Fresh decoder inputs, identical audio. Even a genuine spoken list is
        # allowed when the independent no-hints inference hears it again.
        # A disputed recognition is for human review only. Do not send
        # the suspect text downstream as an ordinary successful transcript.
        try:reply=round_once(())
        except Exception:reply={'status':'error','code':'runtime_error'}
        reason=None
        if reply.get('status')!='ok':
            reason=reply.get('code',reply.get('status','runtime_error'))
        elif any(not recovery_preserves_source(a,reply['text'],hotwords) for a in anchors):
            reason='source_changed'
        if reason:
            original=anchors[-1].strip()
            if reason=='source_changed':
                original=next(a.strip() for a in anchors if not recovery_preserves_source(a,reply['text'],hotwords))
            if not original:return {'status':'error','code':'glossary_recovery_failed'}
            return dict(status='review',text=reply['text'] if reason=='source_changed' else original,
                        hintedText=original,reviewReason=reason,asrAttempts=attempts,
                        recognitionProfile=profile,audioPrefixSamples=prefix)
    if reply.get('status')=='ok':
        reply.update(audioPrefixSamples=prefix,asrAttempts=attempts,
                     glossaryRecovery=recovered,recognitionProfile=profile)
    return reply

IDLE_CACHE_SECONDS = 60.0

def idle_header(stream, clear_cache, wait=select.select):
    # One wait per response on the inference thread. The next frame wins
    # over cleanup. Read the pipe unbuffered so no prefetched header is hidden.
    try:
        ready, _, _ = wait([stream], [], [], IDLE_CACHE_SECONDS)
        if not ready:
            clear_cache()
    except Exception:
        # Optional maintenance must never turn into a failed transcription.
        pass
    return exact(stream,8)

def process_frame(stream, count, options, model, gate, np, loaded):
    # Keep PCM and per-utterance hints scoped to one request, even on silence.
    language=options&3; numeric_context=bool(options&4)
    hotwords=read_hotwords(stream,options)
    if numeric_context:hotwords=list(dict.fromkeys(hotwords+['金额','实付','退款','转账','元','角','分','加','减','乘','除']))
    gate_header=struct.pack('!II',count,language)
    data=exact(stream,count*4);pcm=np.frombuffer(data,dtype='<f4')
    if not np.isfinite(pcm).all() or np.max(np.abs(pcm))>1.01:return {'status':'error','code':'invalid_pcm'}
    started=time.monotonic();gate.stdin.write(gate_header);gate.stdin.write(data);gate.stdin.flush();decision=read_frame(gate.stdout)
    if decision.get('status')=='no_speech':return {'status':'no_speech'}
    if decision.get('status')!='speech':return {'status':'error','code':'vad_runtime'}
    def has_voice(section):
        gate.stdin.write(struct.pack('!II',len(section),language))
        gate.stdin.write(section.tobytes())
        gate.stdin.flush()
        verdict=read_frame(gate.stdout).get('status')
        if verdict not in ('speech','no_speech'):raise RuntimeError('vad_runtime')
        return verdict=='speech'
    reply=recognize_pcm(model,pcm,language,numeric_context,hotwords,np,has_voice)
    if reply.get('status')=='ok':
        reply.update(modelType=loaded,inferenceMs=round((time.monotonic()-started)*1000),
                     vadMs=decision.get('vadMs'),speechSegments=decision.get('speechSegments'))
    return reply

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
        install_short_decoder(model, mx)
        loaded='MLX-Audio 0.6.3 / '+type(model._model).__name__
        frame({'status':'ready','version':PROTOCOL,'modelType':loaded})
        stream=sys.stdin.buffer.raw
        while True:
            try:header=idle_header(stream,lambda: mx.clear_cache())
            except EOFError:break
            count,options=struct.unpack('!II',header)
            if not 0<count<=16000*1800 or options>15:return 4
            reply=process_frame(stream,count,options,model,gate,np,loaded)
            frame(reply)
            # A content disagreement or token limit is not a broken runtime.
            # Keep it ready for the next user action; retire only real faults.
            if reply.get('code')=='runtime_error':return 3
            del reply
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
