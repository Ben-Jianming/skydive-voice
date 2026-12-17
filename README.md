# Skydive Voice

**[下载 Mac 安装包（DMG）](https://github.com/Ben-Jianming/skydive-voice/releases/download/v0.2/Skydive-Voice-0.2-macOS-universal.dmg)** · [0.2 更新说明与校验值](https://github.com/Ben-Jianming/skydive-voice/releases/tag/v0.2) · [配置 Serena](Docs/SERENA.md)

**让 Mac 自动朗读 Skydive 的新回复。** 中文读普通话，英文读英语，混合句按原文顺序切换。气泡出现后无需点选文字。

A macOS menu bar app that reads new Skydive reply bubbles aloud in Mandarin and English. Recognition and speech run locally. No API key is required.

这是独立开发的非官方工具。当前为 **0.2 预览版**，默认使用 macOS 语音。开启可选的 Serena 后，应用会自动在本机加载中文语音模型并静默预热。

## 快速开始

需要 macOS 15 或更高版本和可用的中文、英文系统语音。DMG 包含 Apple 芯片和 Intel 两种架构。使用系统语音无需开发工具、Python 或额外模型。

打开 DMG，把 **Skydive Voice** 拖到 **Applications（应用程序）**，弹出磁盘映像。首次使用前请先暂停其他版本的读屏。

> **签名说明**　安装版使用临时签名，未经 Apple 公证。请核对发布页的 SHA-256。若 macOS 提示无法验证开发者，请先阅读 [Apple 安全打开 App 指南](https://support.apple.com/zh-cn/102445)，仅在确信来源和完整性时自行决定是否打开。若提示文件损坏或含有恶意软件，请停止使用。

1. 在“应用程序”中打开 **Skydive Voice**。启动时读屏处于暂停状态。点 **试听中文** 可以先检查声音，无需录屏权限。
2. 打开 Skydive。回到 Skydive Voice，点 **开始读屏**。如果系统要求授权，在 **系统设置 → 隐私与安全性 → 屏幕与系统音频录制** 中允许当前构建录屏。按系统提示重新打开应用，再检查权限或开始读屏。
3. 等界面显示 **正在等待新回复** 后，在 Skydive 中生成一条新回复。开始读屏前就存在的气泡通常不会重读。
4. **停止朗读** 清空当前队列。**暂停读屏** 同时停止捕获。隐藏主窗口后，可以从菜单栏继续操作。

安装版和源码预览版使用不同的应用标识。macOS 可能要求分别授予录屏权限。已有 Serena 环境的用户可以[复用本机模型](Docs/SERENA.md)。

## 选择声音

| 回复内容 | 默认 | 开启 Serena 后 |
| --- | --- | --- |
| 纯中文短句 | macOS 普通话 | 本机 Qwen3-TTS · Serena |
| 英文或单独数字 | macOS 英语 | macOS 英语 |
| 中英混合 | macOS 按语言分段 | macOS 按语言分段 |
| 超过 96 个 Unicode 标量或含不支持的特殊标记 | 系统语音 | 系统语音 |

[配置本机 Serena](Docs/SERENA.md) 需要 Apple Silicon、macOS 26 或更高版本、CPython 3.11 和单独下载的模型。开关只对当前运行的应用生效。加载、合成或播放失败时，应用会关闭 Serena 并尝试用系统语音重读当前句。

开启后等待绿色 **Serena 已就绪**，无需先点试听。预热只使用固定例句，不会发声。此时收到的中文短句会排队等候。应用分块解码音频，整句校验通过后再播放。空闲 90 秒或持续内存紧张时释放模型。看到 **模型已释放** 时，下一条中文短句会按需加载，等待时间会变长。

一次固定例句测试中，后台准备约 5.3 秒，就绪后从提交句子到播放器启动约 2.4 秒。此计时不包含气泡出现和文字识别。详见[内存、回退与复测方法](Docs/SERENA.md)。

## 识别与隐私

- [ScreenCaptureKit](Sources/Overlay.swift) 按所属应用、窗口层级和尺寸筛选悬浮窗。匹配失败时等待或停止，不会切换到全屏捕获。音频捕获关闭。
- [Vision](Sources/Labels.swift) 在本机识别浅色圆角气泡，[回复跟踪器](Sources/Reading.swift) 过滤重复内容。应用不写入截图、识别历史或朗读录音。
- 可选的 [Serena 合成进程](Qwen/worker.py) 通过匿名管道收发文字和音频。[进程隔离规则](Qwen/offline.sb) 禁止网络访问。合成时无需远程语音服务。
- Skydive Voice 不修改 Skydive。Skydive 自身如何处理用户输入由其独立决定。请避免在他人能听见的环境中自动朗读敏感回复。

Skydive 的窗口层级、配色或气泡样式变化可能导致漏读。OCR 也可能读错标点、数字或生僻字。如果界面始终显示等待，请确认 Skydive 已打开，新版应用已单独获得录屏权限，且出现的是新气泡。避免同时启用多个朗读工具。

## 从源码构建与测试

需要带 macOS SDK 的 Swift 6 开发工具。以下命令获取当前代码并生成独立的项目版应用。

```bash
git clone https://github.com/Ben-Jianming/skydive-voice.git
cd skydive-voice
/bin/bash build.sh
```

脚本会在 `.runtime/builds/` 下创建独立目录，打印应用的完整路径。它不会启动应用、覆盖旧版或下载依赖。项目版的 Serena 使用该项目的 `.runtime/`。GitHub 的 `v0.2` 标签保留最初的源码预览，安装包对应的构建提交见[发布页](https://github.com/Ben-Jianming/skydive-voice/releases/tag/v0.2)。

使用下列命令运行测试、制作通用 DMG，并验证镜像和复制后的应用。打包脚本使用临时签名，输出在 `dist/` 下的新目录中。

```bash
/bin/bash test.sh
image=$(/bin/bash build.sh --dmg)
python3 -ISB Tests/check_dmg.py "$image"
```

测试使用 Swift 6、Python 3 标准库和模拟数据，覆盖语言分段、去重、预热期间排队、文件访问、内存压力、空闲释放、音频格式、取消与回退。无需录屏权限、模型或真实音频设备。0.1 曾验证真实纯中文气泡。0.2 已用本机模型和固定例句验证播放，真实气泡的端到端延迟仍需另测。

仓库提供源代码、测试、构建脚本和依赖清单。模型权重、第三方软件包与 Skydive 应用均需另行获取。本项目尚未指定开源许可证。
