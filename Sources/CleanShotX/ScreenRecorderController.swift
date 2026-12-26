import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

// MARK: - CleanShot X Screen Recorder (MP4 + High-Quality GIF + Facecam PiP + Click Ripple + Keystroke HUD)

enum RecordOutputFormat: String {
    case mp4 = "MP4 视频"
    case gif = "高清 GIF"
}

final class ScreenRecorderController: NSObject, @unchecked Sendable {
    static let shared = ScreenRecorderController()

    private var targetAppKitRect: CGRect = .zero
    private var targetQuartzRect: CGRect = .zero
    private var chosenFormat: RecordOutputFormat = .mp4

    private var setupPanel: NSPanel?
    private var regionBorderWindow: NSWindow?
    private var liveControlPanel: NSPanel?
    private var timerLabel: NSTextField?
    private var pauseButton: NSButton?

    // Facecam PiP + Click Ripple + Keystroke HUD
    private var facecamWindow: NSPanel?
    private var facecamSession: AVCaptureSession?
    private var keystrokePanel: NSPanel?
    private var keystrokeLabel: NSTextField?
    private var keystrokeHideWork: DispatchWorkItem?
    private var globalMouseMonitor: Any?
    private var globalKeyMonitor: Any?

    // ScreenCaptureKit + AVAssetWriter
    private var scStream: SCStream?
    private var streamOutputProxy: SCStreamSampleProxy?
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private let writerQueue = DispatchQueue(label: "com.cleanshotx.clone.writer")

    private var tempMP4URL: URL?
    private var recordedPixelSize: CGSize = .zero
    private var isRecording = false
    private var isPaused = false
    private var sessionStarted = false
    private var recordStartDate: Date?
    private var accumulatedSeconds: Double = 0
    private var uiClockTimer: Timer?

    var onFinishedRecording: ((CaptureRecord, NSImage?) -> Void)?

    private override init() {
        super.init()
    }

    // MARK: - Step 1: Present Pre-Recording Setup Bar Around Selected Area

    func presentRecordingSetup(for appKitRect: CGRect) {
        cleanupAllUIAndMonitors()
        self.targetAppKitRect = appKitRect
        self.targetQuartzRect = ScreenCoords.appKitToQuartz(appKitRect)

        showDashedRegionFrame(appKitRect)
        if AppSettings.shared.enableCameraPiP {
            startFacecamPiP(inside: appKitRect)
        }
        showPreRecordSetupPanel(near: appKitRect)
    }

    private func showDashedRegionFrame(_ rect: CGRect) {
        let winRect = rect.insetBy(dx: -3, dy: -3)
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

        let v = NSView(frame: NSRect(origin: .zero, size: winRect.size))
        v.wantsLayer = true
        v.layer?.borderWidth = 2.2
        v.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor
        v.layer?.cornerRadius = 6
        win.contentView = v
        win.orderFrontRegardless()
        self.regionBorderWindow = win
    }

    private func showPreRecordSetupPanel(near rect: CGRect) {
        let w: CGFloat = 530
        let h: CGFloat = 54
        let screen = NSScreen.main ?? NSScreen.screens.first!
        let px = max(16, min(screen.visibleFrame.maxX - w - 16, rect.midX - w / 2))
        let py = rect.minY > h + 28 ? rect.minY - h - 14 : min(screen.visibleFrame.maxY - h - 16, rect.maxY + 14)

        let panel = NSPanel(
            contentRect: NSRect(x: px, y: py, width: w, height: h),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hasShadow = true

        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        bg.material = .hudWindow
        bg.state = .active
        bg.appearance = NSAppearance(named: .vibrantDark)
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 16
        bg.layer?.borderWidth = 1
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor

        let fmtSeg = NSSegmentedControl(labels: ["🎥 MP4", "🎞️ GIF"], trackingMode: .selectOne, target: self, action: #selector(formatChanged(_:)))
        fmtSeg.selectedSegment = (chosenFormat == .mp4) ? 0 : 1
        fmtSeg.frame = NSRect(x: 12, y: 13, width: 128, height: 28)
        bg.addSubview(fmtSeg)

        let camCheck = NSButton(checkboxWithTitle: "摄像头", target: self, action: #selector(toggleCam(_:)))
        camCheck.state = AppSettings.shared.enableCameraPiP ? .on : .off
        camCheck.font = .systemFont(ofSize: 11.5, weight: .medium)
        camCheck.frame = NSRect(x: 150, y: 16, width: 68, height: 22)
        bg.addSubview(camCheck)

        let clickCheck = NSButton(checkboxWithTitle: "点击高亮", target: self, action: #selector(toggleClicks(_:)))
        clickCheck.state = AppSettings.shared.showClickHighlights ? .on : .off
        clickCheck.font = .systemFont(ofSize: 11.5, weight: .medium)
        clickCheck.frame = NSRect(x: 222, y: 16, width: 78, height: 22)
        bg.addSubview(clickCheck)

        let keyCheck = NSButton(checkboxWithTitle: "按键字幕", target: self, action: #selector(toggleKeys(_:)))
        keyCheck.state = AppSettings.shared.showKeystrokesHUD ? .on : .off
        keyCheck.font = .systemFont(ofSize: 11.5, weight: .medium)
        keyCheck.frame = NSRect(x: 304, y: 16, width: 78, height: 22)
        bg.addSubview(keyCheck)

        let startBtn = NSButton(title: "● 开始录制", target: self, action: #selector(beginRecordingNow))
        startBtn.isBordered = false
        startBtn.wantsLayer = true
        startBtn.layer?.cornerRadius = 9
        startBtn.layer?.backgroundColor = NSColor.systemRed.cgColor
        startBtn.font = .systemFont(ofSize: 12, weight: .bold)
        startBtn.contentTintColor = .white
        startBtn.frame = NSRect(x: 390, y: 11, width: 88, height: 32)
        bg.addSubview(startBtn)

        let cancelBtn = NSButton(title: "✕", target: self, action: #selector(cancelSetup))
        cancelBtn.isBordered = false
        cancelBtn.font = .systemFont(ofSize: 13, weight: .bold)
        cancelBtn.contentTintColor = .secondaryLabelColor
        cancelBtn.frame = NSRect(x: 486, y: 11, width: 32, height: 32)
        bg.addSubview(cancelBtn)

        panel.contentView = bg
        panel.orderFrontRegardless()
        self.setupPanel = panel
    }

    @objc private func formatChanged(_ sender: NSSegmentedControl) {
        chosenFormat = sender.selectedSegment == 0 ? .mp4 : .gif
    }

    @objc private func toggleCam(_ sender: NSButton) {
        let on = (sender.state == .on)
        AppSettings.shared.enableCameraPiP = on
        if on {
            startFacecamPiP(inside: targetAppKitRect)
        } else {
            stopFacecamPiP()
        }
    }

    @objc private func toggleClicks(_ sender: NSButton) {
        AppSettings.shared.showClickHighlights = (sender.state == .on)
    }

    @objc private func toggleKeys(_ sender: NSButton) {
        AppSettings.shared.showKeystrokesHUD = (sender.state == .on)
    }

    @objc private func cancelSetup() {
        cleanupAllUIAndMonitors()
    }

    // MARK: - Step 2: Start ScreenCaptureKit Stream -> AVAssetWriter

    @objc private func beginRecordingNow() {
        setupPanel?.orderOut(nil)
        setupPanel = nil

        showLiveRecordingControlPill()
        installClickAndKeystrokeMonitors()

        Task {
            await startSCStreamCapture()
        }
    }

    private func startSCStreamCapture() async {
        do {
            let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let scDisplay = shareable.displays.first(where: { disp in
                let dFrame = CGRect(x: CGFloat(disp.frame.origin.x), y: CGFloat(disp.frame.origin.y), width: CGFloat(disp.width), height: CGFloat(disp.height))
                return dFrame.intersects(targetQuartzRect)
            }) ?? shareable.displays.first else {
                await MainActor.run {
                    ToastHUD.show(title: "未找到可用显示器", symbolName: "exclamationmark.triangle.fill")
                    self.cleanupAllUIAndMonitors()
                }
                return
            }

            // 排除录制控制条与选区红框自身，但保留摄像头画中画、点击波纹和按键 HUD 被一并录制进画面！
            let excludedWinNumbers: Set<CGWindowID> = await MainActor.run {
                Set([
                    self.liveControlPanel.map { CGWindowID($0.windowNumber) },
                    self.regionBorderWindow.map { CGWindowID($0.windowNumber) }
                ].compactMap { $0 })
            }

            let excludedSCWindows = shareable.windows.filter { excludedWinNumbers.contains($0.windowID) }
            let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedSCWindows)

            let scale = await MainActor.run { NSScreen.main?.backingScaleFactor ?? 2.0 }
            let localRect = CGRect(
                x: max(0, targetQuartzRect.origin.x - scDisplay.frame.origin.x),
                y: max(0, targetQuartzRect.origin.y - scDisplay.frame.origin.y),
                width: min(CGFloat(scDisplay.width), targetQuartzRect.width),
                height: min(CGFloat(scDisplay.height), targetQuartzRect.height)
            )

            // H.264 要求宽高必须为偶数
            let evenW = max(64, (Int((localRect.width * scale).rounded()) / 2) * 2)
            let evenH = max(64, (Int((localRect.height * scale).rounded()) / 2) * 2)
            self.recordedPixelSize = CGSize(width: evenW, height: evenH)

            let cfg = SCStreamConfiguration()
            cfg.sourceRect = localRect
            cfg.width = evenW
            cfg.height = evenH
            let fps = chosenFormat == .gif ? 15 : max(15, AppSettings.shared.recordFPS)
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.showsCursor = true
            cfg.capturesAudio = (chosenFormat == .mp4)

            let outDir = AppSettings.shared.autoSaveToDisk
                ? AppSettings.shared.saveDirectoryURL
                : AppSettings.shared.historyCacheDirectoryURL
            let mp4Name = AppSettings.shared.makeTimestampFilename(prefix: "CleanShot Recording", ext: "mp4")
            let mp4URL = outDir.appendingPathComponent(mp4Name)
            try? FileManager.default.removeItem(at: mp4URL)
            self.tempMP4URL = mp4URL

            let writer = try AVAssetWriter(outputURL: mp4URL, fileType: .mp4)
            let vSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: evenW,
                AVVideoHeightKey: evenH,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: max(2_500_000, evenW * evenH * 4),
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ]
            ]
            let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
            vIn.expectsMediaDataInRealTime = true
            if writer.canAdd(vIn) { writer.add(vIn) }

            var aIn: AVAssetWriterInput?
            if chosenFormat == .mp4 {
                let aSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 128000
                ]
                let audioInputCandidate = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
                audioInputCandidate.expectsMediaDataInRealTime = true
                if writer.canAdd(audioInputCandidate) {
                    writer.add(audioInputCandidate)
                    aIn = audioInputCandidate
                }
            }

            writer.startWriting()

            self.assetWriter = writer
            self.videoInput = vIn
            self.audioInput = aIn
            self.sessionStarted = false
            self.isPaused = false
            self.isRecording = true
            self.accumulatedSeconds = 0
            self.recordStartDate = Date()

            let proxy = SCStreamSampleProxy { [weak self] sampleBuffer, type in
                self?.handleSampleBuffer(sampleBuffer, type: type)
            }
            self.streamOutputProxy = proxy

            let stream = SCStream(filter: filter, configuration: cfg, delegate: nil)
            try stream.addStreamOutput(proxy, type: .screen, sampleHandlerQueue: writerQueue)
            if chosenFormat == .mp4 {
                try? stream.addStreamOutput(proxy, type: .audio, sampleHandlerQueue: writerQueue)
            }
            try await stream.startCapture()
            self.scStream = stream

            await MainActor.run {
                self.startTimerClock()
            }
        } catch {
            await MainActor.run {
                ToastHUD.show(title: "启动录屏失败", subtitle: error.localizedDescription, symbolName: "xmark.octagon.fill")
                self.cleanupAllUIAndMonitors()
            }
        }
    }

    private func handleSampleBuffer(_ sampleBuffer: CMSampleBuffer, type: SCStreamOutputType) {
        guard isRecording, !isPaused else { return }
        guard CMSampleBufferDataIsReady(sampleBuffer),
              let writer = assetWriter,
              writer.status == .writing else {
            return
        }

        if type == .screen {
            // 过滤掉无图像载荷的空状态帧
            guard CMSampleBufferGetImageBuffer(sampleBuffer) != nil else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            if !sessionStarted {
                writer.startSession(atSourceTime: pts)
                sessionStarted = true
            }
            if let vIn = videoInput, vIn.isReadyForMoreMediaData {
                vIn.append(sampleBuffer)
            }
        } else if type == .audio {
            guard sessionStarted, let aIn = audioInput, aIn.isReadyForMoreMediaData else { return }
            aIn.append(sampleBuffer)
        }
    }

    // MARK: - Step 3: Live Control Pill (Timer, Pause/Resume, Stop)

    private func showLiveRecordingControlPill() {
        let w: CGFloat = 248
        let h: CGFloat = 44
        let screen = NSScreen.main ?? NSScreen.screens.first!
        let px = max(16, min(screen.visibleFrame.maxX - w - 16, targetAppKitRect.midX - w / 2))
        let py = targetAppKitRect.maxY + h + 16 < screen.visibleFrame.maxY
            ? targetAppKitRect.maxY + 12
            : max(16, targetAppKitRect.minY - h - 12)

        let panel = NSPanel(
            contentRect: NSRect(x: px, y: py, width: w, height: h),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .screenSaver
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true

        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        bg.material = .hudWindow
        bg.state = .active
        bg.appearance = NSAppearance(named: .vibrantDark)
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 22
        bg.layer?.borderWidth = 1.2
        bg.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.6).cgColor

        let dot = NSView(frame: NSRect(x: 16, y: 17, width: 10, height: 10))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 5
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        bg.addSubview(dot)

        let tLabel = NSTextField(labelWithString: "00:00  \(chosenFormat == .gif ? "GIF" : "MP4")")
        tLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        tLabel.textColor = .white
        tLabel.frame = NSRect(x: 34, y: 13, width: 100, height: 18)
        bg.addSubview(tLabel)
        self.timerLabel = tLabel

        let pBtn = NSButton(title: "暂停", target: self, action: #selector(togglePauseRecording))
        pBtn.bezelStyle = .rounded
        pBtn.frame = NSRect(x: 134, y: 8, width: 52, height: 28)
        bg.addSubview(pBtn)
        self.pauseButton = pBtn

        let stopBtn = NSButton(title: "■ 完成", target: self, action: #selector(stopRecordingNow))
        stopBtn.isBordered = false
        stopBtn.wantsLayer = true
        stopBtn.layer?.cornerRadius = 11
        stopBtn.layer?.backgroundColor = NSColor.systemRed.cgColor
        stopBtn.font = .systemFont(ofSize: 11.5, weight: .bold)
        stopBtn.contentTintColor = .white
        stopBtn.frame = NSRect(x: 190, y: 8, width: 50, height: 28)
        bg.addSubview(stopBtn)

        panel.contentView = bg
        panel.orderFrontRegardless()
        self.liveControlPanel = panel
    }

    private func startTimerClock() {
        uiClockTimer?.invalidate()
        uiClockTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self, self.isRecording else { return }
            let elapsed = self.currentElapsedSeconds()
            let mins = Int(elapsed) / 60
            let secs = Int(elapsed) % 60
            self.timerLabel?.stringValue = String(format: "%02d:%02d  %@", mins, secs, self.chosenFormat == .gif ? "GIF" : "MP4")
        }
    }

    private func currentElapsedSeconds() -> Double {
        if isPaused {
            return accumulatedSeconds
        }
        return accumulatedSeconds + (recordStartDate.map { Date().timeIntervalSince($0) } ?? 0)
    }

    @objc private func togglePauseRecording() {
        if isPaused {
            isPaused = false
            recordStartDate = Date()
            pauseButton?.title = "暂停"
        } else {
            accumulatedSeconds = currentElapsedSeconds()
            isPaused = true
            recordStartDate = nil
            pauseButton?.title = "继续"
        }
    }

    @objc func stopRecordingNow() {
        guard isRecording else {
            cleanupAllUIAndMonitors()
            return
        }
        let totalDuration = max(0.5, currentElapsedSeconds())
        isRecording = false
        uiClockTimer?.invalidate()
        uiClockTimer = nil

        let activeStream = scStream
        scStream = nil
        cleanupAllUIAndMonitors()

        Task {
            try? await activeStream?.stopCapture()

            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                writerQueue.async {
                    self.videoInput?.markAsFinished()
                    self.audioInput?.markAsFinished()
                    if let writer = self.assetWriter, writer.status == .writing && self.sessionStarted {
                        writer.finishWriting {
                            cont.resume()
                        }
                    } else {
                        self.assetWriter?.cancelWriting()
                        cont.resume()
                    }
                }
            }

            guard let mp4URL = self.tempMP4URL, FileManager.default.fileExists(atPath: mp4URL.path) else {
                await MainActor.run {
                    ToastHUD.show(title: "录屏时间过短，未生成视频文件", symbolName: "info.circle")
                }
                return
            }

            let thumb = Self.extractVideoFirstFrame(url: mp4URL)

            if self.chosenFormat == .gif {
                await MainActor.run {
                    ToastHUD.show(title: "正在生成调色板高清 GIF...", subtitle: "请稍候约 1~2 秒", symbolName: "sparkles")
                }
                let gifURL = mp4URL.deletingPathExtension().appendingPathExtension("gif")
                let ok = Self.convertMP4ToHighQualityGIF(mp4URL: mp4URL, gifURL: gifURL, durationSeconds: totalDuration)
                try? FileManager.default.removeItem(at: mp4URL)
                if ok {
                    await MainActor.run {
                        let rec = AppSettings.shared.registerVideoCapture(
                            fileURL: gifURL,
                            kind: .animatedGIF,
                            pixelSize: self.recordedPixelSize,
                            duration: totalDuration
                        )
                        self.onFinishedRecording?(rec, thumb)
                    }
                    return
                }
            }

            await MainActor.run {
                let rec = AppSettings.shared.registerVideoCapture(
                    fileURL: mp4URL,
                    kind: .videoMP4,
                    pixelSize: self.recordedPixelSize,
                    duration: totalDuration
                )
                self.onFinishedRecording?(rec, thumb)
            }
        }
    }

    // MARK: - Facecam PiP Circular Floating Camera Window

    private func startFacecamPiP(inside rect: CGRect) {
        stopFacecamPiP()
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            ToastHUD.show(title: "未检测到可用摄像头", symbolName: "video.slash.fill")
            return
        }
        let session = AVCaptureSession()
        session.sessionPreset = .medium
        if session.canAddInput(input) { session.addInput(input) }

        let size: CGFloat = min(156, max(108, min(rect.width, rect.height) * 0.26))
        let panel = NSPanel(
            contentRect: NSRect(x: rect.maxX - size - 18, y: rect.minY + 18, width: size, height: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true

        let host = NSView(frame: NSRect(origin: .zero, size: NSSize(width: size, height: size)))
        host.wantsLayer = true
        host.layer?.cornerRadius = size / 2
        host.layer?.masksToBounds = true
        host.layer?.borderWidth = 3.0
        host.layer?.borderColor = NSColor.systemCyan.cgColor

        let previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.frame = host.bounds
        // 镜像自拍视角更自然
        if let conn = previewLayer.connection, conn.isVideoMirroringSupported {
            conn.automaticallyAdjustsVideoMirroring = false
            conn.isVideoMirrored = true
        }
        host.layer?.addSublayer(previewLayer)

        panel.contentView = host
        panel.orderFrontRegardless()
        DispatchQueue.global(qos: .userInitiated).async {
            session.startRunning()
        }
        self.facecamSession = session
        self.facecamWindow = panel
    }

    private func stopFacecamPiP() {
        facecamSession?.stopRunning()
        facecamSession = nil
        facecamWindow?.orderOut(nil)
        facecamWindow = nil
    }

    // MARK: - Mouse Click Ripple Highlight & Live Keystroke HUD

    private func installClickAndKeystrokeMonitors() {
        removeMonitors()

        if AppSettings.shared.showClickHighlights {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] evt in
                guard let self = self, self.isRecording, !self.isPaused else { return }
                let loc = NSEvent.mouseLocation
                guard self.targetAppKitRect.contains(loc) else { return }
                let isRight = (evt.type == .rightMouseDown)
                DispatchQueue.main.async {
                    Self.spawnClickRipple(at: loc, color: isRight ? .systemOrange : .systemCyan)
                }
            }
        }

        if AppSettings.shared.showKeystrokesHUD {
            globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] evt in
                guard let self = self, self.isRecording, !self.isPaused else { return }
                if let label = Self.describeShortcutEvent(evt) {
                    DispatchQueue.main.async {
                        self.presentKeystrokePill(label)
                    }
                }
            }
        }
    }

    private func removeMonitors() {
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m); globalMouseMonitor = nil }
        if let k = globalKeyMonitor { NSEvent.removeMonitor(k); globalKeyMonitor = nil }
    }

    private static func spawnClickRipple(at globalPt: CGPoint, color: NSColor) {
        let size: CGFloat = 58
        let win = NSPanel(
            contentRect: NSRect(x: globalPt.x - size / 2, y: globalPt.y - size / 2, width: size, height: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.ignoresMouseEvents = true
        win.level = .floating

        let v = NSView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        v.wantsLayer = true
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: 6, y: 6, width: size - 12, height: size - 12), transform: nil)
        ring.fillColor = color.withAlphaComponent(0.22).cgColor
        ring.strokeColor = color.cgColor
        ring.lineWidth = 3.0
        v.layer?.addSublayer(ring)
        win.contentView = v
        win.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.38
            win.animator().alphaValue = 0
        }, completionHandler: {
            win.orderOut(nil)
        })
    }

    private static func describeShortcutEvent(_ event: NSEvent) -> String? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods = ""
        if flags.contains(.control) { mods += "⌃" }
        if flags.contains(.option)  { mods += "⌥" }
        if flags.contains(.shift)   { mods += "⇧" }
        if flags.contains(.command) { mods += "⌘" }

        let specialNames: [UInt16: String] = [
            36: "⏎ Return", 48: "⇥ Tab", 49: "Space", 51: "⌫ Delete", 53: "⎋ Esc",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        if let sp = specialNames[event.keyCode] {
            return mods.isEmpty ? sp : "\(mods) \(sp)"
        }
        guard !mods.isEmpty, let chars = event.charactersIgnoringModifiers?.uppercased(), !chars.isEmpty else {
            return nil
        }
        return "\(mods) \(chars)"
    }

    private func presentKeystrokePill(_ text: String) {
        keystrokeHideWork?.cancel()
        let w: CGFloat = max(110, CGFloat(text.count) * 18 + 38)
        let h: CGFloat = 42
        let x = targetAppKitRect.midX - w / 2
        let y = targetAppKitRect.minY + 22

        if keystrokePanel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: x, y: y, width: w, height: h),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.level = .floating

            let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            bg.autoresizingMask = [.width, .height]
            bg.material = .hudWindow
            bg.state = .active
            bg.appearance = NSAppearance(named: .vibrantDark)
            bg.wantsLayer = true
            bg.layer?.cornerRadius = 12

            let lbl = NSTextField(labelWithString: text)
            lbl.font = .monospacedSystemFont(ofSize: 18, weight: .heavy)
            lbl.textColor = .white
            lbl.alignment = .center
            lbl.frame = NSRect(x: 8, y: 9, width: w - 16, height: 24)
            lbl.autoresizingMask = [.width]
            bg.addSubview(lbl)

            p.contentView = bg
            self.keystrokePanel = p
            self.keystrokeLabel = lbl
        }

        keystrokeLabel?.stringValue = text
        keystrokePanel?.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
        keystrokePanel?.alphaValue = 1
        keystrokePanel?.orderFrontRegardless()

        let work = DispatchWorkItem { [weak self] in
            self?.keystrokePanel?.orderOut(nil)
        }
        keystrokeHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }

    private func cleanupAllUIAndMonitors() {
        removeMonitors()
        stopFacecamPiP()
        setupPanel?.orderOut(nil); setupPanel = nil
        regionBorderWindow?.orderOut(nil); regionBorderWindow = nil
        liveControlPanel?.orderOut(nil); liveControlPanel = nil
        keystrokePanel?.orderOut(nil); keystrokePanel = nil
    }

    // MARK: - FFmpeg High-Quality Palette GIF Export & Thumbnail Extraction

    private static func convertMP4ToHighQualityGIF(mp4URL: URL, gifURL: URL, durationSeconds: Double) -> Bool {
        let ffmpegCandidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        if let ffmpegBin = ffmpegCandidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: ffmpegBin)
            proc.arguments = [
                "-y", "-i", mp4URL.path,
                "-vf", "fps=15,scale='min(960,iw)':-1:flags=lanczos,split[s0][s1];[s0]palettegen=max_colors=256[p];[s1][p]paletteuse=dither=bayer:bayer_scale=5",
                "-loop", "0",
                gifURL.path
            ]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 && FileManager.default.fileExists(atPath: gifURL.path) {
                return true
            }
        }
        // 原生 ImageIO 兜底转换
        return nativeConvertMP4ToGIF(mp4URL: mp4URL, gifURL: gifURL, durationSeconds: durationSeconds)
    }

    private static func nativeConvertMP4ToGIF(mp4URL: URL, gifURL: URL, durationSeconds: Double) -> Bool {
        let asset = AVAsset(url: mp4URL)
        let durSec = max(0.5, durationSeconds)
        let fps = 10.0
        let totalFrames = min(150, max(3, Int(durSec * fps)))
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 800, height: 800)

        guard let dest = CGImageDestinationCreateWithURL(
            gifURL as CFURL,
            UTType.gif.identifier as CFString,
            totalFrames,
            nil
        ) else { return false }

        let fileProps: [String: Any] = [kCGImagePropertyGIFDictionary as String: [kCGImagePropertyGIFLoopCount as String: 0]]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)
        let frameProps: [String: Any] = [kCGImagePropertyGIFDictionary as String: [kCGImagePropertyGIFDelayTime as String: 1.0 / fps]]

        for i in 0..<totalFrames {
            let t = CMTime(seconds: Double(i) / fps, preferredTimescale: 600)
            if let cg = try? gen.copyCGImage(at: t, actualTime: nil) {
                CGImageDestinationAddImage(dest, cg, frameProps as CFDictionary)
            }
        }
        return CGImageDestinationFinalize(dest)
    }

    private static func extractVideoFirstFrame(url: URL) -> NSImage? {
        let asset = AVAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        let t = CMTime(seconds: 0.05, preferredTimescale: 600)
        if let cg = try? gen.copyCGImage(at: t, actualTime: nil) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
        }
        return nil
    }
}

private final class SCStreamSampleProxy: NSObject, SCStreamOutput {
    let handler: (CMSampleBuffer, SCStreamOutputType) -> Void
    init(handler: @escaping (CMSampleBuffer, SCStreamOutputType) -> Void) {
        self.handler = handler
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        handler(sampleBuffer, type)
    }
}
