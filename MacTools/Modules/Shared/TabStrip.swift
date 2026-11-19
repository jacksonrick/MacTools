import SwiftUI

/// 卡片内页签条（⌘1–4 角标）。
///
/// 三处共用：编解码 4 页、加解密 3 页、图片工具窗口 2 页。
/// 页签的视觉必须统一，否则用户在三个工具之间切换会觉得是三个人写的。
///
/// 角标只在**真的能按**的时候显示 —— 图片工具是 `.window`，没有
/// `router.handle(.command(...))` 那条路，所以它的页签不带 ⌘ 角标。
struct TabStrip<Tab: Hashable>: View {

    struct Item: Identifiable {
        let tab: Tab
        let title: String
        /// 例如 `⌘1`。为空则不显示。
        var badge: String?
        var id: Tab { tab }
    }

    let items: [Item]
    @Binding var selection: Tab

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                button(for: item)
            }
        }
    }

    private func button(for item: Item) -> some View {
        let isOn = item.tab == selection
        return Button {
            selection = item.tab
        } label: {
            HStack(spacing: 5) {
                Text(item.title)
                    .font(.system(size: 12, weight: isOn ? .semibold : .regular))

                // 角标**常显**，不只挂在选中项上：用户得先看见 `⌘2` 才知道有这条捷径，
                // 只在选中时露出等于把捷径藏起来了。对比度也跟着选中态走一档。
                if let badge = item.badge {
                    Text(badge)
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isOn ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isOn ? Color.primary.opacity(0.1) : Color.clear)
            }
            .foregroundStyle(isOn ? Color.primary : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}
