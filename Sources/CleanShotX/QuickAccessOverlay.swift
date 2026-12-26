import AppKit
import Foundation

// MARK: - CleanShot X Signature Bottom-Left Quick Access Overlay (支持原生拖拽输出 + 悬停保活 + 一键标注/复制/保存/置顶/分享)

final class QuickAccessOverlayManager {
    static let shared = QuickAccessOverlayManager()

    private var activeCards: [QuickAccessCardPanel] = []

    var onAnnotateRecord: ((CaptureRecord, NSImage) -> Void)?
    var onPinImage: ((NSImage) -> Void)?
    var onOCRImage: ((NSImage) -> Void)?
    var onShareRecord: ((CaptureRecord) -> Void)?

    private init() {}

    func present(record: CaptureRecord, previewImage: NSImage?) {
        DispatchQueue.main.async { [self] in
            // 最多同屏叠放 3 张快取卡片，超过自动收起最旧一张
            while self.activeCards.count >= 3 {
                let oldest = self.activeCards.removeFirst()
                oldest.orderOut(nil)
            }

            let thumb = previewImage ?? NSImage(contentsOf: record.fileURL) ?? Self.videoPlaceholderImage()
            let card = QuickAccessCardPanel(record: record, thumbnail: thumb)
            card.onDismiss = { [weak self] panel in
                self?.dismissCard(panel)
            }
            card.onCopy = { rec, img in
                if rec.kind == .screenshot || rec.kind == .scrolling {
                    ClipboardHelper.copyImage(img, fileURL: rec.fileURL)
                    ToastHUD.show(title: "图片已复制到剪贴板", symbolName: "doc.on.clipboard.fill")
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([rec.fileURL as NSURL])
                    ToastHUD.show(title: "录屏文件已复制到剪贴板", symbolName: "video.badge.checkmark")
                }
            }
            card.onSave = { [weak self] panel, rec in
                if let savedURL = AppSettings.shared.saveRecordToUserFolder(rec) {
                    ToastHUD.show(title: "已保存至 \(savedURL.deletingLastPathComponent().lastPathComponent)", subtitle: savedURL.lastPathComponent, symbolName: "square.and.arrow.down.fill")
                    if NSEvent.modifierFlags.contains(.option) {
                        NSWorkspace.shared.activateFileViewerSelecting([savedURL])
                    }
                }
                self?.dismissCard(panel)
            }
            card.onAnnotate = { [weak self] panel, rec, img in
                self?.dismissCard(panel)
                if rec.kind == .screenshot || rec.kind == .scrolling {
                    self?.onAnnotateRecord?(rec, img)
                } else {
                    NSWorkspace.shared.open(rec.fileURL)
                }
            }
            card.onPin = { [weak self] panel, img in
                self?.dismissCard(panel)
                self?.onPinImage?(img)
            }
            card.onOCR = { [weak self] _, img in
                self?.onOCRImage?(img)
            }
            card.onShare = { [weak self] _, rec in
                self?.onShareRecord?(rec)
            }

            self.activeCards.append(card)
            self.relayoutCards(animated: true)
            card.startAutoDismissTimer()
        }
    }

    private func dismissCard(_ panel: QuickAccessCardPanel) {
        panel.invalidateTimer()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 0
        }, completionHandler: {
            panel.orderOut(nil)
        })
        activeCards.removeAll { $0 === panel }
        relayoutCards(animated: true)
    }

    func relayoutCards(animated: Bool) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let vf = screen.visibleFrame
        let cardW: CGFloat = 304
        let cardH: CGFloat = 204
        let margin: CGFloat = 20
        let spacing: CGFloat = 14

        for (idx, card) in activeCards.enumerated() {
            let stackOffset = CGFloat(activeCards.count - 1 - idx) * (cardH + spacing)
            let x: CGFloat
            let y: CGFloat
            switch AppSettings.shared.overlayCorner {
            case .bottomLeft:
                x = vf.minX + margin
                y = vf.minY + margin + stackOffset
            case .bottomRight:
                x = vf.maxX - cardW - margin
                y = vf.minY + margin + stackOffset
            case .topRight:
                x = vf.maxX - cardW - margin
                y = vf.maxY - cardH - margin - stackOffset
            case .topLeft:
                x = vf.minX + margin
                y = vf.maxY - cardH - margin - stackOffset
            }
            let targetFrame = NSRect(x: x, y: y, width: cardW, height: cardH)
            if !card.isVisible {
                card.setFrame(targetFrame, display: true)
                card.alphaValue = 0
                card.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    card.animator().alphaValue = 1
                }
            } else if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    card.animator().setFrame(targetFrame, display: true)
                }
            } else {
                card.setFrame(targetFrame, display: true)
            }
        }
    }

    private static func videoPlaceholderImage() -> NSImage {
        let img = NSImage(size: NSSize(width: 320, height: 180))
        img.lockFocus()
        NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 1.0).setFill()
        NSRect(x: 0, y: 0, width: 320, height: 180).fill()
        if let sym = NSImage(systemSymbolName: "video.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 44, weight: .bold)) {
            sym.draw(in: NSRect(x: 132, y: 66, width: 56, height: 48))
        }
        img.unlockFocus()
        return img
    }
}

// MARK: - Individual Floating Quick Access Card

final class QuickAccessCardPanel: NSPanel {
    let record: CaptureRecord
    let thumbnail: NSImage

    var onDismiss: ((QuickAccessCardPanel) -> Void)?
    var onCopy: ((CaptureRecord, NSImage) -> Void)?
    var onSave: ((QuickAccessCardPanel, CaptureRecord) -> Void)?
    var onAnnotate: ((QuickAccessCardPanel, CaptureRecord, NSImage) -> Void)?
    var onPin: ((QuickAccessCardPanel, NSImage) -> Void)?
    var onOCR: ((QuickAccessCardPanel, NSImage) -> Void)?
    var onShare: ((QuickAccessCardPanel, CaptureRecord) -> Void)?

    private var dismissTimer: Timer?
    private var isPointerInside = false

    init(record: CaptureRecord, thumbnail: NSImage) {
        self.record = record
        self.thumbnail = thumbnail
        let rect = NSRect(x: 20, y: 20, width: 304, height: 204)
        super.init(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.level = .floating
        self.hasShadow = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        buildCardUI(size: rect.size)
    }

    func startAutoDismissTimer() {
        invalidateTimer()
        let sec = AppSettings.shared.overlayAutoDismissSeconds
        dismissTimer = Timer.scheduledTimer(withTimeInterval: sec, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            if self.isPointerInside {
                self.startAutoDismissTimer()
            } else {
                self.onDismiss?(self)
            }
        }
    }

    func invalidateTimer() {
        dismissTimer?.invalidate()
        dismissTimer = nil
    }

    private func buildCardUI(size: NSSize) {
        let host = QuickCardHoverContainer(frame: NSRect(origin: .zero, size: size))
        host.material = .hudWindow
        host.state = .active
        host.appearance = NSAppearance(named: .vibrantDark)
        host.wantsLayer = true
        host.layer?.cornerRadius = 18
        host.layer?.borderWidth = 1.2
        host.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        host.onHover = { [weak self] inside in
            self?.isPointerInside = inside
        }

        // 顶部状态与关闭按钮
        let kindTag: String
        switch record.kind {
        case .screenshot:  kindTag = "📸 高清截图"
        case .scrolling:   kindTag = "📜 滚动长截图"
        case .videoMP4:    kindTag = "🎥 MP4 录屏"
        case .animatedGIF: kindTag = "🎞️ 高清 GIF"
        }
        let headerLabel = NSTextField(labelWithString: "\(kindTag) · \(record.sizeLabel)")
        headerLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        headerLabel.textColor = NSColor.white.withAlphaComponent(0.85)
        headerLabel.frame = NSRect(x: 14, y: size.height - 28, width: size.width - 52, height: 16)
        host.addSubview(headerLabel)

        let closeBtn = NSButton(frame: NSRect(x: size.width - 32, y: size.height - 30, width: 22, height: 22))
        closeBtn.isBordered = false
        if let xImg = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "关闭") {
            closeBtn.image = xImg.withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
            closeBtn.contentTintColor = NSColor.white.withAlphaComponent(0.72)
        }
        closeBtn.target = self
        closeBtn.action = #selector(tapClose)
        host.addSubview(closeBtn)

        // 中部支持原生拖拽输出的缩略图区 (按住即可拖入微信/飞书/浏览器/Finder！)
        let dragThumb = DraggableCaptureImageView(
            frame: NSRect(x: 12, y: 50, width: size.width - 24, height: size.height - 84),
            fileURL: record.fileURL,
            image: thumbnail
        )
        dragThumb.onDoubleClick = { [weak self] in
            guard let self = self else { return }
            self.onAnnotate?(self, self.record, self.thumbnail)
        }
        host.addSubview(dragThumb)

        // 底部操作按钮栏
        let isStillImage = (record.kind == .screenshot || record.kind == .scrolling)
        var actions: [(String, Selector)] = [
            ("复制", #selector(tapCopy)),
            ("保存", #selector(tapSave)),
            (isStillImage ? "标注美化" : "播放", #selector(tapAnnotate)),
        ]
        if isStillImage {
            actions.append(("贴图", #selector(tapPin)))
            actions.append(("OCR", #selector(tapOCR)))
        }
        actions.append(("分享", #selector(tapShare)))

        let gap: CGFloat = 5
        let padX: CGFloat = 12
        let btnW = (size.width - padX * 2 - CGFloat(actions.count - 1) * gap) / CGFloat(actions.count)
        var curX = padX
        for (idx, item) in actions.enumerated() {
            let btn = NSButton(title: item.0, target: self, action: item.1)
            btn.isBordered = false
            btn.wantsLayer = true
            btn.layer?.cornerRadius = 8
            btn.layer?.backgroundColor = (idx == 2
                ? NSColor.systemCyan.withAlphaComponent(0.88).cgColor
                : NSColor.white.withAlphaComponent(0.13).cgColor)
            btn.font = .systemFont(ofSize: 11, weight: .bold)
            btn.contentTintColor = idx == 2 ? .black : .white
            btn.frame = NSRect(x: curX, y: 11, width: btnW, height: 29)
            host.addSubview(btn)
            curX += btnW + gap
        }

        self.contentView = host
    }

    @objc private func tapClose() { onDismiss?(self) }
    @objc private func tapCopy() { onCopy?(record, thumbnail) }
    @objc private func tapSave() { onSave?(self, record) }
    @objc private func tapAnnotate() { onAnnotate?(self, record, thumbnail) }
    @objc private func tapPin() { onPin?(self, thumbnail) }
    @objc private func tapOCR() { onOCR?(self, thumbnail) }
    @objc private func tapShare() { onShare?(self, record) }
}

private final class QuickCardHoverContainer: NSVisualEffectView {
    var onHover: ((Bool) -> Void)?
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

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

// MARK: - Native Drag-and-Drop Thumbnail View (直接拖进聊天软件/网页/Finder)

final class DraggableCaptureImageView: NSView, NSDraggingSource {
    let fileURL: URL
    let previewImage: NSImage
    var onDoubleClick: (() -> Void)?
    private var mouseDownEvent: NSEvent?

    init(frame: NSRect, fileURL: URL, image: NSImage) {
        self.fileURL = fileURL
        self.previewImage = image
        super.init(frame: frame)
        self.wantsLayer = true
        self.layer?.cornerRadius = 10
        self.layer?.masksToBounds = true
        self.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.38).cgColor
        self.layer?.borderWidth = 1
        self.layer?.borderColor = NSColor.white.withAlphaComponent(0.1).cgColor
        self.toolTip = "按住可直接拖拽至微信 / 飞书 / 浏览器 / Finder；双击打开标注美化工作台"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let imgSize = previewImage.size
        guard imgSize.width > 0, imgSize.height > 0 else { return }
        let inset = bounds.insetBy(dx: 6, dy: 6)
        let scale = min(inset.width / imgSize.width, inset.height / imgSize.height)
        let drawW = imgSize.width * scale
        let drawH = imgSize.height * scale
        let drawRect = CGRect(
            x: bounds.midX - drawW / 2,
            y: bounds.midY - drawH / 2,
            width: drawW,
            height: drawH
        )
        NSGraphicsContext.current?.imageInterpolation = .high
        previewImage.draw(in: drawRect)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        self.mouseDownEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let draggingItem = NSDraggingItem(pasteboardWriter: fileURL as NSURL)
        draggingItem.setDraggingFrame(bounds, contents: previewImage)
        beginDraggingSession(with: [draggingItem], event: mouseDownEvent ?? event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return .copy
    }
}
