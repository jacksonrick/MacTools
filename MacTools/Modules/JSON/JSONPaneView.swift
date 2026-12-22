import SwiftUI

/// JSON 开发工具的二级内容：左原文、右结果（二级标签在外层工具栏，这里只管两栏）。
///
/// 原来的窗口外壳（`WorkbenchShell`）与顶部工具栏都上交给开发工具窗口；
/// 这里只保留「原始 JSON 输入 + 结果输出」以及 JSON 自己的选项按钮。
struct JSONPaneView: View {
    let controller: JSONController

    var body: some View {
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

    // MARK: - 绑定

    private var sourceBinding: Binding<String> {
        Binding(
            get: { controller.source },
            set: { controller.updateSource($0) }
        )
    }
}

/// JSON 页的选项与动作，放在开发工具窗口二级标签行的右侧。
struct JSONPaneControls: View {
    let controller: JSONController

    var body: some View {
        HStack(spacing: 10) {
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
