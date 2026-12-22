import SwiftUI

/// 新增工具共用的控件底板。
///
/// 编解码 / 加解密 / 图片工具三处的按钮、分段控件、开关看起来必须是一套东西，
/// 否则同一个浮层里点两下就会发现圆角、字号、描边都不一样。
/// 这些样式原来散在 JSON 浮层自己的 `actionButton` 里，这里收成公共件。

// MARK: - 按钮

/// 小胶囊按钮。`prominent` 用于主操作（保存 / 复制结果）。
struct ToolButton: View {
    let title: String
    var symbol: String?
    var prominent: Bool = false
    var enabled: Bool = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 11.5, weight: prominent ? .semibold : .medium))
                    // 窄列里宁可截断也不要把「选择图片」折成竖排。
                    .lineLimit(1)
            }
            .padding(.horizontal, prominent ? 11 : 9)
            .padding(.vertical, 4.5)
            .background {
                Capsule().fill(fill)
            }
            .foregroundStyle(foreground)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .focusable(false)
        .opacity(enabled ? 1 : 0.55)
    }

    private var fill: Color {
        if prominent { return Color.accentColor.opacity(0.16) }
        return Color.primary.opacity(0.08)
    }

    private var foreground: Color {
        if prominent { return Color.accentColor }
        return Color.primary.opacity(0.85)
    }
}

/// 纯图标的复制按钮（摘要行、结果块标题行用）。
struct CopyIconButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
                .foregroundStyle(Color.secondary)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("复制")
    }
}

// MARK: - 分段控件

/// 分段控件（编码 / 解码、CBC / GCM、PNG / JPEG）。
///
/// 没用系统 `Picker(.segmented)`：它的高度与字号塞不进 430 高的卡片，
/// 而且外观不跟着 Liquid Glass 走。
struct SegmentedControl<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var enabled: Bool = true
        var id: Value { value }
    }

    let options: [Option]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                button(for: option)
            }
        }
        .padding(2)
        .background {
            Capsule().fill(Color.primary.opacity(0.06))
        }
    }

    private func button(for option: Option) -> some View {
        let isOn = option.value == selection
        return Button {
            guard option.enabled else { return }
            selection = option.value
        } label: {
            Text(option.title)
                .font(.system(size: 11, weight: isOn ? .semibold : .regular))
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background {
                    if isOn {
                        Capsule().fill(Color.primary.opacity(0.14))
                    }
                }
                .foregroundStyle(
                    option.enabled
                        ? (isOn ? Color.primary : Color.secondary)
                        : Color.secondary.opacity(0.45)
                )
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(option.enabled ? "" : "本次不支持")
    }
}

// MARK: - 开关

/// 文字开关（`⏻ 解码容错` 那种）。点整块都能切。
struct ToggleChip: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary.opacity(0.6))
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(isOn ? Color.primary.opacity(0.9) : Color.secondary)
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

// MARK: - 区块标题

/// 区块标题行：`标题 · 说明 ………… 右侧动作`。
struct BlockHeader<Trailing: View>: View {
    let title: String
    var meta: String?
    var metaTint: Color?
    @ViewBuilder var trailing: () -> Trailing

    init(
        _ title: String,
        meta: String? = nil,
        metaTint: Color? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.meta = meta
        self.metaTint = metaTint
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.85))

            if let meta, !meta.isEmpty {
                Text(meta)
                    .font(.system(size: 10))
                    .foregroundStyle(metaTint ?? Color.secondary.opacity(0.85))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            trailing()
        }
        // 不要写死 18：右侧的 `ToolButton` 实测 24pt 高，固定 18 会被所在分栏裁掉上下各 3pt
        //（表现为「粘贴 / 清空」胶囊顶部缺一块）。统一取 24 既容得下按钮，也让左右两栏的标题行等高。
        .frame(minHeight: 24)
    }
}

extension BlockHeader where Trailing == EmptyView {
    init(_ title: String, meta: String? = nil, metaTint: Color? = nil) {
        self.init(title, meta: meta, metaTint: metaTint) { EmptyView() }
    }
}

/// 带边框的输入 / 输出容器底板（编辑器往上叠）。
struct WellBorder: ViewModifier {
    var cornerRadius: CGFloat = 9
    var tint: Color = Color.primary.opacity(0.08)

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(tint, lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension View {
    func toolWell(cornerRadius: CGFloat = 9, tint: Color = Color.primary.opacity(0.08)) -> some View {
        modifier(WellBorder(cornerRadius: cornerRadius, tint: tint))
    }
}
