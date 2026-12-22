import AppKit
import ImageIO
import Observation
import UniformTypeIdentifiers

/// 图片工具窗口的模型：加载 → 转换（格式 / 缩放 / 质量 / 减色）→ 保存，
/// 以及「Base64 图片」两个方向（Base64 → 图片 / 图片 → Base64）。
/// 二维码子工具的状态单独收在 `qr`（`QRCodeController`）里。
///
/// 它是 `.window` 型而不是 `.page`，理由只有一条：**要拖拽**。
/// 浮层模型下拖不进来 —— 按下鼠标那一刻 Finder 就抢走 key，`didResignKey` 后 160ms
/// 浮层已经收了，拖到一半目标没了。窗口没有这个问题。
///
/// 「格式转换」和「图片压缩」原本是两页，但它们操作的是同一份输入、同一条编码管线，
/// 只是参数不同。分开摆的结果是：想"转成 JPEG 顺便缩到 1280"得先转一次、再切页压一次，
/// 中间还多出一份临时文件。合成一页后，一次编码就把格式、尺寸、质量、减色全解决。
@Observable
@MainActor
final class ImageToolsController {

    enum Tab: String, CaseIterable, Identifiable {
        case convert
        case base64
        case qr

        var id: String { rawValue }

        var title: String {
            switch self {
            case .convert: "转换 / 压缩"
            case .base64: "Base64 图片"
            case .qr: "二维码"
            }
        }
    }

    /// 「Base64 图片」页的两个方向。
    enum Base64Direction: String, CaseIterable, Identifiable {
        case decode
        case encode

        var id: String { rawValue }

        var title: String {
            switch self {
            case .decode: "Base64 → 图片"
            case .encode: "图片 → Base64"
            }
        }
    }

    /// 输出格式。加载图片时会自动跟随源格式（PNG 就 PNG，其余一律 JPEG）。
    enum TargetFormat: String, CaseIterable, Identifiable {
        case png
        case jpeg

        var id: String { rawValue }

        var title: String {
            switch self {
            case .png: "PNG"
            case .jpeg: "JPEG"
            }
        }

        var utType: UTType {
            switch self {
            case .png: .png
            case .jpeg: .jpeg
            }
        }

        var fileExtension: String {
            switch self {
            case .png: "png"
            case .jpeg: "jpg"
            }
        }
    }

    /// PNG 的颜色数。PNG 是无损的，谈"质量"没有意义 ——
    /// 真正能减体积的是**减色**（索引色）和**缩小尺寸**。
    enum Palette: Int, CaseIterable, Identifiable {
        case original = 0
        case p256 = 256
        case p64 = 64

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .original: "原始"
            case .p256: "256 色"
            case .p64: "64 色"
            }
        }
    }

    /// 长边上限（像素）。0 表示不缩放。
    enum MaxEdge: Int, CaseIterable, Identifiable {
        case none = 0
        case px2560 = 2560
        case px1920 = 1920
        case px1280 = 1280

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .none: "原尺寸"
            case .px2560: "2560"
            case .px1920: "1920"
            case .px1280: "1280"
            }
        }
    }

    /// JPEG 没有 alpha 通道：透明区得先铺一层底色，否则会变黑。
    enum Background: String, CaseIterable, Identifiable {
        case white
        case black

        var id: String { rawValue }

        var title: String {
            switch self {
            case .white: "白"
            case .black: "黑"
            }
        }
    }

    struct Source {
        var image: NSImage
        var cgImage: CGImage
        var fileName: String
        var formatName: String
        var pixelWidth: Int
        var pixelHeight: Int
        var byteCount: Int
        /// 保存时的默认文件名（不含扩展名）。
        var baseName: String
        /// 源文件位置。「输出目录」默认落在它旁边。
        var sourceURL: URL
    }

    /// 图片 → Base64 的输入与结果。
    struct Base64Source {
        var image: NSImage
        var cgImage: CGImage
        var fileName: String
        var formatName: String
        var mimeType: String
        var pixelWidth: Int
        var pixelHeight: Int
        var byteCount: Int
        /// 纯 Base64（不含 `data:` 前缀）。
        var encoded: String
    }

    /// 一次转换的结果。`NSImage` 不是 `Sendable`，用盒子带过并发边界。
    private struct Converted: @unchecked Sendable {
        let data: Data
        let preview: NSImage
        let width: Int
        let height: Int
    }

    private struct ConvertFailure: Error {
        let message: String
    }

    /// 把非 `Sendable` 的 `CGImage` 带过并发边界。只读、不可变，安全。
    private struct ImageBox: @unchecked Sendable {
        let image: CGImage
    }

    // MARK: - 状态

    var tab: Tab = .convert

    private(set) var source: Source?

    var targetFormat: TargetFormat = .jpeg { didSet { guard targetFormat != oldValue else { return }; scheduleConversion() } }
    var quality: Double = 0.82 { didSet { guard quality != oldValue else { return }; scheduleConversion() } }
    var palette: Palette = .original { didSet { guard palette != oldValue else { return }; scheduleConversion() } }
    var maxEdge: MaxEdge = .none { didSet { guard maxEdge != oldValue else { return }; scheduleConversion() } }
    var background: Background = .white { didSet { guard background != oldValue else { return }; scheduleConversion() } }

    private(set) var outputData: Data?
    /// 输出结果解码回来：用户要看的正是**输出图**，不是原图 ——
    /// 缩放有没有生效、画质掉了多少，只有在输出上才看得出来。
    private(set) var outputPreview: NSImage?
    private(set) var outputPixels: (width: Int, height: Int)?
    private(set) var isConverting = false
    private(set) var conversionError: String?

    /// 用户显式选过的输出目录。nil 表示跟着源文件走。
    private(set) var outputDirectory: URL?

    // Base64 图片：解码（文本 → 图）
    var base64Direction: Base64Direction = .decode
    var base64Text = "" { didSet { scheduleBase64Decode() } }
    private(set) var decoded: Base64Image.Loaded?
    private(set) var base64Error: String?
    private(set) var isDecodingBase64 = false

    // Base64 图片：编码（图 → 文本）
    var base64IncludesDataPrefix = false
    private(set) var base64Source: Base64Source?
    private(set) var base64EncodeError: String?

    /// 二维码子工具（生成 / 识别）的状态与动作。
    let qr: QRCodeController

    /// 最近一次操作的回执（保存成功、已复制等），2 秒后自动消失。
    private(set) var notice: String?

    private var conversionTask: Task<Void, Never>?
    private var decodeTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?

    private static let lastDirectoryKey = "MacTools.imageTools.lastDirectory"
    private static let outputDirectoryKey = "MacTools.imageTools.outputDirectory"

    init() {
        self.qr = QRCodeController()
        if let path = UserDefaults.standard.string(forKey: Self.outputDirectoryKey) {
            outputDirectory = URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    // MARK: - 派生

    var hasSource: Bool { source != nil }

    /// 源文件的格式。只有 PNG / JPEG 能"原地替换" ——
    /// HEIC、WebP 之类换格式后扩展名就和内容对不上了。
    var sourceFormat: TargetFormat? {
        guard let source else { return nil }
        switch source.sourceURL.pathExtension.lowercased() {
        case "png": return .png
        case "jpg", "jpeg": return .jpeg
        default: return nil
        }
    }

    /// 输出文件名（不含目录）。
    var outputFileName: String {
        guard let source else { return "image.\(targetFormat.fileExtension)" }
        return "\(source.baseName).\(targetFormat.fileExtension)"
    }

    var outputByteCount: Int? { outputData?.count }

    /// 图片 → Base64 的最终文本（按是否带 `data:` 前缀组装）。
    var base64OutputText: String {
        guard let source = base64Source else { return "" }
        return base64IncludesDataPrefix
            ? "data:\(source.mimeType);base64,\(source.encoded)"
            : source.encoded
    }

    /// 能不能替换源文件：格式必须与原文件一致，否则写回去就是
    /// "扩展名叫 .png、内容是 JPEG"的文件 —— 别的软件打不开。
    var canReplaceSource: Bool {
        guard outputData != nil, let sourceFormat else { return false }
        return sourceFormat == targetFormat
    }

    /// 相对于源文件的体积变化（百分比，负数表示变小）。
    var savingPercent: Int? {
        guard let source, source.byteCount > 0, let bytes = outputByteCount else { return nil }
        return Int((Double(bytes) / Double(source.byteCount) - 1) * 100)
    }

    /// 体积变化的文案。
    ///
    /// 不用"节省 0%"：PNG 无损重编码本来就常常只差千分之几，
    /// 一个 0% 读起来像是"没生效"，而实际上它只是没有多少余量可省。
    var savingLabel: String? {
        guard let percent = savingPercent else { return nil }
        if percent > 0 { return "比原图大 \(percent)%" }
        if percent == 0 { return "体积基本不变" }
        return "节省 \(-percent)%"
    }

    /// PNG 无损重编码、又没开减色、体积也没怎么降 —— 这条路走到头了，
    /// 该提示用户换「256 色」或切 JPEG，而不是让他对着 0% 发愣。
    var shouldSuggestLossyCompression: Bool {
        guard targetFormat == .png, palette == .original else { return false }
        guard let percent = savingPercent else { return false }
        return percent > -3
    }

    /// 输出目录：用户选过的优先，否则落在源文件旁边。
    var effectiveDirectory: URL? {
        outputDirectory ?? source?.sourceURL.deletingLastPathComponent()
    }

    var statusText: String {
        if let notice { return notice }

        switch tab {
        case .base64:
            if base64Direction == .encode {
                if let base64EncodeError { return base64EncodeError }
                guard let source = base64Source else {
                    return "拖入或选择图片，转为 Base64（图片上限 1 MB）"
                }
                return "已转换 · \(source.fileName) · "
                    + "\(Self.sizeText(source.byteCount)) → \(source.encoded.count) 字符"
            }
            if let base64Error { return base64Error }
            guard let decoded else { return "粘贴 Base64 后自动还原（输入文本上限 1 MB）" }
            return "已还原 · \(decoded.pixelWidth)×\(decoded.pixelHeight) · "
                + "\(decoded.formatName) · \(Self.sizeText(decoded.byteCount))"

        case .qr:
            return qr.statusText

        case .convert:
            guard let source else { return "拖入图片，或点击选择文件" }
            if let conversionError { return conversionError }
            guard let bytes = outputByteCount else {
                return isConverting ? "正在转换…" : source.fileName
            }
            let pixels = outputPixels.map { "\($0.width)×\($0.height) · " } ?? ""
            let saving = savingLabel.map { " · \($0)" } ?? ""
            return "\(pixels)\(Self.sizeText(source.byteCount)) → \(Self.sizeText(bytes))\(saving)"
        }
    }

    var isError: Bool {
        switch tab {
        case .base64:
            return base64Direction == .encode ? base64EncodeError != nil : base64Error != nil
        case .qr:
            return qr.isError
        case .convert:
            return conversionError != nil
        }
    }

    static func sizeText(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        return String(format: "%.2f MB", kb / 1024)
    }

    // MARK: - 加载

    /// 返回失败原因（给窗口内联提示用），成功返回 nil。
    ///
    /// `switchTab` 只在"替换源文件之后重新读回"时为 false —— 那种情况下
    /// 用户还停在这一页，把他弹回去是没道理的。
    @discardableResult
    func load(url: URL, switchTab: Bool = true) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return "读不出这张图：\(url.lastPathComponent)"
        }

        let typeIdentifier = CGImageSourceGetType(source) as String?
        let formatName = typeIdentifier
            .flatMap { UTType($0)?.preferredFilenameExtension?.uppercased() } ?? "IMG"
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attributes?[.size] as? NSNumber)?.intValue ?? 0

        self.source = Source(
            image: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)),
            cgImage: cgImage,
            fileName: url.lastPathComponent,
            formatName: formatName,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            byteCount: bytes,
            baseName: url.deletingPathExtension().lastPathComponent,
            sourceURL: url
        )

        conversionError = nil
        outputData = nil
        outputPreview = nil
        outputPixels = nil

        if switchTab { tab = .convert }

        // 输出格式跟随源格式：拖进一张 PNG 就想压它，不该先被改成 JPEG。
        // 非 PNG / JPEG（HEIC、GIF、WebP）落成 JPEG —— 这几种没有无损选项，
        // 而 JPEG 是兼容性和体积的平衡点。
        let inferred: TargetFormat = switch url.pathExtension.lowercased() {
        case "png": .png
        default: .jpeg
        }
        if targetFormat != inferred { targetFormat = inferred }

        scheduleConversion()
        return nil
    }

    /// 空态虚线框点击 / 「换一张」。
    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = Self.lastDirectory
        panel.prompt = "打开"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        Self.lastDirectory = url.deletingLastPathComponent()
        if let failure = load(url: url) {
            conversionError = failure
        }
    }

    // MARK: - 转换

    private func scheduleConversion() {
        guard let source else {
            outputData = nil
            outputPreview = nil
            outputPixels = nil
            conversionError = nil
            isConverting = false
            return
        }

        conversionTask?.cancel()
        isConverting = true

        let format = targetFormat
        let quality = quality
        let palette = palette
        let maxEdge = maxEdge.rawValue
        let background = background
        // `CGImage` 不可变、读操作线程安全，但没有标 `Sendable`。
        // 用一个显式盒子把它带进后台队列，比"干脆在主线程编码"好：
        // 4000×3000 的图编一次 JPEG 要几十毫秒，滑杆拖动时会明显掉帧。
        let box = ImageBox(image: source.cgImage)

        // 拖滑杆时每帧都会触发：150ms 防抖 + 放到后台队列。
        conversionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }

            let result = await Task.detached(priority: .userInitiated) {
                Self.convert(
                    box.image,
                    as: format,
                    quality: quality,
                    maxEdge: maxEdge,
                    palette: palette,
                    background: background
                )
            }.value

            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.isConverting = false
            switch result {
            case .success(let output):
                self.outputData = output.data
                self.outputPreview = output.preview
                self.outputPixels = (output.width, output.height)
                self.conversionError = nil
            case .failure(let failure):
                self.outputData = nil
                self.outputPreview = nil
                self.outputPixels = nil
                self.conversionError = "转换失败：\(failure.message)"
            }
        }
    }

    /// 缩放 → 减色 / 编码。顺序不能反：先缩再编码，
    /// 让编码器处理更少的像素；反过来的话缩放还得再解一次码。
    nonisolated private static func convert(
        _ image: CGImage,
        as format: TargetFormat,
        quality: Double,
        maxEdge: Int,
        palette: Palette,
        background: Background
    ) -> Result<Converted, ConvertFailure> {
        var working = image

        if maxEdge > 0 {
            guard let scaled = downscale(image, maxEdge: maxEdge) else {
                return .failure(ConvertFailure(message: "缩放到 \(maxEdge)px 时内存不足"))
            }
            working = scaled
        }

        // 减色只对 PNG 有意义：JPEG 本身就是有损压缩，再叠一层调色板只会更糊。
        // 走自写的索引色编码器 —— CoreGraphics 的 indexed 路径不可用（见该文件注释）。
        if format == .png, palette != .original {
            guard let data = IndexedPNGEncoder.encode(working, colors: palette.rawValue),
                  let preview = NSImage(data: data) else {
                return .failure(ConvertFailure(message: "减色编码失败，这张图可能带不支持的色彩空间"))
            }
            return .success(Converted(
                data: data,
                preview: preview,
                width: working.width,
                height: working.height
            ))
        }

        guard let data = encode(working, as: format, quality: quality, background: background) else {
            return .failure(ConvertFailure(message: "这张图可能带不支持的色彩空间"))
        }
        guard let preview = NSImage(data: data) else {
            return .failure(ConvertFailure(message: "编码结果无法解析"))
        }
        return .success(Converted(
            data: data,
            preview: preview,
            width: working.width,
            height: working.height
        ))
    }

    nonisolated private static func encode(
        _ image: CGImage,
        as format: TargetFormat,
        quality: Double,
        background: Background
    ) -> Data? {
        var working = image
        if format == .jpeg {
            // JPEG 没有 alpha 通道：先把透明区铺成不透明底色，否则会变黑。
            guard let flattened = flatten(image, background: background) else { return nil }
            working = flattened
        }

        // 用 ImageIO 而不是 NSBitmapImageRep：前者线程安全、质量参数明确，
        // 后者要先建 AppKit 对象再编码，用在后台队列里没必要。
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            format.utType.identifier as CFString,
            1,
            nil
        ) else { return nil }

        var properties: [CFString: Any] = [:]
        if format == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = quality
        }
        CGImageDestinationAddImage(destination, working, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    nonisolated private static func flatten(_ image: CGImage, background: Background) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }

        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(background == .black ? CGColor(gray: 0, alpha: 1) : CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }

    /// 等比缩到长边不超过 `maxEdge`。已经够小就原样返回。
    nonisolated private static func downscale(_ image: CGImage, maxEdge: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > maxEdge else { return image }

        let scale = CGFloat(maxEdge) / CGFloat(longest)
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: - 输出

    private func setOutputDirectory(_ url: URL?) {
        outputDirectory = url
        UserDefaults.standard.set(url?.path, forKey: Self.outputDirectoryKey)
    }

    func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = effectiveDirectory
        panel.message = "转换后的图片保存到这个目录"
        panel.prompt = "选择"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        setOutputDirectory(url)
    }

    /// 把输出目录恢复成"跟着源文件走"。
    func followSourceDirectory() {
        setOutputDirectory(nil)
        flash("输出目录跟随源文件")
    }

    /// 写进输出目录。文件名保持原名、只换扩展名。
    ///
    /// **绝不覆盖任何已有文件**：目标已存在就退到 `shot-2.jpg`、`shot-3.jpg`……
    /// 这条规则在同格式转换（png → png）时也是必需的 —— 那时目标正是源文件本身，
    /// 一键保存把原图覆盖掉是不可接受的。撞名不弹窗问，因为这条路径的意义就是
    /// 不打断地存下去；最终的落点写在状态行里。
    func save() {
        guard let data = outputData, let source, let directory = effectiveDirectory else { return }
        guard let url = Self.availableURL(
            in: directory,
            baseName: source.baseName,
            fileExtension: targetFormat.fileExtension
        ) else {
            conversionError = "保存失败：\(directory.lastPathComponent) 里同名文件太多"
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            flash("已保存 \(url.lastPathComponent) · \(Self.sizeText(data.count))")
        } catch {
            conversionError = "保存失败：\(error.localizedDescription)"
        }
    }

    /// 「另存为…」：改文件名 / 换位置时用。存完把输出目录跟过去，
    /// 否则下次点「保存」又回到旧目录，用户会觉得刚才那次白指了路。
    func saveAs() {
        guard let data = outputData else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [targetFormat.utType]
        panel.nameFieldStringValue = outputFileName
        panel.directoryURL = effectiveDirectory
        panel.prompt = "保存"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            setOutputDirectory(url.deletingLastPathComponent())
            Self.lastDirectory = url.deletingLastPathComponent()
            flash("已保存到 \(url.lastPathComponent)")
        } catch {
            conversionError = "保存失败：\(error.localizedDescription)"
        }
    }

    /// 覆盖源文件。**先确认、再备份、最后原子写入**，三件事都不能省：
    /// 确认是因为不可撤销，备份是给用户留后悔药，原子写入保证写一半失败时原图还在。
    func replaceSource() {
        guard let data = outputData, let source, canReplaceSource else { return }
        let url = source.sourceURL
        let backup = url.deletingLastPathComponent()
            .appendingPathComponent("\(source.baseName).orig.\(url.pathExtension)")

        let alert = NSAlert()
        alert.messageText = "用转换后的图片替换源文件？"
        alert.informativeText = """
            \(source.fileName)
            \(Self.sizeText(source.byteCount)) → \(Self.sizeText(data.count))

            原文件会先备份为「\(backup.lastPathComponent)」（已存在则不覆盖备份）。
            """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "替换")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            if !FileManager.default.fileExists(atPath: backup.path) {
                try FileManager.default.copyItem(at: url, to: backup)
            }
            try data.write(to: url, options: .atomic)
            // 重新读回：体积、尺寸、格式都可能变了，不重新加载的话
            // 右栏还挂着旧数字，用户会以为没生效。
            load(url: url, switchTab: false)
            flash("已替换 \(url.lastPathComponent) · \(Self.sizeText(data.count))")
        } catch {
            conversionError = "替换失败：\(error.localizedDescription)"
        }
    }

    /// 逐级找第一个空位。上限 99，跟 Finder「保持两者」的直觉一致，也不会真的转 99 次。
    nonisolated private static func availableURL(
        in directory: URL,
        baseName: String,
        fileExtension: String
    ) -> URL? {
        for index in 1...99 {
            let name = index == 1 ? baseName : "\(baseName)-\(index)"
            let url = directory.appendingPathComponent("\(name).\(fileExtension)")
            if !FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// 复制的是**输出**图，不是原图：既然导出参数已经把图缩过、压过，
    /// 复制原图就等于无视了用户刚做的设置。
    func copyImage() {
        guard let data = outputData else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        // 粘贴板类型跟着输出格式走：`NSPasteboard.PasteboardType` 只给了 `.png` 常量，
        // JPEG 得从 `UTType` 转过来。
        pasteboard.setData(data, forType: NSPasteboard.PasteboardType(targetFormat.utType.identifier))
        flash("已复制图片")
    }

    func saveDecoded(as format: TargetFormat) {
        guard let decoded else { return }
        guard let data = Self.encode(decoded.cgImage, as: format, quality: 1, background: .white) else {
            base64Error = "转换失败"
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.utType]
        panel.nameFieldStringValue = "restored.\(format.fileExtension)"
        panel.directoryURL = Self.lastDirectory
        panel.prompt = "保存"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url)
            Self.lastDirectory = url.deletingLastPathComponent()
            flash("已保存到 \(url.lastPathComponent)")
        } catch {
            base64Error = "保存失败：\(error.localizedDescription)"
        }
    }

    func copyDecodedImage() {
        guard let decoded else { return }
        guard let png = Self.encode(decoded.cgImage, as: .png, quality: 1, background: .white) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        flash("已复制图片")
    }

    func pasteBase64FromClipboard() {
        guard let string = NSPasteboard.general.string(forType: .string), !string.isEmpty else {
            base64Error = "剪贴板里没有文本"
            return
        }
        base64Text = string
    }

    // MARK: - 图片 → Base64

    /// 载入图片并转成 Base64。失败时返回原因，同时在状态行报出来。
    @discardableResult
    func loadBase64Source(url: URL) -> String? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        guard fileSize <= Base64Image.maxImageBytes else {
            base64Source = nil
            base64EncodeError = "图片超过 1 MB 上限（当前 \(Self.sizeText(fileSize))），没有转换"
            return base64EncodeError
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            base64Source = nil
            base64EncodeError = "读不出这张图：\(url.lastPathComponent)"
            return base64EncodeError
        }
        guard data.count <= Base64Image.maxImageBytes else {
            base64Source = nil
            base64EncodeError = "图片超过 1 MB 上限（当前 \(Self.sizeText(data.count))），没有转换"
            return base64EncodeError
        }

        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            base64Source = nil
            base64EncodeError = "读不出这张图：\(url.lastPathComponent)"
            return base64EncodeError
        }

        let typeIdentifier = CGImageSourceGetType(imageSource) as String?
        let utType = typeIdentifier.flatMap { UTType($0) }
        let formatName = utType?.preferredFilenameExtension?.uppercased() ?? "IMG"
        let mimeType = utType?.preferredMIMEType ?? "image/\(formatName.lowercased())"

        base64Source = Base64Source(
            image: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)),
            cgImage: cgImage,
            fileName: url.lastPathComponent,
            formatName: formatName,
            mimeType: mimeType,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            byteCount: data.count,
            encoded: data.base64EncodedString()
        )
        base64EncodeError = nil
        return nil
    }

    func chooseBase64Image() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = Self.lastDirectory
        panel.prompt = "打开"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        Self.lastDirectory = url.deletingLastPathComponent()
        loadBase64Source(url: url)
    }

    func clearBase64Source() {
        base64Source = nil
        base64EncodeError = nil
    }

    func copyBase64Output() {
        guard base64Source != nil else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(base64OutputText, forType: .string)
        flash(base64IncludesDataPrefix ? "已复制 Base64（带 data: 前缀）" : "已复制 Base64")
    }

    // MARK: - 拖拽

    /// 拖进来的文件。非图片**不加载、不弹 alert**，只在状态行内联提示 ——
    /// 拖拽本来就是个流畅动作，一个模态框会把节奏打断。
    func handleDrop(url: URL) {
        let type = UTType(filenameExtension: url.pathExtension.lowercased())
        guard type?.conforms(to: .image) == true else {
            flash("只支持图片文件（PNG / JPEG / GIF / HEIC / WebP）")
            return
        }
        // 拖到哪一页就喂给哪一页：图片工具的三个子工具都吃图片，
        // 统一跳回「转换 / 压缩」会让人莫名其妙。
        switch tab {
        case .convert:
            if let failure = load(url: url) {
                conversionError = failure
            }
        case .base64:
            base64Direction = .encode
            loadBase64Source(url: url)
        case .qr:
            qr.mode = .recognize
            qr.load(url: url)
        }
    }

    // MARK: - Base64 解码

    private func scheduleBase64Decode() {
        decodeTask?.cancel()
        let text = base64Text

        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            decoded = nil
            base64Error = nil
            isDecodingBase64 = false
            return
        }
        isDecodingBase64 = true

        // 手打 / 大段粘贴都会连续触发；1MB 文本每次全量解码会把输入拖住。
        decodeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            do {
                let loaded = try Base64Image.decode(text)
                guard !Task.isCancelled else { return }
                self.decoded = loaded
                self.base64Error = nil
            } catch {
                guard !Task.isCancelled else { return }
                self.decoded = nil
                self.base64Error = (error as? LocalizedError)?.errorDescription ?? "解码失败"
            }
            self.isDecodingBase64 = false
        }
    }

    // MARK: - 杂项

    private func flash(_ message: String) {
        notice = message
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(2000))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    static var lastDirectory: URL? {
        get {
            guard let path = UserDefaults.standard.string(forKey: lastDirectoryKey) else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        set {
            UserDefaults.standard.set(newValue?.path, forKey: lastDirectoryKey)
        }
    }
}
