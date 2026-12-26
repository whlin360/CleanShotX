import AppKit
import CoreGraphics
import Foundation
import Vision

// MARK: - CleanShot X Scrolling Capture Controller (自动滚轮驱动 + Vision 图像配准纵向无缝拼接)

final class ScrollingCaptureController {
    static let shared = ScrollingCaptureController()

    private var borderWindow: NSWindow?
    private var hudPanel: NSPanel?
    private var captureTimer: Timer?
    private var isAutoScrolling = false

    private var targetAppKitRect: CGRect = .zero
    private var targetQuartzRect: CGRect = .zero

    /// 已拼接的累积像素图像 (CGImage 坐标系：顶对齐向下增长)
    private var accumulatedCGImage: CGImage?
    private var lastFrameCGImage: CGImage?
    private var frameCount: Int = 0

    private var previewImageView: NSImageView?
    private var statsLabel: NSTextField?
    private var autoScrollButton: NSButton?

    var onFinishedLongCapture: ((CaptureRecord, NSImage) -> Void)?

    private init() {}

    func startSession(appKitRect: CGRect) {
        stopSessionCleanup()

        self.targetAppKitRect = appKitRect
        self.targetQuartzRect = ScreenCoords.appKitToQuartz(appKitRect)
        self.accumulatedCGImage = nil
        self.lastFrameCGImage = nil
        self.frameCount = 0
        self.isAutoScrolling = false

        // 抓取首帧基准
        guard let firstImg = ScreenCaptureEngine.shared.captureQuartzRectSync(targetQuartzRect),
              let firstCG = Self.extractCGImage(from: firstImg) else {
            ToastHUD.show(title: "无法初始化长截图区域", symbolName: "exclamationmark.triangle.fill")
            return
        }
        self.accumulatedCGImage = firstCG
        self.lastFrameCGImage = firstCG
        self.frameCount = 1

        showRegionHighlightWindow(for: appKitRect)
        showControlHUD(near: appKitRect)
        updatePreviewUI()

        // 启动 140ms 帧采样定时器（无论是用户手动滚动还是自动滚动均可实时配准拼接）
        captureTimer = Timer.scheduledTimer(withTimeInterval: 0.16, repeats: true) { [weak self] _ in
            self?.tickCaptureAndStitch()
        }
    }

    private func showRegionHighlightWindow(for rect: CGRect) {
        let pad: CGFloat = 4
        let winRect = rect.insetBy(dx: -pad, dy: -pad)
        let win = NSWindow(
            contentRect: winRect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.ignoresMouseEvents = true
        win.level = .statusBar
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let boxView = NSView(frame: NSRect(origin: .zero, size: winRect.size))
        boxView.wantsLayer = true
        boxView.layer?.borderColor = NSColor.systemCyan.cgColor
        boxView.layer?.borderWidth = 2.5
        boxView.layer?.cornerRadius = 6
        win.contentView = boxView
        win.orderFrontRegardless()
        self.borderWindow = win
    }

    private func showControlHUD(near rect: CGRect) {
        let panelW: CGFloat = 220
        let panelH: CGFloat = 350
        let screen = NSScreen.main ?? NSScreen.screens.first!
        var px = rect.maxX + 18
        if px + panelW > screen.visibleFrame.maxX {
            px = max(14, rect.minX - panelW - 18)
        }
        let py = max(screen.visibleFrame.minY + 20, min(screen.visibleFrame.maxY - panelH - 20, rect.midY - panelH / 2))

        let panel = NSPanel(
            contentRect: NSRect(x: px, y: py, width: panelW, height: panelH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: panelW, height: panelH))
        effect.material = .hudWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .vibrantDark)
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 18
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor

        let title = NSTextField(labelWithString: "📜 滚动长截图拼接中")
        title.font = .systemFont(ofSize: 13.5, weight: .bold)
        title.textColor = .white
        title.frame = NSRect(x: 16, y: panelH - 34, width: panelW - 32, height: 20)
        effect.addSubview(title)

        let stats = NSTextField(labelWithString: "请滚动框选内的页面...")
        stats.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        stats.textColor = NSColor.systemCyan
        stats.frame = NSRect(x: 16, y: panelH - 54, width: panelW - 32, height: 16)
        effect.addSubview(stats)
        self.statsLabel = stats

        let previewContainer = NSView(frame: NSRect(x: 16, y: 108, width: panelW - 32, height: panelH - 172))
        previewContainer.wantsLayer = true
        previewContainer.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        previewContainer.layer?.cornerRadius = 10
        previewContainer.layer?.borderWidth = 1
        previewContainer.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        let imgView = NSImageView(frame: previewContainer.bounds.insetBy(dx: 6, dy: 6))
        imgView.imageScaling = .scaleProportionallyUpOrDown
        previewContainer.addSubview(imgView)
        effect.addSubview(previewContainer)
        self.previewImageView = imgView

        let autoBtn = NSButton(title: "⚡ 开启自动平滑滚动", target: self, action: #selector(toggleAutoScroll))
        autoBtn.bezelStyle = .rounded
        autoBtn.frame = NSRect(x: 16, y: 62, width: panelW - 32, height: 32)
        effect.addSubview(autoBtn)
        self.autoScrollButton = autoBtn

        let doneBtn = NSButton(title: "✅ 完成生成", target: self, action: #selector(finishScrollingCapture))
        doneBtn.bezelStyle = .rounded
        doneBtn.keyEquivalent = "\r"
        doneBtn.frame = NSRect(x: 16, y: 20, width: 116, height: 32)
        effect.addSubview(doneBtn)

        let cancelBtn = NSButton(title: "取消", target: self, action: #selector(cancelScrollingCapture))
        cancelBtn.bezelStyle = .rounded
        cancelBtn.frame = NSRect(x: 140, y: 20, width: 64, height: 32)
        effect.addSubview(cancelBtn)

        panel.contentView = effect
        panel.orderFrontRegardless()
        self.hudPanel = panel
    }

    @objc private func toggleAutoScroll() {
        isAutoScrolling.toggle()
        autoScrollButton?.title = isAutoScrolling ? "⏸ 暂停自动滚动" : "⚡ 开启自动平滑滚动"
    }

    private func tickCaptureAndStitch() {
        if isAutoScrolling {
            postSyntheticScrollEvent(in: targetQuartzRect, deltaPixels: -72)
        }

        guard let frameNS = ScreenCaptureEngine.shared.captureQuartzRectSync(targetQuartzRect),
              let currCG = Self.extractCGImage(from: frameNS),
              let prevCG = lastFrameCGImage,
              let accCG = accumulatedCGImage else {
            return
        }

        // 限制最大拼接高度为 32000 像素保护内存
        if accCG.height > 32000 {
            finishScrollingCapture()
            return
        }

        guard let shiftY = Self.estimateVerticalScrollPixels(previous: prevCG, current: currCG),
              shiftY >= 6,
              shiftY < Int(Double(currCG.height) * 0.85) else {
            return
        }

        if let merged = Self.appendBottomRows(accumulated: accCG, newFrame: currCG, newlyRevealedPixels: shiftY) {
            self.accumulatedCGImage = merged
            self.lastFrameCGImage = currCG
            self.frameCount += 1
            updatePreviewUI()
        }
    }

    private func postSyntheticScrollEvent(in quartzRect: CGRect, deltaPixels: Int32) {
        // 确保滚轮事件投递在目标区域中心
        if let scrollEvt = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: deltaPixels,
            wheel2: 0,
            wheel3: 0
        ) {
            scrollEvt.location = CGPoint(x: quartzRect.midX, y: quartzRect.midY)
            scrollEvt.post(tap: .cghidEventTap)
        }
    }

    private func updatePreviewUI() {
        guard let acc = accumulatedCGImage else { return }
        let nsImg = NSImage(cgImage: acc, size: NSSize(width: acc.width / 2, height: acc.height / 2))
        previewImageView?.image = nsImg
        statsLabel?.stringValue = "已拼接 \(frameCount) 帧 · \(acc.width) × \(acc.height) px"
    }

    @objc private func finishScrollingCapture() {
        guard let finalCG = accumulatedCGImage else {
            stopSessionCleanup()
            return
        }
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let finalImage = NSImage(
            cgImage: finalCG,
            size: NSSize(width: CGFloat(finalCG.width) / scale, height: CGFloat(finalCG.height) / scale)
        )
        stopSessionCleanup()

        if let rec = AppSettings.shared.registerCapture(image: finalImage, kind: .scrolling) {
            onFinishedLongCapture?(rec, finalImage)
        }
    }

    @objc private func cancelScrollingCapture() {
        stopSessionCleanup()
        ToastHUD.show(title: "已取消滚动长截图", symbolName: "xmark.circle")
    }

    func stopSessionCleanup() {
        captureTimer?.invalidate()
        captureTimer = nil
        isAutoScrolling = false
        borderWindow?.orderOut(nil)
        borderWindow = nil
        hudPanel?.orderOut(nil)
        hudPanel = nil
    }

    // MARK: - Vision Translational Registration + Seam Blending

    private static func extractCGImage(from image: NSImage) -> CGImage? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.cgImage
    }

    /// 利用 Apple Vision `VNTranslationalImageRegistrationRequest` 计算相邻两帧的精确纵向滚动像素位移
    private static func estimateVerticalScrollPixels(previous: CGImage, current: CGImage) -> Int? {
        guard previous.width == current.width, previous.height == current.height else { return nil }
        // 裁除左右各 12% 边缘（规避固定滚动条与悬浮侧边栏干扰）及上下各 8%（规避固定吸顶导航栏）
        let insetX = CGFloat(previous.width) * 0.12
        let insetY = CGFloat(previous.height) * 0.08
        let roi = CGRect(
            x: insetX.rounded(),
            y: insetY.rounded(),
            width: max(32, (CGFloat(previous.width) - insetX * 2).rounded()),
            height: max(32, (CGFloat(previous.height) - insetY * 2).rounded())
        )
        guard let prevCrop = previous.cropping(to: roi),
              let currCrop = current.cropping(to: roi) else {
            return nil
        }

        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: prevCrop)
        let handler = VNImageRequestHandler(cgImage: currCrop, options: [:])
        do {
            try handler.perform([request])
            guard let obs = request.results?.first as? VNImageTranslationAlignmentObservation else {
                return nil
            }
            // 在 CoreGraphics / Vision 图像底部原点坐标系中，页面内容向上滚动 -> 新帧相对旧帧沿 Y 正方向平移
            let dy = obs.alignmentTransform.ty
            let absShift = Int(abs(dy).rounded())
            if dy > 4 {
                return absShift
            }
        } catch {
            return nil
        }
        return nil
    }

    /// 将新帧底部新露出的 `newlyRevealedPixels` 行无缝拼接到累积长图底部（忽略底部可能固定的页脚可保留自然过渡）
    private static func appendBottomRows(accumulated: CGImage, newFrame: CGImage, newlyRevealedPixels: Int) -> CGImage? {
        let w = accumulated.width
        let oldH = accumulated.height
        let addH = min(newlyRevealedPixels, newFrame.height)
        guard addH > 0 else { return nil }

        // 新露出的区域位于 newFrame 底部（去掉最底端固定吸底条干扰时仍取底端切片）
        let sliceRect = CGRect(x: 0, y: newFrame.height - addH, width: w, height: addH)
        guard let bottomSlice = newFrame.cropping(to: sliceRect) else { return nil }

        let totalH = oldH + addH
        guard let colorSpace = accumulated.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: w,
                  height: totalH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        // CGContext 原点在左下角：旧累积图画在上方 [addH .. totalH]，新底部切片画在下方 [0 .. addH]
        ctx.draw(accumulated, in: CGRect(x: 0, y: addH, width: w, height: oldH))
        ctx.draw(bottomSlice, in: CGRect(x: 0, y: 0, width: w, height: addH))
        return ctx.makeImage()
    }
}
