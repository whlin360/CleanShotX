import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

// MARK: - Coordinate Conversion Helper (AppKit Bottom-Left <-> Quartz Top-Left)

enum ScreenCoords {
    static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 900
    }

    static func appKitToQuartz(_ nsRect: CGRect) -> CGRect {
        CGRect(
            x: nsRect.origin.x,
            y: primaryScreenHeight - nsRect.maxY,
            width: nsRect.width,
            height: nsRect.height
        )
    }

    static func quartzToAppKit(_ cgRect: CGRect) -> CGRect {
        CGRect(
            x: cgRect.origin.x,
            y: primaryScreenHeight - (cgRect.origin.y + cgRect.height),
            width: cgRect.width,
            height: cgRect.height
        )
    }
}

// MARK: - Capture Intent Modes

enum AreaSelectionPurpose {
    case quickScreenshot       // 选完松手立即截屏 (经典 ⌥⇧4)
    case allInOneToolbar       // 选完弹出底部功能条 (截屏/标注/置顶/OCR/长图/录MP4/录GIF)
    case ocrOnly               // 选完直接执行 OCR 取字
    case pinOnly               // 选完直接置顶贴图
    case scrollingCapture      // 选完直接启动滚动长截图框
    case recordVideoOrGIF      // 选完进入录屏/GIF 控制台
}

struct WindowCandidate {
    let windowID: CGWindowID
    let ownerName: String
    let title: String
    let quartzFrame: CGRect
    let appKitFrame: CGRect
}

// MARK: - Core Screen Capture Engine

final class ScreenCaptureEngine {
    static let shared = ScreenCaptureEngine()

    private var activeOverlayWindows: [NSWindow] = []
    private var timerWindow: NSPanel?
    private var countdownTimer: Timer?

    /// 供外部控制器绑定的回调路由
    var onCapturedRecord: ((CaptureRecord, NSImage) -> Void)?
    var onOpenAnnotate: ((NSImage, CaptureRecord?) -> Void)?
    var onPinImage: ((NSImage) -> Void)?
    var onRunOCR: ((NSImage) -> Void)?
    var onStartScrolling: ((CGRect) -> Void)?
    var onStartRecording: ((CGRect) -> Void)?

    private init() {}

    // MARK: - Permission Check

    @discardableResult
    func ensureScreenCapturePermission() -> Bool {
        if CGPreflightScreenCaptureAccess() {
            return true
        }
        let granted = CGRequestScreenCaptureAccess()
        if !granted {
            ToastHUD.show(
                title: "需要「屏幕录制」权限",
                subtitle: "请在 系统设置 → 隐私与安全性 → 屏幕录制 中勾选允许",
                symbolName: "lock.shield.fill",
                duration: 4.0
            )
        }
        return granted
    }

    // MARK: - Direct Programmatic Captures (ScreenCaptureKit + screencapture CLI Fallback)

    /// 截取指定 Quartz 全局矩形区域的高分屏图像
    func captureQuartzRectSync(_ quartzRect: CGRect) -> NSImage? {
        guard quartzRect.width >= 2 && quartzRect.height >= 2 else { return nil }
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("csx_rect_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let rectArg = String(
            format: "%d,%d,%d,%d",
            Int(quartzRect.origin.x.rounded()),
            Int(quartzRect.origin.y.rounded()),
            max(2, Int(quartzRect.width.rounded())),
            max(2, Int(quartzRect.height.rounded()))
        )
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-x", "-R", rectArg, tempURL.path]
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0,
               let data = try? Data(contentsOf: tempURL),
               let img = NSImage(data: data) {
                return img
            }
        } catch {}
        return nil
    }

    /// 截取单个 macOS 窗口（支持原生透明阴影或去阴影纯净模式）
    func captureWindowByIDSync(_ windowID: CGWindowID, includeShadow: Bool) -> NSImage? {
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("csx_win_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        var args = ["-x", "-l", "\(windowID)"]
        if !includeShadow {
            args.append("-o")
        }
        args.append(tempURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = args
        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0,
               let data = try? Data(contentsOf: tempURL),
               let img = NSImage(data: data) {
                return img
            }
        } catch {}
        return nil
    }

    /// 全屏极速截屏（自动识别鼠标所在显示器）
    func captureFullscreen() {
        guard ensureScreenCapturePermission() else { return }
        let mouseLoc = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen else { return }

        let qRect = ScreenCoords.appKitToQuartz(screen.frame)
        guard let img = captureQuartzRectSync(qRect) else {
            ToastHUD.show(title: "截屏失败", subtitle: "请检查屏幕录制权限", symbolName: "xmark.octagon.fill")
            return
        }
        if let rec = AppSettings.shared.registerCapture(image: img, kind: .screenshot) {
            onCapturedRecord?(rec, img)
        }
    }

    /// 恢复上一次选区一键重截
    func capturePreviousArea() {
        guard ensureScreenCapturePermission() else { return }
        guard let prevQuartzRect = AppSettings.shared.lastCapturedRect else {
            ToastHUD.show(title: "暂无上次选区记录", subtitle: "已为您切换为新区域选框模式", symbolName: "crop")
            startAreaSelection(purpose: .quickScreenshot)
            return
        }
        guard let img = captureQuartzRectSync(prevQuartzRect) else { return }
        if let rec = AppSettings.shared.registerCapture(image: img, kind: .screenshot) {
            onCapturedRecord?(rec, img)
        }
    }

    /// 延时自拍倒计时截屏 (3s / 5s / 10s)
    func startSelfTimerCapture(seconds: Int, mode: AreaSelectionPurpose = .quickScreenshot) {
        guard ensureScreenCapturePermission() else { return }
        countdownTimer?.invalidate()
        timerWindow?.orderOut(nil)

        if mode == .quickScreenshot {
            // 先让用户框选区域（或全屏），此处支持全屏倒计时以便用户从容展开菜单/悬停提示
            runFullscreenCountdown(seconds: seconds)
        } else {
            runFullscreenCountdown(seconds: seconds)
        }
    }

    private func runFullscreenCountdown(seconds: Int) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        var remaining = seconds

        let w: CGFloat = 210
        let h: CGFloat = 64
        let panel = NSPanel(
            contentRect: NSRect(x: screen.visibleFrame.midX - w / 2, y: screen.visibleFrame.maxY - 96, width: w, height: h),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        bg.material = .hudWindow
        bg.state = .active
        bg.appearance = NSAppearance(named: .vibrantDark)
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 18
        bg.layer?.borderWidth = 1.2
        bg.layer?.borderColor = NSColor.systemCyan.withAlphaComponent(0.55).cgColor

        let label = NSTextField(labelWithString: "⏱ 延时截屏  \(remaining)s")
        label.font = .monospacedDigitSystemFont(ofSize: 18, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 12, y: 20, width: w - 60, height: 24)
        bg.addSubview(label)

        let cancelBtn = NSButton(title: "✕", target: self, action: #selector(cancelCountdown))
        cancelBtn.bezelStyle = .circular
        cancelBtn.isBordered = false
        cancelBtn.font = .systemFont(ofSize: 14, weight: .bold)
        cancelBtn.contentTintColor = .secondaryLabelColor
        cancelBtn.frame = NSRect(x: w - 42, y: 18, width: 28, height: 28)
        bg.addSubview(cancelBtn)

        panel.contentView = bg
        panel.orderFrontRegardless()
        self.timerWindow = panel

        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
            guard let self = self else { t.invalidate(); return }
            remaining -= 1
            if remaining > 0 {
                label.stringValue = "⏱ 延时截屏  \(remaining)s"
                NSSound(named: NSSound.Name("Pop"))?.play()
            } else {
                t.invalidate()
                self.timerWindow?.orderOut(nil)
                self.timerWindow = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    self.captureFullscreen()
                }
            }
        }
    }

    @objc private func cancelCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        timerWindow?.orderOut(nil)
        timerWindow = nil
        ToastHUD.show(title: "已取消延时截屏", symbolName: "xmark.circle")
    }

    // MARK: - Interactive Crosshair Area Selection (含放大镜取色 + 比例锁 + 底部功能条)

    func startAreaSelection(purpose: AreaSelectionPurpose) {
        guard ensureScreenCapturePermission() else { return }
        dismissActiveOverlays()

        let mouseLoc = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen else { return }

        let qScreenRect = ScreenCoords.appKitToQuartz(screen.frame)
        guard let frozenSnapshot = captureQuartzRectSync(qScreenRect) else { return }

        let overlay = AreaSelectionOverlayWindow(
            screen: screen,
            frozenSnapshot: frozenSnapshot,
            purpose: purpose
        )
        overlay.onCancel = { [weak self] in
            self?.dismissActiveOverlays()
        }
        overlay.onFinishSelection = { [weak self] selectedAppKitRectInScreen, chosenPurpose in
            guard let self = self else { return }
            let globalAppKitRect = CGRect(
                x: screen.frame.origin.x + selectedAppKitRectInScreen.origin.x,
                y: screen.frame.origin.y + selectedAppKitRectInScreen.origin.y,
                width: selectedAppKitRectInScreen.width,
                height: selectedAppKitRectInScreen.height
            )
            let globalQuartzRect = ScreenCoords.appKitToQuartz(globalAppKitRect)
            AppSettings.shared.lastCapturedRect = globalQuartzRect

            // 直接从冻结快照无损裁切高分屏像素，确保悬停菜单与瞬态画面 100% 保留！
            let cropped = Self.cropFromFrozenSnapshot(
                frozenSnapshot,
                screenSize: screen.frame.size,
                localAppKitRect: selectedAppKitRectInScreen
            )
            self.dismissActiveOverlays()

            guard let finalImage = cropped else { return }
            self.dispatchSelectionAction(
                image: finalImage,
                globalQuartzRect: globalQuartzRect,
                globalAppKitRect: globalAppKitRect,
                action: chosenPurpose
            )
        }

        activeOverlayWindows.append(overlay)
        NSApp.activate(ignoringOtherApps: true)
        overlay.makeKeyAndOrderFront(nil)
    }

    private func dispatchSelectionAction(
        image: NSImage,
        globalQuartzRect: CGRect,
        globalAppKitRect: CGRect,
        action: SelectionToolbarChoice
    ) {
        switch action {
        case .capture:
            if let rec = AppSettings.shared.registerCapture(image: image, kind: .screenshot) {
                onCapturedRecord?(rec, image)
            }
        case .annotate:
            let rec = AppSettings.shared.registerCapture(image: image, kind: .screenshot)
            onOpenAnnotate?(image, rec)
        case .pin:
            if AppSettings.shared.playShutterSound { ShutterSoundPlayer.playCaptureSound() }
            onPinImage?(image)
        case .ocr:
            onRunOCR?(image)
        case .scrolling:
            onStartScrolling?(globalAppKitRect)
        case .recordVideo, .recordGIF:
            onStartRecording?(globalAppKitRect)
        case .copyOnly:
            ClipboardHelper.copyImage(image)
            if AppSettings.shared.playShutterSound { ShutterSoundPlayer.playCaptureSound() }
            ToastHUD.show(title: "已复制选区截图到剪贴板", subtitle: "\(Int(image.size.width)) × \(Int(image.size.height)) pt", symbolName: "doc.on.clipboard.fill")
        }
    }

    private static func cropFromFrozenSnapshot(_ snapshot: NSImage, screenSize: CGSize, localAppKitRect: CGRect) -> NSImage? {
        guard let tiff = snapshot.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let cgImg = rep.cgImage else { return nil }
        let scaleX = CGFloat(rep.pixelsWide) / screenSize.width
        let scaleY = CGFloat(rep.pixelsHigh) / screenSize.height

        let pxX = (localAppKitRect.origin.x * scaleX).rounded()
        let pxY = ((screenSize.height - localAppKitRect.maxY) * scaleY).rounded()
        let pxW = max(2, (localAppKitRect.width * scaleX).rounded())
        let pxH = max(2, (localAppKitRect.height * scaleY).rounded())

        let cropRect = CGRect(x: pxX, y: pxY, width: pxW, height: pxH)
            .intersection(CGRect(x: 0, y: 0, width: CGFloat(rep.pixelsWide), height: CGFloat(rep.pixelsHigh)))
        guard cropRect.width >= 2, cropRect.height >= 2,
              let subCG = cgImg.cropping(to: cropRect) else { return nil }

        return NSImage(cgImage: subCG, size: localAppKitRect.size)
    }

    // MARK: - Interactive Window Snapping Capture (悬停高亮独立窗口 + 透明阴影开关)

    func startWindowCapture() {
        guard ensureScreenCapturePermission() else { return }
        dismissActiveOverlays()

        let candidates = Self.enumerateOnScreenWindows()
        let mouseLoc = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen else { return }

        let winOverlay = WindowSnapOverlayWindow(screen: screen, candidates: candidates)
        winOverlay.onCancel = { [weak self] in
            self?.dismissActiveOverlays()
        }
        winOverlay.onPickWindow = { [weak self] candidate, includeShadow in
            guard let self = self else { return }
            self.dismissActiveOverlays()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                if let img = self.captureWindowByIDSync(candidate.windowID, includeShadow: includeShadow) {
                    if let rec = AppSettings.shared.registerCapture(image: img, kind: .screenshot) {
                        self.onCapturedRecord?(rec, img)
                    }
                } else if let fallback = self.captureQuartzRectSync(candidate.quartzFrame),
                          let rec = AppSettings.shared.registerCapture(image: fallback, kind: .screenshot) {
                    self.onCapturedRecord?(rec, fallback)
                }
            }
        }
        activeOverlayWindows.append(winOverlay)
        NSApp.activate(ignoringOtherApps: true)
        winOverlay.makeKeyAndOrderFront(nil)
    }

    static func enumerateOnScreenWindows() -> [WindowCandidate] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var results: [WindowCandidate] = []
        for dict in infoList {
            let pid = dict[kCGWindowOwnerPID as String] as? Int32 ?? 0
            if pid == myPID { continue }
            let layer = dict[kCGWindowLayer as String] as? Int ?? 0
            if layer != 0 { continue }
            let alpha = dict[kCGWindowAlpha as String] as? Double ?? 1.0
            if alpha <= 0.05 { continue }
            guard let winID = dict[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                  let qRect = CGRect(dictionaryRepresentation: boundsDict),
                  qRect.width >= 40, qRect.height >= 40 else {
                continue
            }
            let owner = dict[kCGWindowOwnerName as String] as? String ?? "窗口"
            let title = dict[kCGWindowName as String] as? String ?? ""
            results.append(
                WindowCandidate(
                    windowID: winID,
                    ownerName: owner,
                    title: title,
                    quartzFrame: qRect,
                    appKitFrame: ScreenCoords.quartzToAppKit(qRect)
                )
            )
        }
        return results
    }

    func dismissActiveOverlays() {
        for w in activeOverlayWindows {
            w.orderOut(nil)
        }
        activeOverlayWindows.removeAll()
    }
}

// MARK: - Selection Toolbar Action Enum

enum SelectionToolbarChoice {
    case capture
    case annotate
    case pin
    case ocr
    case scrolling
    case recordVideo
    case recordGIF
    case copyOnly
}

enum AspectRatioLock: String, CaseIterable {
    case free = "自由比例"
    case r16_9 = "16:9"
    case r4_3 = "4:3"
    case r1_1 = "1:1"
    case r3_4 = "3:4 小红书"

    var ratioValue: CGFloat? {
        switch self {
        case .free:  return nil
        case .r16_9: return 16.0 / 9.0
        case .r4_3:  return 4.0 / 3.0
        case .r1_1:  return 1.0
        case .r3_4:  return 3.0 / 4.0
        }
    }
}

// MARK: - Crosshair Area Selection Window + Pixel Loupe + Color Picker

final class AreaSelectionOverlayWindow: NSWindow {
    var onCancel: (() -> Void)?
    var onFinishSelection: ((CGRect, SelectionToolbarChoice) -> Void)?

    init(screen: NSScreen, frozenSnapshot: NSImage, purpose: AreaSelectionPurpose) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.level = .screenSaver
        self.isOpaque = true
        self.hasShadow = false
        self.acceptsMouseMovedEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = AreaSelectionCanvasView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            snapshot: frozenSnapshot,
            purpose: purpose
        )
        view.onCancel = { [weak self] in self?.onCancel?() }
        view.onConfirm = { [weak self] rect, choice in self?.onFinishSelection?(rect, choice) }
        self.contentView = view
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class AreaSelectionCanvasView: NSView {
    let snapshot: NSImage
    let bitmapRep: NSBitmapImageRep?
    let purpose: AreaSelectionPurpose

    var onCancel: (() -> Void)?
    var onConfirm: ((CGRect, SelectionToolbarChoice) -> Void)?

    private var mousePoint: CGPoint = .zero
    private var dragStart: CGPoint?
    private var selectionRect: CGRect?
    private var isDraggingSelection = false
    private var isMovingSelectionWithSpace = false
    private var lastDragPoint: CGPoint = .zero
    private var showActionToolbar = false
    private var aspectLock: AspectRatioLock = .free

    private var toolbarButtons: [(rect: CGRect, label: String, icon: String, choice: SelectionToolbarChoice)] = []
    private var ratioPills: [(rect: CGRect, lock: AspectRatioLock)] = []
    private var trackingAreaRef: NSTrackingArea?

    init(frame: NSRect, snapshot: NSImage, purpose: AreaSelectionPurpose) {
        self.snapshot = snapshot
        if let tiff = snapshot.tiffRepresentation {
            self.bitmapRep = NSBitmapImageRep(data: tiff)
        } else {
            self.bitmapRep = nil
        }
        self.purpose = purpose
        super.init(frame: frame)
        let localMouse = CGPoint(
            x: NSEvent.mouseLocation.x - (window?.frame.origin.x ?? 0),
            y: NSEvent.mouseLocation.y - (window?.frame.origin.y ?? 0)
        )
        self.mousePoint = localMouse
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        NSCursor.crosshair.push()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingAreaRef { removeTrackingArea(t) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC
            NSCursor.pop()
            onCancel?()
            return
        }
        if event.keyCode == 49 { // Spacebar
            isMovingSelectionWithSpace = true
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if let r = selectionRect, r.width >= 6, r.height >= 6 {
                NSCursor.pop()
                onConfirm?(r, defaultChoiceForPurpose())
            }
            return
        }
        // 按 C 键一键复制十字准星下的像素 HEX 颜色值（CleanShot / Pixeur 极客取色器）
        if event.charactersIgnoringModifiers?.lowercased() == "c" {
            if let hex = sampleHexColor(at: mousePoint) {
                ClipboardHelper.copyText(hex)
                NSCursor.pop()
                onCancel?()
                ToastHUD.show(title: "已复制屏幕色值 \(hex)", subtitle: "已存入系统剪贴板", symbolName: "eyedropper.halffull")
            }
            return
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            isMovingSelectionWithSpace = false
        }
    }

    override func mouseMoved(with event: NSEvent) {
        mousePoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mousePoint = pt

        // 检查是否点击了顶部比例胶囊
        for pill in ratioPills where pill.rect.contains(pt) {
            aspectLock = pill.lock
            if let r = selectionRect {
                selectionRect = applyAspectLock(to: r, anchor: r.origin)
            }
            needsDisplay = true
            return
        }

        // 检查是否点击了选区下方的功能按钮条
        if showActionToolbar {
            for btn in toolbarButtons where btn.rect.contains(pt) {
                if let r = selectionRect, r.width >= 6, r.height >= 6 {
                    NSCursor.pop()
                    onConfirm?(r, btn.choice)
                }
                return
            }
            // 若点击已有选区内部则平移选区
            if let r = selectionRect, r.contains(pt) {
                isDraggingSelection = true
                isMovingSelectionWithSpace = true
                lastDragPoint = pt
                return
            }
        }

        showActionToolbar = false
        dragStart = pt
        lastDragPoint = pt
        selectionRect = CGRect(origin: pt, size: .zero)
        isDraggingSelection = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mousePoint = pt

        guard isDraggingSelection else { return }

        if isMovingSelectionWithSpace, var r = selectionRect {
            let dx = pt.x - lastDragPoint.x
            let dy = pt.y - lastDragPoint.y
            r.origin.x = max(0, min(bounds.width - r.width, r.origin.x + dx))
            r.origin.y = max(0, min(bounds.height - r.height, r.origin.y + dy))
            selectionRect = r
            dragStart = CGPoint(x: r.origin.x, y: r.origin.y)
        } else if let start = dragStart {
            let raw = CGRect(
                x: min(start.x, pt.x),
                y: min(start.y, pt.y),
                width: abs(pt.x - start.x),
                height: abs(pt.y - start.y)
            )
            if event.modifierFlags.contains(.shift) && aspectLock == .free {
                let side = max(raw.width, raw.height)
                selectionRect = CGRect(
                    x: pt.x >= start.x ? start.x : start.x - side,
                    y: pt.y >= start.y ? start.y : start.y - side,
                    width: side,
                    height: side
                )
            } else {
                selectionRect = applyAspectLock(to: raw, anchor: start, current: pt)
            }
        }
        lastDragPoint = pt
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        isDraggingSelection = false
        isMovingSelectionWithSpace = false

        guard let r = selectionRect, r.width >= 8, r.height >= 8 else {
            selectionRect = nil
            showActionToolbar = false
            needsDisplay = true
            return
        }

        switch purpose {
        case .quickScreenshot, .ocrOnly, .pinOnly, .scrollingCapture, .recordVideoOrGIF:
            NSCursor.pop()
            onConfirm?(r, defaultChoiceForPurpose())
        case .allInOneToolbar:
            showActionToolbar = true
            needsDisplay = true
        }
    }

    private func defaultChoiceForPurpose() -> SelectionToolbarChoice {
        switch purpose {
        case .quickScreenshot, .allInOneToolbar: return .capture
        case .ocrOnly: return .ocr
        case .pinOnly: return .pin
        case .scrollingCapture: return .scrolling
        case .recordVideoOrGIF: return .recordVideo
        }
    }

    private func applyAspectLock(to rect: CGRect, anchor: CGPoint, current: CGPoint? = nil) -> CGRect {
        guard let targetRatio = aspectLock.ratioValue else { return rect }
        let w = max(rect.width, 10)
        let h = w / targetRatio
        if let cur = current {
            let originX = cur.x >= anchor.x ? anchor.x : anchor.x - w
            let originY = cur.y >= anchor.y ? anchor.y : anchor.y - h
            return CGRect(x: originX, y: originY, width: w, height: h)
        }
        return CGRect(x: rect.origin.x, y: rect.origin.y, width: w, height: h)
    }

    private func sampleHexColor(at point: CGPoint) -> String? {
        guard let rep = bitmapRep else { return nil }
        let scaleX = CGFloat(rep.pixelsWide) / bounds.width
        let scaleY = CGFloat(rep.pixelsHigh) / bounds.height
        let px = Int((point.x * scaleX).rounded())
        let py = Int(((bounds.height - point.y) * scaleY).rounded())
        guard px >= 0, py >= 0, px < rep.pixelsWide, py < rep.pixelsHigh,
              let color = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else {
            return nil
        }
        let r = Int((color.redComponent * 255).rounded())
        let g = Int((color.greenComponent * 255).rounded())
        let b = Int((color.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    override func draw(_ dirtyRect: NSRect) {
        snapshot.draw(in: bounds)

        // 半透明暗化遮罩，挖空选区
        let overlayPath = NSBezierPath(rect: bounds)
        if let sel = selectionRect, sel.width > 1, sel.height > 1 {
            overlayPath.append(NSBezierPath(rect: sel))
            overlayPath.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.42).setFill()
        overlayPath.fill()

        // 顶部提示与比例锁 HUD 条
        drawTopGuidanceHUD()

        if let sel = selectionRect, sel.width > 1, sel.height > 1 {
            // 高亮霓虹边框 + 三分辅助网格 + 8 个锚点 + 尺寸胶囊
            NSColor.white.withAlphaComponent(0.22).setStroke()
            let thirdW = sel.width / 3
            let thirdH = sel.height / 3
            let grid = NSBezierPath()
            grid.lineWidth = 0.75
            for i in 1...2 {
                grid.move(to: CGPoint(x: sel.minX + CGFloat(i) * thirdW, y: sel.minY))
                grid.line(to: CGPoint(x: sel.minX + CGFloat(i) * thirdW, y: sel.maxY))
                grid.move(to: CGPoint(x: sel.minX, y: sel.minY + CGFloat(i) * thirdH))
                grid.line(to: CGPoint(x: sel.maxX, y: sel.minY + CGFloat(i) * thirdH))
            }
            grid.stroke()

            let border = NSBezierPath(rect: sel)
            border.lineWidth = 1.8
            NSColor.systemCyan.setStroke()
            border.stroke()

            drawResizeHandles(for: sel)
            drawDimensionBadge(for: sel)

            if showActionToolbar {
                drawActionToolbar(below: sel)
            }
        } else {
            // 未拖拽时绘制全屏十字导引细线
            let cross = NSBezierPath()
            cross.lineWidth = 0.8
            NSColor.white.withAlphaComponent(0.45).setStroke()
            cross.move(to: CGPoint(x: 0, y: mousePoint.y))
            cross.line(to: CGPoint(x: bounds.width, y: mousePoint.y))
            cross.move(to: CGPoint(x: mousePoint.x, y: 0))
            cross.line(to: CGPoint(x: mousePoint.x, y: bounds.height))
            cross.stroke()
        }

        // 拖拽或悬停时显示 8× 像素放大镜与实时 HEX 色值
        if !showActionToolbar {
            drawMagnifierLoupe(around: mousePoint)
        }
    }

    private func drawTopGuidanceHUD() {
        ratioPills.removeAll()
        let barW: CGFloat = 620
        let barH: CGFloat = 38
        let barRect = CGRect(x: bounds.midX - barW / 2, y: bounds.maxY - 64, width: barW, height: barH)
        let bg = NSBezierPath(roundedRect: barRect, xRadius: 19, yRadius: 19)
        NSColor(calibratedWhite: 0.08, alpha: 0.86).setFill()
        bg.fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        bg.lineWidth = 1
        bg.stroke()

        let tip = "拖拽框选 · 空格平移 · 按 C 复制色值 · Esc 取消" as NSString
        let tipAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.82)
        ]
        tip.draw(at: CGPoint(x: barRect.minX + 16, y: barRect.minY + 11), withAttributes: tipAttrs)

        var curX = barRect.maxX - 14
        for lock in AspectRatioLock.allCases.reversed() {
            let title = lock.rawValue as NSString
            let w = title.size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)]).width + 16
            curX -= w
            let pillRect = CGRect(x: curX, y: barRect.minY + 7, width: w, height: 24)
            let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 12, yRadius: 12)
            if aspectLock == lock {
                NSColor.systemCyan.setFill()
                pillPath.fill()
                title.draw(
                    at: CGPoint(x: pillRect.minX + 8, y: pillRect.minY + 5),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.black]
                )
            } else {
                NSColor.white.withAlphaComponent(0.12).setFill()
                pillPath.fill()
                title.draw(
                    at: CGPoint(x: pillRect.minX + 8, y: pillRect.minY + 5),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
                )
            }
            ratioPills.append((pillRect, lock))
            curX -= 6
        }
    }

    private func drawResizeHandles(for rect: CGRect) {
        let pts = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.midX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.midY),
            CGPoint(x: rect.maxX, y: rect.midY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.midX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY),
        ]
        for p in pts {
            let r = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
            let path = NSBezierPath(ovalIn: r)
            NSColor.white.setFill()
            path.fill()
            NSColor.systemCyan.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
    }

    private func drawDimensionBadge(for rect: CGRect) {
        let scale = window?.backingScaleFactor ?? 2.0
        let text = "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded())) pt  (\(Int((rect.width * scale).rounded()))×\(Int((rect.height * scale).rounded())) px)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        let sz = text.size(withAttributes: attrs)
        let badgeY = rect.maxY + 30 < bounds.maxY ? rect.maxY + 8 : rect.minY + 8
        let badgeRect = CGRect(x: rect.minX, y: badgeY, width: sz.width + 18, height: 24)
        let bg = NSBezierPath(roundedRect: badgeRect, xRadius: 7, yRadius: 7)
        NSColor(calibratedWhite: 0.08, alpha: 0.88).setFill()
        bg.fill()
        text.draw(at: CGPoint(x: badgeRect.minX + 9, y: badgeRect.minY + 4.5), withAttributes: attrs)
    }

    private func drawActionToolbar(below rect: CGRect) {
        toolbarButtons.removeAll()
        let items: [(String, String, SelectionToolbarChoice)] = [
            ("截屏快取", "camera.fill", .capture),
            ("直接标注", "pencil.tip.crop.circle", .annotate),
            ("贴图置顶", "pin.fill", .pin),
            ("OCR取字", "text.viewfinder", .ocr),
            ("滚动长图", "arrow.up.and.down.text.horizontal", .scrolling),
            ("录视频/GIF", "record.circle", .recordVideo),
            ("仅复制", "doc.on.clipboard", .copyOnly),
        ]

        let btnW: CGFloat = 82
        let btnH: CGFloat = 34
        let gap: CGFloat = 6
        let totalW = CGFloat(items.count) * btnW + CGFloat(items.count - 1) * gap + 16
        let barH: CGFloat = 46
        var barX = rect.midX - totalW / 2
        barX = max(16, min(bounds.width - totalW - 16, barX))
        let barY = rect.minY > barH + 24 ? rect.minY - barH - 12 : min(bounds.height - barH - 16, rect.maxY + 12)

        let barRect = CGRect(x: barX, y: barY, width: totalW, height: barH)
        let barPath = NSBezierPath(roundedRect: barRect, xRadius: 14, yRadius: 14)
        NSColor(calibratedWhite: 0.09, alpha: 0.94).setFill()
        barPath.fill()
        NSColor.systemCyan.withAlphaComponent(0.45).setStroke()
        barPath.lineWidth = 1.2
        barPath.stroke()

        var x = barRect.minX + 8
        for (label, icon, choice) in items {
            let bRect = CGRect(x: x, y: barRect.minY + 6, width: btnW, height: btnH)
            let hovered = bRect.contains(mousePoint)
            let bPath = NSBezierPath(roundedRect: bRect, xRadius: 9, yRadius: 9)
            (hovered ? NSColor.systemCyan : NSColor.white.withAlphaComponent(0.1)).setFill()
            bPath.fill()

            let fg = hovered ? NSColor.black : NSColor.white
            let str = label as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: fg
            ]
            let sz = str.size(withAttributes: attrs)
            str.draw(at: CGPoint(x: bRect.midX - sz.width / 2, y: bRect.midY - sz.height / 2), withAttributes: attrs)

            toolbarButtons.append((bRect, label, icon, choice))
            x += btnW + gap
        }
    }

    private func drawMagnifierLoupe(around pt: CGPoint) {
        let loupeSize: CGFloat = 116
        var lx = pt.x + 22
        var ly = pt.y - loupeSize - 22
        if lx + loupeSize + 12 > bounds.maxX { lx = pt.x - loupeSize - 22 }
        if ly < 36 { ly = pt.y + 22 }

        let loupeRect = CGRect(x: lx, y: ly, width: loupeSize, height: loupeSize)
        NSGraphicsContext.saveGraphicsState()
        let clip = NSBezierPath(ovalIn: loupeRect)
        clip.addClip()

        let zoom: CGFloat = 7.0
        let sampleW = loupeSize / zoom
        let sampleH = loupeSize / zoom
        let srcRect = CGRect(x: pt.x - sampleW / 2, y: pt.y - sampleH / 2, width: sampleW, height: sampleH)
        NSGraphicsContext.current?.imageInterpolation = .none
        snapshot.draw(in: loupeRect, from: srcRect, operation: .copy, fraction: 1.0)

        // 中心像素准星
        let centerCross = NSBezierPath(rect: CGRect(x: loupeRect.midX - 3.5, y: loupeRect.midY - 3.5, width: 7, height: 7))
        NSColor.systemCyan.setStroke()
        centerCross.lineWidth = 1.4
        centerCross.stroke()
        NSGraphicsContext.restoreGraphicsState()

        let ring = NSBezierPath(ovalIn: loupeRect)
        NSColor.white.setStroke()
        ring.lineWidth = 2.2
        ring.stroke()

        // 底部色值与坐标铭牌
        let hex = sampleHexColor(at: pt) ?? "#FFFFFF"
        let info = "\(hex) · (\(Int(pt.x)),\(Int(pt.y)))" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold),
            .foregroundColor: NSColor.white
        ]
        let sz = info.size(withAttributes: attrs)
        let pill = CGRect(x: loupeRect.midX - (sz.width + 16) / 2, y: loupeRect.minY - 24, width: sz.width + 16, height: 20)
        let pillPath = NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6)
        NSColor(calibratedWhite: 0.07, alpha: 0.92).setFill()
        pillPath.fill()
        info.draw(at: CGPoint(x: pill.minX + 8, y: pill.minY + 3.5), withAttributes: attrs)
    }
}

// MARK: - Window Hover Snapping Overlay (智能识别独立窗口 + 空格切换阴影)

final class WindowSnapOverlayWindow: NSWindow {
    var onCancel: (() -> Void)?
    var onPickWindow: ((WindowCandidate, Bool) -> Void)?

    init(screen: NSScreen, candidates: [WindowCandidate]) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.level = .screenSaver
        self.isOpaque = false
        self.backgroundColor = .clear
        self.acceptsMouseMovedEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = WindowSnapOverlayView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            screenOrigin: screen.frame.origin,
            candidates: candidates
        )
        view.onCancel = { [weak self] in self?.onCancel?() }
        view.onSelect = { [weak self] cand, shadow in self?.onPickWindow?(cand, shadow) }
        self.contentView = view
    }

    override var canBecomeKey: Bool { true }
}

final class WindowSnapOverlayView: NSView {
    let screenOrigin: CGPoint
    let candidates: [WindowCandidate]
    var includeShadow: Bool = AppSettings.shared.includeWindowShadow
    var hoveredCandidate: WindowCandidate?

    var onCancel: (() -> Void)?
    var onSelect: ((WindowCandidate, Bool) -> Void)?
    private var trackingRef: NSTrackingArea?

    init(frame: NSRect, screenOrigin: CGPoint, candidates: [WindowCandidate]) {
        self.screenOrigin = screenOrigin
        self.candidates = candidates
        super.init(frame: frame)
        updateHovered(at: NSEvent.mouseLocation)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingRef { removeTrackingArea(t) }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseMoved], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        updateHovered(at: NSEvent.mouseLocation)
    }

    private func updateHovered(at globalPt: CGPoint) {
        hoveredCandidate = candidates.first(where: { $0.appKitFrame.contains(globalPt) })
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        if let cand = hoveredCandidate {
            onSelect?(cand, includeShadow)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
        } else if event.keyCode == 49 { // Spacebar 切换是否附带 macOS 原生窗口阴影
            includeShadow.toggle()
            AppSettings.shared.includeWindowShadow = includeShadow
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.18).setFill()
        bounds.fill()

        // 顶部操作提示条
        let tip = "点击高亮窗口即可单独截屏 · 按【空格】切换窗口透明阴影（当前：\(includeShadow ? "开启阴影 ✓" : "无阴影纯净")） · Esc 取消" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let sz = tip.size(withAttributes: attrs)
        let bar = CGRect(x: bounds.midX - (sz.width + 32) / 2, y: bounds.maxY - 62, width: sz.width + 32, height: 36)
        let barPath = NSBezierPath(roundedRect: bar, xRadius: 18, yRadius: 18)
        NSColor(calibratedWhite: 0.08, alpha: 0.88).setFill()
        barPath.fill()
        tip.draw(at: CGPoint(x: bar.minX + 16, y: bar.minY + 9), withAttributes: attrs)

        if let cand = hoveredCandidate {
            let localRect = CGRect(
                x: cand.appKitFrame.origin.x - screenOrigin.x,
                y: cand.appKitFrame.origin.y - screenOrigin.y,
                width: cand.appKitFrame.width,
                height: cand.appKitFrame.height
            )
            let box = NSBezierPath(roundedRect: localRect, xRadius: 10, yRadius: 10)
            NSColor.systemCyan.withAlphaComponent(0.18).setFill()
            box.fill()
            NSColor.systemCyan.setStroke()
            box.lineWidth = 3.0
            box.stroke()

            let titleStr = (cand.title.isEmpty ? cand.ownerName : "\(cand.ownerName) — \(cand.title)") as NSString
            let tSize = titleStr.size(withAttributes: attrs)
            let pillW = min(localRect.width - 16, tSize.width + 24)
            let pill = CGRect(x: localRect.midX - pillW / 2, y: localRect.midY - 16, width: pillW, height: 32)
            let pillPath = NSBezierPath(roundedRect: pill, xRadius: 10, yRadius: 10)
            NSColor(calibratedWhite: 0.07, alpha: 0.92).setFill()
            pillPath.fill()
            titleStr.draw(
                in: CGRect(x: pill.minX + 12, y: pill.minY + 7, width: pill.width - 24, height: 20),
                withAttributes: attrs
            )
        }
    }
}
