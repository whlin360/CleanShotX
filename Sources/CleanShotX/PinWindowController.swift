import AppKit
import Foundation

// MARK: - CleanShot X Pin to Screen Manager (支持多张置顶贴图、滚轮缩放、半透明像素比对、鼠标穿透锁定)

final class PinWindowManager {
    static let shared = PinWindowManager()

    private(set) var activePins: [PinnedImagePanel] = []
    var onAnnotatePinned: ((NSImage) -> Void)?

    private init() {}

    func pinImage(_ image: NSImage) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        // 控制初始展示宽高不超过屏幕 55%，保持高分屏清晰比例
        let maxW = screen.visibleFrame.width * 0.52
        let maxH = screen.visibleFrame.height * 0.55
        var dispW = max(140, image.size.width)
        var dispH = max(100, image.size.height)
        if dispW > maxW || dispH > maxH {
            let ratio = min(maxW / dispW, maxH / dispH)
            dispW = (dispW * ratio).rounded()
            dispH = (dispH * ratio).rounded()
        }

        let cascadeOffset = CGFloat((activePins.count % 6) * 26)
        let originX = screen.visibleFrame.midX - dispW / 2 + cascadeOffset
        let originY = screen.visibleFrame.midY - dispH / 2 - cascadeOffset

        let panel = PinnedImagePanel(
            image: image,
            initialRect: NSRect(x: originX, y: originY, width: dispW, height: dispH)
        )
        panel.onRequestClose = { [weak self] p in
            self?.removePin(p)
        }
        panel.onRequestAnnotate = { [weak self] img in
            self?.onAnnotatePinned?(img)
        }
        activePins.append(panel)
        panel.orderFrontRegardless()
        ToastHUD.show(
            title: "已贴图置顶在屏幕最前",
            subtitle: "滚轮可无级缩放 · 悬停右上角调节透明度与穿透",
            symbolName: "pin.fill",
            duration: 2.2
        )
    }

    func unlockAllClickThroughPins() {
        var count = 0
        for p in activePins where p.ignoresMouseEvents {
            p.setClickThrough(false)
            count += 1
        }
        if count > 0 {
            ToastHUD.show(title: "已解锁 \(count) 张鼠标穿透贴图", symbolName: "lock.open.fill")
        } else {
            ToastHUD.show(title: "当前没有处于穿透锁定状态的贴图", symbolName: "info.circle")
        }
    }

    func closeAllPins() {
        for p in activePins {
            p.orderOut(nil)
        }
        activePins.removeAll()
    }

    private func removePin(_ panel: PinnedImagePanel) {
        panel.orderOut(nil)
        activePins.removeAll { $0 === panel }
    }
}

final class PinnedImagePanel: NSPanel {
    let sourceImage: NSImage
    private let imageAspect: CGFloat
    private var opacityLevel: CGFloat = 1.0
    private var controlsBar: NSView!
    private var opacityButton: NSButton!

    var onRequestClose: ((PinnedImagePanel) -> Void)?
    var onRequestAnnotate: ((NSImage) -> Void)?

    init(image: NSImage, initialRect: NSRect) {
        self.sourceImage = image
        self.imageAspect = max(0.1, image.size.width / max(1, image.size.height))
        super.init(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.level = .floating
        self.hasShadow = true
        self.isMovableByWindowBackground = true
        self.aspectRatio = NSSize(width: image.size.width, height: image.size.height)
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        setupContentView(size: initialRect.size)
    }

    override var canBecomeKey: Bool { true }

    func setClickThrough(_ locked: Bool) {
        self.ignoresMouseEvents = locked
        if locked {
            self.alphaValue = min(self.opacityLevel, 0.72)
            controlsBar.isHidden = true
            ToastHUD.show(
                title: "已开启贴图鼠标穿透",
                subtitle: "可在菜单栏点击「解锁全部穿透贴图」恢复交互",
                symbolName: "hand.point.up.braille.fill"
            )
        } else {
            self.alphaValue = self.opacityLevel
        }
    }

    private func setupContentView(size: NSSize) {
        let root = PinHostView(frame: NSRect(origin: .zero, size: size))
        root.autoresizingMask = [.width, .height]
        root.wantsLayer = true
        root.layer?.cornerRadius = 10
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 1.5
        root.layer?.borderColor = NSColor.systemCyan.withAlphaComponent(0.65).cgColor

        let imgView = NSImageView(frame: root.bounds)
        imgView.autoresizingMask = [.width, .height]
        imgView.image = sourceImage
        imgView.imageScaling = .scaleAxesIndependently
        root.addSubview(imgView)

        let barW: CGFloat = 178
        let barH: CGFloat = 30
        let bar = NSVisualEffectView(frame: NSRect(x: size.width - barW - 8, y: size.height - barH - 8, width: barW, height: barH))
        bar.autoresizingMask = [.minXMargin, .minYMargin]
        bar.material = .hudWindow
        bar.state = .active
        bar.appearance = NSAppearance(named: .vibrantDark)
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 9
        bar.isHidden = true

        let btnCopy = makeIconBtn("doc.on.clipboard", tooltip: "复制贴图", x: 6, action: #selector(copyPin))
        let btnEdit = makeIconBtn("pencil.tip", tooltip: "打开标注", x: 38, action: #selector(editPin))
        let btnLock = makeIconBtn("lock.fill", tooltip: "开启鼠标穿透描图", x: 70, action: #selector(lockPin))
        let btnOpac = NSButton(title: "100%", target: self, action: #selector(cycleOpacity))
        btnOpac.bezelStyle = .recessed
        btnOpac.isBordered = false
        btnOpac.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
        btnOpac.contentTintColor = .systemCyan
        btnOpac.frame = NSRect(x: 100, y: 3, width: 44, height: 24)
        self.opacityButton = btnOpac
        let btnClose = makeIconBtn("xmark", tooltip: "关闭贴图", x: 146, action: #selector(closePin))

        bar.addSubview(btnCopy)
        bar.addSubview(btnEdit)
        bar.addSubview(btnLock)
        bar.addSubview(btnOpac)
        bar.addSubview(btnClose)
        root.addSubview(bar)
        self.controlsBar = bar

        root.onHoverChanged = { [weak self] hovering in
            guard let self = self, !self.ignoresMouseEvents else { return }
            self.controlsBar.isHidden = !hovering
        }
        root.onScrollZoom = { [weak self] deltaY in
            self?.zoomByScroll(deltaY: deltaY)
        }

        self.contentView = root
    }

    private func makeIconBtn(_ symbol: String, tooltip: String, x: CGFloat, action: Selector) -> NSButton {
        let btn = NSButton(frame: NSRect(x: x, y: 3, width: 26, height: 24))
        btn.isBordered = false
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) {
            btn.image = img.withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
            btn.contentTintColor = .white
        }
        return btn
    }

    private func zoomByScroll(deltaY: CGFloat) {
        guard abs(deltaY) > 0.1 else { return }
        let factor: CGFloat = deltaY > 0 ? 1.06 : 0.94
        var f = self.frame
        let newW = max(110, min(2800, f.width * factor))
        let newH = newW / max(0.1, sourceImage.size.width / max(1, sourceImage.size.height))
        f.origin.x -= (newW - f.width) / 2
        f.origin.y -= (newH - f.height) / 2
        f.size = NSSize(width: newW, height: newH)
        self.setFrame(f, display: true)
    }

    @objc private func copyPin() {
        ClipboardHelper.copyImage(sourceImage)
        ToastHUD.show(title: "已复制贴图到剪贴板", symbolName: "doc.on.clipboard.fill")
    }

    @objc private func editPin() {
        onRequestAnnotate?(sourceImage)
    }

    @objc private func lockPin() {
        setClickThrough(true)
    }

    @objc private func cycleOpacity() {
        if opacityLevel > 0.85 {
            opacityLevel = 0.65
            opacityButton.title = "65%"
        } else if opacityLevel > 0.5 {
            opacityLevel = 0.35
            opacityButton.title = "35%"
        } else {
            opacityLevel = 1.0
            opacityButton.title = "100%"
        }
        self.alphaValue = opacityLevel
    }

    @objc private func closePin() {
        onRequestClose?(self)
    }
}

private final class PinHostView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var onScrollZoom: ((CGFloat) -> Void)?
    private var trackingRef: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingRef { removeTrackingArea(t) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func scrollWheel(with event: NSEvent) {
        onScrollZoom?(event.scrollingDeltaY)
    }
}
