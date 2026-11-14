import AppKit

/// 浮层锚点。工具浮层顶部贴齐屏幕顶（从刘海垂下），其余场景仍居中。
enum PanelAnchor {
    case top
    case center
}

enum PanelPositioner {

    // MARK: - 尺寸

    /// 工具浮层与网格共用的内容宽度（两侧各留 16）。
    static let contentWidth: CGFloat = 788
    /// 工具浮层宽度，同时也是窗口宽度（顶角是直角，没有外扩）。
    static let panelWidth: CGFloat = 820
    /// 输入框高度。
    static let toolbarHeight: CGFloat = 58
    /// 输入框与卡片之间的间距。
    static let contentGap: CGFloat = 12
    /// 面板底部留白。
    static let bottomPad: CGFloat = 16
    /// 刘海肩部：搜索框若贴顶，光标会被刘海物理遮挡。
    static let notchShoulder: CGFloat = 44
    /// 无刘海屏的肩部。
    static let plainShoulder: CGFloat = 12

    /// 工具浮层的**测量用**初始高度（真正高度由 `NSHostingView.fittingSize` 决定）。
    static var panelSize: CGSize { CGSize(width: panelWidth, height: 540) }
    /// 自适应高度的上下限：太低放不下输入框，太高会盖住整块屏幕。
    static let minPanelHeight: CGFloat = 220
    static let maxPanelHeight: CGFloat = 620

    /// 数据卡片统一高度（列表类需要稳定滚动区）。
    static var cardHeight: CGFloat { 400 }

    // MARK: - 屏幕

    /// 鼠标当前所在屏幕。
    static func activeScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    /// 顶部锚定：水平居中、顶边贴屏幕顶。
    static func topOrigin(for screen: NSScreen, size: CGSize) -> NSPoint {
        let frame = screen.frame
        var x = frame.midX - size.width / 2
        let y = frame.maxY - size.height
        x = min(max(x, frame.minX), frame.maxX - size.width)
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    /// 居中：屏幕高度 × 0.60（从底部算）。仅设置窗之类的兜底场景用。
    static func centeredOrigin(for screen: NSScreen, size: CGSize) -> NSPoint {
        let frame = screen.frame
        let anchorY = frame.minY + frame.height * 0.60
        var x = frame.midX - size.width / 2
        var y = anchorY - size.height / 2
        x = min(max(x, frame.minX), frame.maxX - size.width)
        y = min(max(y, frame.minY), frame.maxY - size.height)
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    @MainActor
    static func apply(to panel: NSPanel, anchor: PanelAnchor) {
        guard let screen = activeScreen() else { return }
        let size = panel.frame.size
        let origin = anchor == .top
            ? topOrigin(for: screen, size: size)
            : centeredOrigin(for: screen, size: size)
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
    }
}
