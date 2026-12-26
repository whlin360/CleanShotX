import AppKit
import Foundation

// MARK: - Interactive Vector Annotation & Beautifier Live Preview Canvas

final class AnnotationDocument: ObservableObject {
    let baseImage: NSImage
    var sourceRecord: CaptureRecord?

    @Published var currentTool: AnnotationToolKind = .arrow
    @Published var strokeColor: NSColor = NSColor(calibratedRed: 1.0, green: 0.23, blue: 0.28, alpha: 1.0)
    @Published var strokeWidth: CGFloat = 4.5
    @Published var hasTextPillBackground: Bool = true

    @Published var items: [AnnotationItem] = []
    @Published var selectedItemID: UUID?
    @Published var cropRect: CGRect?
    @Published var nextCounterValue: Int = 1

    @Published var beautify = BackgroundBeautifyConfig()
    @Published var showBeautifierSidebar: Bool = true
    @Published var refreshCounter: Int = 0

    private var undoStack: [([AnnotationItem], CGRect?, Int)] = []
    private var redoStack: [([AnnotationItem], CGRect?, Int)] = []

    init(image: NSImage, record: CaptureRecord? = nil) {
        self.baseImage = image
        self.sourceRecord = record
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func recordUndoSnapshot() {
        undoStack.append((items, cropRect, nextCounterValue))
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append((items, cropRect, nextCounterValue))
        items = prev.0
        cropRect = prev.1
        nextCounterValue = prev.2
        selectedItemID = nil
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((items, cropRect, nextCounterValue))
        items = next.0
        cropRect = next.1
        nextCounterValue = next.2
        selectedItemID = nil
    }

    func deleteSelected() {
        guard let sel = selectedItemID else { return }
        recordUndoSnapshot()
        items.removeAll { $0.id == sel }
        selectedItemID = nil
    }

    func clearAllAnnotations() {
        guard !items.isEmpty || cropRect != nil else { return }
        recordUndoSnapshot()
        items.removeAll()
        cropRect = nil
        nextCounterValue = 1
        selectedItemID = nil
    }

    func resetCrop() {
        guard cropRect != nil else { return }
        recordUndoSnapshot()
        cropRect = nil
    }

    func exportCompositeImage() -> NSImage {
        AnnotationCompositeRenderer.renderFinalImage(
            baseImage: baseImage,
            cropRect: cropRect,
            items: items,
            beautify: beautify
        )
    }
}

final class AnnotationCanvasNSView: NSView {
    let doc: AnnotationDocument
    var onSelectionChanged: (() -> Void)?

    private var activeDraftItem: AnnotationItem?
    private var activeCropDragRect: CGRect?
    private var dragStartImagePt: CGPoint = .zero
    private var lastDragImagePt: CGPoint = .zero
    private var isDraggingExisting = false
    private var inlineTextField: NSTextField?
    private var editingTextItemID: UUID?

    /// 当前画布中「原图裁剪区域」映射到的视图显示矩形，便于将鼠标点击精确反算回原图坐标
    private var displayedImageRectInView: CGRect = .zero
    private var effectiveCropInImage: CGRect = .zero

    init(doc: AnnotationDocument) {
        self.doc = doc
        super.init(frame: .zero)
        self.wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // 棋盘暗灰画布底色
        NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.13, alpha: 1.0).setFill()
        bounds.fill()

        let fullImgRect = CGRect(origin: .zero, size: doc.baseImage.size)
        let crop = (doc.cropRect ?? fullImgRect).intersection(fullImgRect)
        self.effectiveCropInImage = (crop.width >= 8 && crop.height >= 8) ? crop : fullImgRect

        var allItems = doc.items
        if let draft = activeDraftItem {
            allItems.append(draft)
        }

        // 合成当前帧预览（预览使用 1.0x~1.5x 保证 60FPS 丝滑拖拽，最终导出使用完整高分屏倍率）
        let annotatedImg = AnnotationCompositeRenderer.renderAnnotatedContent(
            baseImage: doc.baseImage,
            cropRect: effectiveCropInImage,
            items: allItems,
            scale: 1.5
        )

        let availBounds = bounds.insetBy(dx: 28, dy: 28)
        guard availBounds.width > 20, availBounds.height > 20 else { return }

        if doc.beautify.enabled {
            let beautified = AnnotationCompositeRenderer.renderFinalImage(
                baseImage: doc.baseImage,
                cropRect: effectiveCropInImage,
                items: allItems,
                beautify: doc.beautify
            )
            let fitScale = min(availBounds.width / max(1, beautified.size.width), availBounds.height / max(1, beautified.size.height))
            let drawW = beautified.size.width * fitScale
            let drawH = beautified.size.height * fitScale
            let outerRect = CGRect(x: bounds.midX - drawW / 2, y: bounds.midY - drawH / 2, width: drawW, height: drawH)
            beautified.draw(in: outerRect)

            // 计算内部截图卡片对应的屏幕映射区域以保持带背景状态仍能精准原位标注！
            let headerH: CGFloat = doc.beautify.showMacWindowHeader ? 32 : 0
            let cardW = effectiveCropInImage.width
            let cardH = effectiveCropInImage.height + headerH
            let imgXInComposite = (beautified.size.width - cardW) / 2
            let imgYInComposite = (beautified.size.height - cardH) / 2
            self.displayedImageRectInView = CGRect(
                x: outerRect.minX + imgXInComposite * fitScale,
                y: outerRect.minY + imgYInComposite * fitScale,
                width: cardW * fitScale,
                height: effectiveCropInImage.height * fitScale
            )
        } else {
            let fitScale = min(availBounds.width / max(1, annotatedImg.size.width), availBounds.height / max(1, annotatedImg.size.height))
            let drawW = annotatedImg.size.width * fitScale
            let drawH = annotatedImg.size.height * fitScale
            let drawRect = CGRect(x: bounds.midX - drawW / 2, y: bounds.midY - drawH / 2, width: drawW, height: drawH)

            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
            shadow.shadowBlurRadius = 22
            shadow.shadowOffset = NSSize(width: 0, height: -6)
            shadow.set()
            NSColor.black.setFill()
            NSRect(x: drawRect.minX, y: drawRect.minY, width: drawRect.width, height: drawRect.height).fill()
            NSGraphicsContext.restoreGraphicsState()

            annotatedImg.draw(in: drawRect)
            self.displayedImageRectInView = drawRect
        }

        // 绘制当前选中对象的蓝色控制框
        if let selID = doc.selectedItemID,
           let selItem = doc.items.first(where: { $0.id == selID }) {
            let vRect = imageRectToViewRect(selItem.boundingRect)
            let box = NSBezierPath(roundedRect: vRect.insetBy(dx: -4, dy: -4), xRadius: 5, yRadius: 5)
            let dash: [CGFloat] = [5, 3]
            box.setLineDash(dash, count: 2, phase: 0)
            NSColor.systemCyan.setStroke()
            box.lineWidth = 1.6
            box.stroke()
        }

        // 绘制正在框选的裁剪虚线框
        if let cropDraft = activeCropDragRect {
            let vCrop = imageRectToViewRect(cropDraft)
            let cPath = NSBezierPath(rect: vCrop)
            NSColor.systemYellow.setStroke()
            cPath.lineWidth = 2.0
            cPath.stroke()
        }
    }

    // MARK: - View <-> Image Coordinate Conversion

    private func viewPointToImagePoint(_ pt: CGPoint) -> CGPoint {
        guard displayedImageRectInView.width > 1, displayedImageRectInView.height > 1 else { return .zero }
        let normX = (pt.x - displayedImageRectInView.minX) / displayedImageRectInView.width
        let normY = (pt.y - displayedImageRectInView.minY) / displayedImageRectInView.height
        return CGPoint(
            x: effectiveCropInImage.minX + normX * effectiveCropInImage.width,
            y: effectiveCropInImage.minY + normY * effectiveCropInImage.height
        )
    }

    private func imageRectToViewRect(_ imgRect: CGRect) -> CGRect {
        guard effectiveCropInImage.width > 1, effectiveCropInImage.height > 1 else { return .zero }
        let scaleX = displayedImageRectInView.width / effectiveCropInImage.width
        let scaleY = displayedImageRectInView.height / effectiveCropInImage.height
        return CGRect(
            x: displayedImageRectInView.minX + (imgRect.minX - effectiveCropInImage.minX) * scaleX,
            y: displayedImageRectInView.minY + (imgRect.minY - effectiveCropInImage.minY) * scaleY,
            width: imgRect.width * scaleX,
            height: imgRect.height * scaleY
        )
    }

    // MARK: - Mouse & Keyboard Handling

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        commitInlineTextIfNeeded()

        let viewPt = convert(event.locationInWindow, from: nil)
        let imgPt = viewPointToImagePoint(viewPt)
        dragStartImagePt = imgPt
        lastDragImagePt = imgPt

        // 双击已有文字可重新编辑
        if event.clickCount == 2 {
            if let hit = hitTestAnnotation(at: imgPt), hit.kind == .text {
                beginInlineTextEditing(for: hit, atViewPoint: viewPt)
                return
            }
        }

        switch doc.currentTool {
        case .select:
            if let hit = hitTestAnnotation(at: imgPt) {
                doc.selectedItemID = hit.id
                doc.recordUndoSnapshot()
                isDraggingExisting = true
            } else {
                doc.selectedItemID = nil
                isDraggingExisting = false
            }
            onSelectionChanged?()
            needsDisplay = true

        case .counter:
            doc.recordUndoSnapshot()
            let item = AnnotationItem(
                kind: .counter,
                startPoint: imgPt,
                endPoint: imgPt,
                color: doc.strokeColor,
                strokeWidth: doc.strokeWidth,
                counterNumber: doc.nextCounterValue
            )
            doc.items.append(item)
            doc.nextCounterValue += 1
            doc.selectedItemID = item.id
            onSelectionChanged?()
            needsDisplay = true

        case .text:
            doc.recordUndoSnapshot()
            let newItem = AnnotationItem(
                kind: .text,
                startPoint: imgPt,
                endPoint: imgPt,
                color: doc.strokeColor,
                strokeWidth: doc.strokeWidth,
                text: "",
                hasTextPillBackground: doc.hasTextPillBackground
            )
            doc.items.append(newItem)
            doc.selectedItemID = newItem.id
            beginInlineTextEditing(for: newItem, atViewPoint: viewPt)
            needsDisplay = true

        case .crop:
            activeCropDragRect = CGRect(origin: imgPt, size: .zero)

        case .pen, .highlighter:
            activeDraftItem = AnnotationItem(
                kind: doc.currentTool,
                startPoint: imgPt,
                endPoint: imgPt,
                pathPoints: [imgPt],
                color: doc.strokeColor,
                strokeWidth: doc.strokeWidth
            )

        default:
            activeDraftItem = AnnotationItem(
                kind: doc.currentTool,
                startPoint: imgPt,
                endPoint: imgPt,
                color: doc.strokeColor,
                strokeWidth: doc.strokeWidth
            )
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        let imgPt = viewPointToImagePoint(viewPt)

        if doc.currentTool == .select, isDraggingExisting, let selID = doc.selectedItemID,
           let idx = doc.items.firstIndex(where: { $0.id == selID }) {
            let dx = imgPt.x - lastDragImagePt.x
            let dy = imgPt.y - lastDragImagePt.y
            doc.items[idx].translate(dx: dx, dy: dy)
            lastDragImagePt = imgPt
            needsDisplay = true
            return
        }

        if doc.currentTool == .crop {
            activeCropDragRect = CGRect(
                x: min(dragStartImagePt.x, imgPt.x),
                y: min(dragStartImagePt.y, imgPt.y),
                width: abs(imgPt.x - dragStartImagePt.x),
                height: abs(imgPt.y - dragStartImagePt.y)
            )
            needsDisplay = true
            return
        }

        if var draft = activeDraftItem {
            if draft.kind == .pen || draft.kind == .highlighter {
                draft.pathPoints.append(imgPt)
                draft.endPoint = imgPt
            } else {
                draft.endPoint = imgPt
            }
            activeDraftItem = draft
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        isDraggingExisting = false

        if doc.currentTool == .crop {
            if let c = activeCropDragRect, c.width >= 20, c.height >= 20 {
                let clamped = c.intersection(CGRect(origin: .zero, size: doc.baseImage.size))
                if clamped.width >= 20 && clamped.height >= 20 {
                    doc.recordUndoSnapshot()
                    doc.cropRect = clamped
                }
            }
            activeCropDragRect = nil
            onSelectionChanged?()
            needsDisplay = true
            return
        }

        if let draft = activeDraftItem {
            let dist = hypot(draft.endPoint.x - draft.startPoint.x, draft.endPoint.y - draft.startPoint.y)
            if draft.kind == .pen || draft.kind == .highlighter || dist >= 4 {
                doc.recordUndoSnapshot()
                doc.items.append(draft)
                doc.selectedItemID = draft.id
            }
            activeDraftItem = nil
            onSelectionChanged?()
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        // Delete / Backspace 删除选中图形
        if event.keyCode == 51 || event.keyCode == 117 {
            doc.deleteSelected()
            onSelectionChanged?()
            needsDisplay = true
            return
        }
        if event.modifierFlags.contains(.command) {
            let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if ch == "z" {
                if event.modifierFlags.contains(.shift) {
                    doc.redo()
                } else {
                    doc.undo()
                }
                onSelectionChanged?()
                needsDisplay = true
                return
            }
            if ch == "c" {
                let finalImg = doc.exportCompositeImage()
                ClipboardHelper.copyImage(finalImg)
                ToastHUD.show(title: "已复制高清标注成品图到剪贴板", symbolName: "doc.on.clipboard.fill")
                return
            }
        }
        super.keyDown(with: event)
    }

    private func hitTestAnnotation(at imgPt: CGPoint) -> AnnotationItem? {
        for item in doc.items.reversed() {
            let hitBox = item.boundingRect.insetBy(dx: -8, dy: -8)
            if hitBox.contains(imgPt) {
                return item
            }
        }
        return nil
    }

    // MARK: - Inline Floating Text Input

    private func beginInlineTextEditing(for item: AnnotationItem, atViewPoint pt: CGPoint) {
        commitInlineTextIfNeeded()
        editingTextItemID = item.id

        let tf = NSTextField(frame: NSRect(x: pt.x, y: pt.y, width: 220, height: 30))
        tf.stringValue = item.text
        tf.placeholderString = "输入文字，回车确认..."
        tf.font = .systemFont(ofSize: 14, weight: .bold)
        tf.bezelStyle = .roundedBezel
        tf.target = self
        tf.action = #selector(inlineTextCommitted)
        addSubview(tf)
        window?.makeFirstResponder(tf)
        inlineTextField = tf
    }

    @objc private func inlineTextCommitted() {
        commitInlineTextIfNeeded()
        window?.makeFirstResponder(self)
    }

    func commitInlineTextIfNeeded() {
        guard let tf = inlineTextField, let id = editingTextItemID else { return }
        let val = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let idx = doc.items.firstIndex(where: { $0.id == id }) {
            if val.isEmpty {
                doc.items.remove(at: idx)
            } else {
                doc.items[idx].text = val
            }
        }
        tf.removeFromSuperview()
        inlineTextField = nil
        editingTextItemID = nil
        needsDisplay = true
    }
}
