import AppKit

/// 工具浮层：每个工具有自己的窗口，关闭即销毁。
///
/// 与常驻网格的分工：网格只负责发现与排布（永不成为 key window），
/// 工具浮层才是真正干活、接收键盘、执行粘贴的那一层。
final class ToolPanel: KeyboardHUDPanel {

    let tool: ModuleID

    /// 入场动画进行中。
    ///
    /// 这期间**不能**再按"当前尺寸"重新定位：`engageKeyboard()` 会调
    /// `positionOnActiveScreen()`，那是一次同步 `setFrame`，会把还在跑的
    /// 展开动画直接顶到终点 —— 表现就是面板闪一下就到位，动画没了。
    private(set) var isEntering = false

    override var isPerformingEntranceAnimation: Bool { isEntering }

    /// 与网格展开完全一致的节奏：同样的细边起点、同样的曲线、同样的时长。
    /// 两个窗口一收一放，视觉上是"网格缩回刘海、功能页从刘海垂下来"。
    ///
    /// Debug 可用 `MACTOOLS_DEBUG_ENTRANCE=1.5` 放慢，方便截屏核对运动是否真的在跑
    /// （正常速度下 260ms 的中间帧基本抓不到）。
    static var entranceDuration: TimeInterval {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["MACTOOLS_DEBUG_ENTRANCE"],
           let value = Double(raw), value > 0 {
            return value
        }
        #endif
        return 0.26
    }
    private static let collapsedHeight: CGFloat = 6

    init(tool: ModuleID) {
        self.tool = tool
        super.init(size: PanelPositioner.panelSize)
        // 功能页浮在菜单栏下方，四角都圆 —— 贴屏幕顶的话顶部那条会被菜单栏压住，
        // 圆角永远看不见，只剩"下摆圆、上沿方"。
        anchor = .belowMenuBar
    }

    /// 销毁前必须摘掉 contentView：`NSHostingView` 持有整棵 SwiftUI 树，
    /// 不断开的话窗口关了、树还活着（连同里面的 controller 与定时器）。
    func teardown() {
        if isVisible {
            orderOut(nil)
        }
        contentView = nil
    }

    /// 从菜单栏下沿的一条细边"垂"到最终高度。
    ///
    /// 为什么动窗口而不是在 SwiftUI 里做位移：窗口投影是 WindowServer 按窗口
    /// alpha 形状算的，内容位移不会带着投影走 —— 那 0.2 秒里投影会孤零零停在原地。
    /// 动 frame 则投影每帧跟着重算，和网格展开是同一套已验证过的做法。
    ///
    /// 窗口变矮只会**裁掉**内容：`presentToolPanel` 把 hosting 放进一个不自动
    /// 调整子视图的翻转容器里，尺寸始终是最终值，SwiftUI 不会因为窗口变矮而重新布局。
    func playEntrance(duration: TimeInterval = ToolPanel.entranceDuration) {
        guard let screen = PanelPositioner.activeScreen() else { return }
        let size = frame.size
        let full = NSRect(
            origin: PanelPositioner.belowMenuBarOrigin(for: screen, size: size),
            size: size
        )
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            setFrame(full, display: false)
            return
        }

        isEntering = true
        var collapsed = full
        collapsed.size.height = Self.collapsedHeight
        collapsed.origin.y = full.maxY - Self.collapsedHeight
        setFrame(collapsed, display: false)
        orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            animator().setFrame(full, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isEntering = false
                // 收起时窗口只有 6pt 高，投影是按那条细边算的；到位后要重算一次。
                self.invalidateShadow()
            }
        }
    }
}

/// 工具浮层的 contentView 容器。
///
/// 两件事，都是为了入场动画：
/// 1. **翻转坐标**：子视图原点在左上角。窗口从 6pt 长到全高时，hosting 始终贴住顶部，
///    被裁掉的是下半截 —— 视觉上就是"从上往下展开"；不翻转的话裁掉的会是上半截，
///    内容看起来在往上顶。
/// 2. **不自动调整子视图**：窗口变矮时 contentView 会被改小，`autoresizesSubviews`
///    默认会把 hosting 一起压扁，SwiftUI 随即重新布局（卡片被挤扁、列表跳动）。
///    关掉以后 hosting 尺寸恒定，窗口只是裁它。
final class ToolPanelContainer: NSView {

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizesSubviews = false
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }
}
