"""Pipe peer for Swift tests. No third-party imports, audio playback or screen access."""
import errno
import os
from pathlib import Path
import select
import socket
import struct
import sys
import time
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Qwen"))
import worker


class Samples:
    def __init__(self, size, value=0.125):
        self.shape = (size,)
        self.value = value

    def tolist(self):
        return [self.value, -self.value] * (self.shape[0] // 2)


class FakeModel:
    def __init__(self):
        self.calls = []
        self.voices = []
        self.warmups = 0

    def generate_custom_voice(self, *, text, speaker, language, instruct, stream, streaming_interval,
                              verbose, max_tokens):
        assert speaker == "Serena" and language == "auto" and instruct == worker.STYLE
        assert stream and streaming_interval == 1.0 and not verbose
        if max_tokens == 12:
            assert text == worker.WARMUP_TEXT
            self.warmups += 1
            yield SimpleNamespace(sample_rate=24000, audio=Samples(23040))
            return
        assert max_tokens == 512
        self.calls.append(text)
        self.voices.append((speaker, language, instruct))
        yield SimpleNamespace(sample_rate=24000, audio=Samples(2400 * len(self.calls) - 400))
        yield SimpleNamespace(sample_rate=24000, audio=Samples(400, 0.5))


def main():
    worker.require_isolation()
    assert not any(k in os.environ for k in ("HF_TOKEN", "HTTP_PROXY", "PYTHONPATH"))
    assert sys.argv[2:] in ([], ["--prewarm"])
    # Only bind an ephemeral loopback port to check that the process sandbox refuses it.
    # No connection is made, and no data is ever sent over a socket.
    try:
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
    except OSError as error:
        assert error.errno == errno.EPERM
    else:
        return 2
    mode = Path(sys.argv[1]).name
    out = sys.stdout.buffer
    if mode in {"normal", "delayed"}:
        model = FakeModel()
        if mode == "delayed":
            assert sys.argv[2:] == ["--prewarm"]
            # Anything sent before SV01 is a protocol and privacy violation.
            if select.select([sys.stdin.buffer], [], [], 0.20)[0]:
                return 2
        if sys.argv[2:]:
            worker.decode_pcm(model, worker.WARMUP_TEXT, warmup=True)
        return worker.serve(model, sys.stdin.buffer, out)
    if mode == "loading":
        time.sleep(4)
        return 2
    if mode in {"DEPS", "SAFE", "FILE", "FAIL", "oops"}:
        out.write(mode.encode("ascii"))
        return 1
    out.write(b"SV01")
    out.flush()
    n, = struct.unpack(">I", sys.stdin.buffer.read(4))
    assert 0 < n <= 384
    assert sys.stdin.buffer.read(n).decode("utf-8") == "模拟。"
    if mode == "timeout":
        time.sleep(4)
    elif mode == "oversize":
        out.write(b"\xff" * 4)
    elif mode == "truncated":
        out.write(struct.pack(">I", 4844) + b"RIFF")
    elif mode == "error":
        out.write(bytes(4))
    elif mode == "broken":
        out.write(struct.pack(">I", 4844) + bytes(4844))
    else:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
