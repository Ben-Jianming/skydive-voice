#!/bin/bash
# All inputs are fixtures. --serena uses a preinstalled project model.
# --ocr uses Vision on a generated label. No capture, playback or downloads.
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# -gt 1 || ( $# == 1 && $1 != --serena && $1 != --ocr ) ]]; then
    echo "Usage: /bin/bash test.sh [--serena | --ocr]" >&2
    exit 2
fi
export MACOSX_DEPLOYMENT_TARGET=15.0
umask 077
[[ ! -L .build ]] || exit 1
mkdir -p .build
work=$(mktemp -d "$PWD/.build/mock.XXXXXX")
trap 'rm -rf "$work"' EXIT
python="$HOME/.local/bin/python3.11"
if [[ ! -x "$python" ]]; then python=$(/usr/bin/xcrun --find python3); fi
/usr/bin/plutil -lint Tools/Info.plist
/bin/bash -n build.sh
compiler=(/usr/bin/swiftc -swift-version 6 -parse-as-library -warnings-as-errors -module-cache-path "$PWD/.build/swift")
"${compiler[@]}" -typecheck Sources/*.swift
"${compiler[@]}" -typecheck Sources/{ContinuousSpeech,Dashboard,Labels,MemoryPressure,Monitor,Overlay,PipeSession,QwenVoice,Reader,ReaderLease,Reading,Speech}.swift Tools/Draw.swift
"$python" -I -S -B Tests/test_worker.py
"${compiler[@]}" -D MOCK_TESTS Sources/{ContinuousSpeech,Speech,ReaderLease,Reading,MemoryPressure,PipeSession,QwenVoice}.swift \
    Tests/{VoiceTests,ReplyTests,MixedTests,ContinuousTests,AudioMetrics,Fixture}.swift -o "$work/tests"
"$work/tests" "$work" "$python"
if [[ $# == 1 && $1 == --ocr ]]; then
    "${compiler[@]}" Sources/{ContinuousSpeech,Labels,Monitor,Overlay,Speech,Reading,MemoryPressure,PipeSession,QwenVoice}.swift \
        Tests/{SyntheticOverlay,Fixture}.swift -o "$work/overlay"
    "$work/overlay"
elif [[ $# == 1 ]]; then
    [[ -x .runtime/venv/bin/python3.11 && -f .runtime/model/config.json ]] || {
        echo "Serena is not installed in .runtime" >&2
        exit 1
    }
    "${compiler[@]}" -D MOCK_TESTS Sources/{ContinuousSpeech,Speech,Reading,MemoryPressure,PipeSession,QwenVoice}.swift \
        Tests/{SerenaOnce,AudioMetrics,Fixture}.swift -o "$work/serena"
    "$work/serena"
fi
