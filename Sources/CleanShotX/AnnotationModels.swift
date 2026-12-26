import AppKit
import CoreImage
import Foundation

// MARK: - CleanShot X Annotation Tool Types

enum AnnotationToolKind: String, CaseIterable, Identifiable {
    case select      = "选择"
    case arrow       = "箭头"
    case rectangle   = "方框"
    case filledRect  = "实心框"
    case ellipse     = "圆圈"
    case line        = "直线"
    case pen         = "画笔"
    case highlighter = "荧光笔"
    case counter     = "序号①"
    case text        = "文字"
    case pixelate    = "马赛克"
    case blur        = "毛玻璃"
    case spotlight   = "聚光灯"
    case crop        = "裁剪"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .select:      return "cursorarrow"
        case .arrow:       return "arrow.up.right"
        case .rectangle:   return "rectangle"
        case .filledRect:  return "rectangle.fill"
        case .ellipse:     return "circle"
        case .line:        return "line.diagonal"
        case .pen:         return "scribble"
        case .highlighter: return "highlighter"
        case .counter:     return "1.circle.fill"
        case .text:        return "textformat"
        case .pixelate:    return "checkerboard.rectangle"
        case .blur:        return "drop.halffull"
        case .spotlight:   return "flashlight.on.fill"
        case .crop:        return "crop"
        }
    }
}

// MARK: - Vector Annotation Object (Normalized / Image-Space Coordinates)

struct AnnotationItem: Identifiable {
    let id: UUID
    var kind: AnnotationToolKind
    /// 图像像素/点空间坐标（原点左下角，与原图尺寸对齐）
    var startPoint: CGPoint
    var endPoint: CGPoint
    var pathPoints: [CGPoint]
    var color: NSColor
    var strokeWidth: CGFloat
    var text: String
    var counterNumber: Int
    var hasTextPillBackground: Bool

    init(
        id: UUID = UUID(),
        kind: AnnotationToolKind,
        startPoint: CGPoint,
        endPoint: CGPoint,
        pathPoints: [CGPoint] = [],
        color: NSColor = .systemRed,
        strokeWidth: CGFloat = 4.0,
        text: String = "",
        counterNumber: Int = 1,
        hasTextPillBackground: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.pathPoints = pathPoints
        self.color = color
        self.strokeWidth = strokeWidth
        self.text = text
        self.counterNumber = counterNumber
        self.hasTextPillBackground = hasTextPillBackground
    }

    var boundingRect: CGRect {
        if kind == .pen || kind == .highlighter {
            guard let first = pathPoints.first else {
                return CGRect(origin: startPoint, size: .zero)
            }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in pathPoints {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            return CGRect(x: minX, y: minY, width: max(4, maxX - minX), height: max(4, maxY - minY))
                .insetBy(dx: -strokeWidth, dy: -strokeWidth)
        }
        if kind == .counter {
            let r: CGFloat = max(15, strokeWidth * 3.6)
            return CGRect(x: startPoint.x - r, y: startPoint.y - r, width: r * 2, height: r * 2)
        }
        if kind == .text {
            let fontSize = max(16, strokeWidth * 4.5)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize, weight: .bold)]
            let sz = ((text.isEmpty ? "双击输入文字" : text) as NSString).size(withAttributes: attrs)
            return CGRect(x: startPoint.x, y: startPoint.y, width: sz.width + 22, height: sz.height + 12)
        }
        return CGRect(
            x: min(startPoint.x, endPoint.x),
            y: min(startPoint.y, endPoint.y),
            width: abs(endPoint.x - startPoint.x),
            height: abs(endPoint.y - startPoint.y)
        )
    }

    mutating func translate(dx: CGFloat, dy: CGFloat) {
        startPoint.x += dx
        startPoint.y += dy
        endPoint.x += dx
        endPoint.y += dy
        for i in pathPoints.indices {
            pathPoints[i].x += dx
            pathPoints[i].y += dy
        }
    }
}

// MARK: - CleanShot X Background Beautifier Presets & Config

enum WallpaperPreset: String, CaseIterable, Identifiable {
    case sonomaAurora  = "极光流光"
    case venturaSunset = "落日珊瑚"
    case montereyMesh  = "深海电光"
    case cyberNeon     = "赛博霓虹"
    case emeraldMist   = "翡翠晨雾"
    case peachCream    = "奶油蜜桃"
    case oceanBreeze   = "冰川天青"
    case minimalLight  = "摄影银白"
    case obsidianDark  = "黑曜暗夜"
    case transparent   = "透明底图"

    var id: String { rawValue }

    var gradientColors: [NSColor] {
        switch self {
        case .sonomaAurora:
            return [
                NSColor(calibratedRed: 0.16, green: 0.38, blue: 0.96, alpha: 1),
                NSColor(calibratedRed: 0.56, green: 0.24, blue: 0.95, alpha: 1),
                NSColor(calibratedRed: 0.08, green: 0.78, blue: 0.86, alpha: 1),
            ]
        case .venturaSunset:
            return [
                NSColor(calibratedRed: 0.98, green: 0.36, blue: 0.38, alpha: 1),
                NSColor(calibratedRed: 0.97, green: 0.64, blue: 0.25, alpha: 1),
                NSColor(calibratedRed: 0.58, green: 0.22, blue: 0.76, alpha: 1),
            ]
        case .montereyMesh:
            return [
                NSColor(calibratedRed: 0.09, green: 0.12, blue: 0.36, alpha: 1),
                NSColor(calibratedRed: 0.38, green: 0.16, blue: 0.74, alpha: 1),
                NSColor(calibratedRed: 0.16, green: 0.56, blue: 0.94, alpha: 1),
            ]
        case .cyberNeon:
            return [
                NSColor(calibratedRed: 0.04, green: 0.06, blue: 0.12, alpha: 1),
                NSColor(calibratedRed: 0.09, green: 0.20, blue: 0.38, alpha: 1),
                NSColor(calibratedRed: 0.24, green: 0.10, blue: 0.36, alpha: 1),
            ]
        case .emeraldMist:
            return [
                NSColor(calibratedRed: 0.06, green: 0.46, blue: 0.43, alpha: 1),
                NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.58, alpha: 1),
            ]
        case .peachCream:
            return [
                NSColor(calibratedRed: 0.99, green: 0.85, blue: 0.78, alpha: 1),
                NSColor(calibratedRed: 0.97, green: 0.75, blue: 0.86, alpha: 1),
            ]
        case .oceanBreeze:
            return [
                NSColor(calibratedRed: 0.12, green: 0.64, blue: 0.92, alpha: 1),
                NSColor(calibratedRed: 0.38, green: 0.88, blue: 0.95, alpha: 1),
            ]
        case .minimalLight:
            return [
                NSColor(calibratedRed: 0.95, green: 0.96, blue: 0.98, alpha: 1),
                NSColor(calibratedRed: 0.88, green: 0.90, blue: 0.94, alpha: 1),
            ]
        case .obsidianDark:
            return [
                NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 1),
                NSColor(calibratedRed: 0.14, green: 0.16, blue: 0.20, alpha: 1),
            ]
        case .transparent:
            return [.clear, .clear]
        }
    }
}

enum SocialAspectPreset: String, CaseIterable, Identifiable {
    case auto   = "自适应"
    case r16_9  = "16:9 横版"
    case r4_3   = "4:3 标准"
    case r1_1   = "1:1 方图"
    case r3_4   = "3:4 小红书"

    var id: String { rawValue }

    var ratio: CGFloat? {
        switch self {
        case .auto:  return nil
        case .r16_9: return 16.0 / 9.0
        case .r4_3:  return 4.0 / 3.0
        case .r1_1:  return 1.0
        case .r3_4:  return 3.0 / 4.0
        }
    }
}

struct BackgroundBeautifyConfig {
    var enabled: Bool = false
    var preset: WallpaperPreset = .sonomaAurora
    var padding: CGFloat = 64
    var cornerRadius: CGFloat = 16
    var shadowOpacity: CGFloat = 0.42
    var shadowBlur: CGFloat = 34
    var showMacWindowHeader: Bool = false
    var aspectPreset: SocialAspectPreset = .auto
}

// MARK: - High-Resolution Vector + CoreImage Composite Renderer

enum AnnotationCompositeRenderer {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// 将原图 + 裁剪 + 马赛克/毛玻璃/聚光灯 + 矢量批注 + 背景美化壁纸合成为一张高分屏无损 NSImage
    static func renderFinalImage(
        baseImage: NSImage,
        cropRect: CGRect?,
        items: [AnnotationItem],
        beautify: BackgroundBeautifyConfig
    ) -> NSImage {
        let fullRect = CGRect(origin: .zero, size: baseImage.size)
        let activeCrop = (cropRect ?? fullRect).intersection(fullRect)
        let effectiveCrop = (activeCrop.width >= 8 && activeCrop.height >= 8) ? activeCrop : fullRect

        // 1. 先在原图尺寸空间渲染原图 + 滤镜层 + 聚光灯 + 矢量图形，再按 effectiveCrop 裁剪
        let scale: CGFloat
        if let tiff = baseImage.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            scale = max(1.0, CGFloat(rep.pixelsWide) / max(1, baseImage.size.width))
        } else {
            scale = 2.0
        }

        let annotatedCropped = renderAnnotatedContent(
            baseImage: baseImage,
            cropRect: effectiveCrop,
            items: items,
            scale: scale
        )

        guard beautify.enabled else {
            return annotatedCropped
        }

        // 2. 叠加 CleanShot X 渐变壁纸、macOS 窗口顶栏、圆角与立体投影
        let headerH: CGFloat = beautify.showMacWindowHeader ? 32 : 0
        let cardW = annotatedCropped.size.width
        let cardH = annotatedCropped.size.height + headerH

        var canvasW = cardW + beautify.padding * 2
        var canvasH = cardH + beautify.padding * 2

        if let targetRatio = beautify.aspectPreset.ratio {
            let currentRatio = canvasW / max(1, canvasH)
            if currentRatio < targetRatio {
                canvasW = canvasH * targetRatio
            } else if currentRatio > targetRatio {
                canvasH = canvasW / targetRatio
            }
        }

        let pxW = max(2, Int((canvasW * scale).rounded()))
        let pxH = max(2, Int((canvasH * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return annotatedCropped
        }
        rep.size = NSSize(width: canvasW, height: canvasH)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let canvasBounds = CGRect(x: 0, y: 0, width: canvasW, height: canvasH)

        // 绘制壁纸渐变
        if beautify.preset != .transparent {
            if let grad = NSGradient(colors: beautify.preset.gradientColors) {
                grad.draw(in: canvasBounds, angle: -38)
            }
            // 叠加柔和中心高光晕染提升高级立体感
            if let radial = NSGradient(colors: [
                NSColor.white.withAlphaComponent(0.16),
                NSColor.white.withAlphaComponent(0.0)
            ]) {
                radial.draw(in: canvasBounds, relativeCenterPosition: NSPoint(x: -0.25, y: 0.35))
            }
        }

        let cardRect = CGRect(
            x: (canvasW - cardW) / 2,
            y: (canvasH - cardH) / 2,
            width: cardW,
            height: cardH
        )
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: beautify.cornerRadius, yRadius: beautify.cornerRadius)

        // 绘制立体悬浮阴影
        if beautify.shadowOpacity > 0.01 && beautify.shadowBlur > 0.5 {
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(beautify.shadowOpacity)
            shadow.shadowBlurRadius = beautify.shadowBlur
            shadow.shadowOffset = NSSize(width: 0, height: -beautify.shadowBlur * 0.28)
            shadow.set()
            NSColor(calibratedWhite: 0.12, alpha: 1.0).setFill()
            cardPath.fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        // 裁切圆角卡片内部绘制窗口顶栏与截图内容
        NSGraphicsContext.saveGraphicsState()
        cardPath.addClip()

        if beautify.showMacWindowHeader {
            let headerRect = CGRect(x: cardRect.minX, y: cardRect.maxY - headerH, width: cardW, height: headerH)
            NSColor(calibratedRed: 0.13, green: 0.14, blue: 0.17, alpha: 1.0).setFill()
            headerRect.fill()

            let dotColors: [NSColor] = [
                NSColor(calibratedRed: 1.0, green: 0.37, blue: 0.34, alpha: 1),
                NSColor(calibratedRed: 1.0, green: 0.74, blue: 0.18, alpha: 1),
                NSColor(calibratedRed: 0.16, green: 0.78, blue: 0.25, alpha: 1),
            ]
            for (idx, col) in dotColors.enumerated() {
                let dRect = CGRect(x: headerRect.minX + 16 + CGFloat(idx) * 20, y: headerRect.midY - 6, width: 12, height: 12)
                col.setFill()
                NSBezierPath(ovalIn: dRect).fill()
            }
        }

        let imgDrawRect = CGRect(x: cardRect.minX, y: cardRect.minY, width: cardW, height: annotatedCropped.size.height)
        annotatedCropped.draw(in: imgDrawRect)
        NSGraphicsContext.restoreGraphicsState()

        // 细腻玻璃描边
        NSColor.white.withAlphaComponent(0.22).setStroke()
        cardPath.lineWidth = 1.0
        cardPath.stroke()

        NSGraphicsContext.restoreGraphicsState()

        let finalImg = NSImage(size: NSSize(width: canvasW, height: canvasH))
        finalImg.addRepresentation(rep)
        return finalImg
    }

    static func renderAnnotatedContent(
        baseImage: NSImage,
        cropRect: CGRect,
        items: [AnnotationItem],
        scale: CGFloat
    ) -> NSImage {
        let pxW = max(2, Int((cropRect.width * scale).rounded()))
        let pxH = max(2, Int((cropRect.height * scale).rounded()))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return baseImage
        }
        rep.size = cropRect.size

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

        // 平移坐标系使原图空间直接对齐裁剪窗口
        let xform = NSAffineTransform()
        xform.translateX(by: -cropRect.origin.x, yBy: -cropRect.origin.y)
        xform.concat()

        let fullBounds = CGRect(origin: .zero, size: baseImage.size)
        baseImage.draw(in: fullBounds)

        // 1) 先应用马赛克与毛玻璃隐私打码滤镜
        let redactionItems = items.filter { $0.kind == .pixelate || $0.kind == .blur }
        if !redactionItems.isEmpty,
           let tiff = baseImage.tiffRepresentation,
           let ciInput = CIImage(data: tiff) {
            let ciScaleX = ciInput.extent.width / max(1, baseImage.size.width)
            let ciScaleY = ciInput.extent.height / max(1, baseImage.size.height)

            for rItem in redactionItems {
                let box = rItem.boundingRect.intersection(fullBounds)
                guard box.width >= 4, box.height >= 4 else { continue }
                let ciRect = CGRect(
                    x: box.origin.x * ciScaleX,
                    y: box.origin.y * ciScaleY,
                    width: box.width * ciScaleX,
                    height: box.height * ciScaleY
                )
                let filtered: CIImage?
                if rItem.kind == .pixelate {
                    let f = CIFilter(name: "CIPixellate")
                    f?.setValue(ciInput, forKey: kCIInputImageKey)
                    f?.setValue(max(12.0, rItem.strokeWidth * 3.8 * ciScaleX), forKey: kCIInputScaleKey)
                    filtered = f?.outputImage
                } else {
                    let f = CIFilter(name: "CIGaussianBlur")
                    f?.setValue(ciInput.clampedToExtent(), forKey: kCIInputImageKey)
                    f?.setValue(max(10.0, rItem.strokeWidth * 3.2 * ciScaleX), forKey: kCIInputRadiusKey)
                    filtered = f?.outputImage?.cropped(to: ciInput.extent)
                }
                if let outCI = filtered,
                   let subCG = ciContext.createCGImage(outCI, from: ciRect) {
                    NSGraphicsContext.saveGraphicsState()
                    NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).addClip()
                    let patch = NSImage(cgImage: subCG, size: box.size)
                    patch.draw(in: box)
                    NSGraphicsContext.restoreGraphicsState()
                }
            }
        }

        // 2) 聚光灯暗化层（若存在至少一个聚光灯对象，压暗其余全部背景，挖空所有聚光灯高亮框）
        let spotlights = items.filter { $0.kind == .spotlight && $0.boundingRect.width >= 6 && $0.boundingRect.height >= 6 }
        if !spotlights.isEmpty {
            let dimPath = NSBezierPath(rect: fullBounds)
            for sp in spotlights {
                dimPath.append(NSBezierPath(roundedRect: sp.boundingRect, xRadius: 10, yRadius: 10))
            }
            dimPath.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.58).setFill()
            dimPath.fill()

            for sp in spotlights {
                let ring = NSBezierPath(roundedRect: sp.boundingRect, xRadius: 10, yRadius: 10)
                NSColor.white.withAlphaComponent(0.45).setStroke()
                ring.lineWidth = 1.5
                ring.stroke()
            }
        }

        // 3) 矢量标注图形（箭头、框、圆、线、画笔、荧光笔、序号标、文字）
        for item in items where item.kind != .pixelate && item.kind != .blur && item.kind != .spotlight {
            drawVectorAnnotation(item)
        }

        NSGraphicsContext.restoreGraphicsState()

        let out = NSImage(size: cropRect.size)
        out.addRepresentation(rep)
        return out
    }

    static func drawVectorAnnotation(_ item: AnnotationItem) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }

        switch item.kind {
        case .arrow:
            drawTaperedArrow(from: item.startPoint, to: item.endPoint, color: item.color, width: item.strokeWidth)

        case .rectangle:
            let rect = item.boundingRect
            setSoftShadow()
            let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
            item.color.setStroke()
            path.lineWidth = item.strokeWidth
            path.stroke()

        case .filledRect:
            let rect = item.boundingRect
            let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
            item.color.withAlphaComponent(0.28).setFill()
            path.fill()
            item.color.setStroke()
            path.lineWidth = max(2, item.strokeWidth * 0.7)
            path.stroke()

        case .ellipse:
            let rect = item.boundingRect
            setSoftShadow()
            let path = NSBezierPath(ovalIn: rect)
            item.color.setStroke()
            path.lineWidth = item.strokeWidth
            path.stroke()

        case .line:
            setSoftShadow()
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineWidth = item.strokeWidth
            path.move(to: item.startPoint)
            path.line(to: item.endPoint)
            item.color.setStroke()
            path.stroke()

        case .pen:
            guard item.pathPoints.count >= 2 else { break }
            setSoftShadow()
            let path = smoothBezierPath(points: item.pathPoints)
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = item.strokeWidth
            item.color.setStroke()
            path.stroke()

        case .highlighter:
            guard item.pathPoints.count >= 2 else { break }
            let path = smoothBezierPath(points: item.pathPoints)
            path.lineCapStyle = .square
            path.lineJoinStyle = .round
            path.lineWidth = max(14, item.strokeWidth * 4.5)
            item.color.withAlphaComponent(0.36).setStroke()
            path.stroke()

        case .counter:
            let radius = max(15, item.strokeWidth * 3.6)
            let circleRect = CGRect(x: item.startPoint.x - radius, y: item.startPoint.y - radius, width: radius * 2, height: radius * 2)
            setSoftShadow()
            let circle = NSBezierPath(ovalIn: circleRect)
            item.color.setFill()
            circle.fill()
            NSColor.white.setStroke()
            circle.lineWidth = 2.2
            circle.stroke()

            let numStr = "\(item.counterNumber)" as NSString
            let font = NSFont.systemFont(ofSize: radius * 1.08, weight: .heavy)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: contrastTextColor(for: item.color)
            ]
            let sz = numStr.size(withAttributes: attrs)
            numStr.draw(
                at: CGPoint(x: circleRect.midX - sz.width / 2, y: circleRect.midY - sz.height / 2),
                withAttributes: attrs
            )

        case .text:
            let content = (item.text.isEmpty ? "批注文字" : item.text) as NSString
            let fontSize = max(16, item.strokeWidth * 4.5)
            let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
            let textColor: NSColor = item.hasTextPillBackground ? contrastTextColor(for: item.color) : item.color
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor
            ]
            let sz = content.size(withAttributes: attrs)
            let pillRect = CGRect(x: item.startPoint.x, y: item.startPoint.y, width: sz.width + 20, height: sz.height + 10)
            setSoftShadow()
            if item.hasTextPillBackground {
                let pill = NSBezierPath(roundedRect: pillRect, xRadius: 9, yRadius: 9)
                item.color.setFill()
                pill.fill()
            }
            content.draw(at: CGPoint(x: pillRect.minX + 10, y: pillRect.minY + 5), withAttributes: attrs)

        default:
            break
        }
    }

    /// CleanShot X 标志性流线锥形箭头（尾窄头宽 + 锐利翼尖 + 立体投影）
    private static func drawTaperedArrow(from start: CGPoint, to end: CGPoint, color: NSColor, width: CGFloat) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 6 else { return }

        let ux = dx / length
        let uy = dy / length
        let px = -uy
        let py = ux

        let headLen = min(length * 0.48, max(16, width * 4.6))
        let headHalfW = max(9, width * 2.5)
        let neckHalfW = max(2.2, width * 0.72)
        let tailHalfW = max(1.0, width * 0.24)

        let neckCenter = CGPoint(x: end.x - ux * headLen * 0.76, y: end.y - uy * headLen * 0.76)
        let wingBase = CGPoint(x: end.x - ux * headLen, y: end.y - uy * headLen)

        let path = NSBezierPath()
        path.move(to: CGPoint(x: start.x + px * tailHalfW, y: start.y + py * tailHalfW))
        path.line(to: CGPoint(x: neckCenter.x + px * neckHalfW, y: neckCenter.y + py * neckHalfW))
        path.line(to: CGPoint(x: wingBase.x + px * headHalfW, y: wingBase.y + py * headHalfW))
        path.line(to: end)
        path.line(to: CGPoint(x: wingBase.x - px * headHalfW, y: wingBase.y - py * headHalfW))
        path.line(to: CGPoint(x: neckCenter.x - px * neckHalfW, y: neckCenter.y - py * neckHalfW))
        path.line(to: CGPoint(x: start.x - px * tailHalfW, y: start.y - py * tailHalfW))
        path.close()

        setSoftShadow()
        color.setFill()
        path.fill()
    }

    private static func smoothBezierPath(points: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 2 {
            path.line(to: points[1])
            return path
        }
        for i in 1..<(points.count - 1) {
            let mid = CGPoint(
                x: (points[i].x + points[i + 1].x) * 0.5,
                y: (points[i].y + points[i + 1].y) * 0.5
            )
            path.curve(to: mid, controlPoint1: points[i], controlPoint2: points[i])
        }
        if let last = points.last {
            path.line(to: last)
        }
        return path
    }

    private static func setSoftShadow() {
        let s = NSShadow()
        s.shadowColor = NSColor.black.withAlphaComponent(0.28)
        s.shadowBlurRadius = 5
        s.shadowOffset = NSSize(width: 0, height: -2)
        s.set()
    }

    private static func contrastTextColor(for bg: NSColor) -> NSColor {
        guard let rgb = bg.usingColorSpace(.sRGB) else { return .white }
        let lum = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
        return lum > 0.68 ? .black : .white
    }
}
