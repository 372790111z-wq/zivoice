#!/usr/bin/env python3
"""Owned offline ASR process + BLE probe. Audio crosses anonymous pipes only."""
import argparse
import array
import json
import math
import os
from pathlib import Path
import queue
import select
import signal
import struct
import subprocess
import sys
import threading
import time
import uuid

ROOT = Path(__file__).resolve().parents[2]
APP = Path.home() / 'Applications/ZiVoice.app/Contents'
SUPPORT = Path.home() / 'Library/Application Support/ZiVoice'
MAX_SAMPLES = 320000
TEXT_WORKER = ROOT/'build/soundcore-complete-pipeline/ProbeRefinement.app/Contents/MacOS/ProbeRefinement'

def emit(event, **data):
    print(json.dumps(dict(event=event, monotonic_s=time.monotonic(), **data), ensure_ascii=False), flush=True)

def exact(fd, count, timeout=30):
    end = time.monotonic() + timeout
    value = bytearray()
    while len(value) < count:
        left = end - time.monotonic()
        if left <= 0 or not select.select([fd], [], [], left)[0]:
            raise TimeoutError('pipe timeout')
        part = os.read(fd, count - len(value))
        if not part:
            raise EOFError('pipe closed early')
        value.extend(part)
    return bytes(value)

def reply(fd, timeout=30):
    n = struct.unpack('!I', exact(fd, 4, timeout))[0]
    if not 0 < n <= 1048576:
        raise ValueError('response limit')
    return json.loads(exact(fd, n, timeout))

def pcm_for_asr(data):
    if not data or len(data) % 4 or len(data) // 4 > MAX_SAMPLES:
        raise ValueError('PCM size')
    samples = array.array('f'); samples.frombytes(data)
    if sys.byteorder != 'little': samples.byteswap()
    if not all(math.isfinite(x) for x in samples): raise ValueError('PCM nonfinite')
    peak = max(map(abs, samples))
    if peak > 4: raise ValueError('PCM excessive peak')
    # Fixed whole-clip headroom normalization only if float Opus overshoots unity.
    # No AGC, no silence trimming, no content-dependent edits or answer prompting.
    scale = 1 / peak if peak > 1 else 1
    if scale != 1: samples = array.array('f', (x * scale for x in samples))
    if sys.byteorder != 'little': samples.byteswap()
    return samples.tobytes(), scale

def stop_owned(process):
    if process is not None and process.poll() is None:
        try: os.killpg(process.pid, signal.SIGTERM)
        except ProcessLookupError: return
        try: process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL); process.wait(timeout=2)

def refine(worker, source):
    if not isinstance(source,str) or not source.strip() or len(source)>3000 or len(source.encode('utf-8'))>12000:
        raise ValueError('refinement source size')
    payload=json.dumps({'text':source},ensure_ascii=False).encode('utf-8')
    if len(payload)>16384: raise ValueError('refinement frame limit')
    worker.stdin.write(struct.pack('!I',len(payload))+payload); worker.stdin.flush()
    result=reply(worker.stdout.fileno(),45)
    validate_refinement(result,source)
    return result

def validate_refinement(result,source):
    if not isinstance(result,dict) or result.get('status') not in ('ok','protected_raw'):
        raise ValueError('complete refinement failed')
    if result.get('source')!=source or not isinstance(result.get('text'),str) or not result['text'].strip():
        raise ValueError('refinement source/output mismatch')
    evidence=result.get('refinement',{});run=result.get('run',{})
    if (evidence.get('level')!='natural' or run.get('provider')!='local' or run.get('status')!='success'
        or run.get('reportedModel')!='zivoice-qwen2.5-1.5b-q4km'):
        raise ValueError('refinement proof missing')
    if result['status']=='ok' and evidence.get('status')!='success': raise ValueError('false refinement success')
    if result['status']=='protected_raw' and (evidence.get('status')!='rejected_raw' or result['text']!=source):
        raise ValueError('invalid protection fallback')

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--device', type=uuid.UUID)
    parser.add_argument('--warm-only', action='store_true')
    parser.add_argument('--refine',action='store_true',help='Prewarm full local natural refinement and chain after verified ASR')
    args = parser.parse_args()
    if not args.warm_only and args.device is None: parser.error('explicit device required')
    env = dict(HOME=str(Path.home()), PATH='/usr/bin:/bin', TMPDIR=os.environ.get('TMPDIR','/tmp'),
               HF_HOME=str(ROOT/'build/soundcore-prefix-fast/hf-cache'), HF_HUB_OFFLINE='1',
               TRANSFORMERS_OFFLINE='1', HF_HUB_DISABLE_TELEMETRY='1', DO_NOT_TRACK='1',
               TOKENIZERS_PARALLELISM='false', PYTHONDONTWRITEBYTECODE='1')
    worker = probe = text_worker = None
    pcm_read = pcm_write = None
    watchdog = None
    try:
        start = time.monotonic()
        worker = subprocess.Popen([str(APP/'Resources/Python/bin/python3.12'), '-I','-B','-u',
            str(APP/'Resources/qwen_asr_worker.py'), str(os.getpid()),
            str(SUPPORT/'Models/Qwen3-ASR-0.6B-8bit'), str(APP/'MacOS/zivoice-asr-worker'),
            str(SUPPORT/'Models/ggml-silero-v6.2.0.bin')],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            env=env, start_new_session=True)
        ready = reply(worker.stdout.fileno(), 45)
        if ready.get('status') != 'ready' or ready.get('version') != 'qwen3-asr-mlx-0.6.3-v4':
            raise RuntimeError('ASR not ready: ' + str(ready.get('code','protocol')))
        emit('asr_ready', cold_start_s=time.monotonic()-start, backend='existing local Qwen3 0.6B', audio_saved=False)
        if args.refine:
            start=time.monotonic()
            text_worker=subprocess.Popen([str(TEXT_WORKER),'--worker-parent',str(os.getpid())],
                stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,env=env,start_new_session=True)
            ready=reply(text_worker.stdout.fileno(),55)
            if ready.get('status')!='ready' or ready.get('protocol')!='ble-natural-v1' or ready.get('level')!='natural':
                raise RuntimeError('complete local refinement not ready')
            emit('refinement_ready',cold_start_s=time.monotonic()-start,level='natural',complete_refinement=True)
        if args.warm_only: return 0
        pcm_read, pcm_write = os.pipe()
        received = queue.Queue(maxsize=1)
        def drain_pcm():
            try:
                count = struct.unpack('!I', exact(pcm_read,4,240))[0]
                if not 0 < count <= MAX_SAMPLES: raise ValueError('audio count limit')
                audio = exact(pcm_read,count*4,10)
                if exact_eof(pcm_read, 10) is not True: raise ValueError('extra PCM')
                received.put(audio)
            except Exception as e: received.put(e)
        reader = threading.Thread(target=drain_pcm,daemon=True); reader.start()
        probe_env = dict(env, PROBE_PCM_FD=str(pcm_write))
        probe = subprocess.Popen([str(ROOT/'build/soundcore-prefix-fast/SoundcoreBLEProbe.app/Contents/MacOS/SoundcoreBLEProbe'),
            'prefix','--device',str(args.device).upper()], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            env=probe_env, pass_fds=(pcm_write,), start_new_session=True, text=True)
        os.close(pcm_write); pcm_write=None
        watchdog=threading.Timer(240,lambda:stop_owned(probe)); watchdog.start()
        summary=None; summary_received_at=None; stop_received_at=None
        for line in probe.stdout:
            event=json.loads(line)
            if event.get('event')=='recording_state_event' and event.get('value')==0 and stop_received_at is None:
                stop_received_at=time.monotonic()
            if event.get('event')=='summary': summary=event; summary_received_at=time.monotonic()
            print(line,end='',flush=True)
        probe.wait(timeout=5); watchdog.cancel()
        if probe.returncode != 0 or not summary or not summary.get('recovery_complete') or not summary.get('full_audio_proven'):
            raise RuntimeError('recovery unverified; ASR not run')
        data=received.get(timeout=10)
        if isinstance(data,Exception): raise data
        data,scale=pcm_for_asr(data)
        if len(data)//4 != summary['recovered_samples_16k']: raise ValueError('audio summary mismatch')
        start=time.monotonic()
        # language=1: exact existing Chinese profile, no expected text/hotwords.
        worker.stdin.write(struct.pack('!II',len(data)//4,1)+data); worker.stdin.flush()
        result=reply(worker.stdout.fileno(),45)
        elapsed=time.monotonic()-start
        emit('asr_result', result=result, asr_wall_s=elapsed, whole_clip_scale=scale,
             stop_to_result_s=time.monotonic()-summary_received_at+
                summary.get('stop_to_verified_pcm_seconds',0),
             audio_saved=False, complete_refinement=False, automatic_input=False)
        if args.refine:
            if result.get('status')!='ok' or stop_received_at is None:
                raise RuntimeError('ASR or physical stop missing; refinement not run')
            start=time.monotonic()
            final=refine(text_worker,result.get('text'))
            emit('pipeline_result',result=final,refinement_wall_s=time.monotonic()-start,
                 stop_received_to_final_s=time.monotonic()-stop_received_at,
                 complete_refinement=True,automatic_input=False,audio_saved=False,
                 success=final['status']=='ok')
            return 0 if final['status']=='ok' else 2
        return 0 if result.get('status')=='ok' else 2
    except Exception as e:
        emit('probe_error', reason=str(e)); return 2
    finally:
        if watchdog is not None: watchdog.cancel()
        stop_owned(probe); stop_owned(worker); stop_owned(text_worker)
        for fd in (pcm_read,pcm_write):
            if fd is not None:
                try: os.close(fd)
                except OSError: pass

def exact_eof(fd,timeout):
    if not select.select([fd],[],[],timeout)[0]: raise TimeoutError('PCM EOF timeout')
    return os.read(fd,1)==b''

if __name__=='__main__': raise SystemExit(main())
