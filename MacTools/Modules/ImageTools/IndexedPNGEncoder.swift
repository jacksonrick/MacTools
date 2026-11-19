import Compression
import CoreGraphics
import Foundation

/// 把图片编码成**索引色 PNG**（colorType 3，每像素 1 字节 + 一张 PLTE）。
///
/// 为什么要自己拼 PNG，而不是交给 ImageIO：
/// 1. `CGContext(space: 索引色)` 直接返回 nil —— CGBitmapContext 不支持索引色空间；
/// 2. 手工构造一个 indexed `CGImage` 再交给 `CGImageDestination`：数据确实原样进去了
///    （`dataProvider.data` 比对过），但渲染和编码出来**全黑**，调色板根本没生效。
///
/// PNG 的结构足够简单，自己写反而可控：IHDR → PLTE → IDAT → IEND。
/// 收益也很明确：一张 960×640 的截图，量化到 216 色后体积降到原来的 4%。
///
/// 只处理不透明图：索引色 PNG 要靠 tRNS 才能表达透明，这里直接铺白底
/// —— 压缩的目标是照片与截图，透明图本来也不该走减色这条路。
enum IndexedPNGEncoder {

    /// 量化到约 `colors` 种颜色后编码。`colors` 会向下取到 `n³`。
    static func encode(_ image: CGImage, colors: Int) -> Data? {
        let levels = max(2, Int(cbrt(Double(colors)).rounded(.down)))
        let paletteCount = levels * levels * levels
        let width = image.width
        let height = image.height
        guard width > 0, height > 0, paletteCount > 1, paletteCount <= 256,
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        guard let pixels = rgbaBytes(of: image, space: sRGB) else { return nil }

        // 调色板是均匀网格（每维 levels 级），所以"最近色"可以直接取整算出来，
        // 不必对每个像素做 paletteCount 次距离比较。
        let top = Double(levels - 1)
        var indices = [UInt8](repeating: 0, count: width * height)
        for index in 0..<(width * height) {
            let red = Int((Double(pixels[index * 4]) / 255 * top).rounded())
            let green = Int((Double(pixels[index * 4 + 1]) / 255 * top).rounded())
            let blue = Int((Double(pixels[index * 4 + 2]) / 255 * top).rounded())
            indices[index] = UInt8((red * levels + green) * levels + blue)
        }

        // 调色板的顺序必须和上面的索引算法一致（r 外层 / g 中层 / b 内层）。
        var palette = [UInt8]()
        palette.reserveCapacity(paletteCount * 3)
        for red in 0..<levels {
            for green in 0..<levels {
                for blue in 0..<levels {
                    palette.append(UInt8((CGFloat(red) / CGFloat(levels - 1) * 255).rounded()))
                    palette.append(UInt8((CGFloat(green) / CGFloat(levels - 1) * 255).rounded()))
                    palette.append(UInt8((CGFloat(blue) / CGFloat(levels - 1) * 255).rounded()))
                }
            }
        }

        guard let scanlines = filteredScanlines(indices: indices, width: width, height: height),
              let compressed = zlibCompress(scanlines) else { return nil }

        var png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

        // IHDR：宽、高、位深 8、颜色类型 3（索引）、压缩 0、滤波 0、隔行 0。
        var header = bigEndian(UInt32(width)) + bigEndian(UInt32(height))
        header += [8, 3, 0, 0, 0]
        png += chunk("IHDR", header)
        png += chunk("PLTE", palette)
        png += chunk("IDAT", compressed)
        png += chunk("IEND", [])
        return Data(png)
    }

    // MARK: - 像素

    /// 画进 sRGB 8bpc RGBA 缓冲。`CGImage` 可能带 alpha / P3，统一在这里归一化。
    private static func rgbaBytes(of image: CGImage, space: CGColorSpace) -> [UInt8]? {
        let width = image.width
        let height = image.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            // 索引色没有 alpha 通道，透明区先铺白，否则会变成黑块。
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? buffer : nil
    }

    // MARK: - 滤波

    /// 逐行挑滤波方式，取「变换后绝对值和」更小的那个。
    ///
    /// 这是 PNG 规范推荐的启发式。对索引色来说，`Sub`（同行差分）通常赢
    /// —— 大片同色区域的索引值相同，差分后整行都是 0，zlib 几乎不花字节。
    /// 只试 `None` 和 `Sub` 两种：`Up`/`Average`/`Paeth` 在索引色上收益很小，
    /// 每行多跑三遍不划算。
    private static func filteredScanlines(indices: [UInt8], width: Int, height: Int) -> [UInt8]? {
        var raw = [UInt8]()
        raw.reserveCapacity(height * (width + 1))

        var sub = [UInt8](repeating: 0, count: width)
        for row in 0..<height {
            let start = row * width
            let line = Array(indices[start ..< start + width])

            var noneScore = 0
            for value in line { noneScore += absScore(value) }

            // bpp = 1（每个像素 1 字节），所以差分就是相邻字节相减。
            sub[0] = line[0]
            for column in 1..<width {
                sub[column] = line[column] &- line[column - 1]
            }
            var subScore = 0
            for value in sub { subScore += absScore(value) }

            if subScore < noneScore {
                raw.append(1)
                raw.append(contentsOf: sub)
            } else {
                raw.append(0)
                raw.append(contentsOf: line)
            }
        }
        return raw
    }

    /// 把字节当作有符号数取绝对值（255 视为 -1）。
    private static func absScore(_ value: UInt8) -> Int {
        let wide = Int(value)
        return min(wide, 256 - wide)
    }

    // MARK: - zlib

    /// `compression_encode_buffer(... COMPRESSION_ZLIB)` 输出的是 **raw deflate**，
    /// 不带 zlib 的 2 字节头和尾部 adler32。PNG 的 IDAT 要的是完整 zlib 流，
    /// 所以这里补上：`0x78 0x9C` + deflate + adler32。
    private static func zlibCompress(_ raw: [UInt8]) -> [UInt8]? {
        guard !raw.isEmpty else { return nil }

        var capacity = max(1024, raw.count + raw.count / 2 + 64)
        for _ in 0..<3 {
            var destination = [UInt8](repeating: 0, count: capacity)
            let written = raw.withUnsafeBufferPointer { source in
                destination.withUnsafeMutableBufferPointer { output in
                    compression_encode_buffer(
                        output.baseAddress!, output.count,
                        source.baseAddress!, source.count,
                        nil, COMPRESSION_ZLIB
                    )
                }
            }
            if written > 0 {
                var result: [UInt8] = [0x78, 0x9C]
                result.append(contentsOf: destination.prefix(written))
                var checksum = adler32(raw).bigEndian
                withUnsafeBytes(of: &checksum) { result.append(contentsOf: $0) }
                return result
            }
            // 返回 0 表示目标缓冲不够，翻倍重试。
            capacity *= 2
        }
        return nil
    }

    private static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        for byte in bytes {
            a &+= UInt32(byte)
            if a >= 65521 { a -= 65521 }
            b &+= a
            if b >= 65521 { b -= 65521 }
        }
        return (b << 16) | a
    }

    // MARK: - 组装

    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        var be = value.bigEndian
        return withUnsafeBytes(of: &be) { Array($0) }
    }

    private static func chunk(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(payload.count + 12)
        out += bigEndian(UInt32(payload.count))
        let typeBytes = Array(type.utf8)
        out += typeBytes
        out += payload
        out += bigEndian(crc32(typeBytes + payload))
        return out
    }

    // MARK: - CRC32

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) != 0
                ? (0xEDB8_8320 ^ (value >> 1))
                : (value >> 1)
        }
        return value
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var value: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            value = crcTable[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8)
        }
        return value ^ 0xFFFF_FFFF
    }
}
