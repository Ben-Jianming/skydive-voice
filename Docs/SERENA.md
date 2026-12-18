# 用 Serena 的同一声线朗读中英文

[返回快速开始](../README.md) · [锁定的 Python 包](../Qwen/requirements.lock) · [模型清单](../Qwen/model.json) · [文件校验值](../Qwen/model.sha256)

默认系统声音无需执行下列步骤。Serena 使用 [Qwen3-TTS CustomVoice](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice) 的 [MLX 6-bit 模型快照](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-6bit/tree/1c6c0ff58c43afa8df571facde2efa077efd85e2) 和 [MLX-Audio 0.6.12](https://pypi.org/project/mlx-audio/0.6.12/)。模型与各依赖适用各自上游的使用条款和许可。

## 准备环境

在 Apple Silicon Mac 上使用 macOS 26 或更高版本、原生 arm64 CPython 3.11 以及系统自带的 `/usr/bin/sandbox-exec`。已验证的配置使用 16 GiB 统一内存。请为模型、依赖及临时文件预留至少 6 GB 磁盘空间。

### 已有可用的本机环境

继续使用源码项目版时，保留原有的 `.runtime/` 并直接进入第 3 步。若改用 DMG 安装版，可以在已配置 Serena 的**可信仓库根目录**运行以下命令，通过符号链接复用环境。该链接指向含 Python 程序的目录，请只使用本人安装并核验过的环境。如果目标路径已经存在，命令会停止。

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

请保留原项目与模型目录。安装版下次启用 Serena 时会使用该链接，可直接进入第 3 步。

### 首次配置

选择与应用匹配的一组路径，在同一终端窗口继续第 1、2 步。下载依赖和权重需要联网。先审阅清单，遇到版本或摘要不匹配时停止并核对来源，保留系统朗读。

**DMG 安装版**已把应用拖入“应用程序”时，无需额外获取源码。

```bash
runtime="$HOME/Library/Application Support/Skydive Voice/runtime"
qwen="/Applications/Skydive Voice.app/Contents/Resources/Qwen"
```

**源码项目版**先构建应用，在仓库根目录中设置路径。

```bash
runtime="$PWD/.runtime"
qwen="$PWD/Qwen"
```

### 1. 创建独立 Python 环境

安装清单包含 43 个 wheel，总计约 108 MB。请使用全新环境。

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

### 2. 下载并校验固定模型

共 12 个文件，约 2.70 GB。保留 `speech_tokenizer/` 子目录。两份权重使用上游 SHA-256，其余文件的校验值来自同一固定提交。以下命令在目标目录已经存在时停止。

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

应用只在对应的运行目录里查找 `venv/bin/python3.11` 和 `model/`。源码版应用应保留在构建目录中，安装版使用当前用户的应用程序支持目录。模型目录中不要添加其他文件、下载缓存或符号链接。

### 3. 先试听，再开始读屏

打开应用，保持读屏暂停。默认的 **试听中文** 使用系统普通话。打开 **Serena · 中英同一声线**，确认 **仅本次启用**。模型自动加载并静默预热。等绿色的 **Serena 已就绪** 出现后，点 **试听中英** 听「今天的风很轻，good morning。」试听不需要录屏权限。

如果项目在“文稿”中，macOS 可能会询问是否允许读取该文件夹。应用在后台检查本机模型文件是否能打开，之后才开始计算合成进程 45 秒的启动时限。取消授权仍可使用系统语音。等待期间可点 **停止预热** 取消任务。

## 中英文如何保持同一声线

开启 Serena 时，应用把短句的完整原文送入一次 `generate_custom_voice` 调用。说话人固定为 `Serena`，语言设置为 `auto`，中文、英文和中英混合内容使用同一条语气指令。语言切换发生在同一次合成中。系统英语不会参与。关闭 Serena 后，macOS 仍可按语言分别朗读。

每次模型请求最多接收 96 个 Unicode 标量。回复超过上限时优先按完整句子、逗号或空格拆分，保留完整字符。长回复的每一段都由 Serena 合成，播放时可提前准备下一段。若系统识别出同一批的几行中英文，能放进一次请求时会合在一起。迟到的新文字仍可能另起一段。特殊控制标记、超长单个字符等不适合送入模型的内容会跳过并提示。

模型能保持同一个说话人，个别英语单词的口音、停顿和语调仍会随上下文和每次生成而变化。录屏文字不会成为语音风格指令。

## 预热、内存与回退

- 只在用户开启 Serena 或启用后恢复读屏时预热。进程验证模型与依赖，使用固定例句生成最多 12 个音频 token，丢弃样本后才报告就绪。等候中的中英文回复按顺序进入同一进程，不会额外启动第二份模型。
- MLX 空闲缓冲区缓存上限为 256 MiB。模型权重及运算所需的内存另计。解码按约一秒音频分块进行，最后一块可以更短。整句通过校验后才交给播放器。
- 关闭 Serena、停止预热、停止朗读、暂停读屏或退出会取消相关任务。预热或合成完成后空闲 90 秒会释放模型。下次直接合成实际句子，省去额外的预热片段。
- 收到系统内存压力通知时，应用会释放空闲模型。就绪期间还会每 5 秒复查可用的系统压力指标，连续两次警告时提前释放。正在合成的句子可继续完成。后续请求会等到压力缓解，再按需加载同一声线。

应用在收到完整且通过校验的 WAV 后开始播放。如果隔离规则不可用、文件校验失败、合成超时或音频无效，请检查界面提示。无需为语音模型开放网络权限。系统语音可独立使用。

如果预热、合成或播放器启动失败，界面会显示 **Serena 已暂停**。尚未开始的文字保留在内存队列中。点 **重试 Serena** 继续用同一声音，或点 **改用系统语音** 主动关闭 Serena，让 macOS 朗读尚未播放的内容。直接切换开关、停止朗读或暂停读屏会清空队列。若播放已开始后中断，应用会跳过这段音频，避免重读已听到的部分。

气泡末行改写时，应用会核对最近的排版和没变的完整行或句子。如果旧稿仍整条在队列里，就替换旧稿并复用可用的音频。若旧稿已开始播放，只补读变化的末尾。没有稳定的消息编号时，文字识别出错、相同开头的独立消息或大幅改写仍可能导致误判。

### 固定例句的静默测试

运行 **/bin/bash test.sh --serena** 可以复测。每条固定例句经过模拟气泡更新、重复帧、语音队列和 WAV 解码。测试逐条核对送入模型的完整原文、合成次数、系统语音调用次数和音频数量，不捕获屏幕或输出到扬声器。

本机一次优化构建的静默测试启用了与应用相同的内存监测。预热约 7.91 秒，测试进程与模型的合计物理内存占用峰值约 3.63 GiB。以下每条使用一次 Serena 请求，得到一段 WAV，系统语音调用为零。等待时间从提交给语音队列计到能解码完整 WAV，不包含预热、文字识别、等待气泡稳定和音频设备启动。

| 固定例句 | 合成等待 | 音频时长 |
| --- | ---: | ---: |
| 今天的风很轻，good morning。 | 1.28 秒 | 2.16 秒 |
| 春天的风很轻。Good morning. 我们一起散步吧。 | 1.98 秒 | 3.68 秒 |
| Good morning，今天的风很轻。 | 1.37 秒 | 2.48 秒 |
| Good morning. How are you today? | 1.24 秒 | 2.16 秒 |
| 今天的天气真不错。等忙完了，我们一起去河边散散步，好吗？ | 2.81 秒 | 5.36 秒 |
| 今天练习 English speaking 然后一起散步。 | 1.92 秒 | 3.68 秒 |

系统负载和模型生成结果会影响数字。静默测试能检查选声与合成路径。要核对听感，请在「正在等待新回复」时让 Skydive 显示一条新的中英混合气泡，观察是否显示「正在朗读 · Serena」，并听完整句，留意是否换声或重播。测试期间不要点试听。

### 按需加载和提前预热的对照测量

以下使用同一条固定例句，分别启动新进程。不同次生成的音频时长略有变化，数字仅供参考。

| 测试 | 后台准备 | 首句等待 | 应用和进程合计峰值 |
| --- | ---: | ---: | ---: |
| 按需合成 | 无 | 7.04 秒到完整 WAV | 3.82 GiB |
| 预热后合成 | 5.29 秒 | 1.89 秒到完整 WAV | 3.82 GiB |
| 预热后实际播放 | 5.33 秒 | 2.44 秒到播放器启动 | 3.77 GiB |

前两行各连续生成四次，峰值包含四次合成。最后一行播放一次。等待期间应用和模型合计约 2.81 GiB，提前释放后约 36 MiB。使用 macOS 的物理内存占用指标取样。连续合成时曾出现整机内存压力警告。计时不包含用户授权、屏幕捕获、文字识别或扬声器实际出声的延迟。若首句在就绪前到来，还要等待剩余的准备时间。

## 可选诊断

使用构建脚本打印的应用路径替换下方示例路径。以下诊断只处理固定例句，不开启读屏。一次运行一条，避免重复加载模型。

```bash
app=".runtime/builds/Voice.XXXXXX/Skydive Voice.app"
"$app/Contents/MacOS/SkydiveVoice" --check-qwen
```

| 参数 | 行为 |
| --- | --- |
| `--check-qwen` | 直接合成四次，计时到完整 WAV，不播放 |
| `--check-preload` | 先静默预热，再合成四次，分开报告准备与合成时间，不播放 |
| `--listen-preloaded` | 先开启 Serena，等待就绪再朗读一次，报告播放器启动时间 |
| `--listen-serena` | 开启 Serena 后马上提交例句，等待时间包含尚未完成的预热 |
| `--listen-system` | 用系统语音试听一次 |
