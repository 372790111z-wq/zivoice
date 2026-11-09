"""Lossless inference framing and untouched-language contracts; no model/network needed."""
from pathlib import Path
import runpy,json,hashlib,sys
import numpy as np
r=Path(__file__).resolve().parents[1];worker=runpy.run_path(str(r/'native/qwen_asr_worker.py'))
assert worker['PROTOCOL']=='qwen3-asr-mlx-0.6.3-v4'
rng=np.random.default_rng(20261103);cases=0
for length in [1,79,80,81,159,160,161,7999,8000,15999,16000,16001,319999,320000]:
 for strided in [False,True]:
  storage=rng.uniform(-.8,.8,length*(2 if strided else 1)).astype('<f4');x=storage[::2] if strided else storage
  original=x.copy();x.flags.writeable=False
  for language in range(4):
   for numeric in [False,True]:
    prefix,profile=worker['input_profile'](language,numeric)
    y=worker['aligned_audio'](x,prefix,np)
    assert y.dtype==np.float32 and len(y)==len(x)+prefix and np.array_equal(y[prefix:],original)
    assert np.array_equal(x,original) and (prefix==0 or np.array_equal(y[:prefix],np.zeros(prefix,dtype=np.float32)))
    if numeric:assert prefix==0 and 'diagnostic' in profile
    elif language==1:assert prefix==80 and 'half-hop' in profile
    else:assert prefix==0 and 'half-hop' not in profile and y is x
    cases+=1
try:worker['aligned_audio'](np.zeros(3,dtype=np.float32),81,np);raise AssertionError('Unexpected arbitrary offset accepted')
except ValueError:pass
# Existing completeness rejects omitted tail, fabricated starts and token limit.
assert worker['output_complete'](1,[{'start':0,'end':10.005}],10.005)
assert not worker['output_complete'](1,[{'start':.08,'end':10.005}],10.005)
assert not worker['output_complete'](8192,[{'start':0,'end':10.005}],10.005)
assert not worker['output_complete'](1,[{'start':0,'end':9.9}],10.005)
print(json.dumps({'losslessAndLanguageContractCases':cases,'arbitraryOffsetRejected':True,'completenessChecks':4,'writesAudio':False,'network':False}))
# A replay can restore only commas; changes to words, values, operators,
# identifier separators or any other punctuation remain unconfirmed.
split=worker['split_quantity_boundary'];choose=worker['boundary_replay_choice']
assert split('请不要转账，金额是九元四，角六分。')
assert split('十三加十九不是十三，减十九。')
assert not split('周四，减少预算。')
assert not split('金额是四，分别交给两个人。')
assert choose('十三加十九不是十三，减十九。','十三加十九，不是十三减十九。')=='original'
assert choose('请不要转账，金额是九元四，角六分。','请不要转账，金额是九元四角六分。')=='original'
assert choose('请不要转账，金额是九元四，角六分。','请转账，金额是九元四角六分。')=='unconfirmed'
assert choose('十三加十九不是十三，减十九。','十三减十九，不是十三减十九。')=='unconfirmed'
assert choose('金额是九元四，角六分。','金额是九元四角五分。')=='unconfirmed'
assert choose('金额一，二元四，角六分。','金额一二元四角六分。')=='unconfirmed'
assert choose('金额1,23元四，角六分。','金额123元四角六分。')=='unconfirmed'
assert choose('金额1,-2元四，角六分。','金额1-2元四角六分。')=='unconfirmed'
assert choose('编号A,B，金额四，角六分。','编号AB，金额四角六分。')=='unconfirmed'
assert choose('金额四，角六分。','金额四，角六分。')=='primary'
print(json.dumps({'boundaryReplayChecks':14,'wordNumberNegationAndListChangesRejected':True}))
for left,right in [('1, -2','1 -2'),('1, −2','1 −2'),('1，負二','1負二'),('1，.2','1.2'),('１，２','１２'),('壹，贰','壹贰')]:
 assert choose('金额'+left+'元四，角六分。','金额'+right+'元四角六分。')=='unconfirmed'
print(json.dumps({'signedDecimalUnicodeListChecks':6}))

# New glossary framing consumes only its own bytes; PCM remains byte-identical.
import io,struct
words=['智擎启悟','ZiVoice'];payload=json.dumps(words,ensure_ascii=False).encode();pcm=b'\x00\x00\x00\x00'*4
stream=io.BytesIO(struct.pack('!I',len(payload))+payload+pcm)
assert worker['read_hotwords'](stream,8)==words and stream.read()==pcm
stream=io.BytesIO(pcm);assert worker['read_hotwords'](stream,0)==[] and stream.read()==pcm
for invalid in [['x']*65,['x'*41],['bad\nword'],[False],{'term':'x'},['x'*40]*21]:
    data=json.dumps(invalid).encode()
    try:worker['read_hotwords'](io.BytesIO(struct.pack('!I',len(data))+data),8);raise AssertionError('invalid glossary accepted')
    except ValueError:pass
print(json.dumps({'glossaryFrameChecks':8,'unchangedPCM':True}))
