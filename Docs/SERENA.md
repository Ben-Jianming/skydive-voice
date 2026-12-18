# Set up Serena

[Back to skydive voice](../README.md) · [Controls in English](Controls.md) · [Measurements](#measurements)

Serena reads Mandarin, English and mixed sentences in the same voice. The app's built-in macOS voices work without this setup. You only need the steps below if you want Serena.

## Before you start

| Requirement | What to check |
| --- | --- |
| Mac | Apple silicon, macOS 26 or later, with the system tool `/usr/bin/sandbox-exec` |
| Python | Native arm64 CPython 3.11, available as `python3.11` in Terminal |
| Storage | At least 6 GB free for the packages, model and temporary files |
| Memory | Tested on a Mac with 16 GiB of unified memory. See [memory and recovery](#memory-and-recovery). |
| Network | Setup downloads packages from PyPI and a model from Hugging Face. Speech runs offline. |

This setup uses [MLX-Audio](https://pypi.org/project/mlx-audio/0.6.12/) with the [6-bit MLX conversion](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-6bit/tree/1c6c0ff58c43afa8df571facde2efa077efd85e2) of [Qwen3-TTS CustomVoice](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice). Check the upstream terms and licenses for each component.

**Already have Serena working in a local build?** [Reuse that environment](#reuse-an-existing-environment) to avoid a second download.

## Install the local voice

Review the [package lock](../Qwen/requirements.lock), [model manifest](../Qwen/model.json) and [file checksums](../Qwen/model.sha256) before downloading. If a command fails or a hash differs, stop and check the source. You can still use the built-in voices.

### 1. Choose your app

Run **one** of the two blocks below. Keep the same Terminal window open for the remaining steps.

**Downloaded app** — Move the app from the DMG or ZIP into Applications first. The app includes the manifests, so you can skip cloning the repository.

```bash
runtime="$HOME/Library/Application Support/Skydive Voice/runtime"
qwen="/Applications/Skydive Voice.app/Contents/Resources/Qwen"
```

**Built from source** — Run this from the repository root after [building the app](../README.md#build-and-test). Keep the app in its original build directory.

```bash
runtime="$PWD/.runtime"
qwen="$PWD/Qwen"
```

### 2. Create a Python environment

The lock file lists 43 wheels totaling about 108 MB. This block creates an isolated environment and stops if one already exists.

```bash
(
  set -eu
  umask 077
  test -n "$runtime"
  test -f "$qwen/requirements.lock"
  test ! -e "$runtime/venv"
  test ! -L "$runtime/venv"
  python3.11 -m venv "$runtime/venv"
  "$runtime/venv/bin/python3.11" -m pip --isolated install \
    --index-url https://pypi.org/simple --only-binary=:all: \
    --require-hashes -r "$qwen/requirements.lock"
  "$runtime/venv/bin/python3.11" -m pip check
)
```

### 3. Download and verify the model

The pinned snapshot contains 12 files totaling about 2.70 GB. The two weight files use upstream SHA-256 values. The remaining hashes come from the same snapshot. The block stops if the model directory already exists.

```bash
(
  set -eu
  umask 077
  test -n "$runtime"
  test -f "$qwen/model.sha256"
  revision=1c6c0ff58c43afa8df571facde2efa077efd85e2
  repo=mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-6bit
  mkdir "$runtime/model"
  mkdir "$runtime/model/speech_tokenizer"
  while read -r digest file; do
    curl --fail --location --retry 2 --proto '=https' --proto-redir '=https' \
      --output "$runtime/model/$file" \
      "https://huggingface.co/$repo/resolve/$revision/$file"
  done < "$qwen/model.sha256"
  cd "$runtime/model"
  shasum -a 256 -c "$qwen/model.sha256"
)
```

Check that all 12 files pass verification. Keep the `speech_tokenizer/` subdirectory intact. The app expects `venv/bin/python3.11` and `model/` under the chosen runtime directory. Keep extra files, caches and symbolic links out of the model directory.

### 4. Try Serena

1. Open the app with automatic reading paused. **Preview Mandarin** plays a built-in voice.
2. Turn on **Serena** and choose **Enable for this session**. The model loads and warms up silently.
3. Wait for the green **Serena is ready** indicator. Select **Preview Mandarin and English** to hear a fixed bilingual sample. Previews need no screen recording access.
4. For a live check, select **Start reading**. Once the app says **Waiting for new replies**, have Skydive show one new bilingual bubble. Look for **Reading with Serena** and listen through the language change. Leave the preview button alone during this check.

The [English control guide](Controls.md) maps these names to the Chinese labels in the app. If the project lives in Documents, macOS may ask for permission to read that folder. The app checks access to local files before starting the worker's 45-second startup timer. You can cancel warm-up or use built-in voices if you decline access.

## Reuse an existing environment

If you already run Serena from a source build, keep its `.runtime/` directory and [try Serena](#4-try-serena) directly.

To use that environment with the downloaded app, run this optional block from the root of the **trusted repository you used to set up Serena**. It links the installed app to executable Python code in that directory. Only link an environment you installed and verified yourself. The block stops if the destination exists.

```bash
(
  set -eu
  home="$HOME/Library/Application Support/Skydive Voice"
  test -x "$PWD/.runtime/venv/bin/python3.11"
  test -f "$PWD/.runtime/model/model.safetensors"
  test ! -e "$home/runtime"
  test ! -L "$home/runtime"
  mkdir -p "$home"
  ln -s "$PWD/.runtime" "$home/runtime"
)
```

Keep the project and its model directory in place. The next time you enable Serena, the installed app will follow the link. Continue with [Try Serena](#4-try-serena).

## How bilingual speech works

For a short reply, the [worker](../Qwen/worker.py) calls `generate_custom_voice` once with the original text, speaker `Serena` and language `auto`. It uses the same style instruction for both languages. Recognized text never becomes a style instruction. Individual words, pauses and accents can vary between generations.

Each request accepts up to 96 Unicode scalars. The app combines lines that arrive together when they fit. It splits longer replies at sentence boundaries, punctuation or spaces where possible, keeping whole characters intact. Serena reads every part, and the next part can be prepared during playback. Text that arrives later may form a separate segment. The app skips unsupported control tokens and oversized individual characters with a warning.

The reader checks recent layouts, complete lines and sentences when a bubble changes. It tries to replace an unplayed draft in the queue and reuse matching audio. Once playback has started, it tries to speak only the changed ending. Text recognition can still confuse separate replies that share an opening.

## Memory and recovery

- **Warm-up.** Enabling Serena or resuming reading with Serena enabled starts a single local worker. It verifies the runtime, generates up to 12 audio tokens from a fixed sample and discards them. Incoming replies wait in order.
- **Playback.** The worker decodes audio in chunks of about one second. Playback starts after the app validates the complete WAV for a segment. MLX caches up to 256 MiB of unused buffers. Model weights and active calculations use additional memory.
- **Idle time.** After 90 seconds without work, the app releases the model. The next request loads the model and synthesizes the reply directly, skipping the warm-up sample.
- **Memory pressure.** The app releases an idle model on a system warning. While ready, it also checks available pressure indicators every five seconds and releases after two consecutive warnings. A synthesis in progress can finish. New requests wait until pressure eases.
- **Before playback.** If warm-up, synthesis or player startup fails, pending text stays in memory. Select **Retry Serena** or **Use system voices** to continue with pending text. If local isolation or file verification fails, check the app's warning. The worker needs no network access.
- **After playback starts.** The app skips an interrupted segment to avoid replaying what you already heard. Toggling Serena directly, stopping speech, pausing reading or quitting clears the queue.

## Measurements

Run `/bin/bash test.sh --serena` from the repository with the project environment configured. The [silent test](../Tests/SerenaOnce.swift) passes fixed replies through simulated bubble updates, repeated frames, the speech queue and WAV decoding. It checks the text, number of model requests, output clips and calls to system speech. It never captures your screen or plays audio.

In one optimized run on a 16 GiB Mac, warm-up took **7.91 seconds**. The test process and worker together peaked at **3.63 GiB**. Each fixture produced one Serena request, one WAV and zero system voice calls.

| Test fixture | Language order | Time to decoded WAV | Audio duration |
| --- | --- | ---: | ---: |
| `morning` | Mandarin → English | 1.28 s | 2.16 s |
| `dialogue` | Mandarin → English → Mandarin | 1.98 s | 3.68 s |
| `reverse` | English → Mandarin | 1.37 s | 2.48 s |
| `english` | English | 1.24 s | 2.16 s |
| `mandarin` | Mandarin | 2.81 s | 5.36 s |
| `inline` | English phrase within Mandarin | 1.92 s | 3.68 s |

The [sample sentences](../Sources/Speech.swift) and [test fixtures](../Tests/Fixture.swift) are fixed. Timing starts when text enters the speech queue and ends when the full WAV can be decoded. It excludes warm-up, capture, recognition, waiting for a bubble to settle and audio output startup. System load and generated audio length affect results.

### Cold start and warm-up

A separate comparison used a fresh process for each row and the same Mandarin sentence. The first two rows include four consecutive syntheses in the peak memory measurement. The playback row covers one utterance.

| Test | Background warm-up | First request | Combined peak memory |
| --- | ---: | --- | ---: |
| Load on demand | None | 7.04 s to complete WAV | 3.82 GiB |
| Warm up first | 5.29 s | 1.89 s to complete WAV | 3.82 GiB |
| Warm up and play | 5.33 s | 2.44 s to player start | 3.77 GiB |

The app and worker used about 2.81 GiB while ready and about 36 MiB after releasing the model, measured using macOS physical memory footprint. Repeated synthesis triggered a memory pressure warning during testing. These timings exclude user permission prompts, capture, recognition and the delay between player startup and audible sound. A reply that arrives early also waits for any remaining warm-up.

## Optional diagnostics

Replace the path with the one printed by the build script. Run one command at a time to avoid loading multiple copies of the model. Each command uses a fixed sample with screen capture off.

```bash
app=".runtime/builds/Voice.XXXXXX/Skydive Voice.app"
"$app/Contents/MacOS/SkydiveVoice" --check-qwen
```

| Flag | What it does |
| --- | --- |
| `--check-qwen` | Synthesizes four times on demand and reports time to complete WAVs without playback. |
| `--check-preload` | Warms up silently, then measures four syntheses separately from warm-up. |
| `--listen-preloaded` | Waits for Serena to be ready, plays one sample and reports player startup time. |
| `--listen-serena` | Queues the sample immediately, including remaining warm-up in the wait. |
| `--listen-system` | Plays one sample with a built-in voice. |
