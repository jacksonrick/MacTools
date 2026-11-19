import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Base64 → 图片。**只做这一个方向**。
///
/// 不做「图片 → Base64」是刻意的：那个方向随手一个截图工具就能干，
/// 而这个方向（别人发来一段 Base64、或从接口响应里抠出一张图）才是真的没地方处理。
///
/// 上限按**输入文本** ≤ 1 MB 算（解码后约 762 KB）：
/// 风险在粘贴那一侧 —— 1MB 文本粘进来本身就要一会儿，预览也会把 430 高的卡片顶满。
/// 超限**直接拒绝并报出实际大小**，绝不截断：截断出来的图是坏的，比拒绝更难查。
enum Base64Image {

    static let maxTextBytes = 1_048_576

    struct Loaded {
        var image: NSImage
        var cgImage: CGImage
        var formatName: String
        var pixelWidth: Int
        var pixelHeight: Int
        var byteCount: Int
    }

    enum DecodeError: LocalizedError {
        case tooLarge(actual: Int)
        case empty
        case notBase64
        case notImage

        var errorDescription: String? {
            switch self {
            case .tooLarge(let actual):
                "超过 1 MB 上限（当前 \(Self.megabytes(actual))），没有解码"
            case .empty:
                "先粘贴 Base64 文本"
            case .notBase64:
                "不是合法的 Base64（去掉空白后长度或字符集不匹配）"
            case .notImage:
                "解码成功，但内容不是图片（PNG / JPEG / GIF / WebP / HEIC 都认）"
            }
        }

        static func megabytes(_ bytes: Int) -> String {
            let mb = Double(bytes) / 1_048_576
            return mb < 1 ? String(format: "%.0f KB", Double(bytes) / 1024)
                          : String(format: "%.2f MB", mb)
        }
    }

    static func decode(_ text: String) throws -> Loaded {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DecodeError.empty }

        // 先量后解：1MB 的字符串做一次 utf8.count 是 O(1)（UTF8View 的 count 是线性的，
        // 但 1MB 也就零点几毫秒），而 base64 解码 + 建图是另一回事。
        let byteCount = trimmed.utf8.count
        guard byteCount <= maxTextBytes else {
            throw DecodeError.tooLarge(actual: byteCount)
        }

        guard let data = Data(base64Encoded: sanitize(trimmed)) else {
            throw DecodeError.notBase64
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw DecodeError.notImage
        }

        let typeIdentifier = CGImageSourceGetType(source) as String?
        let formatName = typeIdentifier
            .flatMap { UTType($0)?.preferredFilenameExtension?.uppercased() } ?? "IMG"

        return Loaded(
            image: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)),
            cgImage: cgImage,
            formatName: formatName,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            byteCount: data.count
        )
    }

    /// 剥 `data:` 前缀、丢空白、URL-safe 还原、补 `=`。
    static func sanitize(_ text: String) -> String {
        var body = text
        if body.lowercased().hasPrefix("data:"), let comma = body.firstIndex(of: ",") {
            body = String(body[body.index(after: comma)...])
        }

        var cleaned = ""
        cleaned.reserveCapacity(body.count)
        for character in body {
            switch character {
            case "A"..."Z", "a"..."z", "0"..."9", "+", "/":
                cleaned.append(character)
            case "-":
                cleaned.append("+")
            case "_":
                cleaned.append("/")
            default:
                continue
            }
        }
        while cleaned.count % 4 != 0 { cleaned += "=" }
        return cleaned
    }
}
