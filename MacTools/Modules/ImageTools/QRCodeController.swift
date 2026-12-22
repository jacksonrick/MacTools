import AppKit
import ImageIO
import Observation
import UniformTypeIdentifiers

/// 图片工具里的「二维码」子工具：文字 → 二维码图片，以及从图片里识别二维码。
///
/// 两个方向共用一页，用 `mode` 切换：
/// - 生成：文字上限 1000 字符，边打边生成；可保存 PNG，也可直接复制成图片；
/// - 识别：支持剪贴板图片、拖入图片、选择图片文件，结果可逐条复制。
@Observable
@MainActor
final class QRCodeController {

    enum Mode: String, CaseIterable, Identifiable {
        case generate
        case recognize

        var id: String { rawValue }

        var title: String {
            switch self {
            case .generate: "生成二维码"
            case .recognize: "识别二维码"
            }
        }
    }

    struct Recognized: Identifiable {
        let id = UUID()
        let text: String
    }

    struct SourceImage {
        var image: NSImage
        var cgImage: CGImage
        var name: String
        var pixelWidth: Int
        var pixelHeight: Int
        /// 剪贴板来的图没有文件体积，记 0。
        var byteCount: Int
    }

    /// 把非 `Sendable` 的 `CGImage` 带过并发边界。只读、不可变，安全。
    private struct ImageBox: @unchecked Sendable {
        let image: CGImage
    }

    /// 文字上限：按字符计（`Character`），不是 UTF-8 字节。
    static let maxTextCount = 1000

    // MARK: - 状态

    var mode: Mode = .generate

    // 生成
    var text = "" { didSet { guard text != oldValue else { return }; scheduleGenerate() } }
    private(set) var qrImage: NSImage?
    private(set) var qrPNG: Data?
    private(set) var generateError: String?
    private(set) var isGenerating = false

    // 识别
    private(set) var source: SourceImage?
    private(set) var results: [Recognized] = []
    private(set) var recognizeError: String?
    private(set) var isRecognizing = false

    private(set) var notice: String?

    private var generateTask: Task<Void, Never>?
    private var recognizeTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?

    // MARK: - 派生状态

    var isOverTextLimit: Bool { text.count > Self.maxTextCount }

    var statusText: String {
        if let notice { return notice }

        switch mode {
        case .generate:
            if let generateError { return generateError }
            if text.isEmpty { return "输入文字后自动生成二维码（上限 \(Self.maxTextCount) 字符）" }
            if isGenerating { return "正在生成二维码…" }
            guard let qrPNG else { return "二维码生成中…" }
            return "已生成 · \(ImageToolsController.sizeText(qrPNG.count)) · 可保存图片或直接复制"

        case .recognize:
            if let recognizeError { return recognizeError }
            guard let source else { return "粘贴剪贴板图片、拖入图片，或点击选择文件" }
            if isRecognizing { return "正在识别 \(source.name)…" }
            if results.isEmpty { return "\(source.name) · 没有识别到二维码" }
            return "\(source.name) · 识别到 \(results.count) 个二维码"
        }
    }

    var isError: Bool {
        switch mode {
        case .generate: generateError != nil
        case .recognize: recognizeError != nil
        }
    }

    // MARK: - 生成

    private func scheduleGenerate() {
        generateTask?.cancel()
        let content = text

        guard !content.isEmpty else {
            qrImage = nil
            qrPNG = nil
            generateError = nil
            isGenerating = false
            return
        }

        let count = content.count
        guard count <= Self.maxTextCount else {
            qrImage = nil
            qrPNG = nil
            generateError = "超过 \(Self.maxTextCount) 字符上限（当前 \(count) 字符），没有生成"
            isGenerating = false
            return
        }

        generateError = nil
        isGenerating = true

        // 打字时每次输入都会触发：120ms 防抖 + 后台渲染，输入不卡。
        generateTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }

            let data = await Task.detached(priority: .userInitiated) {
                QRCodeCodec.renderPNG(text: content)
            }.value

            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.isGenerating = false

            guard let data, let image = NSImage(data: data) else {
                self.qrImage = nil
                self.qrPNG = nil
                self.generateError = "内容过长，二维码容纳不下（UTF-8 \(content.utf8.count) 字节）"
                return
            }
            self.qrPNG = data
            self.qrImage = image
            self.generateError = nil
        }
    }

    func pasteTextFromClipboard() {
        guard let string = NSPasteboard.general.string(forType: .string), !string.isEmpty else {
            flash("剪贴板里没有文本")
            return
        }
        text = string
    }

    func saveQRImage() {
        guard let png = qrPNG else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "qrcode.png"
        panel.directoryURL = ImageToolsController.lastDirectory
        panel.prompt = "保存"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try png.write(to: url, options: .atomic)
            ImageToolsController.lastDirectory = url.deletingLastPathComponent()
            flash("已保存到 \(url.lastPathComponent)")
        } catch {
            generateError = "保存失败：\(error.localizedDescription)"
        }
    }

    func copyQRImage() {
        guard let png = qrPNG else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        flash("已复制二维码图片")
    }

    // MARK: - 识别

    func pasteImageFromClipboard() {
        let pasteboard = NSPasteboard.general
        if let png = pasteboard.data(forType: .png),
           let imageSource = CGImageSourceCreateWithData(png as CFData, nil),
           let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) {
            setSource(cgImage: cgImage, name: "剪贴板图片", byteCount: png.count)
            return
        }
        if let image = NSImage(pasteboard: pasteboard),
           let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            setSource(cgImage: cgImage, name: "剪贴板图片", byteCount: 0)
            return
        }
        recognizeError = "剪贴板里没有图片"
    }

    func chooseRecognitionImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = ImageToolsController.lastDirectory
        panel.prompt = "打开"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        ImageToolsController.lastDirectory = url.deletingLastPathComponent()
        load(url: url)
    }

    func load(url: URL) {
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            source = nil
            results = []
            recognizeError = "读不出这张图：\(url.lastPathComponent)"
            return
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        setSource(cgImage: cgImage, name: url.lastPathComponent, byteCount: bytes)
    }

    func clearRecognitionSource() {
        recognizeTask?.cancel()
        source = nil
        results = []
        recognizeError = nil
        isRecognizing = false
    }

    func copyRecognized(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        flash("已复制识别内容")
    }

    private func setSource(cgImage: CGImage, name: String, byteCount: Int) {
        source = SourceImage(
            image: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)),
            cgImage: cgImage,
            name: name,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            byteCount: byteCount
        )
        results = []
        recognizeError = nil
        recognize()
    }

    private func recognize() {
        recognizeTask?.cancel()
        guard let source else {
            results = []
            recognizeError = nil
            isRecognizing = false
            return
        }

        isRecognizing = true
        let box = ImageBox(image: source.cgImage)

        recognizeTask = Task { @MainActor [weak self] in
            let texts = await Task.detached(priority: .userInitiated) {
                QRCodeCodec.detectQR(in: box.image)
            }.value

            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.isRecognizing = false
            self.results = texts.filter { !$0.isEmpty }.map { Recognized(text: $0) }
        }
    }

    // MARK: - 回执

    private func flash(_ message: String) {
        notice = message
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(2000))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}
