import AppKit
import Foundation

// MARK: - Capture Item & History Model

enum CaptureMediaKind: String, Codable {
    case screenshot
    case scrolling
    case videoMP4
    case animatedGIF
}

struct CaptureRecord: Identifiable, Codable {
    let id: String
    let filename: String
    let filePath: String
    let kind: CaptureMediaKind
    let pixelWidth: Int
    let pixelHeight: Int
    let createdAt: Date
    var durationSeconds: Double?

    var fileURL: URL {
        URL(fileURLWithPath: filePath)
    }

    var sizeLabel: String {
        if let dur = durationSeconds, dur > 0 {
            return String(format: "%d×%d · %.1fs", pixelWidth, pixelHeight, dur)
        }
        return "\(pixelWidth) × \(pixelHeight)"
    }
}

enum OverlayCorner: String, CaseIterable, Codable {
    case bottomLeft = "左下角 (CleanShot 经典)"
    case bottomRight = "右下角"
    case topRight = "右上角"
    case topLeft = "左上角"
}

// MARK: - Global App Preferences & History Store

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var saveDirectoryPath: String {
        didSet { UserDefaults.standard.set(saveDirectoryPath, forKey: "csx_saveDir") }
    }
    @Published var autoCopyToClipboard: Bool {
        didSet { UserDefaults.standard.set(autoCopyToClipboard, forKey: "csx_autoCopy") }
    }
    @Published var autoSaveToDisk: Bool {
        didSet { UserDefaults.standard.set(autoSaveToDisk, forKey: "csx_autoSave") }
    }
    @Published var playShutterSound: Bool {
        didSet { UserDefaults.standard.set(playShutterSound, forKey: "csx_sound") }
    }
    @Published var includeWindowShadow: Bool {
        didSet { UserDefaults.standard.set(includeWindowShadow, forKey: "csx_winShadow") }
    }
    @Published var overlayCorner: OverlayCorner {
        didSet { UserDefaults.standard.set(overlayCorner.rawValue, forKey: "csx_corner") }
    }
    @Published var overlayAutoDismissSeconds: Double {
        didSet { UserDefaults.standard.set(overlayAutoDismissSeconds, forKey: "csx_dismissSec") }
    }
    @Published var recordFPS: Int {
        didSet { UserDefaults.standard.set(recordFPS, forKey: "csx_fps") }
    }
    @Published var showClickHighlights: Bool {
        didSet { UserDefaults.standard.set(showClickHighlights, forKey: "csx_clicks") }
    }
    @Published var showKeystrokesHUD: Bool {
        didSet { UserDefaults.standard.set(showKeystrokesHUD, forKey: "csx_keys") }
    }
    @Published var enableCameraPiP: Bool {
        didSet { UserDefaults.standard.set(enableCameraPiP, forKey: "csx_camPiP") }
    }
    @Published var recordMicrophone: Bool {
        didSet { UserDefaults.standard.set(recordMicrophone, forKey: "csx_mic") }
    }
    @Published var desktopIconsHidden: Bool = false

    /// 记住上一次区域截屏的屏幕坐标，供「恢复上次选区截屏」一键复用
    var lastCapturedRect: CGRect? {
        get {
            guard let str = UserDefaults.standard.string(forKey: "csx_lastRect") else { return nil }
            let r = NSRectFromString(str)
            return r.width > 4 && r.height > 4 ? r : nil
        }
        set {
            if let r = newValue {
                UserDefaults.standard.set(NSStringFromRect(r), forKey: "csx_lastRect")
            }
        }
    }

    @Published private(set) var history: [CaptureRecord] = []

    private let historyFileURL: URL

    private init() {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures")
        let defaultSaveDir = pictures.appendingPathComponent("CleanShotX_Captures")
        try? FileManager.default.createDirectory(at: defaultSaveDir, withIntermediateDirectories: true)

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let storeDir = appSupport.appendingPathComponent("CleanShotXClone")
        try? FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
        self.historyFileURL = storeDir.appendingPathComponent("capture_history.json")

        let ud = UserDefaults.standard
        self.saveDirectoryPath = ud.string(forKey: "csx_saveDir") ?? defaultSaveDir.path
        self.autoCopyToClipboard = ud.object(forKey: "csx_autoCopy") as? Bool ?? true
        self.autoSaveToDisk = ud.object(forKey: "csx_autoSave") as? Bool ?? false
        self.playShutterSound = ud.object(forKey: "csx_sound") as? Bool ?? true
        self.includeWindowShadow = ud.object(forKey: "csx_winShadow") as? Bool ?? true
        if let rawCorner = ud.string(forKey: "csx_corner"), let c = OverlayCorner(rawValue: rawCorner) {
            self.overlayCorner = c
        } else {
            self.overlayCorner = .bottomLeft
        }
        let dismiss = ud.double(forKey: "csx_dismissSec")
        self.overlayAutoDismissSeconds = dismiss > 0 ? dismiss : 12.0
        let fps = ud.integer(forKey: "csx_fps")
        self.recordFPS = fps > 0 ? fps : 30
        self.showClickHighlights = ud.object(forKey: "csx_clicks") as? Bool ?? true
        self.showKeystrokesHUD = ud.object(forKey: "csx_keys") as? Bool ?? true
        self.enableCameraPiP = ud.object(forKey: "csx_camPiP") as? Bool ?? false
        self.recordMicrophone = ud.object(forKey: "csx_mic") as? Bool ?? false

        // 检测当前桌面图标是否被隐藏
        self.desktopIconsHidden = Self.readFinderCreateDesktopFlag() == false
        loadHistory()
    }

    var saveDirectoryURL: URL {
        let url = URL(fileURLWithPath: saveDirectoryPath)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    var historyCacheDirectoryURL: URL {
        let dir = saveDirectoryURL.appendingPathComponent(".history_vault")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func makeTimestampFilename(prefix: String = "CleanShot", ext: String = "png") -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(prefix) \(fmt.string(from: Date())).\(ext)"
    }

    func registerCapture(image: NSImage, kind: CaptureMediaKind = .screenshot) -> CaptureRecord? {
        let id = UUID().uuidString.prefix(8).lowercased()
        let filename = makeTimestampFilename(prefix: kind == .scrolling ? "CleanShot Scroll" : "CleanShot", ext: "png")
        let targetDir = autoSaveToDisk ? saveDirectoryURL : historyCacheDirectoryURL
        let fileURL = targetDir.appendingPathComponent("\(id)_\(filename)")

        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let pngData = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        do {
            try pngData.write(to: fileURL, options: .atomic)
        } catch {
            return nil
        }

        if autoCopyToClipboard {
            ClipboardHelper.copyImage(image, fileURL: fileURL)
        }
        if playShutterSound {
            ShutterSoundPlayer.playCaptureSound()
        }

        let rec = CaptureRecord(
            id: String(id),
            filename: filename,
            filePath: fileURL.path,
            kind: kind,
            pixelWidth: rep.pixelsWide,
            pixelHeight: rep.pixelsHigh,
            createdAt: Date(),
            durationSeconds: nil
        )
        appendRecord(rec)
        return rec
    }

    func registerVideoCapture(fileURL: URL, kind: CaptureMediaKind, pixelSize: CGSize, duration: Double) -> CaptureRecord {
        let id = UUID().uuidString.prefix(8).lowercased()
        let rec = CaptureRecord(
            id: String(id),
            filename: fileURL.lastPathComponent,
            filePath: fileURL.path,
            kind: kind,
            pixelWidth: Int(pixelSize.width),
            pixelHeight: Int(pixelSize.height),
            createdAt: Date(),
            durationSeconds: duration
        )
        if autoCopyToClipboard {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([fileURL as NSURL])
        }
        appendRecord(rec)
        return rec
    }

    func saveRecordToUserFolder(_ record: CaptureRecord) -> URL? {
        let destURL = saveDirectoryURL.appendingPathComponent(record.filename)
        if record.fileURL.standardizedFileURL == destURL.standardizedFileURL {
            return destURL
        }
        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                let unique = "\(UUID().uuidString.prefix(4))_\(record.filename)"
                let alt = saveDirectoryURL.appendingPathComponent(unique)
                try FileManager.default.copyItem(at: record.fileURL, to: alt)
                return alt
            } else {
                try FileManager.default.copyItem(at: record.fileURL, to: destURL)
                return destURL
            }
        } catch {
            return nil
        }
    }

    func deleteRecord(_ record: CaptureRecord) {
        history.removeAll { $0.id == record.id }
        try? FileManager.default.removeItem(at: record.fileURL)
        persistHistory()
    }

    func clearExpiredHistory(olderThanDays days: Int = 30) {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        let expired = history.filter { $0.createdAt < cutoff }
        for item in expired {
            if item.filePath.contains(".history_vault") {
                try? FileManager.default.removeItem(at: item.fileURL)
            }
        }
        history.removeAll { $0.createdAt < cutoff }
        persistHistory()
    }

    private func appendRecord(_ record: CaptureRecord) {
        DispatchQueue.main.async {
            self.history.insert(record, at: 0)
            if self.history.count > 120 {
                self.history = Array(self.history.prefix(120))
            }
            self.persistHistory()
        }
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyFileURL),
              let decoded = try? JSONDecoder().decode([CaptureRecord].self, from: data) else {
            return
        }
        self.history = decoded.filter { FileManager.default.fileExists(atPath: $0.filePath) }
    }

    private func persistHistory() {
        guard let data = try? JSONEncoder().encode(history) else { return }
        try? data.write(to: historyFileURL, options: .atomic)
    }

    // MARK: - Hide / Show Desktop Icons (CleanShot X 经典功能)

    func toggleDesktopIcons() {
        let shouldShow = desktopIconsHidden
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        proc.arguments = ["write", "com.apple.finder", "CreateDesktop", "-bool", shouldShow ? "true" : "false"]
        try? proc.run()
        proc.waitUntilExit()

        let killFinder = Process()
        killFinder.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        killFinder.arguments = ["Finder"]
        try? killFinder.run()
        killFinder.waitUntilExit()

        desktopIconsHidden = !shouldShow
        ToastHUD.show(
            title: desktopIconsHidden ? "已隐藏桌面图标" : "已恢复显示桌面图标",
            subtitle: desktopIconsHidden ? "截屏录屏更清爽 · 随时在菜单栏一键恢复" : "桌面文件已重新显示",
            symbolName: desktopIconsHidden ? "eye.slash.fill" : "eye.fill"
        )
    }

    private static func readFinderCreateDesktopFlag() -> Bool {
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        proc.arguments = ["read", "com.apple.finder", "CreateDesktop"]
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "1"
            return !(out == "0" || out == "false" || out == "no")
        } catch {
            return true
        }
    }
}

// MARK: - Clipboard & Sound & Toast Helpers

enum ClipboardHelper {
    static func copyImage(_ image: NSImage, fileURL: URL? = nil) {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            pb.setData(png, forType: .png)
            pb.setData(tiff, forType: .tiff)
        } else {
            pb.writeObjects([image])
        }
    }

    static func copyText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    static func readImageFromClipboard() -> NSImage? {
        let pb = NSPasteboard.general
        if let img = NSImage(pasteboard: pb) {
            return img
        }
        return nil
    }
}

enum ShutterSoundPlayer {
    static func playCaptureSound() {
        let systemSoundPath = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        if FileManager.default.fileExists(atPath: systemSoundPath),
           let sound = NSSound(contentsOfFile: systemSoundPath, byReference: true) {
            sound.play()
        } else {
            NSSound(named: NSSound.Name("Tink"))?.play()
        }
    }
}

// MARK: - Lightweight Floating Toast Notification HUD

final class ToastHUD {
    private static var currentWindow: NSPanel?
    private static var dismissWorkItem: DispatchWorkItem?

    static func show(title: String, subtitle: String = "", symbolName: String = "checkmark.circle.fill", duration: Double = 2.4) {
        DispatchQueue.main.async {
            dismissWorkItem?.cancel()
            currentWindow?.orderOut(nil)

            let width: CGFloat = 340
            let height: CGFloat = subtitle.isEmpty ? 54 : 68
            guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
            let x = screen.visibleFrame.midX - width / 2
            let y = screen.visibleFrame.maxY - height - 36

            let panel = NSPanel(
                contentRect: NSRect(x: x, y: y, width: width, height: height),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .statusBar
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.appearance = NSAppearance(named: .vibrantDark)
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 16
            effect.layer?.borderWidth = 1
            effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor

            let iconView = NSImageView(frame: NSRect(x: 16, y: (height - 26) / 2, width: 26, height: 26))
            if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
                iconView.image = img.withSymbolConfiguration(cfg)
                iconView.contentTintColor = NSColor.systemCyan
            }
            effect.addSubview(iconView)

            let titleLabel = NSTextField(labelWithString: title)
            titleLabel.font = .systemFont(ofSize: 13.5, weight: .bold)
            titleLabel.textColor = .white
            titleLabel.lineBreakMode = .byTruncatingTail
            titleLabel.frame = NSRect(x: 52, y: subtitle.isEmpty ? (height - 19) / 2 : height - 30, width: width - 66, height: 19)
            effect.addSubview(titleLabel)

            if !subtitle.isEmpty {
                let subLabel = NSTextField(labelWithString: subtitle)
                subLabel.font = .systemFont(ofSize: 11.5, weight: .regular)
                subLabel.textColor = NSColor.white.withAlphaComponent(0.75)
                subLabel.lineBreakMode = .byTruncatingTail
                subLabel.frame = NSRect(x: 52, y: 12, width: width - 66, height: 16)
                effect.addSubview(subLabel)
            }

            panel.contentView = effect
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                panel.animator().alphaValue = 1
            }
            currentWindow = panel

            let work = DispatchWorkItem {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    panel.animator().alphaValue = 0
                }, completionHandler: {
                    panel.orderOut(nil)
                })
            }
            dismissWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }
}
