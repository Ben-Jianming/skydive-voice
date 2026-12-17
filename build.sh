#!/bin/bash
# Run only for a separately approved, local preview build. No installations or app launch.
set -euo pipefail
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=15.0
umask 077
for path in .build .runtime .runtime/builds; do
    if [[ -L "$path" ]]; then echo "Refusing symlink $path" >&2; exit 1; fi
    mkdir -p "$path"
done
work=$(mktemp -d "$PWD/.build/compile.XXXXXX")
trap 'rm -rf "$work"' EXIT
sources=(Sources/{Dashboard,Labels,MemoryPressure,Monitor,Overlay,PipeSession,QwenVoice,Reader,Reading,Speech}.swift)
compiler=(/usr/bin/swiftc -swift-version 6 -parse-as-library -warnings-as-errors -module-cache-path "$PWD/.build/swift")
"${compiler[@]}" "${sources[@]}" Tools/Draw.swift -o "$work/draw"
"$work/draw" "$work/Reader.iconset"
app="$work/Skydive Voice.app"
bundle="$app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources/Qwen"
/usr/bin/iconutil --convert icns "$work/Reader.iconset" -o "$bundle/Resources/Reader.icns"
cp Tools/Info.plist "$bundle/Info.plist"
cp Qwen/{worker.py,model.json,requirements.lock,offline.sb} "$bundle/Resources/Qwen/"
"${compiler[@]}" -O "${sources[@]}" Sources/App.swift -o "$bundle/MacOS/SkydiveVoice"
/usr/bin/codesign --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
destination=$(mktemp -d "$PWD/.runtime/builds/Voice.XXXXXX")
mv -n "$app" "$destination/"
printf '%s\n' "$destination/Skydive Voice.app"
