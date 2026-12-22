import AppKit
import SwiftUI

/// 图片工具里的「二维码」页：生成（文字 → 二维码图片）与识别（图片 → 文字）共用一页。
///
/// 生成侧边打边出图，不设「生成」按钮 —— 与本窗口「边改边转」的节奏一致。
struct QRCodePaneView: View {
    let controller: QRCodeController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SegmentedControl(
                    options: QRCodeController.Mode.allCases.map {
                        .init(value: $0, title: $0.title)
                    },
                    selection: Binding(
                        get: { controller.mode },
                        set: { controller.mode = $0 }
                    )
                )
                Spacer(minLength: 8)
                Text(modeHint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .frame(height: 26)

            switch controller.mode {
            case .generate:
                generatePane
            case .recognize:
                recognizePane
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var modeHint: String {
        switch controller.mode {
        case .generate:
            "文字上限 \(QRCodeController.maxTextCount) 字符 · 自动生成"
        case .recognize:
            "支持剪贴板图片 / 拖入图片 / 选择文件"
        }
    }

    // MARK: - 生成二维码

    private var generatePane: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                BlockHeader(
                    "文字",
                    meta: "\(controller.text.count) / \(QRCodeController.maxTextCount) 字符",
                    metaTint: controller.isOverTextLimit ? .red : nil
                ) {
                    HStack(spacing: 6) {
                        ToolButton(title: "粘贴", symbol: "doc.on.clipboard") {
                            controller.pasteTextFromClipboard()
                        }
                        ToolButton(title: "清空", enabled: !controller.text.isEmpty) {
                            controller.text = ""
                        }
                    }
                }

                PlainTextEditor(
                    text: Binding(get: { controller.text }, set: { controller.text = $0 }),
                    fontSize: 12,
                    placeholder: "输入要生成二维码的文字或链接（最多 1000 字符）",
                    autoFocus: true
                )
                .toolWell(tint: controller.generateError != nil
                    ? Color.red.opacity(0.45)
                    : Color.primary.opacity(0.08))
                .frame(maxHeight: .infinity)

                if let error = controller.generateError {
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.red.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 8) {
                BlockHeader("二维码", meta: qrMeta)

                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.04))

                    if let image = controller.qrImage {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .padding(14)
                    } else {
                        Text(controller.isGenerating ? "生成中…" : "输入文字后自动生成")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            controller.generateError == nil
                                ? Color.primary.opacity(0.08)
                                : Color.red.opacity(0.35),
                            lineWidth: 1
                        )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(spacing: 8) {
                    ToolButton(
                        title: "保存图片…",
                        symbol: "square.and.arrow.down",
                        prominent: true,
                        enabled: controller.qrPNG != nil
                    ) {
                        controller.saveQRImage()
                    }
                    ToolButton(
                        title: "复制图片",
                        symbol: "doc.on.doc",
                        enabled: controller.qrPNG != nil
                    ) {
                        controller.copyQRImage()
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(width: 292)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private var qrMeta: String? {
        guard let png = controller.qrPNG else { return nil }
        return "PNG · \(ImageToolsController.sizeText(png.count))"
    }

    // MARK: - 识别二维码

    private var recognizePane: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                BlockHeader("图片") {
                    HStack(spacing: 6) {
                        ToolButton(title: "粘贴图片", symbol: "doc.on.clipboard") {
                            controller.pasteImageFromClipboard()
                        }
                        ToolButton(title: "选择图片", symbol: "photo.on.rectangle") {
                            controller.chooseRecognitionImage()
                        }
                        ToolButton(title: "清空", enabled: controller.source != nil) {
                            controller.clearRecognitionSource()
                        }
                    }
                }

                recognizeSourcePreview

                if let error = controller.recognizeError {
                    Text(error)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.red.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 292)
            .frame(maxHeight: .infinity, alignment: .top)

            recognizeResult
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var sourceMeta: String? {
        guard let source = controller.source else { return nil }
        var parts = ["\(source.pixelWidth)×\(source.pixelHeight)"]
        if source.byteCount > 0 {
            parts.append(ImageToolsController.sizeText(source.byteCount))
        }
        return parts.joined(separator: " · ")
    }

    private var recognizeSourcePreview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))

            if let source = controller.source {
                Image(nsImage: source.image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(12)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("粘贴、拖入或选择二维码图片")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("支持 PNG · JPEG · 截图")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { controller.chooseRecognitionImage() }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    controller.recognizeError == nil
                        ? Color.primary.opacity(0.08)
                        : Color.red.opacity(0.35),
                    lineWidth: 1
                )
        }
        .overlay(alignment: .topLeading) {
            if let source = controller.source {
                fileNameBadge(source.name)
                    .padding(10)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let meta = sourceMeta {
                cornerBadge(meta)
                    .padding(10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 贴在预览右下角的规格胶囊（尺寸 · 体积）。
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

    private func fileNameBadge(_ name: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "photo")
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

    private var recognizeResult: some View {
        VStack(alignment: .leading, spacing: 8) {
            BlockHeader("识别结果", meta: resultMeta)

            if controller.results.isEmpty {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.035))
                    Text(emptyResultText)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if controller.results.count == 1, let only = controller.results.first {
                ResultBlock(
                    title: "内容",
                    meta: "\(only.text.count) 字符",
                    text: only.text,
                    placeholder: "",
                    onCopy: { controller.copyRecognized(only.text) }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(Array(controller.results.enumerated()), id: \.element.id) { index, item in
                            ResultBlock(
                                title: "二维码 \(index + 1)",
                                meta: "\(item.text.count) 字符",
                                text: item.text,
                                placeholder: "",
                                onCopy: { controller.copyRecognized(item.text) }
                            )
                            .frame(height: 130)
                        }
                    }
                    .padding(.bottom, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var resultMeta: String? {
        guard !controller.results.isEmpty else { return nil }
        return "\(controller.results.count) 个"
    }

    private var emptyResultText: String {
        if controller.recognizeError != nil { return "读取图片失败" }
        if controller.source == nil { return "识别到的文字会显示在这里" }
        if controller.isRecognizing { return "正在识别…" }
        return "没有识别到二维码"
    }
}
