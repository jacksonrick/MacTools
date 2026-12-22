import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 图片工具窗口的内容：三页（转换 / 压缩 · Base64 图片 · 二维码）+ 窗口级拖拽。
///
/// 拖拽是**窗口级**的，拖到哪一页就喂给哪一页：转换页直接加载、Base64 图片页转 Base64、
/// 二维码页直接识别。
/// 空态不自动弹 `NSOpenPanel` —— 自动弹会挡住拖拽，而拖拽正是把它做成窗口的理由。
struct ImageToolsRootView: View {
    let controller: ImageToolsController

    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider().opacity(0.6)
            content
            footer
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // 必须显式给底色：`NSHostingView` 默认透明，靠的是窗口那层 `windowBackgroundColor`。
        // 少了这一层，一旦视图树被单独渲染（快照、截图、离屏合成）就只剩浅色文字浮在
        // 透明底上，看起来像整个界面塌了。SSH 的详情区也是这么做的。
        .background(Color(nsColor: .windowBackgroundColor))
        // `.dropDestination(for: URL.self)` 而不是 `.onDrop(of:)`：
        // 后者的 completion 是 @Sendable 的，要把 MainActor 上的 controller 带进去
        // 就得额外包一层盒子；前者直接在主线程回调，也没有 NSSecureCoding 的转换。
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            controller.handleDrop(url: url)
            return true
        } isTargeted: { targeted in
            isTargeted = targeted
        }
        .overlay {
            if isTargeted {
                dropHighlight
            }
        }
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 10) {
            TabStrip(items: tabItems, selection: Binding(
                get: { controller.tab },
                set: { controller.tab = $0 }
            ))
            Spacer(minLength: 0)
        }
        .frame(height: 26)
    }

    private var tabItems: [TabStrip<ImageToolsController.Tab>.Item] {
        // 窗口型没有 `router.handle(.command(...))` 那条路，所以不带 ⌘ 角标。
        ImageToolsController.Tab.allCases.map { .init(tab: $0, title: $0.title) }
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        switch controller.tab {
        case .convert: convertPane
        case .base64: base64Pane
        case .qr: QRCodePaneView(controller: controller.qr)
        }
    }

    // MARK: 转换 / 压缩

    private var convertPane: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                BlockHeader("预览", meta: previewMeta) {
                    if controller.hasSource {
                        HStack(spacing: 6) {
                            CopyIconButton {
                                controller.copyImage()
                            }
                            .disabled(controller.outputData == nil)
                            .opacity(controller.outputData == nil ? 0.4 : 1)
                            .help("复制转换后的图片")

                            ToolButton(title: "换一张", symbol: "photo.on.rectangle") {
                                controller.chooseFile()
                            }
                        }
                    }
                }

                previewArea
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            convertControls
                .frame(width: 292)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    /// 有输出就报输出的尺寸和体积 —— 缩放过之后，源尺寸已经不是答案了。
    private var previewMeta: String? {
        guard let source = controller.source else { return nil }
        if let pixels = controller.outputPixels, let bytes = controller.outputByteCount {
            return "\(pixels.width)×\(pixels.height) · \(ImageToolsController.sizeText(bytes))"
        }
        return "\(source.pixelWidth)×\(source.pixelHeight) · \(source.formatName) · "
            + ImageToolsController.sizeText(source.byteCount)
    }

    @ViewBuilder
    private var previewArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))

            // 显示的是**输出**图：缩放和画质损失只有在结果上才看得出来。
            if let preview = controller.outputPreview ?? controller.source?.image {
                Image(nsImage: preview)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(12)
            } else {
                emptyDropZone
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        // 文件名贴在图片左上角：这里才是"这张图叫什么"的语境。
        // 原来挂在页签右侧，既离图远，又和页签抢同一行。
        .overlay(alignment: .topLeading) {
            if controller.hasSource {
                fileNameBadge(badgeText)
                    .padding(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// `photo.png → photo.jpg`。同名同格式时不画箭头，省得读成"改了名"。
    private var badgeText: String {
        guard let source = controller.source else { return "" }
        let output = controller.outputFileName
        return output == source.fileName ? source.fileName : "\(source.fileName) → \(output)"
    }

    private func fileNameBadge(_ name: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: controller.isConverting ? "hourglass" : "photo")
                .font(.system(size: 9.5, weight: .semibold))
            Text(name)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var emptyDropZone: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
            Text("拖入图片，或点击选择")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text("PNG · JPEG · GIF · HEIC · WebP 均可读入")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { controller.chooseFile() }
    }

    private var convertControls: some View {
        VStack(alignment: .leading, spacing: 13) {
            controlGroup("输出格式") {
                SegmentedControl(
                    options: ImageToolsController.TargetFormat.allCases.map {
                        .init(value: $0, title: $0.title)
                    },
                    selection: Binding(
                        get: { controller.targetFormat },
                        set: { controller.targetFormat = $0 }
                    )
                )
            }

            // PNG 是无损的，"质量" 对它没有意义 —— 换成真正有效的旋钮：
            // 颜色数（减色）。JPEG 反过来，减色只会更糊，用质量滑杆。
            if controller.targetFormat == .jpeg {
                controlGroup("质量") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { controller.quality },
                                set: { controller.quality = $0 }
                            ),
                            in: 0.2...1.0
                        )
                        Text("\(Int((controller.quality * 100).rounded()))")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, alignment: .trailing)
                    }
                }

                controlGroup("透明背景") {
                    SegmentedControl(
                        options: ImageToolsController.Background.allCases.map {
                            .init(value: $0, title: $0.title)
                        },
                        selection: Binding(
                            get: { controller.background },
                            set: { controller.background = $0 }
                        )
                    )
                }
            } else {
                controlGroup("颜色数") {
                    SegmentedControl(
                        options: ImageToolsController.Palette.allCases.map {
                            .init(value: $0, title: $0.title)
                        },
                        selection: Binding(
                            get: { controller.palette },
                            set: { controller.palette = $0 }
                        )
                    )
                }
            }

            controlGroup("长边上限") {
                SegmentedControl(
                    options: ImageToolsController.MaxEdge.allCases.map {
                        .init(value: $0, title: $0.title)
                    },
                    selection: Binding(
                        get: { controller.maxEdge },
                        set: { controller.maxEdge = $0 }
                    )
                )
            }

            outputSummary

            Spacer(minLength: 0)

            directoryBlock

            HStack(spacing: 8) {
                ToolButton(title: "保存", symbol: "square.and.arrow.down", prominent: true) {
                    controller.save()
                }
                .disabled(controller.outputData == nil)

                ToolButton(title: "另存为…") {
                    controller.saveAs()
                }
                .disabled(controller.outputData == nil)
                .help("自选位置和文件名")

                ToolButton(title: "替换源文件", symbol: "arrow.triangle.2.circlepath") {
                    controller.replaceSource()
                }
                .disabled(!controller.canReplaceSource)
                .help(replaceHelp)
            }
        }
    }

    private var replaceHelp: String {
        if controller.sourceFormat == nil {
            return "源文件不是 PNG / JPEG，无法原地替换，请用「保存」"
        }
        if controller.targetFormat != controller.sourceFormat {
            return "输出格式与源文件不一致（会变成扩展名与内容不符的文件），请用「保存」"
        }
        return "覆盖源文件，原文件先备份为 .orig"
    }

    private var directoryBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("输出目录")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                ToolButton(
                    title: "源目录",
                    enabled: controller.outputDirectory != nil
                ) {
                    controller.followSourceDirectory()
                }
                .help("输出目录改回跟随源文件所在目录")
                ToolButton(title: "选择…") {
                    controller.chooseOutputDirectory()
                }
            }

            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                Text(directoryLabel)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(controller.effectiveDirectory?.path ?? "未选择")
            }

            Text("保存为 \(controller.outputFileName)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var directoryLabel: String {
        guard let url = controller.effectiveDirectory else { return "未选择（默认源文件所在目录）" }
        // 显示最后两级就够定位，整条路径会挤掉右边那一列。
        // 用 `.head` 截断不行：路径的尾部才是"在哪"，截掉尾部等于什么都没说。
        let components = url.pathComponents.filter { $0 != "/" }
        guard !components.isEmpty else { return "/" }
        let tail = components.suffix(2).joined(separator: "/")
        return components.count > 2 ? "…/\(tail)" : "/\(tail)"
    }

    private var outputSummary: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let source = controller.source {
                comparisonRow("旧", name: source.fileName, size: ImageToolsController.sizeText(source.byteCount))
                comparisonRow(
                    "新",
                    name: controller.outputFileName,
                    size: controller.outputByteCount.map(ImageToolsController.sizeText) ?? "…",
                    highlight: true
                )
                savingBar

                if controller.shouldSuggestLossyCompression {
                    Text("无损重编码几乎不减体积，可试「256 色」或换成 JPEG")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("加载图片后这里会显示体积变化")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        }
    }

    private func comparisonRow(_ label: String, name: String, size: String, highlight: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.tertiary)
                .frame(width: 14, alignment: .leading)
            Text(name)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Text(size)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(highlight ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
        }
    }

    /// 一根体积比例条：长度是输出体积相对原图的比例。
    /// 数字（-69%）说明结果，这根条说明"省下的量"有多大，一眼就能比。
    @ViewBuilder
    private var savingBar: some View {
        if let source = controller.source, source.byteCount > 0,
           let bytes = controller.outputByteCount {
            let ratio = min(1, max(0, Double(bytes) / Double(source.byteCount)))
            VStack(alignment: .leading, spacing: 4) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(ratio > 0.999 ? Color.orange : Color.accentColor)
                            .frame(width: max(2, geometry.size.width * ratio))
                    }
                }
                .frame(height: 4)

                if let percent = controller.savingPercent, let label = controller.savingLabel {
                    Text(label)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(percent > 0 ? Color.orange : Color.accentColor)
                }
            }
            .padding(.top, 2)
        }
    }

    private func controlGroup<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            content()
        }
    }

    // MARK: Base64 图片

    private var base64Pane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SegmentedControl(
                    options: ImageToolsController.Base64Direction.allCases.map {
                        .init(value: $0, title: $0.title)
                    },
                    selection: Binding(
                        get: { controller.base64Direction },
                        set: { controller.base64Direction = $0 }
                    )
                )
                Spacer(minLength: 8)
                Text(base64Hint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .frame(height: 26)

            if controller.base64Direction == .decode {
                base64DecodePane
            } else {
                base64EncodePane
            }
        }
    }

    private var base64Hint: String {
        controller.base64Direction == .decode
            ? "自动剥离 data: 前缀与换行 · 文本上限 1 MB"
            : "支持 PNG / JPEG / GIF / HEIC / WebP · 图片上限 1 MB"
    }

    private var base64DecodePane: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                BlockHeader(
                    "Base64",
                    meta: "\(ImageToolsController.sizeText(controller.base64Text.utf8.count)) / 上限 1 MB",
                    metaTint: controller.base64Text.utf8.count > Base64Image.maxTextBytes ? .red : nil
                ) {
                    HStack(spacing: 6) {
                        ToolButton(title: "粘贴", symbol: "doc.on.clipboard") {
                            controller.pasteBase64FromClipboard()
                        }
                        ToolButton(title: "清空") {
                            controller.base64Text = ""
                        }
                    }
                }

                PlainTextEditor(
                    text: Binding(get: { controller.base64Text }, set: { controller.base64Text = $0 }),
                    fontSize: 10.5,
                    placeholder: "粘贴 Base64（可带 data: 前缀、可含换行）",
                    autoFocus: true
                )
                .toolWell()
                .frame(maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            base64Preview
                .frame(width: 292)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var base64Preview: some View {
        VStack(alignment: .leading, spacing: 8) {
            BlockHeader("预览", meta: decodedMeta) {
                if controller.decoded != nil {
                    ToolButton(title: "复制图片", symbol: "doc.on.doc") {
                        controller.copyDecodedImage()
                    }
                }
            }

            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                if let decoded = controller.decoded {
                    Image(nsImage: decoded.image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .padding(12)
                } else {
                    Text(controller.isDecodingBase64 ? "解码中…" : "还原后的图片会显示在这里")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        controller.base64Error == nil ? Color.primary.opacity(0.08) : Color.red.opacity(0.35),
                        lineWidth: 1
                    )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 8) {
                ToolButton(title: "存为 PNG", prominent: true) {
                    controller.saveDecoded(as: .png)
                }
                ToolButton(title: "存为 JPEG") {
                    controller.saveDecoded(as: .jpeg)
                }
            }
            .disabled(controller.decoded == nil)
        }
    }

    private var decodedMeta: String? {
        guard let decoded = controller.decoded else { return nil }
        return "\(decoded.pixelWidth)×\(decoded.pixelHeight) · \(decoded.formatName) · \(ImageToolsController.sizeText(decoded.byteCount))"
    }

    // MARK: 图片 → Base64

    private var base64EncodePane: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                BlockHeader("图片") {
                    HStack(spacing: 6) {
                        ToolButton(title: "选择图片", symbol: "photo.on.rectangle") {
                            controller.chooseBase64Image()
                        }
                        ToolButton(title: "清空", enabled: controller.base64Source != nil) {
                            controller.clearBase64Source()
                        }
                    }
                }

                base64SourcePreview

                if let error = controller.base64EncodeError {
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.red.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 292)
            .frame(maxHeight: .infinity, alignment: .top)

            base64Output
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var base64SourceMeta: String? {
        guard let source = controller.base64Source else { return nil }
        return "\(source.pixelWidth)×\(source.pixelHeight) · \(source.formatName) · \(ImageToolsController.sizeText(source.byteCount))"
    }

    private var base64SourcePreview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))

            if let source = controller.base64Source {
                Image(nsImage: source.image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(12)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("拖入图片，或点击选择")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("图片文件上限 1 MB")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { controller.chooseBase64Image() }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    controller.base64EncodeError == nil ? Color.primary.opacity(0.08) : Color.red.opacity(0.35),
                    lineWidth: 1
                )
        }
        .overlay(alignment: .topLeading) {
            if let source = controller.base64Source {
                fileNameBadge(source.fileName)
                    .padding(10)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let meta = base64SourceMeta {
                cornerBadge(meta)
                    .padding(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 贴在预览右下角的规格胶囊（尺寸 · 格式 · 体积）。
    private func cornerBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
            .fixedSize(horizontal: true, vertical: false)
    }

    private var base64Output: some View {
        VStack(alignment: .leading, spacing: 8) {
            BlockHeader("Base64", meta: base64OutputMeta)

            ZStack(alignment: .topLeading) {
                ReadOnlyTextView(text: controller.base64OutputText, isError: false)

                if controller.base64Source == nil {
                    Text("选择或拖入图片后，Base64 文本会显示在这里")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolWell(tint: controller.base64EncodeError != nil
                ? Color.red.opacity(0.45)
                : Color.primary.opacity(0.08))

            HStack(spacing: 8) {
                ToggleChip(title: "带 data: 前缀", isOn: Binding(
                    get: { controller.base64IncludesDataPrefix },
                    set: { controller.base64IncludesDataPrefix = $0 }
                ))
                Spacer(minLength: 0)
                ToolButton(
                    title: "复制 Base64",
                    symbol: "doc.on.doc",
                    prominent: true,
                    enabled: controller.base64Source != nil
                ) {
                    controller.copyBase64Output()
                }
            }
        }
    }

    private var base64OutputMeta: String? {
        guard let source = controller.base64Source else { return nil }
        return "\(ImageToolsController.sizeText(source.byteCount)) → \(controller.base64OutputText.count) 字符"
    }

    // MARK: - 底部

    private var footer: some View {
        HStack(spacing: 6) {
            Text(controller.statusText)
                .font(.system(size: 11))
                .foregroundStyle(controller.isError ? AnyShapeStyle(Color.red.opacity(0.9)) : AnyShapeStyle(.secondary))
                .lineLimit(1)

            Spacer(minLength: 8)

            Text(footerTrailing)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .frame(height: 18)
    }

    private var footerTrailing: String {
        switch controller.tab {
        case .convert: "格式 · 尺寸 · 质量"
        case .base64: "Base64 ⇄ 图片 · 上限 1 MB"
        case .qr: "文字 → 二维码 · 图片 → 文字"
        }
    }

    // MARK: - 拖拽高亮

    private var dropHighlight: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
            }
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(Color.accentColor)
                    Text("松手即可加载")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .allowsHitTesting(false)
            .padding(8)
    }
}
