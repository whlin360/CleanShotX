import AppKit
import Foundation
import Vision

// MARK: - Apple Vision Neural Engine High-Accuracy OCR + QR/Barcode Engine

final class OCREngine {
    static let shared = OCREngine()

    private var resultWindow: NSWindow?

    private init() {}

    func recognizeAndPresent(from image: NSImage, showInspector: Bool = true) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let cgImage = rep.cgImage else {
            ToastHUD.show(title: "OCR 读取图像失败", symbolName: "exclamationmark.triangle.fill")
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            var recognizedLines: [String] = []
            var barcodes: [String] = []

            let textReq = VNRecognizeTextRequest { req, _ in
                guard let observations = req.results as? [VNRecognizedTextObservation] else { return }
                // 按从上到下、从左到右排序文本块
                let sorted = observations.sorted { a, b in
                    if abs(a.boundingBox.midY - b.boundingBox.midY) > 0.022 {
                        return a.boundingBox.midY > b.boundingBox.midY
                    }
                    return a.boundingBox.minX < b.boundingBox.minX
                }
                for obs in sorted {
                    if let top = obs.topCandidates(1).first {
                        let s = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !s.isEmpty {
                            recognizedLines.append(s)
                        }
                    }
                }
            }
            textReq.recognitionLevel = .accurate
            textReq.usesLanguageCorrection = true
            textReq.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP"]

            let barcodeReq = VNDetectBarcodesRequest { req, _ in
                guard let results = req.results as? [VNBarcodeObservation] else { return }
                for item in results {
                    if let payload = item.payloadStringValue, !payload.isEmpty {
                        barcodes.append(payload)
                    }
                }
            }

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try? handler.perform([textReq, barcodeReq])

            var allPieces: [String] = []
            if !barcodes.isEmpty {
                allPieces.append(contentsOf: barcodes.map { "[二维码/条码] \($0)" })
            }
            allPieces.append(contentsOf: recognizedLines)
            let finalText = allPieces.joined(separator: "\n")

            DispatchQueue.main.async {
                if finalText.isEmpty {
                    ToastHUD.show(
                        title: "未在选区中识别到文字或二维码",
                        subtitle: "请尝试框选更清晰的文字区域",
                        symbolName: "text.magnifyingglass"
                    )
                    return
                }
                ClipboardHelper.copyText(finalText)
                NSSound(named: NSSound.Name("Glass"))?.play()
                ToastHUD.show(
                    title: "已识别 \(recognizedLines.count + barcodes.count) 行文字并复制到剪贴板",
                    subtitle: String(finalText.prefix(42)).replacingOccurrences(of: "\n", with: " "),
                    symbolName: "doc.text.viewfinder"
                )
                if showInspector {
                    self.presentOCRResultWindow(text: finalText, sourceImage: image)
                }
            }
        }
    }

    /// 供命令行自动化测试直接同步提取 OCR 字符串
    func recognizeTextSync(from image: NSImage) -> String {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let cgImage = rep.cgImage else { return "" }
        var lines: [String] = []
        let req = VNRecognizeTextRequest { r, _ in
            guard let obs = r.results as? [VNRecognizedTextObservation] else { return }
            for o in obs {
                if let top = o.topCandidates(1).first {
                    lines.append(top.string)
                }
            }
        }
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        req.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([req])
        return lines.joined(separator: "\n")
    }

    private func presentOCRResultWindow(text: String, sourceImage: NSImage) {
        resultWindow?.close()

        let w: CGFloat = 520
        let h: CGFloat = 390
        let screen = NSScreen.main ?? NSScreen.screens.first!
        let rect = NSRect(x: screen.visibleFrame.midX - w / 2, y: screen.visibleFrame.midY - h / 2, width: w, height: h)

        let win = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "CleanShot X · 屏幕取字 (OCR) 结果（已自动复制到剪贴板）"
        win.level = .floating
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named: .darkAqua)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        container.autoresizingMask = [.width, .height]

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 58, width: w - 32, height: h - 76))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let textView = NSTextView(frame: scroll.bounds)
        textView.isEditable = true
        textView.isRichText = false
        textView.font = .systemFont(ofSize: 13.5)
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.string = text
        scroll.documentView = textView
        container.addSubview(scroll)

        let mergeBtn = NSButton(title: "合并多余换行（PDF段落重排）", target: nil, action: nil)
        mergeBtn.bezelStyle = .rounded
        mergeBtn.frame = NSRect(x: 16, y: 14, width: 206, height: 32)
        container.addSubview(mergeBtn)

        let copyBtn = NSButton(title: "📋 重新复制全文", target: nil, action: nil)
        copyBtn.bezelStyle = .rounded
        copyBtn.keyEquivalent = "\r"
        copyBtn.frame = NSRect(x: w - 160, y: 14, width: 144, height: 32)
        copyBtn.autoresizingMask = [.minXMargin]
        container.addSubview(copyBtn)

        final class ActionProxy: NSObject {
            let tv: NSTextView
            init(tv: NSTextView) { self.tv = tv }
            @objc func mergeLines() {
                let merged = tv.string
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                tv.string = merged
                ClipboardHelper.copyText(merged)
                ToastHUD.show(title: "已合并段落换行并重新复制", symbolName: "text.alignleft")
            }
            @objc func copyAgain() {
                ClipboardHelper.copyText(tv.string)
                ToastHUD.show(title: "已复制到剪贴板", symbolName: "doc.on.clipboard.fill")
            }
        }

        let proxy = ActionProxy(tv: textView)
        objc_setAssociatedObject(win, "ocr_proxy", proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        mergeBtn.target = proxy
        mergeBtn.action = #selector(ActionProxy.mergeLines)
        copyBtn.target = proxy
        copyBtn.action = #selector(ActionProxy.copyAgain)

        win.contentView = container
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        self.resultWindow = win
    }
}
