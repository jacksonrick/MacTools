import AppKit

/// 定尺寸图标缓存。
///
/// 渲染路径上绝不能同步读盘：`NSWorkspace.icon(forFile:)` 每调用一次都可能摸磁盘，
/// 网格里十几个图标一起求值就是十几毫秒的卡顿。这里按「路径 + 尺寸」缓存已缩放好的位图，
/// 命中时只是一次字典查找。
@MainActor
final class IconCache {

    static let shared = IconCache()

    private let cache = NSCache<NSString, NSImage>()

    private init() {
        // 15 个 176² 的位图约 1.9MB，给到 64 条上限足够覆盖应用列表与最近使用。
        cache.countLimit = 64
    }

    func icon(forPath path: String, size: CGFloat) -> NSImage? {
        let key = "\(path)@\(Int(size))" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let image = Self.render(path: path, size: size)
        if let image {
            cache.setObject(image, forKey: key)
        }
        return image
    }

    /// 扫描完成后一次性预热，把 IO 挡在渲染路径之外。
    func prewarm(paths: [String], size: CGFloat) {
        for path in paths {
            _ = icon(forPath: path, size: size)
        }
    }

    /// 系统图标：走 SF Symbol，不需要缓存（SwiftUI 自己会缓存）。
    static func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
    }

    private static func render(path: String, size: CGFloat) -> NSImage? {
        let source = NSWorkspace.shared.icon(forFile: path)
        guard source.size.width > 0, source.size.height > 0 else { return nil }

        let target = NSSize(width: size, height: size)
        let image = NSImage(size: target)
        image.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(
            in: NSRect(origin: .zero, size: target),
            from: NSRect(origin: .zero, size: source.size),
            operation: .sourceOver,
            fraction: 1
        )
        image.unlockFocus()
        return image
    }
}
