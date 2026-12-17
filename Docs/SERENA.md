# 可选的本机中文语音 Serena

[返回快速开始](../README.md) · [锁定的 Python 包](../Qwen/requirements.lock) · [模型清单](../Qwen/model.json) · [文件校验值](../Qwen/model.sha256)

默认系统声音无需执行下列步骤。Serena 使用 [Qwen3-TTS CustomVoice](https://huggingface.co/Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice) 的 [MLX 6-bit 模型快照](https://huggingface.co/mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-6bit/tree/1c6c0ff58c43afa8df571facde2efa077efd85e2) 和 [MLX-Audio 0.6.12](https://pypi.org/project/mlx-audio/0.6.12/)。模型与各依赖适用各自上游的使用条款和许可。

## 准备环境

在 Apple Silicon Mac 上使用 macOS 26 或更高版本、原生 arm64 CPython 3.11 以及系统自带的 `/usr/bin/sandbox-exec`。已验证的配置使用 16 GiB 统一内存，整句合成时观察到约 7 GiB 峰值和短暂内存压力警告。请为模型、依赖及临时文件预留至少 6 GB 磁盘空间。

先按快速开始构建应用。下方命令均在仓库根目录运行，适合全新目录。下载依赖和权重需要联网，建议先审阅清单。遇到版本或摘要不匹配时停止并核对来源，保留系统朗读。

### 1. 创建独立 Python 环境

安装清单包含 43 个 wheel，总计约 108 MB。请使用空的 `.runtime/venv` 路径。

```bash
(
  set -eu
  test ! -e .runtime/venv
  python3.11 -m venv .runtime/venv
  .runtime/venv/bin/python3.11 -m pip --isolated install \
    --index-url https://pypi.org/simple --only-binary=:all: \
    --require-hashes -r Qwen/requirements.lock
  .runtime/venv/bin/python3.11 -m pip check
)
```

### 2. 下载并校验固定模型

共 12 个文件，约 2.70 GB。保留 `speech_tokenizer/` 子目录。两份权重使用上游 SHA-256，其余文件的校验值来自同一固定提交。以下命令在目标目录已经存在时停止。

```bash
(
  set -eu
  revision=1c6c0ff58c43afa8df571facde2efa077efd85e2
  repo=mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-6bit
  mkdir .runtime/model
  mkdir .runtime/model/speech_tokenizer
  while read -r digest file; do
    curl --fail --location --retry 2 --proto '=https' --proto-redir '=https' \
      --output ".runtime/model/$file" \
      "https://huggingface.co/$repo/resolve/$revision/$file"
  done < Qwen/model.sha256
  cd .runtime/model
  shasum -a 256 -c ../../Qwen/model.sha256
)
```

应用只查找 `.runtime/venv/bin/python3.11` 和 `.runtime/model/`。请把应用保留在构建目录的原始位置，模型目录中不要添加其他文件、下载缓存或符号链接。

### 3. 先试听，再开始读屏

打开应用，保持读屏暂停。点 **试听中文** 听系统声音。打开 **Serena · 本机中文**，确认 **仅本次启用**，再点 **试听中文**。两次播放使用同一句固定的中文，均无需录屏权限。

应用在收到完整且通过校验的 WAV 后开始播放。如果隔离规则不可用、文件校验失败、合成超时或音频无效，请检查界面提示。无需为语音模型开放网络权限。系统语音可独立使用。

## 可选诊断

使用构建脚本打印的应用路径替换下方示例路径。以下诊断只处理固定例句，不开启读屏。一次运行一条，避免重复加载模型。

```bash
app=".runtime/builds/Voice.XXXXXX/Skydive Voice.app"
"$app/Contents/MacOS/SkydiveVoice" --check-qwen
```

`--check-qwen` 连续合成四次但不播放。替换为 `--listen-system` 或 `--listen-serena` 可单独试听对应声音。
