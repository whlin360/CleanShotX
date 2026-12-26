import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - CleanShot X Full Annotation & Background Beautifier Studio Window

final class AnnotationStudioManager {
    static let shared = AnnotationStudioManager()

    private var openWindows: [NSWindow] = []
    var onPinComposite: ((NSImage) -> Void)?
    var onOCRComposite: ((NSImage) -> Void)?
    var onShareComposite: ((CaptureRecord) -> Void)?

    private init() {}

    func openStudio(for image: NSImage, record: CaptureRecord? = nil) {
        let doc = AnnotationDocument(image: image, record: record)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1220, height: 790),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "CleanShot X · 矢量标注与社交背景美化工作台"
        win.minSize = NSSize(width: 960, height: 620)
        win.appearance = NSAppearance(named: .darkAqua)
        win.center()
        win.isReleasedWhenClosed = false

        let studioView = AnnotationStudioRootView(
            doc: doc,
            onPin: { [weak self] img in
                self?.onPinComposite?(img)
            },
            onOCR: { [weak self] img in
                self?.onOCRComposite?(img)
            },
            onShare: { [weak self] img in
                if let rec = AppSettings.shared.registerCapture(image: img, kind: .screenshot) {
                    self?.onShareComposite?(rec)
                }
            },
            onCloseWindow: { [weak win] in
                win?.close()
            }
        )
        win.contentView = NSHostingView(rootView: studioView)
        openWindows.append(win)
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }
}

private struct CanvasRepresentable: NSViewRepresentable {
    @ObservedObject var doc: AnnotationDocument
    let refreshToken: Int

    func makeNSView(context: Context) -> AnnotationCanvasNSView {
        let view = AnnotationCanvasNSView(doc: doc)
        return view
    }

    func updateNSView(_ nsView: AnnotationCanvasNSView, context: Context) {
        _ = refreshToken
        nsView.needsDisplay = true
    }
}

private struct AnnotationStudioRootView: View {
    @ObservedObject var doc: AnnotationDocument
    let onPin: (NSImage) -> Void
    let onOCR: (NSImage) -> Void
    let onShare: (NSImage) -> Void
    let onCloseWindow: () -> Void

    private let paletteColors: [NSColor] = [
        NSColor(calibratedRed: 1.0, green: 0.23, blue: 0.28, alpha: 1), // CleanShot Red
        NSColor(calibratedRed: 1.0, green: 0.58, blue: 0.0, alpha: 1),  // Vibrant Orange
        NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.04, alpha: 1), //Highlighter Yellow
        NSColor(calibratedRed: 0.19, green: 0.82, blue: 0.35, alpha: 1),// Emerald Green
        NSColor(calibratedRed: 0.04, green: 0.72, blue: 1.0, alpha: 1), // Electric Cyan
        NSColor(calibratedRed: 0.35, green: 0.34, blue: 0.96, alpha: 1),// Indigo
        NSColor(calibratedRed: 0.75, green: 0.35, blue: 0.95, alpha: 1),// Purple
        NSColor.white,
    ]

    var body: some View {
        VStack(spacing: 0) {
            topToolbar
            Divider().background(Color.white.opacity(0.12))

            HStack(spacing: 0) {
                CanvasRepresentable(doc: doc, refreshToken: doc.refreshCounter)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if doc.showBeautifierSidebar {
                    Divider().background(Color.white.opacity(0.12))
                    beautifierInspector
                        .frame(width: 288)
                }
            }

            Divider().background(Color.white.opacity(0.12))
            bottomExportBar
        }
        .background(Color(red: 0.10, green: 0.11, blue: 0.14))
    }

    // MARK: - Top Annotation Tools & Color/Stroke Bar

    private var topToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(AnnotationToolKind.allCases) { tool in
                    Button {
                        doc.currentTool = tool
                        bumpRefresh()
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tool.symbolName)
                                .font(.system(size: 14, weight: .semibold))
                            Text(tool.rawValue)
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundStyle(doc.currentTool == tool ? Color.black : Color.white.opacity(0.9))
                        .frame(width: 48, height: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(doc.currentTool == tool ? Color.cyan : Color.white.opacity(0.06))
                        )
                    }
                    .buttonStyle(.plain)
                }

                Divider().frame(height: 30).padding(.horizontal, 4)

                // 8 色快捷调色盘
                HStack(spacing: 5) {
                    ForEach(Array(paletteColors.enumerated()), id: \.offset) { _, nsCol in
                        Circle()
                            .fill(Color(nsColor: nsCol))
                            .frame(width: 19, height: 19)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white, lineWidth: isSameColor(doc.strokeColor, nsCol) ? 2.5 : 0.6)
                            )
                            .onTapGesture {
                                doc.strokeColor = nsCol
                                if let sel = doc.selectedItemID, let idx = doc.items.firstIndex(where: { $0.id == sel }) {
                                    doc.items[idx].color = nsCol
                                }
                                bumpRefresh()
                            }
                    }
                }

                Divider().frame(height: 30).padding(.horizontal, 4)

                // 线宽与字号调节
                HStack(spacing: 4) {
                    ForEach([(2.5, "细"), (4.5, "中"), (8.0, "粗")], id: \.1) { (w, label) in
                        Button(label) {
                            doc.strokeWidth = w
                            if let sel = doc.selectedItemID, let idx = doc.items.firstIndex(where: { $0.id == sel }) {
                                doc.items[idx].strokeWidth = w
                            }
                            bumpRefresh()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(abs(doc.strokeWidth - w) < 0.5 ? .black : .white)
                        .frame(width: 28, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(abs(doc.strokeWidth - w) < 0.5 ? Color.cyan : Color.white.opacity(0.08))
                        )
                    }
                }

                if doc.currentTool == .text {
                    Toggle("文字底色", isOn: $doc.hasTextPillBackground)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .padding(.leading, 4)
                }

                Divider().frame(height: 30).padding(.horizontal, 4)

                // 撤销 / 重做 / 删除 / 清空
                Group {
                    Button {
                        doc.undo(); bumpRefresh()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .disabled(!doc.canUndo)
                    .help("撤销 (⌘Z)")

                    Button {
                        doc.redo(); bumpRefresh()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    .disabled(!doc.canRedo)
                    .help("重做 (⌘⇧Z)")

                    Button {
                        doc.deleteSelected(); bumpRefresh()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(doc.selectedItemID == nil)
                    .help("删除选中批注 (Delete)")

                    if doc.cropRect != nil {
                        Button("还原裁剪") {
                            doc.resetCrop(); bumpRefresh()
                        }
                        .font(.system(size: 11))
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color(red: 0.12, green: 0.13, blue: 0.17))
    }

    // MARK: - Right Background Beautifier Inspector (CleanShot X Social Wallpaper Studio)

    private var beautifierInspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label("背景美化器", systemImage: "sparkles")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(.cyan)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { doc.beautify.enabled },
                        set: { doc.beautify.enabled = $0; bumpRefresh() }
                    ))
                    .toggleStyle(.switch)
                }

                Text("一键为截图包裹 macOS 高定流光渐变壁纸、圆角立体阴影与社交平台画幅比例。")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.62))

                VStack(alignment: .leading, spacing: 8) {
                    Text("精选壁纸风格 (10套)")
                        .font(.system(size: 11.5, weight: .semibold))
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(WallpaperPreset.allCases) { preset in
                            Button {
                                doc.beautify.enabled = true
                                doc.beautify.preset = preset
                                bumpRefresh()
                            } label: {
                                HStack(spacing: 7) {
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(
                                            LinearGradient(
                                                colors: preset.gradientColors.map { Color(nsColor: $0) },
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                        .frame(width: 22, height: 22)
                                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.25), lineWidth: 0.8))
                                    Text(preset.rawValue)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white)
                                    Spacer(minLength: 0)
                                }
                                .padding(6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(doc.beautify.preset == preset && doc.beautify.enabled
                                              ? Color.cyan.opacity(0.22)
                                              : Color.white.opacity(0.05))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8)
                                                .strokeBorder(doc.beautify.preset == preset && doc.beautify.enabled ? Color.cyan : Color.clear, lineWidth: 1.2)
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Group {
                    sliderControl(title: "外边距留白 (Padding)", value: Binding(
                        get: { doc.beautify.padding },
                        set: { doc.beautify.enabled = true; doc.beautify.padding = $0; bumpRefresh() }
                    ), range: 16...160, unit: "px")

                    sliderControl(title: "截图圆角 (Radius)", value: Binding(
                        get: { doc.beautify.cornerRadius },
                        set: { doc.beautify.enabled = true; doc.beautify.cornerRadius = $0; bumpRefresh() }
                    ), range: 0...36, unit: "px")

                    sliderControl(title: "悬浮阴影强度 (Shadow)", value: Binding(
                        get: { doc.beautify.shadowBlur },
                        set: { doc.beautify.enabled = true; doc.beautify.shadowBlur = $0; bumpRefresh() }
                    ), range: 0...64, unit: "px")
                }

                Toggle("添加 macOS 红黄绿窗口顶栏", isOn: Binding(
                    get: { doc.beautify.showMacWindowHeader },
                    set: { doc.beautify.enabled = true; doc.beautify.showMacWindowHeader = $0; bumpRefresh() }
                ))
                .font(.system(size: 11.5, weight: .medium))

                VStack(alignment: .leading, spacing: 6) {
                    Text("输出画幅比例")
                        .font(.system(size: 11.5, weight: .semibold))
                    Picker("", selection: Binding(
                        get: { doc.beautify.aspectPreset },
                        set: { doc.beautify.enabled = true; doc.beautify.aspectPreset = $0; bumpRefresh() }
                    )) {
                        ForEach(SocialAspectPreset.allCases) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    .labelsHidden()
                }
            }
            .padding(16)
        }
        .background(Color(red: 0.11, green: 0.12, blue: 0.16))
    }

    private func sliderControl(title: String, value: Binding<CGFloat>, range: ClosedRange<CGFloat>, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 11.5, weight: .medium))
                Spacer()
                Text("\(Int(value.wrappedValue)) \(unit)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.cyan)
            }
            Slider(value: value, in: range)
        }
    }

    // MARK: - Bottom Export & Quick Integration Bar

    private var bottomExportBar: some View {
        HStack(spacing: 10) {
            Button {
                doc.showBeautifierSidebar.toggle()
            } label: {
                Label(doc.showBeautifierSidebar ? "收起美化侧栏" : "展开背景美化", systemImage: "sidebar.right")
            }

            Button("清空全部批注") {
                doc.clearAllAnnotations()
                bumpRefresh()
            }

            Spacer()

            Button {
                let out = doc.exportCompositeImage()
                onPin(out)
            } label: {
                Label("贴图置顶", systemImage: "pin.fill")
            }

            Button {
                let out = doc.exportCompositeImage()
                onOCR(out)
            } label: {
                Label("OCR 取字", systemImage: "text.viewfinder")
            }

            Button {
                let out = doc.exportCompositeImage()
                onShare(out)
            } label: {
                Label("生成分享链接", systemImage: "link.badge.plus")
            }

            Button {
                saveAsDialog()
            } label: {
                Label("另存为 PNG...", systemImage: "square.and.arrow.down")
            }

            Button {
                let out = doc.exportCompositeImage()
                ClipboardHelper.copyImage(out)
                _ = AppSettings.shared.registerCapture(image: out, kind: .screenshot)
                ToastHUD.show(title: "高清标注图已复制并归档", subtitle: "可直接 ⌘V 粘贴到任意应用", symbolName: "checkmark.seal.fill")
                onCloseWindow()
            } label: {
                Text("📋 复制并完成")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.cyan))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(red: 0.12, green: 0.13, blue: 0.17))
    }

    private func saveAsDialog() {
        let out = doc.exportCompositeImage()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = AppSettings.shared.makeTimestampFilename(prefix: "CleanShot Annotated", ext: "png")
        panel.directoryURL = AppSettings.shared.saveDirectoryURL
        if panel.runModal() == .OK, let dest = panel.url {
            if let tiff = out.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dest, options: .atomic)
                ToastHUD.show(title: "已导出高清 PNG", subtitle: dest.lastPathComponent, symbolName: "checkmark.circle.fill")
            }
        }
    }

    private func bumpRefresh() {
        doc.refreshCounter += 1
    }

    private func isSameColor(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let ra = a.usingColorSpace(.sRGB), let rb = b.usingColorSpace(.sRGB) else { return false }
        return abs(ra.redComponent - rb.redComponent) < 0.04
            && abs(ra.greenComponent - rb.greenComponent) < 0.04
            && abs(ra.blueComponent - rb.blueComponent) < 0.04
    }
}
