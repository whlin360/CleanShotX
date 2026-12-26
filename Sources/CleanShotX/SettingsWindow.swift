import AppKit
import SwiftUI

// MARK: - CleanShot X Preferences & Global Shortcuts Window

final class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    private init() {}

    func showSettings() {
        if let w = window {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 500),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "CleanShot X · 偏好设置与快捷键中心"
        win.appearance = NSAppearance(named: .darkAqua)
        win.center()
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: SettingsRootView())
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        self.window = win
    }
}

private final class SettingsTabState: ObservableObject {
    @Published var tab: Int = 0
}

private struct SettingsRootView: View {
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var tabState = SettingsTabState()

    var body: some View {
        TabView(selection: $tabState.tab) {
            generalTab
                .tabItem { Label("通用与快取", systemImage: "slider.horizontal.3") }
                .tag(0)

            recordingTab
                .tabItem { Label("录屏与演示", systemImage: "video.badge.waveform") }
                .tag(1)

            shortcutsTab
                .tabItem { Label("全局快捷键", systemImage: "command") }
                .tag(2)
        }
        .padding(18)
        .frame(width: 640, height: 500)
        .background(Color(red: 0.09, green: 0.10, blue: 0.13))
    }

    private var generalTab: some View {
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("默认保存目录").font(.system(size: 13, weight: .semibold))
                        Text(settings.saveDirectoryPath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("更改目录...") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        if panel.runModal() == .OK, let url = panel.url {
                            settings.saveDirectoryPath = url.path
                        }
                    }
                    Button("打开") {
                        NSWorkspace.shared.open(settings.saveDirectoryURL)
                    }
                }
                .padding(.vertical, 4)

                Toggle("截屏/录屏后自动复制到系统剪贴板", isOn: $settings.autoCopyToClipboard)
                Toggle("截屏后立即自动保存原图至默认目录（关闭则仅归档入 30 天历史画廊）", isOn: $settings.autoSaveToDisk)
                Toggle("播放清脆快门音效", isOn: $settings.playShutterSound)
                Toggle("窗口截屏默认保留 macOS 原生透明立体阴影（截窗口时可按空格实时切换）", isOn: $settings.includeWindowShadow)

                Picker("悬浮快取预览卡片弹出角落", selection: $settings.overlayCorner) {
                    ForEach(OverlayCorner.allCases, id: \.self) { c in
                        Text(c.rawValue).tag(c)
                    }
                }

                HStack {
                    Text("悬浮快取卡片自动收起时间")
                    Spacer()
                    Slider(value: $settings.overlayAutoDismissSeconds, in: 4...30, step: 1)
                        .frame(width: 200)
                    Text("\(Int(settings.overlayAutoDismissSeconds)) 秒")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.cyan)
                        .frame(width: 46, alignment: .trailing)
                }
            }
        }
        .padding(12)
    }

    private var recordingTab: some View {
        Form {
            Section {
                Picker("MP4 视频录制帧率", selection: $settings.recordFPS) {
                    Text("15 FPS（轻量省空间）").tag(15)
                    Text("30 FPS（标准高清）").tag(30)
                    Text("60 FPS（极致丝滑演示）").tag(60)
                }
                Toggle("录屏时高亮鼠标左右键点击波纹（左键青色 / 右键橙色）", isOn: $settings.showClickHighlights)
                Toggle("录屏时实时悬浮显示快捷键按键字幕 HUD（教程演示神器）", isOn: $settings.showKeystrokesHUD)
                Toggle("默认开启圆形摄像头画中画 (Facecam PiP)", isOn: $settings.enableCameraPiP)
            }
        }
        .padding(12)
    }

    private var shortcutsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("以下全局快捷键在任意应用前台时均可随时呼出（点击右侧按钮也可立即体验）：")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)

                ForEach(HotkeyAction.allCases, id: \.rawValue) { action in
                    HStack {
                        Text(action.title)
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(action.displayShortcut)
                            .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.cyan)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
                        Button("立即试用") {
                            HotkeyManager.shared.onTrigger?(action)
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.04)))
                }
            }
            .padding(10)
        }
    }
}
