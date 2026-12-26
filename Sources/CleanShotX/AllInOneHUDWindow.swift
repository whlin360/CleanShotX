import AppKit
import SwiftUI

// MARK: - CleanShot X All-In-One Floating HUD Launcher (⌥⇧A)

final class AllInOneHUDController {
    static let shared = AllInOneHUDController()

    private var panel: NSPanel?

    var onSelectAction: ((AllInOneItem) -> Void)?

    enum AllInOneItem: CaseIterable {
        case area
        case window
        case fullscreen
        case scrolling
        case ocr
        case pin
        case record
        case timer5s
        case history

        var title: String {
            switch self {
            case .area:       return "区域截屏"
            case .window:     return "窗口截屏"
            case .fullscreen: return "全屏截屏"
            case .scrolling:  return "滚动长图"
            case .ocr:        return "屏幕取字"
            case .pin:        return "贴图置顶"
            case .record:     return "录屏/GIF"
            case .timer5s:    return "5秒延时"
            case .history:    return "历史画廊"
            }
        }

        var shortcutHint: String {
            switch self {
            case .area:       return "⌥⇧4"
            case .window:     return "⌥⇧W"
            case .fullscreen: return "⌥⇧3"
            case .scrolling:  return "⌥⇧S"
            case .ocr:        return "⌥⇧O"
            case .pin:        return "⌥⇧P"
            case .record:     return "⌥⇧V"
            case .timer5s:    return "5s"
            case .history:    return "⌥⇧H"
            }
        }

        var symbolName: String {
            switch self {
            case .area:       return "viewfinder"
            case .window:     return "macwindow"
            case .fullscreen: return "rectangle.inset.filled"
            case .scrolling:  return "scroll.fill"
            case .ocr:        return "text.viewfinder"
            case .pin:        return "pin.fill"
            case .record:     return "video.fill"
            case .timer5s:    return "timer"
            case .history:    return "clock.arrow.circlepath"
            }
        }
    }

    private init() {}

    func toggle() {
        if let p = panel, p.isVisible {
            dismiss()
        } else {
            show()
        }
    }

    func show() {
        dismiss()
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let width: CGFloat = 756
        let height: CGFloat = 106
        let x = screen.visibleFrame.midX - width / 2
        let y = screen.visibleFrame.minY + 86

        let p = NSPanel(
            contentRect: NSRect(x: x, y: y, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .floating
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let rootView = AllInOneHUDView(
            onPick: { [weak self] item in
                self?.dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    self?.onSelectAction?(item)
                }
            },
            onClose: { [weak self] in
                self?.dismiss()
            }
        )
        p.contentView = NSHostingView(rootView: rootView)
        p.orderFrontRegardless()
        self.panel = p
    }

    func dismiss() {
        panel?.orderOut(nil)
        panel = nil
    }
}

private final class AllInOneHoverState: ObservableObject {
    @Published var hovered: AllInOneHUDController.AllInOneItem? = nil
}

private struct AllInOneHUDView: View {
    let onPick: (AllInOneHUDController.AllInOneItem) -> Void
    let onClose: () -> Void
    @ObservedObject var state = AllInOneHoverState()

    var body: some View {
        HStack(spacing: 8) {
            ForEach(AllInOneHUDController.AllInOneItem.allCases, id: \.self) { item in
                Button {
                    onPick(item)
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: item.symbolName)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(state.hovered == item ? Color.black : Color.cyan)
                            .frame(width: 40, height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(state.hovered == item ? Color.cyan : Color.white.opacity(0.08))
                            )
                        Text(item.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(item.shortcutHint)
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    .frame(width: 72, height: 82)
                }
                .buttonStyle(.plain)
                .onHover { isIn in
                    state.hovered = isIn ? item : nil
                }
            }

            Divider()
                .frame(height: 54)
                .background(Color.white.opacity(0.16))

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(red: 0.07, green: 0.09, blue: 0.14).opacity(0.94))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.cyan.opacity(0.55), Color.purple.opacity(0.4)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.2
                        )
                )
        )
    }
}
