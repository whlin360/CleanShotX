import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - CleanShot X Central Coordinator & Native macOS Menu Bar Controller

final class MenuBarController: NSObject, NSMenuDelegate {
    static let shared = MenuBarController()

    private var statusItem: NSStatusItem!
    private var desktopToggleMenuItem: NSMenuItem!

    private override init() {
        super.init()
    }

    func setup() {
        setupStatusBarItem()
        wireAllModuleCallbacks()
        HotkeyManager.shared.registerAllHotkeys()
        LocalCloudShareServer.shared.ensureStarted()

        // 启动时自动弹出全能捕获坞 + 顶部提示，方便双击打开立即上手
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            AllInOneHUDController.shared.show()
            ToastHUD.show(
                title: "CleanShot X 已就绪并常驻顶部菜单栏",
                subtitle: "按 ⌥⇧A 呼出全能坞 · 按 ⌥⇧4 立即框选截屏",
                symbolName: "camera.viewfinder",
                duration: 3.2
            )
        }
    }

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            if let img = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "CleanShot X") {
                let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
                let configured = img.withSymbolConfiguration(cfg)
                configured?.isTemplate = true
                btn.image = configured
            } else {
                btn.title = "CSX"
            }
            btn.toolTip = "CleanShot X 全功能截屏录屏套件 (⌥⇧A)"
        }

        let menu = NSMenu(title: "CleanShot X")
        menu.delegate = self

        let itemAllInOne = makeItem("✨ 全能捕获坞 (All-In-One)", symbol: "sparkles.rectangle.stack", shortcut: "A", action: #selector(actAllInOne))
        menu.addItem(itemAllInOne)
        menu.addItem(.separator())

        menu.addItem(makeItem("区域截屏 (Capture Area)", symbol: "viewfinder", shortcut: "4", action: #selector(actCaptureArea)))
        menu.addItem(makeItem("区域截屏并弹出工具条", symbol: "slider.horizontal.below.rectangle", shortcut: "", action: #selector(actCaptureAreaWithBar)))
        menu.addItem(makeItem("窗口截屏 (Capture Window)", symbol: "macwindow", shortcut: "W", action: #selector(actCaptureWindow)))
        menu.addItem(makeItem("全屏截屏 (Capture Fullscreen)", symbol: "rectangle.inset.filled", shortcut: "3", action: #selector(actCaptureFullscreen)))
        menu.addItem(makeItem("恢复上次选区截屏", symbol: "arrow.clockwise.circle", shortcut: "R", action: #selector(actCapturePrevious)))

        // 延时自拍子菜单
        let timerItem = NSMenuItem(title: "延时自拍截屏 (Self-Timer)", action: nil, keyEquivalent: "")
        timerItem.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        let timerSub = NSMenu()
        timerSub.addItem(makeItem("3 秒后全屏截屏", symbol: "3.circle", shortcut: "", action: #selector(actTimer3s)))
        timerSub.addItem(makeItem("5 秒后全屏截屏", symbol: "5.circle", shortcut: "", action: #selector(actTimer5s)))
        timerSub.addItem(makeItem("10 秒后全屏截屏", symbol: "10.circle", shortcut: "", action: #selector(actTimer10s)))
        timerItem.submenu = timerSub
        menu.addItem(timerItem)

        menu.addItem(.separator())
        menu.addItem(makeItem("滚动长截图 (Scrolling Capture)", symbol: "scroll", shortcut: "S", action: #selector(actScrollingCapture)))
        menu.addItem(makeItem("屏幕取字 / 二维码 (OCR)", symbol: "text.viewfinder", shortcut: "O", action: #selector(actOCRCapture)))
        menu.addItem(makeItem("选区贴图置顶 (Pin to Screen)", symbol: "pin", shortcut: "P", action: #selector(actPinCapture)))
        menu.addItem(makeItem("录制屏幕视频 / 高清 GIF", symbol: "video", shortcut: "V", action: #selector(actRecordScreen)))

        menu.addItem(.separator())
        menu.addItem(makeItem("从剪贴板打开标注与美化工作台", symbol: "doc.on.clipboard", shortcut: "", action: #selector(actAnnotateFromClipboard)))
        menu.addItem(makeItem("打开本地图片进行标注与背景美化...", symbol: "folder.badge.plus", shortcut: "", action: #selector(actOpenLocalFileAnnotate)))
        menu.addItem(makeItem("从剪贴板直接置顶贴图", symbol: "pin.circle", shortcut: "", action: #selector(actPinFromClipboard)))

        let pinManageItem = NSMenuItem(title: "贴图窗口管理", action: nil, keyEquivalent: "")
        pinManageItem.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)
        let pinSub = NSMenu()
        pinSub.addItem(makeItem("解锁全部鼠标穿透贴图", symbol: "lock.open", shortcut: "", action: #selector(actUnlockPins)))
        pinSub.addItem(makeItem("关闭全部置顶贴图", symbol: "xmark.circle", shortcut: "", action: #selector(actCloseAllPins)))
        pinManageItem.submenu = pinSub
        menu.addItem(pinManageItem)

        menu.addItem(.separator())
        desktopToggleMenuItem = makeItem("隐藏桌面图标", symbol: "eye.slash", shortcut: "D", action: #selector(actToggleDesktopIcons))
        menu.addItem(desktopToggleMenuItem)

        menu.addItem(makeItem("捕获历史画廊 (最近 30 天)", symbol: "clock.arrow.circlepath", shortcut: "H", action: #selector(actOpenHistory)))
        menu.addItem(makeItem("偏好设置与快捷键...", symbol: "gearshape", shortcut: ",", useCmd: true, action: #selector(actOpenSettings)))
        menu.addItem(.separator())
        menu.addItem(makeItem("退出 CleanShot X", symbol: "power", shortcut: "q", useCmd: true, action: #selector(actQuit)))

        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        let hidden = AppSettings.shared.desktopIconsHidden
        desktopToggleMenuItem.title = hidden ? "✓ 桌面图标已隐藏（点击恢复显示）" : "隐藏桌面图标 (Hide Desktop Icons)"
    }

    private func makeItem(_ title: String, symbol: String, shortcut: String, useCmd: Bool = false, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: useCmd ? shortcut.lowercased() : shortcut.lowercased())
        item.target = self
        if !shortcut.isEmpty {
            item.keyEquivalentModifierMask = useCmd ? [.command] : [.option, .shift]
        }
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            item.image = img
        }
        return item
    }

    // MARK: - Module Callback Wiring

    private func wireAllModuleCallbacks() {
        let engine = ScreenCaptureEngine.shared
        let overlay = QuickAccessOverlayManager.shared
        let studio = AnnotationStudioManager.shared
        let pinMgr = PinWindowManager.shared
        let ocr = OCREngine.shared
        let scroller = ScrollingCaptureController.shared
        let recorder = ScreenRecorderController.shared
        let share = LocalCloudShareServer.shared

        engine.onCapturedRecord = { rec, img in
            overlay.present(record: rec, previewImage: img)
        }
        engine.onOpenAnnotate = { img, rec in
            studio.openStudio(for: img, record: rec)
        }
        engine.onPinImage = { img in
            pinMgr.pinImage(img)
        }
        engine.onRunOCR = { img in
            ocr.recognizeAndPresent(from: img)
        }
        engine.onStartScrolling = { appKitRect in
            scroller.startSession(appKitRect: appKitRect)
        }
        engine.onStartRecording = { appKitRect in
            recorder.presentRecordingSetup(for: appKitRect)
        }

        scroller.onFinishedLongCapture = { rec, img in
            overlay.present(record: rec, previewImage: img)
        }
        recorder.onFinishedRecording = { rec, thumb in
            overlay.present(record: rec, previewImage: thumb)
        }

        overlay.onAnnotateRecord = { rec, img in
            studio.openStudio(for: img, record: rec)
        }
        overlay.onPinImage = { img in
            pinMgr.pinImage(img)
        }
        overlay.onOCRImage = { img in
            ocr.recognizeAndPresent(from: img)
        }
        overlay.onShareRecord = { rec in
            _ = share.shareRecordAndPresent(rec)
        }

        pinMgr.onAnnotatePinned = { img in
            studio.openStudio(for: img, record: nil)
        }

        studio.onPinComposite = { img in
            pinMgr.pinImage(img)
        }
        studio.onOCRComposite = { img in
            ocr.recognizeAndPresent(from: img)
        }
        studio.onShareComposite = { rec in
            _ = share.shareRecordAndPresent(rec)
        }

        AllInOneHUDController.shared.onSelectAction = { [weak self] item in
            guard let self = self else { return }
            switch item {
            case .area:       self.actCaptureAreaWithBar()
            case .window:     self.actCaptureWindow()
            case .fullscreen: self.actCaptureFullscreen()
            case .scrolling:  self.actScrollingCapture()
            case .ocr:        self.actOCRCapture()
            case .pin:        self.actPinCapture()
            case .record:     self.actRecordScreen()
            case .timer5s:    self.actTimer5s()
            case .history:    self.actOpenHistory()
            }
        }

        HotkeyManager.shared.onTrigger = { [weak self] hk in
            guard let self = self else { return }
            switch hk {
            case .allInOne:      AllInOneHUDController.shared.toggle()
            case .captureArea:   self.actCaptureArea()
            case .captureFull:   self.actCaptureFullscreen()
            case .captureWindow: self.actCaptureWindow()
            case .prevArea:      self.actCapturePrevious()
            case .scrolling:     self.actScrollingCapture()
            case .ocrText:       self.actOCRCapture()
            case .pinScreen:     self.actPinCapture()
            case .recordScreen:  self.actRecordScreen()
            case .toggleDesktop: self.actToggleDesktopIcons()
            case .openHistory:   self.actOpenHistory()
            }
        }
    }

    // MARK: - Menu Actions

    @objc func actAllInOne() { AllInOneHUDController.shared.show() }
    @objc func actCaptureArea() { ScreenCaptureEngine.shared.startAreaSelection(purpose: .quickScreenshot) }
    @objc func actCaptureAreaWithBar() { ScreenCaptureEngine.shared.startAreaSelection(purpose: .allInOneToolbar) }
    @objc func actCaptureWindow() { ScreenCaptureEngine.shared.startWindowCapture() }
    @objc func actCaptureFullscreen() { ScreenCaptureEngine.shared.captureFullscreen() }
    @objc func actCapturePrevious() { ScreenCaptureEngine.shared.capturePreviousArea() }
    @objc func actTimer3s() { ScreenCaptureEngine.shared.startSelfTimerCapture(seconds: 3) }
    @objc func actTimer5s() { ScreenCaptureEngine.shared.startSelfTimerCapture(seconds: 5) }
    @objc func actTimer10s() { ScreenCaptureEngine.shared.startSelfTimerCapture(seconds: 10) }
    @objc func actScrollingCapture() { ScreenCaptureEngine.shared.startAreaSelection(purpose: .scrollingCapture) }
    @objc func actOCRCapture() { ScreenCaptureEngine.shared.startAreaSelection(purpose: .ocrOnly) }
    @objc func actPinCapture() { ScreenCaptureEngine.shared.startAreaSelection(purpose: .pinOnly) }
    @objc func actRecordScreen() { ScreenCaptureEngine.shared.startAreaSelection(purpose: .recordVideoOrGIF) }

    @objc func actAnnotateFromClipboard() {
        if let img = ClipboardHelper.readImageFromClipboard() {
            AnnotationStudioManager.shared.openStudio(for: img)
        } else {
            ToastHUD.show(title: "剪贴板中暂无图片", subtitle: "请先复制一张图片或先执行截屏", symbolName: "clipboard")
        }
    }

    @objc func actOpenLocalFileAnnotate() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .png, .jpeg]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url, let img = NSImage(contentsOf: url) {
            AnnotationStudioManager.shared.openStudio(for: img)
        }
    }

    @objc func actPinFromClipboard() {
        if let img = ClipboardHelper.readImageFromClipboard() {
            PinWindowManager.shared.pinImage(img)
        } else {
            ToastHUD.show(title: "剪贴板中暂无图片可置顶", symbolName: "pin.slash")
        }
    }

    @objc func actUnlockPins() { PinWindowManager.shared.unlockAllClickThroughPins() }
    @objc func actCloseAllPins() { PinWindowManager.shared.closeAllPins() }
    @objc func actToggleDesktopIcons() { AppSettings.shared.toggleDesktopIcons() }
    @objc func actOpenHistory() { CaptureHistoryWindowController.shared.showHistoryWindow() }
    @objc func actOpenSettings() { SettingsWindowController.shared.showSettings() }
    @objc func actQuit() { NSApp.terminate(nil) }
}
