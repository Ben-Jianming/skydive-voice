<p align="center">
  <img src="Assets/AppIcon.png" alt="" width="104" height="104">
</p>

<h1 align="center">skydive voice</h1>

<p align="center">
  Hear new Skydive replies as they appear on your Mac.<br>
  With Serena, Mandarin and English flow together in one voice.
</p>

<p align="center">
  <a href="https://github.com/Ben-Jianming/skydive-voice/releases/download/serena-bilingual/Skydive-Voice-macOS-universal.dmg"><img src="Assets/Download.svg" width="208" height="46" alt="Download for Mac (DMG)"></a>
</p>

<p align="center">
  <a href="https://github.com/Ben-Jianming/skydive-voice/releases/download/serena-bilingual/Skydive-Voice-macOS-universal.zip">Download ZIP</a> &nbsp;·&nbsp;
  <a href="https://github.com/Ben-Jianming/skydive-voice/releases/tag/serena-bilingual">Release notes</a> &nbsp;·&nbsp;
  <a href="Docs/SERENA.md">Set up Serena</a> &nbsp;·&nbsp;
  <a href="Docs/Controls.md">Controls in English</a>
</p>

<p align="center">
  <sub>macOS 15 or later &nbsp;·&nbsp; Apple silicon and Intel &nbsp;·&nbsp; Signed with Developer ID and notarized by Apple</sub>
</p>

## How it works

**skydive voice** lives in the menu bar. When a new white reply bubble appears in Skydive, the app reads it aloud. You can leave the window hidden and keep working.

- **Hands-free reading.** New replies play automatically. There's no text to select or copy.
- **One voice across languages.** The optional Serena voice can switch languages in the middle of a sentence without changing speakers.
- **Fewer repeats.** The app groups updates as a reply grows, checks for copies across windows and skips familiar opening lines when the ending changes.
- **On-device processing.** Your Mac recognizes the text and generates speech locally. No API key is required.

## Get started

1. **Install the app.** Open the [DMG](https://github.com/Ben-Jianming/skydive-voice/releases/download/serena-bilingual/Skydive-Voice-macOS-universal.dmg), drag **Skydive Voice** to **Applications** and eject the disk image. The [ZIP](https://github.com/Ben-Jianming/skydive-voice/releases/download/serena-bilingual/Skydive-Voice-macOS-universal.zip) contains the same app. Choose one download and pause reading in any other copy.
2. **Try the voice.** Open the app and select **Preview Mandarin**. This plays a sample with a built-in voice. You can try it before granting screen recording access.
3. **Allow screen recording.** Open Skydive, then select **Start reading** in the reader. If prompted, allow the app in **System Settings → Privacy & Security → Screen & System Audio Recording**. Reopen it if macOS asks and select **Check permission** or **Start reading**.
4. **Listen for a new reply.** Once the reader says **Waiting for new replies**, ask Skydive a question. Bubbles already on screen when reading starts are normally skipped.

> [!TIP]
> The app's controls are in Chinese. The [English control guide](Docs/Controls.md) pairs each label with its meaning and explains how to pause reading, check permissions and change voices.

## Choose a voice

| | Built-in voices | Serena |
| --- | --- | --- |
| Mandarin and English | macOS switches voices by language | The same speaker reads both languages |
| Mac | Apple silicon or Intel, macOS 15+ | Apple silicon, macOS 26+ |
| Setup | Use the Mandarin and English voices on your Mac | Install CPython 3.11, the pinned packages and the local model |
| First use | Ready when the app opens | Enable for the session and wait for silent warm-up |

Built-in voices are the default. For a consistent voice in a bilingual conversation, [set up Serena](Docs/SERENA.md). The model and Python packages are separate downloads. After setup, speech synthesis works offline.

## Privacy

The app uses [ScreenCaptureKit](Sources/Overlay.swift) to capture matching Skydive overlay windows with audio capture disabled. If it can't find one, it waits or stops. It never switches to capturing the entire display.

[Apple Vision](Sources/Labels.swift) recognizes text on the Mac. Recent replies stay in memory to help [avoid repeats](Sources/Reading.swift). Pausing reading clears that history. The app saves no screenshots, transcripts or recordings. The optional [Serena worker](Qwen/worker.py) exchanges text and audio through local pipes, with [network access blocked](Qwen/offline.sb).

This is an independent, unofficial companion to Skydive. It does not modify Skydive or control how Skydive handles your input. Anyone nearby may hear spoken replies.

## Troubleshooting

<details>
<summary><strong>I see a reply but hear nothing.</strong></summary>

Try the preview first. Check that Skydive is open and the copy you're using has screen recording access. macOS may list an installed app and a local build separately. Wait for a new white reply bubble. Changes to Skydive's window layout, colors or bubble style can affect recognition.

</details>

<details>
<summary><strong>A reply repeats or a line is missing.</strong></summary>

Pause reading in every other copy, including older readers. Hiding a window keeps the reader active. The app blocks simultaneous reading in compatible copies and may ask you to check older ones manually.

Screen text has no stable message ID. The app groups streaming updates for up to about 2.8 seconds and tries to replace queued drafts before they play. If speech has started, it tries to read only the new ending. Identical text that reappears within about eight seconds may be grouped with the original. Recognition errors, major edits or separate replies with the same opening can still cause missed or repeated words.

</details>

<details>
<summary><strong>Serena paused or takes longer to start.</strong></summary>

After 90 seconds of inactivity or under memory pressure, the app releases the model. The next reply may need to wait for it to load. If synthesis fails, retry Serena or choose system voices for pending text. Audio that has already started won't restart automatically. See [warm-up and recovery](Docs/SERENA.md#memory-and-recovery).

</details>

<details>
<summary><strong>How do I verify the download?</strong></summary>

Compare your file's SHA-256 with the [release checksums](https://github.com/Ben-Jianming/skydive-voice/releases/tag/serena-bilingual). If macOS reports damage, an unverified developer or malware, stop and follow [Apple's guidance on opening apps safely](https://support.apple.com/en-us/102445).

</details>

## Build and test

<details>
<summary><strong>Build from source with Swift 6 and the macOS SDK</strong></summary>

```bash
git clone https://github.com/Ben-Jianming/skydive-voice.git
cd skydive-voice
/bin/bash build.sh
```

The script prints a new app path under `.runtime/builds/`. It leaves existing apps in place and doesn't download dependencies or launch the build. Keep the app in that directory to use the project's Serena environment.

The default tests use Swift, the Python 3 standard library and fixtures. They cover reply tracking, multiple readers, warm-up, queueing, memory pressure, cancellation, audio validation and error recovery.

```bash
/bin/bash test.sh
```

- `/bin/bash test.sh --ocr` also runs Vision on generated bubbles, including a rewritten final line.
- `/bin/bash test.sh --serena` also synthesizes [six fixed samples](Docs/SERENA.md#measurements) with a configured local model and checks that no system voice was called.

These tests run without screen capture, speaker playback or model downloads.

To build and verify a universal disk image, run the following from the repository root. Local builds use ad hoc signing. The [published app](https://github.com/Ben-Jianming/skydive-voice/releases/tag/serena-bilingual) carries a Developer ID signature and Apple notarization.

```bash
image=$(/bin/bash build.sh --dmg)
python3 -ISB Tests/check_dmg.py "$image"
```

</details>

The repository contains the reader's source, tests, build scripts and dependency manifests. Skydive, model weights and third-party packages are distributed separately. This project has no declared open-source license.
