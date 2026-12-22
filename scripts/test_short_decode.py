"""Exercise the short ASR path without audio, a model, or device access."""
from pathlib import Path
import runpy
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import patch


install = runpy.run_path(str(Path(__file__).resolve().parents[1] /
                             "native/qwen_asr_worker.py"))["install_short_decoder"]


class Qwen3ASRModel:
    def __init__(self):
        self.calls = []
        self._tokenizer = SimpleNamespace(decode=lambda t, skip_special_tokens: tuple(t))

    def _preprocess_audio(self, pcm):
        self.calls.append(("audio", len(pcm)))
        return "features", "mask", 17

    def _build_prompt(self, n, language, system_prompt):
        self.calls.append((n, language, system_prompt))

        class IDs:
            shape = (1, 23)

            def __getitem__(self, i):
                return ("prompt", i)

        return IDs()

    def _eos_token_ids(self):
        return {5, 7}

    def get_audio_features(self, features, mask):
        return features, mask

    def _build_inputs_embeds(self, ids, encoded):
        return [encoded]

    def _generate_single_chunk(self, audio, **options):
        return "original", len(audio), options


class ShortDecodeTests(unittest.TestCase):
    def setUp(self):
        self.inner = Qwen3ASRModel()
        self.options = dict(max_tokens=73, language="Chinese", system_prompt="local-example",
                            sampler=object(), logits_processors=[object()],
                            prefill_step_size=512, verbose=False)
        self.mx = SimpleNamespace(eval=lambda _: None)
        install(SimpleNamespace(_model=self.inner), self.mx)

    def run_short(self, seq, **overrides):
        def generate_step(**kwargs):
            self.kwargs = kwargs
            for token in seq:
                yield token, None

        stub = SimpleNamespace(generate_step=generate_step)
        with patch.dict(sys.modules, {"mlx_audio.lm.generate": stub}):
            return self.inner._generate_single_chunk(range(48000), **(self.options | overrides))

    def test_exact_features_and_options(self):
        self.assertEqual(self.run_short([1, 2, 7, 3]), ((1, 2), 23, 2))
        self.assertEqual(self.inner.calls, [("audio", 48000), (17, "Chinese", "local-example")])
        self.assertEqual(self.kwargs["prompt"], ("prompt", 0))
        self.assertEqual(self.kwargs["input_embeddings"], ("features", "mask"))
        self.assertIs(self.kwargs["model"], self.inner)
        for k in ("sampler", "logits_processors", "max_tokens", "prefill_step_size"):
            self.assertIs(self.kwargs[k], self.options[k])

    def test_next_utterance_does_not_inherit_tokens_or_hints(self):
        self.run_short([8, 5])
        self.assertEqual(self.run_short([6, 5], language=None, system_prompt=None), ((6,), 23, 1))
        self.assertEqual(self.inner.calls[-1], (17, None, None))

    def test_first_eos_and_budget(self):
        self.assertEqual(self.run_short([5, 2]), ((), 0, 0))
        self.assertEqual(self.run_short([1, 4], max_tokens=2), ((1, 4), 23, 2))
        self.assertEqual(self.kwargs["max_tokens"], 2)

    def test_other_paths(self):
        for n, verbose in [(48001, False), (8000, True)]:
            opts = self.options | dict(verbose=verbose)
            self.assertEqual(self.inner._generate_single_chunk(range(n), **opts),
                             ("original", n, opts))
        self.assertFalse(self.inner.calls)
        other = SimpleNamespace()
        install(SimpleNamespace(_model=other), self.mx)
        self.assertFalse(hasattr(other, "_generate_single_chunk"))

    def test_incomplete_decode_does_not_return_partial_result(self):
        def broken():
            yield 1
            raise RuntimeError("interrupted")
        with self.assertRaises(RuntimeError):
            self.run_short(broken())
        self.assertEqual(self.run_short([9, 7]), ((9,), 23, 1))


if __name__ == "__main__":
    unittest.main()
