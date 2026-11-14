import SwiftUI
import AppKit

/// 快捷应用组件（3×2）：三列宫格，纵向滚动。
///
/// 从 3×3 改成 3×2 是因为 3×3 在定宽网格里太占地方，而九格本身又常常装不满。
/// 现在固定露出两行、多于 6 个靠滚动 —— 滚动条隐藏，靠上下边缘的渐隐提示还有内容。
///
/// 这里**没有**添加按钮，也**不响应**"点空白进内页"：管理入口统一在设置里
/// （加/删/排序/从访达拖入），宫格里点击只有"启动这个应用"一个含义。
struct QuickAppsWidgetView: View {
    let controller: QuickAppsController
    let router: HUDRouter

    private let columns = 3
    private let gap: CGFloat = 6
    private let padding: CGFloat = 8
    /// 一格的高度。两行 + 间距正好填满 160 高的组件（（160 - 8×2 - 6）/ 2）。
    private let rowHeight: CGFloat = 69

    var body: some View {
        let side = IslandMetrics.size(for: GridSpan(3, 2)).width
        let cell = (side - padding * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let items = controller.filtered

        ZStack {
            // 空白处吞掉点击：既不跳内页，也不至于让一次误点把整个岛关掉。
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {}

            if items.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.fixed(cell), spacing: gap), count: columns),
                        spacing: gap
                    ) {
                        ForEach(items) { app in
                            appCell(app, cell: cell)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(padding)
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 16, weight: .light))
                .foregroundStyle(.tertiary)
            Text("设置 → 快捷应用 里添加")
                .font(.system(size: 8.5))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func appCell(_ app: QuickApp, cell: CGFloat) -> some View {
        Button {
            controller.launch(app, router: router)
        } label: {
            VStack(spacing: 4) {
                icon(for: app, size: 32)
                    .opacity(app.exists ? 1 : 0.35)
                Text(app.name)
                    .font(.system(size: 8.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(.secondary)
            }
            .frame(width: cell, height: rowHeight)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(WidgetAppButtonStyle())
        .help(app.exists ? app.name : "\(app.name)（已不在原位置）")
    }

    @ViewBuilder
    private func icon(for app: QuickApp, size: CGFloat) -> some View {
        if let image = IconCache.shared.icon(forPath: app.path, size: size) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: size * 0.6, weight: .light))
                .foregroundStyle(.tertiary)
                .frame(width: size, height: size)
        }
    }
}

/// 宫格格子的悬停反馈。用 `configuration.isPressed` 控制按下缩放，
/// 悬停态自己做（SwiftUI 的 Button 在 macOS 上没有 hover 效果）。
private struct WidgetAppButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(hovered ? 0.09 : 0))
            }
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovered)
            .onHover { inside in
                hovered = inside
                if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
            }
    }
}
