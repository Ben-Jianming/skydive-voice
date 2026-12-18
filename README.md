# Skydive Voice

**[下载 Mac 安装包（DMG）](https://github.com/Ben-Jianming/skydive-voice/releases/download/serena-bilingual/Skydive-Voice-macOS-universal.dmg)** · [下载 ZIP](https://github.com/Ben-Jianming/skydive-voice/releases/download/serena-bilingual/Skydive-Voice-macOS-universal.zip) · [更新说明与校验值](https://github.com/Ben-Jianming/skydive-voice/releases/tag/serena-bilingual) · [配置 Serena](Docs/SERENA.md)

**让 Mac 自动朗读 Skydive 的新回复。** 开启 Serena 后，她会用同一种声音读完「今天的风很轻，good morning。」气泡出现后无需点选文字。

A macOS menu bar app that reads new Skydive reply bubbles aloud in Mandarin and English. Recognition and speech run locally. No API key is required.

Skydive Voice 是独立开发的非官方工具。默认使用 macOS 系统语音。配置本机模型并开启 Serena 后，应用会静默预热，中文、英文和中英混句都由 Serena 朗读。

## 如何避免重复朗读

1. 先暂停其他 Voice 和 Reader 的读屏。看到「暂停读屏」表示那份应用仍在监听，隐藏窗口也会继续朗读。应用会阻止同一用户同时启用多份支持互斥的读屏程序。如果列出了无法自动检查的旧应用，请确认它们都已暂停，再点「旧版已暂停，继续」。
2. 在新版打开「Serena · 中英同一声线」，选「仅本次启用」。等到「Serena 已就绪」，点「试听中英」即可听固定例句，无需录屏权限。项目版请留在原构建目录中，以便继续使用本机模型。
3. 所有捕获窗口共享气泡记录。连续更新先合并，识别较慢时最多等待约 2.8 秒再提交当前片段。气泡在排队或合成期间改稿，应用会尽量用新稿替换尚未播放的整条旧稿。如果已经开始播放，应用只补读新增内容或改写后的末尾。手动试听可以重复。

文字识别拿不到稳定的消息编号。应用根据完整行、句子和最近的排版推断改写，保留可确认的相同开头。若气泡消失后约 8 秒内相同文字又出现，可能被当作同一条回复。相同开头的不同消息、识别错误或大幅改写仍可能造成漏读或重读。短期记录只放在内存里，暂停读屏时清空。进程互斥使用空的本机临时文件，不写入语音、文字或截图。

## 快速开始

需要 macOS 15 或更高版本和可用的中文、英文系统语音。DMG 和 ZIP 内含同一份通用应用，支持 Apple 芯片和 Intel。发布包内的应用已使用 Developer ID 签名并通过 Apple 公证。使用系统语音无需开发工具、Python 或额外模型。

打开 DMG，把 **Skydive Voice** 拖到 **Applications（应用程序）**，弹出磁盘映像。选择 ZIP 时，解压后把应用拖到同一位置即可。两种方式任选其一。首次使用前请先暂停其他副本的读屏。

> **下载校验**　请核对[发布页](https://github.com/Ben-Jianming/skydive-voice/releases/tag/serena-bilingual)列出的 SHA-256 和签名信息。若 macOS 提示文件损坏、无法验证开发者或含有恶意软件，请停止安装并参考 [Apple 安全打开 App 指南](https://support.apple.com/zh-cn/102445)。

1. 在“应用程序”中打开 **Skydive Voice**。启动时读屏处于暂停状态。点 **试听中文** 可以先检查声音，无需录屏权限。
2. 打开 Skydive。回到 Skydive Voice，点 **开始读屏**。如果系统要求授权，在 **系统设置 → 隐私与安全性 → 屏幕与系统音频录制** 中允许当前构建录屏。按系统提示重新打开应用，再检查权限或开始读屏。
3. 等界面显示 **正在等待新回复** 后，在 Skydive 中生成一条新回复。开始读屏前就存在的气泡通常不会重读。
4. **停止朗读** 清空当前队列。**暂停读屏** 同时停止捕获。隐藏主窗口后，可以从菜单栏继续操作。

安装版和源码预览版使用不同的应用标识。macOS 可能要求分别授予录屏权限。已有 Serena 环境的用户可以[复用本机模型](Docs/SERENA.md)。

## 选择声音

| 回复内容 | 默认 | 开启 Serena 后 |
| --- | --- | --- |
| 纯中文短句 | macOS 普通话 | 本机 Qwen3-TTS · Serena |
| 英文或单独数字 | macOS 英语 | Serena |
| 中英混合 | macOS 按语言分段 | 整句原文交给 Serena，自动识别语言 |
| 超过 96 个 Unicode 标量 | macOS 按语言分段 | 优先按标点分段，每段都用 Serena |
| 含不支持的特殊控制标记 | 系统语音 | 跳过该条并提示 |

[配置本机 Serena](Docs/SERENA.md) 需要 Apple Silicon、macOS 26 或更高版本、CPython 3.11 和单独下载的模型。匹配清单的本机环境可直接复用。开关只对当前运行的应用生效。

内存紧张时，等待压力缓解后继续使用 Serena。若预热、合成或启动播放失败，可点 **重试 Serena**，或主动选择 **改用系统语音** 朗读尚未播放的内容。播放器启动后若发生中断，应用会提示并跳过当前音频，避免重播。正常切换 Serena 开关会清空队列。

预热只使用固定例句，不会发声。此时收到的回复排队等候。应用分块解码音频，每段校验通过后再播放。空闲 90 秒或持续内存紧张时释放模型。看到 **模型已释放** 时，下次朗读会按需加载，等待时间会变长。

有关历史测量和本地测试方法，详见[内存、回退与复测方法](Docs/SERENA.md)。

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

脚本会在 `.runtime/builds/` 下创建独立目录，打印应用的完整路径。它不会启动应用、覆盖已有应用或下载依赖。项目版的 Serena 使用该项目的 `.runtime/`。安装包对应的构建提交见[发布页](https://github.com/Ben-Jianming/skydive-voice/releases/tag/serena-bilingual)。

使用下列命令运行测试、制作通用 DMG，并验证镜像和复制后的应用。打包脚本使用临时签名，输出在 `dist/` 下的新目录中。

```bash
/bin/bash test.sh
image=$(/bin/bash build.sh --dmg)
python3 -ISB Tests/check_dmg.py "$image"
```

默认测试使用 Swift 6、Python 3 标准库和模拟数据，覆盖进程互斥、跨窗口去重、流式更新、预热排队、文件访问、内存压力、空闲释放、音频格式、取消与回退。无需录屏权限、模型或真实音频设备。

- 运行 **/bin/bash test.sh --ocr** 可额外用本机 Vision 识别程序生成的中文和中英混合气泡图，验证文字顺序、移位、重现和三行气泡的末行改写。不同系统的文字识别结果可能不同。
- 运行 **/bin/bash test.sh --serena** 可额外用已配置的离线 Serena 合成六条固定回复。测试核对原文、模型调用次数、音频数量，并确认系统语音调用为零。两项测试都不读屏、不播放声音，也不下载模型。

仓库提供源代码、测试、构建脚本和依赖清单。模型权重、第三方软件包与 Skydive 应用均需另行获取。本项目尚未指定开源许可证。
