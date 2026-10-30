import SwiftUI

/// JSON 格式化：结果区 + 一排操作按钮。
struct JSONModuleView: View {
    let controller: JSONController
    let router: HUDRouter

    var body: some View {
        ModuleCard(
            height: CardMetrics.listHeight,
            status: cardStatus,
            hint: cardHint,
            alert: controller.errorMessage != nil || controller.toast != nil
        ) {
            VStack(spacing: 10) {
                toolbar
                codeArea
            }
        }
    }

    // MARK: 按钮栏

    private var toolbar: some View {
        HStack(spacing: 8) {
            actionButton("格式化", symbol: "wand.and.stars", enabled: true) {
                controller.format(router: router)
            }
            actionButton("压缩", symbol: "arrow.down.right.and.arrow.up.left", enabled: !controller.formatted.isEmpty) {
                controller.minify(router: router)
            }
            actionButton("复制", symbol: "doc.on.doc", enabled: !controller.formatted.isEmpty) {
                controller.copyToPasteboard()
            }
            actionButton(
                controller.isAllCollapsed ? "展开" : "折叠",
                symbol: controller.isAllCollapsed ? "chevron.down.square" : "chevron.up.square",
                enabled: controller.canFold
            ) {
                controller.toggleFoldAll()
            }

            Spacer(minLength: 0)

            if controller.isEditing {
                actionButton("完成", symbol: "checkmark", enabled: true) {
                    controller.commitEdit()
                    router.requestFocus()
                }
            } else if !controller.formatted.isEmpty {
                actionButton("编辑", symbol: "pencil", enabled: true) {
                    controller.beginEditing()
                }
            }
        }
    }

    private func actionButton(
        _ title: String,
        symbol: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background {
                Capsule().fill(Color.primary.opacity(enabled ? 0.08 : 0.03))
            }
            .foregroundStyle(enabled ? Color.primary.opacity(0.85) : Color.secondary.opacity(0.5))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .focusable(false)
    }

    // MARK: 代码区

    @ViewBuilder
    private var codeArea: some View {
        if controller.formatted.isEmpty && !controller.isEditing {
            emptyState
        } else {
            CodeTextView(
                text: controller.displayText,
                isEditable: controller.isEditing,
                onChange: { controller.updateEditedText($0) },
                onRequestEdit: { controller.beginEditing() },
                onEscape: {
                    controller.commitEdit()
                    router.requestFocus()
                }
            )
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "curlybraces")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
            Text("粘贴 JSON 后按 ↩ 格式化")
                .font(Typography.hint)
                .foregroundStyle(.secondary)
            Text("自动去掉多余转义、2 空格缩进；⌘M 压缩，⌘K 折叠")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 状态

    private var cardStatus: String {
        if let error = controller.errorMessage { return error }
        if let toast = controller.toast { return toast }
        if controller.isEditing { return "编辑中 · ↩ 完成" }

        guard !controller.formatted.isEmpty else { return "等待输入" }

        let lineCount = controller.formatted.split(separator: "\n", omittingEmptySubsequences: false).count
        var parts = ["JSON", "\(lineCount) 行"]
        if controller.hiddenLineCount > 0 {
            parts.append("已折叠 \(controller.hiddenLineCount) 行")
        }
        return parts.joined(separator: " · ")
    }

    private var cardHint: String {
        if controller.isEditing {
            return "⌘A 全选 · Esc 退出编辑"
        }
        if controller.formatted.isEmpty {
            return "在输入框粘贴原文后按 ↩"
        }
        return "↩ 重新格式化 · ⌘M 压缩 · ⌘C 复制 · ⌘K 折叠 · 双击编辑"
    }
}
