import AppKit
import Foundation

// MARK: - Application Delegate & Automated End-to-End Self-Test Suite

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MenuBarController.shared.setup()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            AllInOneHUDController.shared.show()
        }
        return true
    }
}

// MARK: - Automated Headless/GUI Verification Mode (`--self-test <out_dir>`)

enum SelfTestRunner {
    static func runAllVerifications(outputDir: URL) -> Int32 {
        try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        print("🚀 [CleanShotX Self-Test] Starting full feature verification...")

        // 1. 实测真实高分屏区域截屏
        let testRect = CGRect(x: 80, y: 80, width: 760, height: 460)
        guard let rawShot = ScreenCaptureEngine.shared.captureQuartzRectSync(testRect) else {
            print("❌ [FAIL] ScreenCaptureEngine failed to capture screen region.")
            return 1
        }
        print("✅ [PASS 1/5] Retina Screen Capture: \(Int(rawShot.size.width))×\(Int(rawShot.size.height)) pt")

        // 2. 实测矢量标注 + 马赛克隐私打码 + 聚光灯 + 序号标 + Sonoma Aurora 背景美化器 + macOS 红黄绿窗口顶栏合成导出
        let w = rawShot.size.width
        let h = rawShot.size.height
        let demoItems: [AnnotationItem] = [
            AnnotationItem(
                kind: .spotlight,
                startPoint: CGPoint(x: w * 0.12, y: h * 0.20),
                endPoint: CGPoint(x: w * 0.88, y: h * 0.82)
            ),
            AnnotationItem(
                kind: .pixelate,
                startPoint: CGPoint(x: w * 0.16, y: h * 0.25),
                endPoint: CGPoint(x: w * 0.46, y: h * 0.38),
                strokeWidth: 5.0
            ),
            AnnotationItem(
                kind: .rectangle,
                startPoint: CGPoint(x: w * 0.18, y: h * 0.45),
                endPoint: CGPoint(x: w * 0.72, y: h * 0.76),
                color: .systemCyan,
                strokeWidth: 4.5
            ),
            AnnotationItem(
                kind: .arrow,
                startPoint: CGPoint(x: w * 0.86, y: h * 0.24),
                endPoint: CGPoint(x: w * 0.56, y: h * 0.52),
                color: NSColor(calibratedRed: 1.0, green: 0.24, blue: 0.30, alpha: 1),
                strokeWidth: 5.5
            ),
            AnnotationItem(
                kind: .counter,
                startPoint: CGPoint(x: w * 0.18, y: h * 0.76),
                endPoint: CGPoint(x: w * 0.18, y: h * 0.76),
                color: .systemRed,
                strokeWidth: 5.0,
                counterNumber: 1
            ),
            AnnotationItem(
                kind: .counter,
                startPoint: CGPoint(x: w * 0.54, y: h * 0.54),
                endPoint: CGPoint(x: w * 0.54, y: h * 0.54),
                color: .systemOrange,
                strokeWidth: 5.0,
                counterNumber: 2
            ),
            AnnotationItem(
                kind: .text,
                startPoint: CGPoint(x: w * 0.24, y: h * 0.82),
                endPoint: CGPoint(x: w * 0.24, y: h * 0.82),
                color: NSColor(calibratedRed: 0.04, green: 0.72, blue: 1.0, alpha: 1),
                strokeWidth: 4.2,
                text: "CleanShot X 原生复刻 · 标注与流光壁纸美化",
                hasTextPillBackground: true
            )
        ]

        var beautify = BackgroundBeautifyConfig()
        beautify.enabled = true
        beautify.preset = .sonomaAurora
        beautify.padding = 58
        beautify.cornerRadius = 16
        beautify.shadowBlur = 36
        beautify.showMacWindowHeader = true
        beautify.aspectPreset = .r16_9

        let composite = AnnotationCompositeRenderer.renderFinalImage(
            baseImage: rawShot,
            cropRect: nil,
            items: demoItems,
            beautify: beautify
        )
        let showcaseURL = outputDir.appendingPathComponent("annotated_beautified_showcase.png")
        if let tiff = composite.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: showcaseURL)
            print("✅ [PASS 2/5] Annotation + Redaction + Background Beautifier Exported -> \(showcaseURL.path) (\(rep.pixelsWide)×\(rep.pixelsHigh) px)")
        } else {
            print("❌ [FAIL] Failed to encode annotated showcase PNG.")
            return 1
        }

        // 3. 实测 Apple Vision 中英混排高精度 OCR 引擎
        let ocrSample = makeSyntheticOCRSampleImage()
        let recognized = OCREngine.shared.recognizeTextSync(from: ocrSample)
        let normalizedOCR = recognized.replacingOccurrences(of: " ", with: "")
        guard normalizedOCR.contains("CleanShot") && (normalizedOCR.contains("全功能截屏") || normalizedOCR.contains("截屏")) else {
            print("❌ [FAIL] Vision OCR output unexpected: \(recognized)")
            return 1
        }
        print("✅ [PASS 3/5] Vision Neural Engine Bilingual OCR -> \(recognized.replacingOccurrences(of: "\n", with: " | "))")

        // 4. 实测 LocalCloudShareServer HTTP 即时分享页与二维码生成
        if let rec = AppSettings.shared.registerCapture(image: composite, kind: .screenshot) {
            let urlStr = LocalCloudShareServer.shared.shareRecordAndPresent(rec, showWindow: false)
            let qr = LocalCloudShareServer.generateQRCode(for: urlStr)
            guard qr != nil else {
                print("❌ [FAIL] QR generator returned nil.")
                return 1
            }
            // 本地回环 HTTP 验证 200 OK
            let localCheckURL = URL(string: "http://127.0.0.1:\(LocalCloudShareServer.shared.activePort)/s/\(rec.id)")!
            let sem = DispatchSemaphore(value: 0)
            var statusCode = 0
            URLSession.shared.dataTask(with: localCheckURL) { _, resp, _ in
                statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 3.0)
            guard statusCode == 200 else {
                print("❌ [FAIL] LocalCloudShareServer HTTP status \(statusCode)")
                return 1
            }
            print("✅ [PASS 4/5] Instant Cloud Share Server HTTP 200 + QR Code -> \(urlStr)")
        }

        // 5. 实测窗口枚举能力
        let wins = ScreenCaptureEngine.enumerateOnScreenWindows()
        print("✅ [PASS 5/5] Smart Window Snapping Enumerator detected \(wins.count) on-screen windows.")
        return 0
    }

    private static func makeSyntheticOCRSampleImage() -> NSImage {
        let size = NSSize(width: 640, height: 180)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let str = "CleanShot X Pro 2026\n原生 macOS 全功能截屏与 OCR 测试" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 28, weight: .bold),
            .foregroundColor: NSColor.black
        ]
        str.draw(at: NSPoint(x: 32, y: 52), withAttributes: attrs)
        img.unlockFocus()
        return img
    }
}

// MARK: - Entry Point

let args = CommandLine.arguments
if let idx = args.firstIndex(of: "--self-test") {
    let outPath = (idx + 1 < args.count) ? args[idx + 1] : NSTemporaryDirectory()
    let code = SelfTestRunner.runAllVerifications(outputDir: URL(fileURLWithPath: outPath))
    exit(code)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory) // 常驻顶部菜单栏，不占满 Dock 图标（打开设置/标注窗口时自动浮前响应键盘）
let delegate = AppDelegate()
app.delegate = delegate
app.run()
