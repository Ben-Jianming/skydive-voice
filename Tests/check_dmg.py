"""Check a local or Xcode-exported disk image without starting or installing the app."""

import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
NAME = "Skydive Voice.app"
GUIDE = "安装说明.txt"
WORKER = ("worker.py", "model.json", "model.sha256", "requirements.lock", "offline.sb")


def run(*command):
    return subprocess.check_output(command)


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def inspect(app):
    run("/usr/bin/codesign", "--verify", "--strict", "--all-architectures", app)
    base = app / "Contents"
    allowed = {"Info.plist", "MacOS/SkydiveVoice", "_CodeSignature/CodeResources",
               "Resources/Reader.icns", "Resources/Guide.txt"}
    # Xcode emits this fixed record during archive. The Swift-only build omits it.
    package_info = base / "PkgInfo"
    if package_info.exists():
        require(not package_info.is_symlink() and package_info.is_file()
                and package_info.read_bytes() == b"APPL????", "unexpected PkgInfo")
        allowed.add("PkgInfo")
    # A stapled app carries its notarization ticket outside _CodeSignature.
    ticket = base / "CodeResources"
    if ticket.exists():
        require(not ticket.is_symlink() and ticket.is_file(), "unexpected ticket type")
        run("/usr/bin/xcrun", "stapler", "validate", app)
        allowed.add("CodeResources")
    allowed.update("Resources/Qwen/" + name for name in WORKER)
    files = set()
    for path in app.rglob("*"):
        require(not path.is_symlink(), "unexpected symlink in application")
        if path.is_dir():
            continue
        name = str(path.relative_to(base))
        require(path.is_file() and name in allowed, "unexpected resource: " + name)
        require(not re.search(rb"/Users/|/private/var/folders/|/opt/homebrew/|/usr/local/",
                              path.read_bytes()), "local build path in " + name)
        files.add(name)
    require(files == allowed, "missing resources")
    for name in WORKER:
        require((base / "Resources/Qwen" / name).read_bytes() == (ROOT / "Qwen" / name).read_bytes(),
                "changed worker resource: " + name)
    require((base / "Resources/Guide.txt").read_bytes() == (ROOT / "Tools/Guide.txt").read_bytes(),
            "guide mismatch")
    info = plistlib.loads((base / "Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == "io.github.ben-jianming.SkydiveVoice", "wrong app ID")
    expected = plistlib.loads((ROOT / "Tools/Info.plist").read_bytes())
    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        require(info.get(key) and info[key] == expected[key], "wrong build metadata")
    require(info["CFBundleDisplayName"] == "Skydive Voice", "unexpected display name")
    require(info.get("SkydiveVoiceReaderLease") is True, "missing reader lock marker")
    require(info["LSMinimumSystemVersion"] == "15.0" and info["LSUIElement"], "wrong app metadata")
    binary = base / "MacOS" / info["CFBundleExecutable"]
    require(os.access(binary, os.X_OK), "not executable")
    archs = run("/usr/bin/lipo", "-archs", binary).decode().split()
    require(sorted(archs) == ["arm64", "x86_64"], "missing universal slice")
    for arch in archs:
        version = run("/usr/bin/xcrun", "vtool", "-arch", arch, "-show-build", binary)
        require(re.search(rb"\bminos 15\.0(?:\.0)?\s", version), "wrong deployment target: " + arch)
        libs = run("/usr/bin/otool", "-arch", arch, "-L", binary).splitlines()[1:]
        require(libs and all(line.strip().startswith((b"/System/Library/", b"/usr/lib/")) for line in libs),
                "non-system dependency: " + arch)
    return hashlib.sha256(binary.read_bytes()).hexdigest()


def check(image):
    require(image.name == "Skydive-Voice-macOS-universal.dmg", "unexpected DMG name")
    digest = hashlib.sha256(image.read_bytes()).hexdigest()
    checksum = image.with_suffix(".dmg.sha256")
    require(checksum.read_text().strip() == digest + "  " + image.name, "incorrect DMG checksum")
    run("/usr/bin/hdiutil", "verify", "-quiet", image)
    require(plistlib.loads(run("/usr/bin/hdiutil", "imageinfo", "-plist", image))["Format"] == "UDZO",
            "expected a compressed, read-only image")
    with tempfile.TemporaryDirectory(prefix="dmg-test.") as scratch:
        mount = Path(scratch) / "image"
        mount.mkdir()
        copied = Path(scratch) / "Applications" / NAME
        copied.parent.mkdir()
        run("/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-noautoopen", "-readonly",
            "-mountpoint", mount, image)
        try:
            require({f.name for f in mount.iterdir()} == {NAME, "Applications", GUIDE}, "wrong DMG contents")
            require(os.readlink(mount / "Applications") == "/Applications", "wrong drop target")
            require((mount / GUIDE).read_bytes() == (ROOT / "Tools/Guide.txt").read_bytes(), "wrong instructions")
            executable = inspect(mount / NAME)
            run("/usr/bin/ditto", mount / NAME, copied)
        finally:
            run("/usr/bin/hdiutil", "detach", "-quiet", mount)
        require(inspect(copied) == executable, "application changed after copy")
    print("PASS DMG contents, integrity, universal slices, macOS 15, system libraries and relocation")
    print("SHA-256", digest, image.name)


if __name__ == "__main__":
    require(len(sys.argv) == 2, "Pass the path printed by build.sh --dmg")
    check(Path(sys.argv[1]).resolve(strict=True))
