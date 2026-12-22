import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

/// 二维码的纯计算：文字 → PNG，以及从图片里识别二维码。
/// 不碰 UI，自检可以直接调用。
enum QRCodeCodec {

    /// 生成二维码 PNG：白底 + 四模块静区，按整数倍最近邻放大，模块边缘保持锐利。
    ///
    /// 纠错等级用 `L`：1000 字符的中文 UTF-8 最长可到 3000 字节，
    /// 只有 L 档的约 2953 字节容量勉强兜得住；`M` / `Q` 在大段中文下会直接编码失败。
    /// 放不下时返回 nil，由调用方报出"内容过长"，绝不悄悄截断文字。
    static func renderPNG(text: String) -> Data? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("L", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }

        let extent = output.extent.integral
        let modules = Int(extent.width)
        guard modules > 0 else { return nil }

        let ciContext = CIContext()
        guard let moduleImage = ciContext.createCGImage(output, from: output.extent) else { return nil }

        // 静区是规范要求的 4 个模块宽白边，少了扫码器会认不出边界。
        let quiet = 4
        // 目标边长约 480–560 px：足够清晰，又不会把预览撑爆。
        let scale = max(6, 480 / modules)
        let side = (modules + quiet * 2) * scale

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }

        context.interpolationQuality = .none
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.draw(
            moduleImage,
            in: CGRect(
                x: quiet * scale,
                y: quiet * scale,
                width: modules * scale,
                height: modules * scale
            )
        )
        guard let cgImage = context.makeImage() else { return nil }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// 识别图片里的二维码，返回全部内容。一张图里可能有多个码，按识别顺序返回。
    static func detectQR(in image: CGImage) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let observations = request.results ?? []
        return observations.compactMap { $0.payloadStringValue }
    }
}
