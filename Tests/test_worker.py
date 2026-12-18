"""Standard-library fixtures only. Never import the real MLX runtime."""
from contextlib import contextmanager
import hashlib
import io
import json
from pathlib import Path
import re
import struct
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock
import wave

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tests"))
from mock_worker import FakeModel, Samples, worker


def message(data):
    return struct.pack(">I", len(data)) + data


@contextmanager
def fake_snapshot():
    # Tiny, synthetic byte sequences with a fixture-only manifest.
    with tempfile.TemporaryDirectory(dir=ROOT / ".build") as scratch:
        root = Path(scratch)
        (root / "speech_tokenizer").mkdir()
        config = dict(model_type="qwen3_tts", tts_model_size="1b7", tts_model_type="custom_voice",
                      quantization={"bits": 6}, talker_config={"spk_id": {"serena": 3066}})
        manifest = {"assets": ["config.json", "tokenizer_config.json"], "weights": {}}
        (root / "config.json").write_text(json.dumps(config))
        (root / "tokenizer_config.json").write_text("{}")
        for name in ["dummy.bin", "speech_tokenizer/dummy.bin"]:
            (root / name).write_bytes(b"test")
            manifest["weights"][name] = {"bytes": 4, "sha256": hashlib.sha256(b"test").hexdigest()}
        yield root, manifest


class Checks(unittest.TestCase):
    def test_lock(self):
        lines = (ROOT / "Qwen/requirements.lock").read_text().splitlines()
        files, total = {}, 0
        for n, line in enumerate(lines):
            if not line or line.startswith(("#", "--")):
                continue
            match = re.fullmatch(r"([a-z0-9-]+)==([0-9.]+) --hash=sha256:([0-9a-f]{64})", line)
            self.assertIsNotNone(match)
            name, version, digest = match.groups()
            self.assertNotIn(name, files)
            label, filename, size = lines[n - 1].split()
            self.assertEqual(label, "#")
            self.assertTrue(filename.startswith(name.replace("-", "_") + "-" + version + "-"))
            self.assertRegex(filename, r"-(any|macosx_.+(?:arm64|universal2))\.whl$")
            total += int(size)
            files[name] = version
        self.assertEqual((len(files), total), (43, 107_516_156))
        self.assertEqual(files["mlx-audio"], "0.6.12")
        self.assertEqual(files["mlx"], files["mlx-metal"])
        self.assertEqual(files["tokenizers"], "0.23.3")
        manifest = json.loads((ROOT / "Qwen/model.json").read_bytes())
        self.assertEqual(len(manifest["assets"]), 10)
        self.assertRegex(manifest["revision"], "^[a-f0-9]{40}$")
        self.assertEqual(sum(i["bytes"] for i in manifest["weights"].values()), 2_691_560_967)
        for weight in manifest["weights"].values():
            self.assertRegex(weight["sha256"], "^[a-f0-9]{64}$")

    def test_missing_bad_hash_extra_code_and_link(self):
        with fake_snapshot() as (root, manifest):
            worker.verify_model(root, manifest)
            for path, blob in [("dummy.bin", b"fake"), ("speech_tokenizer/dummy.bin", b"xx"),
                               ("config.json", b"{}"), ("tokenizer_config.json", b'{"auto_map":{"a":"b"}}')]:
                old = (root / path).read_bytes()
                (root / path).write_bytes(blob)
                with self.assertRaises((ValueError, KeyError)):
                    worker.verify_model(root, manifest)
                (root / path).write_bytes(old)
            (root / "untrusted.py").write_bytes(b"# fixture")
            with self.assertRaises(ValueError):
                worker.verify_model(root, manifest)
            (root / "untrusted.py").unlink()
            (root / "dummy.bin").unlink()
            with self.assertRaises(ValueError):
                worker.verify_model(root, manifest)
            (root / "dummy.bin").symlink_to(root / "speech_tokenizer/dummy.bin")
            with self.assertRaises(ValueError):
                worker.verify_model(root, manifest)

    def test_reject_other_quantization_and_voice(self):
        with fake_snapshot() as (root, manifest):
            config = json.loads((root / "config.json").read_bytes())
            for key, value in [("quantization", {"bits": 4}), ("tts_model_type", "base"),
                               ("talker_config", {"spk_id": {"someone": 123}})]:
                (root / "config.json").write_text(json.dumps({**config, key: value}))
                with self.assertRaises(ValueError):
                    worker.verify_model(root, manifest)

    def test_no_network_hook(self):
        for event in ("socket.connect", "socket.bind", "socket.getaddrinfo", "os.exec", "subprocess.Popen"):
            with self.assertRaises(PermissionError):
                worker.disallow_network(event, ())

    def test_unprotected_start_refused_without_reading_text(self):
        stream = io.BytesIO()
        with mock.patch.object(worker, "load_voice") as load:
            self.assertEqual(worker.main(stream), 1)
            self.assertEqual(stream.getvalue(), b"SAFE")
            load.assert_not_called()

    def test_missing_packages(self):
        with tempfile.TemporaryDirectory(dir=ROOT / ".build") as scratch:
            with self.assertRaises(RuntimeError):
                worker.packages(Path(scratch))

    def test_version_check_before_import(self):
        # Only mocked distribution metadata. The directory has no installed packages.
        pins = re.findall(r"^([a-z0-9-]+)==([0-9.]+) ", (ROOT / "Qwen/requirements.lock").read_text(), re.M)
        records = [SimpleNamespace(metadata={"Name": k.replace("-", "_")}, version=v) for k, v in pins]
        with tempfile.TemporaryDirectory(dir=ROOT / ".build") as scratch, \
                mock.patch.object(sys, "version_info", (3, 11, 16)), \
                mock.patch.object(sys, "path", list(sys.path)), \
                mock.patch.object(worker.metadata, "distributions", return_value=records):
            root = Path(scratch).resolve()
            site = root / "venv/lib/python3.11/site-packages"
            site.mkdir(parents=True)
            worker.packages(root)
            self.assertEqual(sys.path.pop(), str(site))
            records[0].version = "0.0.0"
            with self.assertRaises(RuntimeError):
                worker.packages(root)
            self.assertNotIn(str(site), sys.path)

    def test_loader_contract(self):
        loader = mock.Mock()
        model = SimpleNamespace(tokenizer=True, speech_tokenizer=True, sample_rate=24000,
                                get_supported_speakers=lambda: ["serena"],
                                get_supported_languages=lambda: ["Auto", "Chinese", "English"])
        loader.return_value = model
        core = mock.Mock()
        with mock.patch.dict(sys.modules, {"mlx_audio.tts.utils": SimpleNamespace(load_model=loader),
                                           "mlx": SimpleNamespace(core=core), "mlx.core": core}):
            self.assertIs(worker.load_voice(ROOT), model)
            core.set_cache_limit.assert_called_once_with(256 * 1024 * 1024)
            loader.assert_called_once_with(ROOT, lazy=False, strict=True)
            with mock.patch.object(model, "get_supported_languages", return_value=["auto", "chinese"]):
                with self.assertRaises(RuntimeError):
                    worker.load_voice(ROOT)
            model.speech_tokenizer = None
            with self.assertRaises(RuntimeError):
                worker.load_voice(ROOT)

    def test_protocol_and_wav(self):
        inputs = ["您好。", "第一行\n第二行。"]
        channel, model = io.BytesIO(), FakeModel()
        source = io.BytesIO(b"".join(message(t.encode()) for t in inputs))
        self.assertEqual(worker.serve(model, source, channel), 0)
        self.assertEqual(model.calls, inputs)
        channel.seek(0)
        self.assertEqual(channel.read(4), b"SV01")
        for length in (2400, 4800):
            n, = struct.unpack(">I", channel.read(4))
            with wave.open(io.BytesIO(channel.read(n)), "rb") as audio:
                self.assertEqual(audio.getparams()[:4], (1, 2, 24000, length))
                self.assertEqual(audio.readframes(1), struct.pack("<h", 4096))
                audio.setpos(length - 400)
                self.assertEqual(audio.readframes(1), struct.pack("<h", 16384))
        self.assertFalse(channel.read())

    def bootstrap(self, model, flags, request=b""):
        source = io.BytesIO(request)
        target = io.BytesIO()
        with mock.patch.object(worker, "require_isolation"), mock.patch.object(sys, "addaudithook"), \
                mock.patch.object(worker, "verify_model"), mock.patch.object(worker, "packages"), \
                mock.patch.object(worker, "load_voice", return_value=model), \
                mock.patch.object(sys, "argv", ["worker.py", str(ROOT)] + flags), \
                mock.patch.object(sys, "stdin", SimpleNamespace(buffer=source)):
            status = worker.main(target)
        return status, target.getvalue(), source.tell()

    def test_prewarm_does_not_emit_audio(self):
        model = FakeModel()
        self.assertEqual(self.bootstrap(model, ["--prewarm"]), (0, b"SV01", 0))
        self.assertEqual((model.warmups, model.calls), (1, []))
        self.assertIn(worker.WARMUP_TEXT, (ROOT / "Sources/Speech.swift").read_text())
        model = FakeModel()
        self.assertEqual(self.bootstrap(model, []), (0, b"SV01", 0))
        self.assertEqual((model.warmups, model.calls), (0, []))

    def test_prewarm_failure_never_reads_a_request(self):
        for samples in [Samples(0), Samples(24000, 0), Samples(24002), Samples(23040, float("nan"))]:
            part = SimpleNamespace(sample_rate=24000, audio=samples)
            model = SimpleNamespace(generate_custom_voice=lambda **kw: [part])
            self.assertEqual(self.bootstrap(model, ["--prewarm"], message("测试".encode())),
                             (1, b"FAIL", 0))
        self.assertEqual(self.bootstrap(FakeModel(), ["--prewarm", "unknown"]), (1, b"FAIL", 0))

    def test_prewarm_is_not_the_first_reply(self):
        model = FakeModel()
        data = message("测试".encode())
        status, result, consumed = self.bootstrap(model, ["--prewarm"], data)
        self.assertEqual((status, consumed, model.warmups, model.calls), (0, len(data), 1, ["测试"]))
        self.assertEqual(result[:8], b"SV01" + struct.pack(">I", 4844))
        self.assertEqual(len(result), 8 + 4844)

    def test_no_partial_audio_on_late_chunk_failure(self):
        good = SimpleNamespace(sample_rate=24000, audio=Samples(3000))
        for bad in [SimpleNamespace(sample_rate=22050, audio=Samples(100)),
                    SimpleNamespace(sample_rate=24000, audio=Samples(100, float("nan"))),
                    SimpleNamespace(sample_rate=24000, audio=Samples(1)), good]:
            model = SimpleNamespace(generate_custom_voice=lambda **kw: [good, bad])
            out = io.BytesIO()
            with mock.patch.object(worker, "LIMIT", 5000):
                self.assertEqual(worker.serve(model, io.BytesIO(message("测试".encode())), out), 1)
            self.assertEqual(out.getvalue(), b"SV01" + bytes(4))

    def test_one_speaker_in_one_call_per_utterance(self):
        texts = ["今天的风很轻，good morning。", "Good morning, 今天一起散步吧。",
                 "English only.", "中文。", "100%", "Ｆｕｌｌ café", "好a" * 48]
        target, model = io.BytesIO(), FakeModel()
        data = b"".join(message(s.encode()) for s in texts)
        self.assertEqual(worker.serve(model, io.BytesIO(data), target), 0)
        self.assertEqual(model.calls, texts)
        self.assertEqual(model.voices, [("Serena", "auto", worker.STYLE)] * len(texts))
        output = io.BytesIO(target.getvalue())
        self.assertEqual(output.read(4), b"SV01")
        for _ in texts:
            n, = struct.unpack(">I", output.read(4))
            self.assertEqual(output.read(n)[:4], b"RIFF")
        self.assertFalse(output.read())

    def test_non_text_and_oversize(self):
        for data in (b"\x01", bytes(4), b"\xff" * 4, message(b"\xff"), message(b"   "),
                     message(b"a" * 385), message("太".encode())[:-1],
                     message(b"a" * 97), message(("汉" * 97).encode()), message(b"!????"),
                     message("Good<|im_end|>".encode()), message("中\u202edirection".encode()),
                     message("汉<|测试|>".encode()), message("汉\x00字".encode())):
            target, model = io.BytesIO(), FakeModel()
            self.assertEqual(worker.serve(model, io.BytesIO(data), target), 1)
            self.assertEqual(target.getvalue(), b"SV01" + bytes(4))
            self.assertFalse(model.calls)

    def test_invalid_audio(self):
        for rate, samples in [(16000, Samples(4000)), (24000, Samples(100)), (24000, Samples(2400, 0)),
                              (24000, Samples(worker.LIMIT + 1)), (24000, Samples(2400, float("nan"))),
                              (24000, Samples(2400, float("inf"))), (24000, Samples(2400, 5))]:
            part = SimpleNamespace(audio=samples, sample_rate=rate)
            model = SimpleNamespace(generate_custom_voice=lambda **kw: [part])
            with self.assertRaises(ValueError):
                worker.synthesize(model, "无效。")

    def test_private_error_not_returned(self):
        model = mock.Mock()
        model.generate_custom_voice.side_effect = RuntimeError("synthetic-error-not-for-logging")
        channel = io.BytesIO()
        self.assertEqual(worker.serve(model, io.BytesIO(message("例句".encode())), channel), 1)
        self.assertEqual(channel.getvalue(), b"SV01" + bytes(4))


if __name__ == "__main__":
    unittest.main()
