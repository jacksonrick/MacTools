import SwiftUI

/// JSON 工作台窗口的内容：左原文、右结果，顶部切输出形态。
///
/// 为什么是窗口而不是浮层：这个工具的用法是「贴一段、来回核对、改一遍再看」，
/// 期间还要切到浏览器 / 终端去对照字段。浮层的「失焦即收」会在第一次切窗口时
/// 把正在比对的两栏一起收走，这功能就没法用了。
struct JSONWorkbenchView: View {
    let controller: JSONController

    var body: some View {
        WorkbenchShell(
            status: controller.statusText,
            tone: controller.statusIsError ? .warning : .normal,
            hint: hint
        ) {
            toolbar
        } content: {
            HSplitView {
                inputPane
                    .frame(minWidth: 280)
                    .padding(.leading, 16)
                    .padding(.trailing, 12)
                    .padding(.vertical, 12)

                outputPane
                    .frame(minWidth: 320)
                    // 左右各留一点：分栏线是可拖的，右栏标题如果贴着线会像是左栏的一部分。
                    .padding(.leading, 12)
                    .padding(.trailing, 16)
                    .padding(.vertical, 12)
            }
        }
    }

    // MARK: - 顶部

    private var toolbar: some View {
        HStack(spacing: 10) {
            SegmentedControl(options: kindOptions, selection: kindBinding)

            // 固定宽度的「生成选项」槽位：不生成代码时留空。
            // 不这么做的话，切到「格式化」按钮会整体左移，点两下就会发现手指总差一格。
            Group {
                if controller.outputKind.needsTypeName {
                    HStack(spacing: 8) {
                        Text("类名")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        TextField("Root", text: rootNameBinding)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(width: 96)
                        if controller.outputKind == .java {
                            ToggleChip(title: "getter/setter", isOn: gettersBinding)
                        }
                    }
                }
            }
            .frame(width: 268, alignment: .leading)

            Spacer(minLength: 8)

            ToggleChip(title: "自动", isOn: autoRefreshBinding)

            // 粘贴 / 清空只放在左栏标题行：它们作用于左栏，放在工具栏会让「作用于谁」
            // 变得含糊，也和标题行那一对重复。
            ToolButton(title: "去除转义", symbol: "textformat.abc.smallcaps", enabled: !controller.source.isEmpty) {
                controller.unescapeInPlace()
            }
            ToolButton(title: "格式化", symbol: "wand.and.stars", prominent: true) {
                controller.formatNow()
            }
            ToolButton(title: "复制结果", symbol: "doc.on.doc", prominent: true, enabled: controller.canCopy) {
                controller.copyOutput()
            }
        }
    }

    private var kindOptions: [SegmentedControl<JSONController.OutputKind>.Option] {
        JSONController.OutputKind.allCases.map { .init(value: $0, title: $0.title) }
    }

    // MARK: - 左栏

    private var inputPane: some View {
        VStack(alignment: .leading, spacing: 6) {
            BlockHeader("原始 JSON", meta: controller.sourceSummary) {
                HStack(spacing: 6) {
                    ToolButton(title: "粘贴", symbol: "doc.on.clipboard") {
                        controller.pasteSource()
                    }
                    ToolButton(title: "清空", enabled: !controller.source.isEmpty) {
                        controller.clearSource()
                    }
                }
            }

            PlainTextEditor(
                text: sourceBinding,
                fontSize: 12.5,
                placeholder: "在这里粘贴 JSON"
            )
            .toolWell()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 右栏

    private var outputPane: some View {
        VStack(alignment: .leading, spacing: 6) {
            BlockHeader(outputTitle, meta: controller.outputSummary) {
                CopyIconButton {
                    controller.copyOutput()
                }
                .disabled(!controller.canCopy)
                .opacity(controller.canCopy ? 1 : 0.35)
            }

            ZStack {
                CodeTextView(
                    text: controller.displayText,
                    isEditable: false,
                    foldStates: controller.foldStates,
                    onChange: { _ in },
                    onRequestEdit: {},
                    onEscape: {},
                    onToggleFold: { controller.toggleFold(atDisplayLine: $0) }
                )
                .toolWell()

                if controller.output.isEmpty {
                    emptyState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var outputTitle: String {
        switch controller.outputKind {
        case .pretty: "格式化结果"
        case .minified: "压缩结果"
        case .java: "Java"
        case .python: "Python"
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "curlybraces")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)

            Text(controller.errorMessage == nil ? "左边贴一段 JSON" : "等一个合法的 JSON")
                .font(Typography.hint)
                .foregroundStyle(.secondary)

            Text("右栏按所选形态实时出结果，也能生成 Java / Python 类")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)

            if controller.source.isEmpty {
                ToolButton(title: "载入示例", symbol: "sparkles") {
                    controller.loadSample()
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 底部

    private var hint: String {
        switch controller.outputKind {
        case .pretty:
            "⌘↩ 重算 · 点行号折叠 · ⌘⇧U 去转义 · ⌘⇧C 复制"
        case .minified, .java, .python:
            "⌘↩ 重算 · ⌘⇧U 去转义 · ⌘⇧C 复制"
        }
    }

    // MARK: - 绑定

    private var sourceBinding: Binding<String> {
        Binding(
            get: { controller.source },
            set: { controller.updateSource($0) }
        )
    }

    private var kindBinding: Binding<JSONController.OutputKind> {
        Binding(
            get: { controller.outputKind },
            set: { controller.setOutputKind($0) }
        )
    }

    private var rootNameBinding: Binding<String> {
        Binding(
            get: { controller.rootName },
            set: { controller.rootName = $0 }
        )
    }

    private var gettersBinding: Binding<Bool> {
        Binding(
            get: { controller.javaGetters },
            set: { controller.javaGetters = $0 }
        )
    }

    private var autoRefreshBinding: Binding<Bool> {
        Binding(
            get: { controller.autoRefresh },
            set: { controller.autoRefresh = $0 }
        )
    }
}
