import AppKit

/// 常驻网格窗口。
///
/// 三条硬约束：
/// 1. `canBecomeKey` 恒为 false —— 悬停展开绝不抢键盘焦点（否则用户正在打的字会丢）。
/// 2. 窗口 frame 严格等于网格的可见 bounds，不做"大透明窗"：`NSWindow` 的命中测试在
///    WindowServer 层完成，透明区域依然会吃掉菜单栏的点击，`hitTest` 返回 nil 只是丢弃事件。
/// 3. 生命周期与 App 同寿，`orderOut` 而不是 `close`，所以开合不动视图树。
final class IslandGridPanel: NSPanel {

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: IslandMetrics.islandWidth, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        // 高于菜单栏：网格是从刘海"垂下来"的，压在菜单栏之上才成立。
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        // 同工具浮层：投影交给窗口，SwiftUI 的 `.shadow` 会被窗口边界裁掉。
        hasShadow = true
        isMovableByWindowBackground = false
        animationBehavior = .none
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        ignoresMouseEvents = false
        worksWhenModal = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
