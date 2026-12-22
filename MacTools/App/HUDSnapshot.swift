#if DEBUG
import AppKit

/// 仅 DEBUG：把浮窗 / 设置窗口渲染成 PNG，用于在没有屏幕录制权限的机器上检查版式。
///
/// 用法：
/// `MACTOOLS_DEBUG_SNAPSHOT=/tmp/hud.png MACTOOLS_DEBUG_SNAPSHOT_STATE=clipboard \
///  MACTOOLS_DEBUG_SOLID=1 ./MacTools`
///
/// `MACTOOLS_DEBUG_SNAPSHOT_STATE=settings` 抓的是设置窗口，可用 `…_PAGE` 指定选中页
/// （general / clipboard / translation / about）。
///
/// 说明：Liquid Glass 由窗口服务器合成，位图里会是透明的；配合 `MACTOOLS_DEBUG_SOLID=1`
/// 把材质降级成实体后再抓图，几何/字号/间距与真实一致，仅材质不同。
@MainActor
enum HUDSnapshot {

    static func capture(window: NSWindow, overlays: [NSWindow] = [], to path: String) throws {
        guard let view = window.contentView else {
            throw SnapshotError.noContentView
        }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw SnapshotError.bitmapUnavailable
        }
        view.cacheDisplay(in: view.bounds, to: rep)

        // 独立的小窗口（取色的 loupe 就是这样一块）不在主窗口的视图树里，
        // 只拍主窗口会把它整块漏掉。按两个窗口在屏幕上的相对位置叠上去。
        if !overlays.isEmpty {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            for overlay in overlays {
                guard let overlayView = overlay.contentView,
                      let overlayRep = overlayView.bitmapImageRepForCachingDisplay(in: overlayView.bounds)
                else { continue }
                overlayView.layoutSubtreeIfNeeded()
                overlayView.displayIfNeeded()
                overlayView.cacheDisplay(in: overlayView.bounds, to: overlayRep)
                guard let image = overlayRep.cgImage else { continue }
                let target = NSRect(
                    x: overlay.frame.minX - window.frame.minX,
                    y: overlay.frame.minY - window.frame.minY,
                    width: overlayView.bounds.width,
                    height: overlayView.bounds.height
                )
                NSGraphicsContext.current?.cgContext.draw(image, in: target)
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw SnapshotError.encodeFailed
        }
        try data.write(to: URL(fileURLWithPath: path))
    }

    static func capture(panel: NSPanel, to path: String) throws {
        try capture(window: panel, to: path)
    }

    enum SnapshotError: Error {
        case noContentView
        case bitmapUnavailable
        case encodeFailed
    }
}

/// 仅 DEBUG：给截图流程造一张「假桌面」，用来在没有真实屏幕录制授权的机器上核查版式。
@MainActor
enum DebugScreenMock {

    static func image(size: CGSize) -> NSImage {
        // 指定背景图时直接铺满：README 用的截图需要一张干净壁纸，
        // 否则下面那句「假桌面 · 截图版式自查」会被一起拍进去。
        if let path = ProcessInfo.processInfo.environment["MACTOOLS_DEBUG_BACKDROP"],
           let backdrop = NSImage(contentsOfFile: path) {
            let image = NSImage(size: size)
            image.lockFocus()
            defer { image.unlockFocus() }
            // 按「填满」而不是「适应」缩放，避免留出黑边。
            let scale = max(size.width / backdrop.size.width, size.height / backdrop.size.height)
            let drawn = CGSize(width: backdrop.size.width * scale, height: backdrop.size.height * scale)
            backdrop.draw(in: NSRect(
                x: (size.width - drawn.width) / 2,
                y: (size.height - drawn.height) / 2,
                width: drawn.width,
                height: drawn.height
            ))
            return image
        }

        let image = NSImage(size: size)
        image.lockFocus()
        defer { image.unlockFocus() }

        NSGradient(colors: [
            NSColor(calibratedRed: 0.10, green: 0.14, blue: 0.26, alpha: 1),
            NSColor(calibratedRed: 0.24, green: 0.12, blue: 0.22, alpha: 1),
        ])?.draw(in: NSRect(origin: .zero, size: size), angle: -55)

        // 几个「窗口」色块
        let blocks: [(CGRect, NSColor)] = [
            (CGRect(x: size.width * 0.06, y: size.height * 0.55, width: size.width * 0.34, height: size.height * 0.34),
             NSColor(calibratedWhite: 0.16, alpha: 1)),
            (CGRect(x: size.width * 0.46, y: size.height * 0.5, width: size.width * 0.3, height: size.height * 0.4),
             NSColor(calibratedWhite: 0.22, alpha: 1)),
        ]
        for (rect, color) in blocks {
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
            NSColor(calibratedWhite: 1, alpha: 0.16).setStroke()
            let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
            path.lineWidth = 1
            path.stroke()
        }

        let caption = "假桌面 · 截图版式自查"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: NSColor(calibratedWhite: 1, alpha: 0.7),
        ]
        (caption as NSString).draw(
            at: NSPoint(x: size.width * 0.06, y: size.height * 0.42),
            withAttributes: attributes
        )

        for index in 0..<6 {
            NSColor(calibratedWhite: 1, alpha: 0.06).setFill()
            NSRect(x: size.width * 0.06, y: size.height * (0.34 - Double(index) * 0.045),
                   width: size.width * 0.7, height: 10).fill()
        }
        return image
    }
}

/// 仅 DEBUG：编解码快照用的样例文本。
///
/// JWT 里的 `exp` 是固定的过去时间，就是为了让状态行稳定显示「已过期」——
/// 这正是需要核对的那一类分支，用当前时间会随日期漂移，截图对不上。
enum CodecDebugSeed {
    static let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6Ik1hY1Rvb2xzIiwicm9sZSI6ImFkbWluIiwiaWF0IjoxNzYyMDAwMDAwLCJleHAiOjE3NjIwMDM2MDB9.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
}

/// 仅 DEBUG：图片工具快照用的样例图。
///
/// 走的是真文件、真 `CGImageSource`，不是往 model 里塞一个 NSImage ——
/// 那样会绕过「读不出这张图」这条最该核的失败分支。
enum ImageDebugSeed {

    @MainActor
    static func writeSamplePNG() -> URL? {
        let size = NSSize(width: 480, height: 320)
        let image = DebugScreenMock.image(size: size)
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mactools-sample.png")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    /// 给「二维码识别」快照准备一张真二维码图片。
    static func writeSampleQR(_ text: String) -> URL? {
        guard let png = QRCodeCodec.renderPNG(text: text) else { return nil }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mactools-sample-qr.png")
        do {
            try png.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// Base64 图片页的输入：整段放进一行，用来核「长文本折叠 + 1 MB 计数」。
    static func sampleBase64(from url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return data.base64EncodedString()
    }
}
#endif
