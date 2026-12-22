import SwiftUI

/// 页签条。
///
/// 两处共用：开发工具窗口的一级标签（`prominence: .primary`，带图标 + 更重的选中底色）
/// 与二级标签（默认样式，纯文字）。
/// 视觉必须统一，否则同一扇窗口里两行标签像两个人写的。
///
/// 角标只在**真的能按**的时候显示 —— 开发工具的一级 / 二级标签都不绑快捷键，
/// 这里保留 `badge` 只为图片工具等未来需要标 `⌘` 的地方。
struct TabStrip<Tab: Hashable>: View {

    enum Prominence {
        /// 二级标签 / 普通页签：轻量胶囊。
        case secondary
        /// 一级标签：字号大一号，带图标，选中项用更重的底色高亮（不加下划线）。
        case primary
    }

    struct Item: Identifiable {
        let tab: Tab
        let title: String
        /// 例如 `⌘1`。为空则不显示。
        var badge: String?
        /// 一级标签的图标；二级标签留空。
        var symbol: String?
        var id: Tab { tab }

        init(tab: Tab, title: String, badge: String? = nil, symbol: String? = nil) {
            self.tab = tab
            self.title = title
            self.badge = badge
            self.symbol = symbol
        }
    }

    let items: [Item]
    @Binding var selection: Tab
    var prominence: Prominence = .secondary

    init(items: [Item], selection: Binding<Tab>, prominence: Prominence = .secondary) {
        self.items = items
        self._selection = selection
        self.prominence = prominence
    }

    var body: some View {
        HStack(spacing: prominence == .primary ? 4 : 2) {
            ForEach(items) { item in
                button(for: item)
            }
        }
    }

    private func button(for item: Item) -> some View {
        let isOn = item.tab == selection
        let isPrimary = prominence == .primary
        return Button {
            selection = item.tab
        } label: {
            HStack(spacing: 5) {
                if isPrimary, let symbol = item.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .medium))
                }

                Text(item.title)
                    .font(.system(size: isPrimary ? 13 : 12, weight: isOn ? .semibold : .regular))

                // 角标**常显**，不只挂在选中项上：用户得先看见 `⌘2` 才知道有这条捷径，
                // 只在选中时露出等于把捷径藏起来了。对比度也跟着选中态走一档。
                if let badge = item.badge {
                    Text(badge)
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isOn ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                }
            }
            .padding(.horizontal, isPrimary ? 12 : 10)
            .padding(.vertical, isPrimary ? 5 : 4)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isOn ? Color.primary.opacity(isPrimary ? 0.14 : 0.1) : Color.clear)
            }
            .foregroundStyle(isOn ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}
