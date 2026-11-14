import SwiftUI

private let islandCoordinateSpace = "island-grid"

/// 网格容器。
///
/// 视图树恒定：这里**没有** `if isVisible` / `.opacity(isOpen ? …)` 这类分支。
/// 展开与收起只发生在窗口层（`IslandGridController`），所以在第二次之后的每一次
/// 唤起，SwiftUI 都不用重新求值任何 body。
struct IslandGridView<Content: View>: View {
    /// 传 store 而不是传值：布局变更要能驱动 SwiftUI 重新求值。
    /// （根视图只在启动时构建一次，传值会让后续所有改动静默失效。）
    let settings: SettingsStore
    let drag: IslandDragController
    let onActivate: (ModuleID) -> Void
    let onRelocate: (IslandPlacement) -> Void
    let onDismiss: () -> Void
    @ViewBuilder var tileContent: (ModuleID) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var layout: IslandLayout { settings.islandLayout }
    private var rows: Int { max(layout.rowCount, 1) }

    private var layoutAnimation: Animation? {
        Motion.resolve(.spring(response: 0.30, dampingFraction: 0.82), reduceMotion: reduceMotion)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // 空白处点击 = 收起（等价于点了一下岛外）。
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { onDismiss() }

            dropIndicator

            ForEach(layout.placements) { placement in
                tile(placement)
            }
        }
        .frame(
            width: IslandMetrics.islandWidth,
            height: IslandMetrics.islandHeight(rows: rows),
            alignment: .topLeading
        )
        .coordinateSpace(name: islandCoordinateSpace)
        .notchShell()
        .animation(layoutAnimation, value: layout)
    }

    // MARK: - 落位提示

    @ViewBuilder
    private var dropIndicator: some View {
        if let target = drag.target, drag.isDragging {
            let offset = IslandMetrics.offset(for: target)
            let size = IslandMetrics.size(for: target.span)
            RoundedRectangle(cornerRadius: target.span.cellCount > 1 ? 22 : 20, style: .continuous)
                .strokeBorder(
                    Color.accentColor.opacity(0.7),
                    style: StrokeStyle(lineWidth: 2, dash: [7, 5])
                )
                .background(
                    RoundedRectangle(cornerRadius: target.span.cellCount > 1 ? 22 : 20, style: .continuous)
                        .fill(Color.accentColor.opacity(0.10))
                )
                .frame(width: size.width, height: size.height)
                .offset(x: offset.x, y: offset.y)
                .allowsHitTesting(false)
                .zIndex(1)
        }
    }

    // MARK: - 格子

    @ViewBuilder
    private func tile(_ placement: IslandPlacement) -> some View {
        let offset = IslandMetrics.offset(for: placement)
        let isDragging = drag.dragging == placement.module
        let translation = isDragging ? drag.translation : .zero

        IslandTileView(
            module: placement.module,
            span: placement.span,
            isDragging: isDragging
        ) {
            tileContent(placement.module)
        }
        .offset(x: offset.x + translation.width, y: offset.y + translation.height)
        .zIndex(isDragging ? 10 : 0)
        .onTapGesture { onActivate(placement.module) }
        .gesture(dragGesture(for: placement))
    }

    private func dragGesture(for placement: IslandPlacement) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(islandCoordinateSpace))
            .onChanged { value in
                if drag.dragging != placement.module {
                    drag.begin(placement.module, layout: layout)
                }
                drag.update(value.translation)
            }
            .onEnded { _ in
                if let target = drag.end() {
                    onRelocate(target)
                }
            }
    }
}
