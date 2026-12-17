#!/bin/bash
# Default: independent project build. --dmg: universal, relocatable preview.
# Neither mode installs or starts the reader, fetches models, or uses a signing identity.
set -euo pipefail
cd "$(dirname "$0")"
export MACOSX_DEPLOYMENT_TARGET=15.0
umask 077
paths=(.build .runtime .runtime/builds)
if [[ $# == 1 && $1 == --dmg ]]; then
    paths=(.build dist)
elif [[ $# != 0 ]]; then
    echo "Usage: /bin/bash build.sh [--dmg]" >&2
    exit 2
fi
for path in "${paths[@]}"; do
    if [[ -L "$path" ]]; then echo "Refusing symlink $path" >&2; exit 1; fi
    mkdir -p "$path"
done
work=$(mktemp -d "$PWD/.build/compile.XXXXXX")
trap 'rm -rf "$work"' EXIT
if [[ $# == 1 ]]; then umask 022; fi
sources=(Sources/{Dashboard,Labels,MemoryPressure,Monitor,Overlay,PipeSession,QwenVoice,Reader,Reading,Speech}.swift)
compiler=(/usr/bin/swiftc -swift-version 6 -parse-as-library -warnings-as-errors -module-cache-path "$PWD/.build/swift")
"${compiler[@]}" "${sources[@]}" Tools/Draw.swift -o "$work/draw"
"$work/draw" "$work/Reader.iconset"
app="$work/Skydive Voice.app"
bundle="$app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources/Qwen"
/usr/bin/iconutil --convert icns "$work/Reader.iconset" -o "$bundle/Resources/Reader.icns"
cp -X Tools/Info.plist "$bundle/Info.plist"
cp -X Qwen/{worker.py,model.json,requirements.lock,offline.sb} "$bundle/Resources/Qwen/"
if [[ $# == 1 ]]; then
    # The DMG contains only files explicitly staged here. Do not copy a developer's .app.
    /usr/bin/plutil -replace CFBundleIdentifier -string io.github.ben-jianming.SkydiveVoice "$bundle/Info.plist"
    /usr/bin/plutil -replace CFBundleVersion -string 3 "$bundle/Info.plist"
    /usr/bin/plutil -replace NSScreenCaptureUsageDescription -string \
        '仅识别 Skydive 的新回复气泡，图片在这台 Mac 上处理。可以不授权，仅试听固定例句。' "$bundle/Info.plist"
    cp -X Qwen/model.sha256 "$bundle/Resources/Qwen/"
    cp -X Tools/Guide.txt "$bundle/Resources/"
    for arch in arm64 x86_64; do
        "${compiler[@]}" -O -target "$arch-apple-macosx15.0" -file-prefix-map "$PWD"=. \
            "${sources[@]}" Sources/App.swift -o "$work/voice-$arch"
    done
    binary="$bundle/MacOS/SkydiveVoice"
    /usr/bin/lipo -create "$work/voice-arm64" "$work/voice-x86_64" -output "$binary"
    for arch in arm64 x86_64; do
        /usr/bin/lipo "$binary" -verify_arch "$arch"
    done
    /usr/bin/codesign --force --sign - --options runtime --timestamp=none "$app"
    /usr/bin/codesign --verify --strict --all-architectures "$app"

    version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$bundle/Info.plist")
    [[ "$version" =~ ^[0-9]+\.[0-9]+$ ]]
    file="Skydive-Voice-$version-macOS-universal.dmg"
    stage="$work/volume"
    mkdir "$stage"
    mv "$app" "$stage/"
    ln -s /Applications "$stage/Applications"
    cp -X Tools/Guide.txt "$stage/安装说明.txt"
    /usr/bin/hdiutil create -quiet -srcfolder "$stage" -volname "Skydive Voice $version" \
        -fs HFS+ -format UDZO -nospotlight -noanyowners "$work/$file"
    /usr/bin/hdiutil verify -quiet "$work/$file"
    destination=$(mktemp -d "$PWD/dist/Voice.XXXXXX")
    mv -n "$work/$file" "$destination/"
    (cd "$destination" && /usr/bin/shasum -a 256 "$file" > "$file.sha256")
    printf '%s\n' "$destination/$file"
    exit 0
fi
"${compiler[@]}" -O -target "$(/usr/bin/uname -m)-apple-macosx15.0" \
    "${sources[@]}" Sources/App.swift -o "$bundle/MacOS/SkydiveVoice"
/usr/bin/codesign --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
destination=$(mktemp -d "$PWD/.runtime/builds/Voice.XXXXXX")
mv -n "$app" "$destination/"
printf '%s\n' "$destination/Skydive Voice.app"
