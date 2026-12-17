#!/bin/bash
# All inputs are fixtures. This test never builds or starts the application.
set -euo pipefail
cd "$(dirname "$0")"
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
"${compiler[@]}" -typecheck Sources/{Dashboard,Labels,MemoryPressure,Monitor,Overlay,PipeSession,QwenVoice,Reader,Reading,Speech}.swift Tools/Draw.swift
"$python" -I -S -B Tests/test_worker.py
"${compiler[@]}" -D MOCK_TESTS Sources/{Speech,Reading,MemoryPressure,PipeSession,QwenVoice}.swift Tests/VoiceTests.swift -o "$work/tests"
"$work/tests" "$work" "$python"
