import array
import copy
import importlib.util
import math
import os
from pathlib import Path
import struct
import unittest

spec=importlib.util.spec_from_file_location('asr_probe',Path(__file__).with_name('asr_probe.py'))
p=importlib.util.module_from_spec(spec); spec.loader.exec_module(p)

class Boundaries(unittest.TestCase):
    def test_pcm_preserves_all_samples(self):
        data=array.array('f',[0,.2,-.7,.9]).tobytes()
        output,scale=p.pcm_for_asr(data)
        self.assertEqual(output,data); self.assertEqual(scale,1)
    def test_one_fixed_scale_preserves_sign_and_length(self):
        data=array.array('f',[0,1.2,-.6,.3]).tobytes()
        output,scale=p.pcm_for_asr(data); result=array.array('f'); result.frombytes(output)
        self.assertEqual(len(output),len(data)); self.assertAlmostEqual(result[1],1)
        self.assertAlmostEqual(result[2],-.5); self.assertAlmostEqual(scale,1/1.2,places=6)
    def test_invalid_audio(self):
        for data in [b'',b'a',array.array('f',[math.nan]).tobytes(),array.array('f',[math.inf]).tobytes(),array.array('f',[5]).tobytes(),b'\0'*(320001*4)]:
            with self.assertRaises(ValueError):p.pcm_for_asr(data)
    def test_pipe_partial_eof(self):
        r,w=os.pipe()
        try:
            os.write(w,b'12');os.close(w);w=None
            with self.assertRaises(EOFError):p.exact(r,3,.1)
        finally:
            os.close(r)
            if w is not None:os.close(w)
    def test_pipe_timeout(self):
        r,w=os.pipe()
        try:
            with self.assertRaises(TimeoutError):p.exact(r,1,.01)
        finally:os.close(r);os.close(w)
    def test_reply_length_bound(self):
        for n in [0,1048577]:
            r,w=os.pipe()
            try:
                os.write(w,struct.pack('!I',n))
                with self.assertRaises(ValueError):p.reply(r,.1)
            finally:os.close(r);os.close(w)
    def test_valid_framed_reply(self):
        r,w=os.pipe()
        try:
            raw=b'{"status":"ready"}';os.write(w,struct.pack('!I',len(raw))+raw)
            self.assertEqual(p.reply(r,.1),{'status':'ready'})
        finally:os.close(r);os.close(w)
    def proof(self):
        return {'status':'ok','source':'不要转账123.45元','text':'不要转账123.45元。',
                'refinement':{'level':'natural','status':'success'},
                'run':{'provider':'local','status':'success','reportedModel':'zivoice-qwen2.5-1.5b-q4km'}}
    def test_refinement_success_needs_actual_evidence(self):
        data=self.proof();p.validate_refinement(data,data['source'])
        for key in ('source','text','refinement','run'):
            with self.subTest(key=key),self.assertRaises(ValueError):
                broken=copy.deepcopy(data);broken.pop(key);p.validate_refinement(broken,data['source'])
    def test_refinement_rejects_wrong_source_or_model(self):
        for section,key,value in [(None,'source','请转账123.45元'),(None,'text',''),
                ('run','provider','remote'),('run','reportedModel','other'),('run','status','failed'),
                ('refinement','level','written'),('refinement','status','rejected_raw')]:
            with self.subTest(key=key),self.assertRaises(ValueError):
                data=self.proof();(data[section] if section else data)[key]=value
                p.validate_refinement(data,'不要转账123.45元')
    def test_protected_raw_is_distinct_from_success(self):
        data=self.proof();data['status']='protected_raw';data['refinement']['status']='rejected_raw'
        data['text']=data['source'];p.validate_refinement(data,data['source'])
        data['text']='请转账123.45元'
        with self.assertRaises(ValueError):p.validate_refinement(data,data['source'])
    def test_invalid_source_never_sent(self):
        for source in ('',None,'中'*3001,'a'*12001):
            with self.subTest(source_type=type(source).__name__),self.assertRaises(ValueError):p.refine(None,source)

if __name__=='__main__':unittest.main()
