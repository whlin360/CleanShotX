import AppKit
import CoreImage
import Foundation
import Network
import SwiftUI

// MARK: - 1. Embedded CleanShot-Cloud-Style Instant Local/LAN Share Server & QR Popover

final class LocalCloudShareServer {
    static let shared = LocalCloudShareServer()

    private var listener: NWListener?
    private(set) var activePort: UInt16 = 18960
    private var sharedRecords: [String: CaptureRecord] = [:]
    private var sharePopoverWindow: NSWindow?

    private init() {}

    func ensureStarted() {
        guard listener == nil else { return }
        for candidatePort: UInt16 in [18960, 18961, 18962, 18963] {
            if let nwPort = NWEndpoint.Port(rawValue: candidatePort),
               let l = try? NWListener(using: .tcp, on: nwPort) {
                self.activePort = candidatePort
                l.newConnectionHandler = { [weak self] conn in
                    self?.handleConnection(conn)
                }
                l.start(queue: .global(qos: .userInitiated))
                self.listener = l
                break
            }
        }
    }

    func shareRecordAndPresent(_ record: CaptureRecord, showWindow: Bool = true) -> String {
        ensureStarted()
        sharedRecords[record.id] = record
        let host = Self.detectPrimaryLANIP() ?? "127.0.0.1"
        let shareURL = "http://\(host):\(activePort)/s/\(record.id)"
        ClipboardHelper.copyText(shareURL)
        ToastHUD.show(
            title: "分享链接已生成并复制到剪贴板",
            subtitle: shareURL,
            symbolName: "icloud.and.arrow.up.fill"
        )
        if showWindow {
            presentShareQRWindow(url: shareURL, record: record)
        }
        return shareURL
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: .global(qos: .userInitiated))
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self = self,
                  let data = data,
                  let reqStr = String(data: data, encoding: .utf8),
                  let firstLine = reqStr.components(separatedBy: "\r\n").first else {
                conn.cancel()
                return
            }
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2 else { conn.cancel(); return }
            let path = String(parts[1])

            if path.hasPrefix("/raw/") {
                let id = path.replacingOccurrences(of: "/raw/", with: "")
                if let rec = self.sharedRecords[id],
                   let rawData = try? Data(contentsOf: rec.fileURL) {
                    let mime = Self.mimeType(for: rec.kind)
                    self.sendHTTPResponse(conn: conn, status: "200 OK", contentType: mime, body: rawData)
                    return
                }
            } else if path.hasPrefix("/s/") {
                let id = path.replacingOccurrences(of: "/s/", with: "")
                if let rec = self.sharedRecords[id] {
                    let html = Self.buildShareHTMLPage(record: rec)
                    self.sendHTTPResponse(conn: conn, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8))
                    return
                }
            }
            self.sendHTTPResponse(conn: conn, status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: Data("404 Not Found".utf8))
        }
    }

    private func sendHTTPResponse(conn: NWConnection, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private static func mimeType(for kind: CaptureMediaKind) -> String {
        switch kind {
        case .screenshot, .scrolling: return "image/png"
        case .videoMP4: return "video/mp4"
        case .animatedGIF: return "image/gif"
        }
    }

    private static func buildShareHTMLPage(record: CaptureRecord) -> String {
        let mediaTag: String
        if record.kind == .videoMP4 {
            mediaTag = "<video controls autoplay loop style='max-width:100%;max-height:74vh;border-radius:14px;box-shadow:0 24px 60px rgba(0,0,0,0.55);' src='/raw/\(record.id)'></video>"
        } else {
            mediaTag = "<img style='max-width:100%;max-height:76vh;border-radius:14px;box-shadow:0 24px 60px rgba(0,0,0,0.55);' src='/raw/\(record.id)' alt='capture'/>"
        }
        return """
        <!DOCTYPE html><html lang="zh-CN"><head><meta charset="UTF-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(record.filename) · CleanShot Share</title>
        <style>
          body{margin:0;background:#0B0F19;color:#F8FAFC;font-family:-apple-system,"PingFang SC",sans-serif;display:flex;flex-direction:column;min-height:100vh;}
          header{padding:18px 28px;display:flex;justify-content:space-between;align-items:center;border-bottom:1px solid rgba(255,255,255,0.1);}
          main{flex:1;display:flex;align-items:center;justify-content:center;padding:28px;}
          a.btn{background:#38BDF8;color:#0B0F19;text-decoration:none;padding:9px 18px;border-radius:9px;font-weight:700;font-size:14px;}
        </style></head><body>
        <header>
          <div><b>CleanShot X Instant Cloud</b> · <span style="opacity:.65;font-size:13px;">\(record.filename) (\(record.sizeLabel))</span></div>
          <a class="btn" href="/raw/\(record.id)" download="\(record.filename)">⬇ 下载原文件</a>
        </header>
        <main>\(mediaTag)</main></body></html>
        """
    }

    private func presentShareQRWindow(url: String, record: CaptureRecord) {
        sharePopoverWindow?.close()
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "CleanShot Cloud · 局域网即时分享链接"
        win.appearance = NSAppearance(named: .darkAqua)
        win.center()
        win.isReleasedWhenClosed = false

        let qrImage = Self.generateQRCode(for: url)
        let view = VStack(spacing: 14) {
            Text("☁️ 分享链接已复制到剪贴板")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.cyan)
            if let qr = qrImage {
                Image(nsImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 148, height: 148)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
            }
            Text(url)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 12) {
                Button("再次复制链接") {
                    ClipboardHelper.copyText(url)
                    ToastHUD.show(title: "链接已复制", symbolName: "doc.on.clipboard.fill")
                }
                Button("浏览器打开预览") {
                    if let u = URL(string: url) {
                        NSWorkspace.shared.open(u)
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 380, height: 320)
        .background(Color(red: 0.08, green: 0.10, blue: 0.15))

        win.contentView = NSHostingView(rootView: view)
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        self.sharePopoverWindow = win
    }

    static func generateQRCode(for text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let ciImg = filter.outputImage else { return nil }
        let scaled = ciImg.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let rep = NSCIImageRep(ciImage: scaled)
        let nsImg = NSImage(size: rep.size)
        nsImg.addRepresentation(rep)
        return nsImg
    }

    private static func detectPrimaryLANIP() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr {
            for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
                let interface = ptr.pointee
                let addrFamily = interface.ifa_addr.pointee.sa_family
                if addrFamily == UInt8(AF_INET) {
                    let name = String(cString: interface.ifa_name)
                    if name == "en0" || name == "en1" {
                        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        getnameinfo(
                            interface.ifa_addr,
                            socklen_t(interface.ifa_addr.pointee.sa_len),
                            &hostname,
                            socklen_t(hostname.count),
                            nil,
                            0,
                            NI_NUMERICHOST
                        )
                        address = String(cString: hostname)
                        if name == "en0" { break }
                    }
                }
            }
            freeifaddrs(ifaddr)
        }
        return address
    }
}

// MARK: - 2. CleanShot X 30-Day Capture History Gallery Window (⌥⇧H)

final class CaptureHistoryWindowController {
    static let shared = CaptureHistoryWindowController()

    private var window: NSWindow?

    private init() {}

    func showHistoryWindow() {
        AppSettings.shared.clearExpiredHistory(olderThanDays: 30)

        if let w = window {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "CleanShot X · 捕获历史画廊（自动保留最近 30 天）"
        win.minSize = NSSize(width: 720, height: 480)
        win.appearance = NSAppearance(named: .darkAqua)
        win.center()
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView: CaptureHistoryGalleryView())
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        self.window = win
    }
}

private final class HistoryFilterState: ObservableObject {
    @Published var filterKind: CaptureMediaKind? = nil
}

private struct CaptureHistoryGalleryView: View {
    @ObservedObject var settings = AppSettings.shared
    @ObservedObject var filterState = HistoryFilterState()

    private var filteredItems: [CaptureRecord] {
        guard let k = filterState.filterKind else { return settings.history }
        return settings.history.filter { $0.kind == k }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("历史捕获记录 (\(filteredItems.count))", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.cyan)

                Spacer()

                Picker("筛选", selection: $filterState.filterKind) {
                    Text("全部").tag(CaptureMediaKind?.none)
                    Text("截图").tag(CaptureMediaKind?.some(.screenshot))
                    Text("长截图").tag(CaptureMediaKind?.some(.scrolling))
                    Text("MP4视频").tag(CaptureMediaKind?.some(.videoMP4))
                    Text("高清GIF").tag(CaptureMediaKind?.some(.animatedGIF))
                }
                .pickerStyle(.segmented)
                .frame(width: 340)

                Button {
                    NSWorkspace.shared.open(settings.saveDirectoryURL)
                } label: {
                    Label("打开保存目录", systemImage: "folder")
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(red: 0.12, green: 0.13, blue: 0.17))

            Divider().background(Color.white.opacity(0.1))

            if filteredItems.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 44))
                        .foregroundStyle(.white.opacity(0.3))
                    Text("暂无历史捕获记录")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    Text("按下 ⌥⇧A 打开全能捕获坞，或按 ⌥⇧4 立即框选截屏")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 16)], spacing: 16) {
                        ForEach(filteredItems) { rec in
                            HistoryCardCell(record: rec)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .background(Color(red: 0.08, green: 0.09, blue: 0.12))
    }
}

private struct HistoryCardCell: View {
    let record: CaptureRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(0.42))
                    .frame(height: 148)

                if let img = NSImage(contentsOf: record.fileURL) {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(height: 138)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Image(systemName: record.kind == .videoMP4 ? "film.fill" : "sparkles.tv.fill")
                        .font(.system(size: 36))
                        .foregroundStyle(.cyan)
                }
            }

            Text(record.filename)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)

            Text(record.sizeLabel)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.white.opacity(0.55))

            HStack(spacing: 6) {
                Button("复制") {
                    if let img = NSImage(contentsOf: record.fileURL), (record.kind == .screenshot || record.kind == .scrolling) {
                        ClipboardHelper.copyImage(img, fileURL: record.fileURL)
                    } else {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([record.fileURL as NSURL])
                    }
                    ToastHUD.show(title: "已复制到剪贴板", symbolName: "doc.on.clipboard.fill")
                }

                if record.kind == .screenshot || record.kind == .scrolling {
                    Button("标注美化") {
                        if let img = NSImage(contentsOf: record.fileURL) {
                            AnnotationStudioManager.shared.openStudio(for: img, record: record)
                        }
                    }
                    Button("置顶") {
                        if let img = NSImage(contentsOf: record.fileURL) {
                            PinWindowManager.shared.pinImage(img)
                        }
                    }
                } else {
                    Button("播放") {
                        NSWorkspace.shared.open(record.fileURL)
                    }
                }

                Button("分享") {
                    _ = LocalCloudShareServer.shared.shareRecordAndPresent(record)
                }

                Spacer()

                Button {
                    AppSettings.shared.deleteRecord(record)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.red.opacity(0.85))
                }
                .buttonStyle(.plain)
            }
            .font(.system(size: 11))
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(Color.white.opacity(0.05))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.1), lineWidth: 1))
        )
    }
}
