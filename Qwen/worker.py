"""Skydive Voice's private, offline, single-speaker worker (no server)."""
from array import array
import errno
import hashlib
from importlib import metadata
import io
import json
import math
import os
from pathlib import Path
import re
import struct
import sys
import unicodedata
import wave

HERE = Path(__file__).resolve().parent
RATE = 24_000
LIMIT = 45 * RATE
CACHE_BYTES = 256 * 1024 * 1024
WARMUP_TOKENS = 12
WARMUP_TEXT = "今天的天气真不错。等忙完了，我们一起去河边散散步，好吗？"
STYLE = "像平时聊天一样，用温柔自然的声音朗读，中文和英文连贯地说，保持相同的音色和语速。"
LETTER = re.compile(
    r"[A-Za-z\u00c0-\u024f\u1e00-\u1eff\uff21-\uff3a\uff41-\uff5a"
    r"\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\U00020000-\U000323af]"
)


def require_isolation():
    if not (sys.flags.isolated and sys.flags.no_site and sys.dont_write_bytecode):
        raise RuntimeError()
    for key in ("HF_HUB_OFFLINE", "HF_HUB_DISABLE_TELEMETRY", "HF_HUB_DISABLE_IMPLICIT_TOKEN",
                "HF_HUB_DISABLE_XET", "DO_NOT_TRACK"):
        if os.environ.get(key) != "1":
            raise RuntimeError()
    # A harmless canary detects accidental execution without the bundled profile.
    try:
        fd = os.open("/dev/zero", os.O_RDONLY)
    except OSError as error:
        if error.errno != errno.EPERM:
            raise
    else:
        os.close(fd)
        raise RuntimeError()


def disallow_network(event, args):
    if event in {"socket.connect", "socket.bind", "socket.sendto", "socket.getaddrinfo",
                 "socket.gethostbyname", "socket.gethostbyaddr", "socket.getnameinfo",
                 "subprocess.Popen", "os.system", "os.exec", "os.posix_spawn"}:
        raise PermissionError()


def verify_model(directory, manifest):
    weights = manifest["weights"]
    expected = set(weights) | set(manifest["assets"])
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError()
    found = set()
    for path in directory.rglob("*"):
        name = path.relative_to(directory).as_posix()
        if path.is_symlink():
            raise ValueError()
        if name == "speech_tokenizer" and path.is_dir():
            continue
        if name not in expected or not path.is_file():
            raise ValueError()
        size = path.stat().st_size
        if name in weights:
            if size != weights[name]["bytes"]:
                raise ValueError()
        elif not 0 < size <= 4_000_000:
            raise ValueError()
        found.add(name)
    if found != expected:
        raise ValueError()
    config = json.loads((directory / "config.json").read_bytes())
    if (config["model_type"] != "qwen3_tts" or config["tts_model_size"] != "1b7"
            or config["tts_model_type"] != "custom_voice" or config["quantization"]["bits"] != 6
            or "serena" not in config["talker_config"]["spk_id"]):
        raise ValueError()
    for name in manifest["assets"]:
        if name.endswith(".json"):
            doc = json.loads((directory / name).read_bytes())
            if not isinstance(doc, dict) or doc.get("auto_map") or doc.get("trust_remote_code"):
                raise ValueError()
    for name, info in weights.items():
        digest = hashlib.sha256()
        with (directory / name).open("rb") as file:
            for chunk in iter(lambda: file.read(1 << 20), b""):
                digest.update(chunk)
        if digest.hexdigest() != info["sha256"]:
            raise ValueError()


def packages(root):
    if sys.version_info[:2] != (3, 11):
        raise RuntimeError()
    # -I -S skips user site, the working directory, startup hooks and .pth files.
    site = root / "venv/lib/python3.11/site-packages"
    if not site.is_dir() or site.resolve() != site:
        raise RuntimeError()
    versions = {}
    for dist in metadata.distributions(path=[str(site)]):
        name = re.sub(r"[-_.]+", "-", dist.metadata["Name"]).lower()
        if name in versions:
            raise RuntimeError()
        versions[name] = dist.version
    lock = (HERE / "requirements.lock").read_text(encoding="utf-8")
    pins = re.findall(r"^([a-z0-9-]+)==([0-9.]+) --hash=sha256:[0-9a-f]{64}$", lock, re.M)
    if not pins or any(versions.get(name) != version for name, version in pins):
        raise RuntimeError()
    sys.path.append(str(site))


def load_voice(directory):
    from mlx_audio.tts.utils import load_model
    import mlx.core as mx

    # Limit free buffers in this worker only. Active weights and inference
    # allocations are separate from the cache.
    mx.set_cache_limit(CACHE_BYTES)
    # A Path to a checked local snapshot. No remote model ID or auto-download path.
    model = load_model(directory, lazy=False, strict=True)
    if (model.tokenizer is None or model.speech_tokenizer is None or model.sample_rate != RATE
            or "serena" not in {name.lower() for name in model.get_supported_speakers()}
            or not {"auto", "chinese", "english"} <= {s.lower() for s in model.get_supported_languages()}):
        raise RuntimeError()
    return model


def speakable(c):
    return c.isnumeric() or (c.isalpha() and LETTER.fullmatch(c) is not None)


def decode_pcm(model, text, *, warmup=False):
    # Use a single fixed identity and style for the whole utterance. Auto
    # controls the language tokens only. Screen text cannot set parameters.
    if (not text.strip() or len(text) > 96 or "<|" in text or "|>" in text
            or any(unicodedata.category(c) in {"Cc", "Cf"} and c not in "\n\r\t" for c in text)
            or not any(map(speakable, text))):
        raise ValueError()
    results = model.generate_custom_voice(
        text=text, speaker="Serena", language="auto", instruct=STYLE,
        stream=True, streaming_interval=1.0, verbose=False,
        max_tokens=WARMUP_TOKENS if warmup else 512,
    )
    # Drain the generator, including its final short chunk and decoder cleanup.
    # Nothing reaches the pipe until the entire utterance has passed validation.
    limit = RATE if warmup else LIMIT
    pcm = array("h")
    for result in results:
        audio = result.audio
        if result.sample_rate != RATE or len(audio.shape) != 1 or not 0 < audio.shape[0] <= limit - len(pcm):
            raise ValueError()
        chunk = audio.tolist()
        if len(chunk) != audio.shape[0]:
            raise ValueError()
        for value in chunk:
            if not math.isfinite(value) or abs(value) > 4:
                raise ValueError()
            pcm.append(round(max(-1.0, min(1.0, value)) * 32767))
    if not 1200 <= len(pcm) <= limit or not any(pcm):
        raise ValueError()
    return pcm


def synthesize(model, text):
    pcm = decode_pcm(model, text)
    if sys.byteorder != "little":
        pcm.byteswap()
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as file:
        file.setparams((1, 2, RATE, 0, "NONE", "NONE"))
        file.writeframes(pcm.tobytes())
    return buffer.getvalue()


def serve(model, source, target):
    target.write(b"SV01")
    target.flush()
    while True:
        header = source.read(4)
        if not header:
            return 0
        try:
            size, = struct.unpack(">I", header)
            if not 0 < size <= 384:
                raise ValueError()
            raw = source.read(size)
            if len(raw) != size:
                raise ValueError()
            wav = synthesize(model, raw.decode("utf-8"))
        except Exception:
            target.write(bytes(4))
            target.flush()
            return 1
        target.write(struct.pack(">I", len(wav)))
        target.write(wav)
        target.flush()
        del raw, wav


def main(target):
    failure = b"SAFE"
    try:
        require_isolation()
        sys.addaudithook(disallow_network)
        root = Path(sys.argv[1]).resolve(strict=True)
        directory = root / "model"
        failure = b"FILE"
        verify_model(directory, json.loads((HERE / "model.json").read_bytes()))
        failure = b"DEPS"
        packages(root)
        failure = b"FAIL"
        if sys.argv[2:] not in ([], ["--prewarm"]):
            raise ValueError()
        model = load_voice(directory)
        if sys.argv[2:]:
            # Fixed input only. Discard the samples before the ready handshake.
            decode_pcm(model, WARMUP_TEXT, warmup=True)
    except Exception:
        target.write(failure)
        target.flush()
        return 1
    return serve(model, sys.stdin.buffer, target)


if __name__ == "__main__":
    # Third-party console output must never enter the protocol or the application log.
    with os.fdopen(os.dup(1), "wb") as channel, open(os.devnull, "wb") as sink:
        os.dup2(sink.fileno(), 1)
        os.dup2(sink.fileno(), 2)
        sys.exit(main(channel))
