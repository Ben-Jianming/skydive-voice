import AppKit
import SwiftUI

struct Mark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.04, green: 0.62, blue: 0.57),
                            Color(red: 0.02, green: 0.29, blue: 0.35),
                        ],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "waveform")
                .font(.system(size: 29, weight: .medium))
                .foregroundStyle(.white)
                .offset(y: 1)
        }.frame(width: 56, height: 56)
    }
}

struct Dashboard: View {
    @ObservedObject var reader: Reader
    var hide: () -> Void
    @State private var confirmSerena = false
    @Environment(\.colorScheme) var scheme
    var accent: Color {
        scheme == .dark
            ? Color(red: 0.29, green: 0.85, blue: 0.75) : Color(red: 0.02, green: 0.42, blue: 0.39)
    }
    var voiceDetail: String {
        if let issue = reader.voiceIssue { return issue }
        guard reader.serena else { return "默认使用 macOS 语音。Serena 需要另备本机模型。" }
        switch reader.modelState {
        case .warming: return "新回复会按序等候。如系统询问，请确认模型文件夹访问权限。"
        case .ready: return "空闲 90 秒后释放模型，内存紧张时会提前释放。"
        case .released: return "下一条中文短句到来时会重新加载模型。"
        case .loading: return "正在为当前中文短句准备本机语音。"
        case .constrained: return "内存压力恢复正常后，下次朗读会按需加载。"
        }
    }
    var detail: String {
        switch reader.state {
        case .waiting:
            return "打开 Skydive 提问，新的白色回复气泡会自动朗读。"
        case .starting:
            return
                "首次识别可能需要一分钟。已经显示的气泡不会重读。"
        case .ready:
            return
                "自动朗读新回复，英文和中英混合句由系统按原文分段朗读。"
        case .paused: return "已停止读屏。可以先试听固定例句，或开始自动朗读新回复。"
        case .permission:
            return
                "请在系统设置中允许 Skydive Voice 录屏，再点“检查权限”。无需授权即可试听固定例句。"
        case .error: return "识别失败，请确认 Skydive 可见后重试。"
        case .interrupted: return "窗口捕获已中断，重新启动朗读即可继续。"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Mark().accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Skydive Voice 0.2").font(
                        .system(size: 23, weight: .semibold, design: .rounded))
                    Text("中文  /  English").font(.system(size: 14, weight: .medium)).foregroundStyle(
                        .secondary)
                }
                Spacer()
                if reader.state == .starting { ProgressView().controlSize(.small) }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle().fill(reader.running ? accent : .secondary).frame(width: 9, height: 9)
                    Text(
                        reader.speaking?.title
                            ?? reader.state.rawValue
                    )
                    .font(.system(size: 16, weight: .semibold))
                }
                Text(detail).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
                if let lang = reader.missing {
                    Text(lang == .mandarin ? "普通话语音不可用" : "英语语音不可用")
                        .foregroundStyle(.orange)
                }
                if reader.state == .permission {
                    Button("请求录屏权限…") {
                        _ = CGRequestScreenCaptureAccess()
                        reader.start()
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Toggle(
                        "Serena · 本机中文",
                        isOn: Binding(
                            get: { reader.serena },
                            set: { value in
                                if value { confirmSerena = true } else { reader.setSerena(false) }
                            }
                        )
                    ).toggleStyle(.switch).tint(accent)
                    Spacer()
                    Button("试听中文") { reader.preview() }
                        .disabled(reader.speaking != nil || CommandLine.arguments.contains("--silent"))
                }
                HStack(spacing: 7) {
                    if reader.serena {
                        if reader.modelState == .warming || reader.modelState == .loading {
                            ProgressView().controlSize(.small)
                        } else {
                            Circle().fill(reader.modelState == .ready ? Color.green : Color.secondary)
                                .frame(width: 8, height: 8)
                        }
                        Text(reader.modelState.title).fontWeight(.medium)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(voiceDetail)
                        .foregroundStyle(reader.voiceIssue == nil ? Color.secondary : .orange)
                        .fixedSize(horizontal: false, vertical: true)
                }.font(.callout).frame(minHeight: 38, alignment: .leading)
            }
            .alert("本次使用 Serena 朗读纯中文？", isPresented: $confirmSerena) {
                Button("取消", role: .cancel) {}
                Button("仅本次启用") { reader.setSerena(true) }
            } message: {
                Text(
                    "开启后会在本机静默预热 Qwen3-TTS，等待时约占 2.8 GiB 内存，空闲 90 秒后释放。内存紧张、英文、混合句及长句使用系统语音。切换会清空队列，失败时自动回退，不会下载文件。"
                )
            }
            HStack(spacing: 12) {
                Text("语速").fontWeight(.medium)
                Slider(value: $reader.speed, in: 0.65...1.3, step: 0.05)
                    .accessibilityLabel("朗读速度").tint(accent)
                Text(String(format: "%.2f×", reader.speed)).monospacedDigit().frame(
                    width: 52, alignment: .trailing)
            }
            HStack(spacing: 10) {
                Button {
                    if reader.running { reader.stop() } else { reader.start() }
                } label: {
                    Label(
                        reader.running
                            ? "暂停读屏" : reader.state == .permission ? "检查权限" : "开始读屏",
                        systemImage: reader.running ? "pause.fill" : "play.fill"
                    )
                    .frame(minWidth: 108)
                }.buttonStyle(.borderedProminent).tint(accent)
                Button(reader.speaking == nil && reader.modelState == .warming ? "停止预热" : "停止朗读") {
                    reader.silence()
                }.disabled(!reader.canStop)
                Spacer()
                Button("隐藏", action: hide).help("在菜单栏继续运行")
            }.controlSize(.large)
            Divider()
            HStack {
                Image(systemName: "lock.fill").accessibilityHidden(true)
                Text("仅在本机处理 · 不保存朗读记录")
                Spacer()
                if let guide = Bundle.main.url(forResource: "Guide", withExtension: "txt") {
                    Button("使用说明") { NSWorkspace.shared.open(guide) }.buttonStyle(.link)
                }
                Button("退出") { NSApp.terminate(nil) }.buttonStyle(.link).keyboardShortcut("q")
            }.font(.callout).foregroundStyle(.secondary)
        }.padding(.horizontal, 24).padding(.top, 15).padding(.bottom, 22)
            .frame(width: 454)
    }
}
