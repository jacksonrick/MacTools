import SwiftUI

/// 编解码工作台：顶部四页与方向，中间左输入右输出，底部状态行。
///
/// 与浮层版的差别不在功能，而在「留得住」：窗口可以一直开着，
/// 编好一段去浏览器里贴一下再回来，页签与输入都还在。
struct CodecWorkbenchView: View {
    let controller: CodecController

    var body: some View {
        WorkbenchShell(
            status: controller.statusText,
            tone: statusTone,
            hint: controller.hintText
        ) {
            toolbar
        } content: {
            VStack(spacing: 10) {
                pane
                if controller.tab != .jwt {
                    optionsRow
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var statusTone: WorkbenchTone {
        if controller.isError { return .warning }
        return controller.toast == nil ? .normal : .notice
    }

    // MARK: - 工具栏

    private var toolbar: some View {
        HStack(spacing: 10) {
            TabStrip(items: tabItems, selection: tabBinding)

            Spacer(minLength: 8)

            if controller.tab.isReversible {
                SegmentedControl(
                    options: [
                        .init(value: CodecController.Direction.encode, title: "编码"),
                        .init(value: CodecController.Direction.decode, title: "解码"),
                    ],
                    selection: directionBinding
                )

                ToolButton(title: "反转", symbol: "arrow.triangle.2.circlepath") {
                    controller.direction = controller.direction.toggled
                }
            }

            ToolButton(
                title: "复制结果",
                symbol: "doc.on.doc",
                prominent: true,
                enabled: controller.canCopy
            ) {
                controller.copyPrimaryResult()
            }
        }
    }

    private var tabItems: [TabStrip<CodecController.Tab>.Item] {
        CodecController.Tab.allCases.map {
            .init(tab: $0, title: $0.title, badge: $0.badge)
        }
    }

    // MARK: - 内容

    @ViewBuilder
    private var pane: some View {
        if controller.tab == .jwt {
            jwtPane
        } else {
            editorPane
        }
    }

    /// URL / Base64 / Unicode 共用两栏：左输入、右输出。
    private var editorPane: some View {
        HSplitView {
            inputColumn
                .frame(minWidth: 300)
                .padding(.trailing, 12)

            ResultBlock(
                title: "输出",
                meta: outputMeta,
                metaTint: controller.isError ? .red : nil,
                text: controller.output,
                placeholder: outputPlaceholder,
                isError: controller.isError,
                onCopy: { controller.copyPrimaryResult() }
            )
            .frame(minWidth: 300)
            .padding(.leading, 12)
        }
    }

    private var inputColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            BlockHeader("输入", meta: "\(controller.input.count) 字符") {
                HStack(spacing: 6) {
                    ToolButton(title: "粘贴", symbol: "doc.on.clipboard") {
                        controller.pasteFromClipboard()
                    }
                    ToolButton(title: "清空", enabled: controller.hasInput) {
                        controller.clearInput()
                    }
                }
            }

            PlainTextEditor(
                text: inputBinding,
                fontSize: 12.5,
                placeholder: inputPlaceholder
            )
            .toolWell()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var optionsRow: some View {
        switch controller.tab {
        case .url:
            HStack(spacing: 14) {
                ToggleChip(title: "按组件编码", isOn: Binding(
                    get: { controller.urlComponent },
                    set: { controller.urlComponent = $0 }
                ))
                ToggleChip(title: "空格转 +", isOn: Binding(
                    get: { controller.plusForSpace },
                    set: { controller.plusForSpace = $0 }
                ))
                Spacer(minLength: 0)
                Text(controller.urlComponent ? "组件：/ : ? & 会被转义" : "整串：保留 URL 结构符号")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
            .frame(height: 22)

        case .base64:
            HStack(spacing: 14) {
                Text("字母表")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                SegmentedControl(
                    options: [
                        .init(value: false, title: "标准"),
                        .init(value: true, title: "URL-safe"),
                    ],
                    selection: Binding(
                        get: { controller.base64URLSafe },
                        set: { controller.base64URLSafe = $0 }
                    )
                )
                ToggleChip(title: "每 76 字符换行", isOn: Binding(
                    get: { controller.base64Wrap },
                    set: { controller.base64Wrap = $0 }
                ))
                Spacer(minLength: 0)
                Text("解码自动容错")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
            .frame(height: 22)

        case .unicode:
            HStack(spacing: 12) {
                SegmentedControl(
                    options: CodecEngine.UnicodeStyle.allCases.map { .init(value: $0, title: $0.title) },
                    selection: Binding(
                        get: { controller.unicodeStyle },
                        set: { controller.unicodeStyle = $0 }
                    )
                )
                ToggleChip(title: "仅转非 ASCII", isOn: Binding(
                    get: { controller.unicodeOnlyNonASCII },
                    set: { controller.unicodeOnlyNonASCII = $0 }
                ))
                ToggleChip(title: "大写", isOn: Binding(
                    get: { controller.unicodeUppercase },
                    set: { controller.unicodeUppercase = $0 }
                ))
                ToggleChip(title: "emoji 用代理对", isOn: Binding(
                    get: { controller.unicodeSurrogatePairs },
                    set: { controller.unicodeSurrogatePairs = $0 }
                ))
                Spacer(minLength: 0)
            }
            .frame(height: 22)

        case .jwt:
            EmptyView()
        }
    }

    // MARK: - JWT

    private var jwtPane: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                BlockHeader("Token", meta: tokenMeta) {
                    HStack(spacing: 6) {
                        ToolButton(title: "粘贴", symbol: "doc.on.clipboard") {
                            controller.pasteFromClipboard()
                        }
                        ToolButton(title: "清空", enabled: controller.hasInput) {
                            controller.clearInput()
                        }
                    }
                }

                PlainTextEditor(
                    text: inputBinding,
                    fontSize: 10.5,
                    placeholder: inputPlaceholder
                )
                .toolWell()
                .frame(height: 76)
            }

            HSplitView {
                ResultBlock(
                    title: "Header",
                    meta: controller.jwt.map { "\($0.headerFieldCount) 字段" },
                    text: controller.jwt?.header ?? "",
                    placeholder: "第 1 段解码结果",
                    isError: controller.isError,
                    onCopy: {
                        controller.copy(controller.jwt?.header ?? "", label: "已复制 header")
                    }
                )
                .frame(minWidth: 300)
                .padding(.trailing, 12)

                ResultBlock(
                    title: "Payload",
                    meta: controller.jwt.map { "\($0.payloadFieldCount) 字段" },
                    text: controller.jwt?.payload ?? "",
                    placeholder: "第 2 段解码结果",
                    isError: controller.isError,
                    onCopy: {
                        controller.copy(controller.jwt?.payload ?? "", label: "已复制 payload")
                    }
                )
                .frame(minWidth: 300)
                .padding(.leading, 12)
            }
        }
    }

    private var tokenMeta: String {
        guard let jwt = controller.jwt else { return "3 段" }
        return "3 段 · 签名 \(jwt.signature.count) 字符"
    }

    // MARK: - 绑定

    private var tabBinding: Binding<CodecController.Tab> {
        Binding(get: { controller.tab }, set: { controller.tab = $0 })
    }

    private var directionBinding: Binding<CodecController.Direction> {
        Binding(get: { controller.direction }, set: { controller.direction = $0 })
    }

    private var inputBinding: Binding<String> {
        Binding(get: { controller.input }, set: { controller.input = $0 })
    }

    // MARK: - 文案

    private var inputPlaceholder: String {
        switch controller.tab {
        case .url:
            controller.direction == .encode
                ? "输入要编码的文本或 URL"
                : "粘贴 %E4%B8%AD%E6%96%87 这样的编码串"
        case .base64:
            controller.direction == .encode
                ? "输入文本"
                : "粘贴 Base64（可含换行、可缺 =、可带 data: 前缀）"
        case .unicode:
            controller.direction == .encode
                ? "输入中文、emoji 或任意文本"
                : "粘贴 \\u4E2D\\u6587 或 &#x4E2D;"
        case .jwt:
            "粘贴 JWT（可带 Bearer 前缀、可带引号）"
        }
    }

    private var outputPlaceholder: String {
        if controller.isError { return "" }
        if controller.input.isEmpty { return "转换结果实时出现在这里" }
        return "—"
    }

    private var outputMeta: String? {
        guard !controller.output.isEmpty else { return nil }
        return "\(controller.output.count) 字符"
    }
}
