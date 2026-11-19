import AppKit
import SwiftTerm
import SwiftUI

/// 终端留白。横向比纵向多一点：行首贴着左边缘最刺眼，上下还有标签栏和状态栏兜着。
enum TerminalMetrics {
    static let horizontalInset: CGFloat = 12
    static let verticalInset: CGFloat = 9
    /// 右边不留白：SwiftTerm 已经为内置滚动条预留了 15pt 轨道（列宽按它扣的，
    /// 藏了滚动条那 15pt 也还在），拿它当右内边距正好 —— 再多留 12pt
    /// 会让右侧比左侧宽出一截，文字像被推到中间。我们自己画的滑块就落在这一条里。
    static let rightInset: CGFloat = 0
}

/// 把 SwiftTerm 的 `TerminalView` 嵌进 SwiftUI，并给它一圈内边距。
///
/// 三条约定：
/// - **字体用等宽系统字体**，不引入自定义字体资源；字号由设置页控制。
/// - **内边距由容器算，不用 SwiftUI 的 `.padding()`**：`.padding()` 只改 frame，
///   而 SwiftTerm 的绘制内容存在图层 contents 里，只有它自己 invalidate 时才更新。
///   SwiftUI 挪一下视图，contents 还停在旧几何上 —— 表现是文字整体偏右几十点、
///   右边反而被窗口切掉（见 AGENTS.md 坑 36）。
/// - **视图不重建**：标签切换靠 `opacity` 隐藏，而不是 `if` 拆掉。
///   拆掉会丢掉滚回内容与远端程序状态（`vim` 里切个标签回来会看到 shell）。
struct TerminalPane: NSViewRepresentable {

    let session: SSHSession
    let isActive: Bool
    var fontSize: Double = TerminalFont.defaultSize

    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TerminalContainerView {
        let terminal = SSHTerminalView(frame: .zero, font: TerminalFont.font(size: fontSize))
        applyColors(terminal)
        session.attach(terminal)
        return TerminalContainerView(terminal: terminal)
    }

    func updateNSView(_ view: TerminalContainerView, context: Context) {
        let terminal = view.terminal
        session.attach(terminal)
        // 深浅色切换时重设一次：`nativeBackgroundColor` 是 NSColor 动态色，
        // 但 SwiftTerm 内部缓存了 CGColor，不重设会停在旧颜色上。
        if context.coordinator.colorScheme != colorScheme {
            context.coordinator.colorScheme = colorScheme
            applyColors(terminal)
            // 容器负责内边距那一圈的底色，深浅色换了也要跟着重画。
            view.needsDisplay = true
        }
        if terminal.font.pointSize != fontSize {
            terminal.font = TerminalFont.font(size: fontSize)
        }
        view.needsLayout = true

        // 焦点只在"这个标签刚变成活动"时抢一次。
        // 每次 update 都 makeFirstResponder 会把侧栏搜索框的焦点抢走。
        if isActive, !context.coordinator.isFocused {
            context.coordinator.isFocused = true
            DispatchQueue.main.async {
                guard let window = terminal.window, window.firstResponder !== terminal else { return }
                window.makeFirstResponder(terminal)
            }
        } else if !isActive {
            context.coordinator.isFocused = false
        }
    }

    /// 终端配色跟随系统：浅色 = 白底黑字，深色 = 深底浅字。
    ///
    /// 为什么不写死深色：窗口的其它部分是系统材质，浅色系统下塞一块黑终端
    /// 会像"贴上去的"，而「终端.app」默认也是跟随系统。
    private func applyColors(_ view: TerminalView) {
        view.nativeBackgroundColor = .textBackgroundColor
        view.nativeForegroundColor = .textColor
        view.caretColor = .textColor
        view.selectedTextBackgroundColor = .selectedTextBackgroundColor
    }

    @MainActor
    final class Coordinator {
        var isFocused = false
        var colorScheme: ColorScheme?
    }
}

/// SwiftTerm 的 `TerminalView` + 一条自己画的竖向滚动条。
///
/// SwiftTerm 自己会挂一个 `NSScroller`，但用的是 `legacy` 样式（15pt 宽、上下带箭头）。
/// 它独立挂在视图上、不属于任何 `NSScrollView`，外观是坏的：实测在窗口右下角画出
/// 一小块白色圆角，被直接读成"横向滚动条"；滚动内容越多 `knobProportion` 越小，
/// 滑块越短、越"不跟手"。改成 `overlay` 样式更糟 —— AppKit 的 overlay 外观要靠
/// `NSScrollView` 驱动淡入，单独挂着一个像素都不画（实测右侧全空）。
///
/// 所以：把那条内置滚动条隐藏，用 `TerminalScrollbarView` 接管它本来占的 15pt 轨道。
/// 位置/比例直接读 `TerminalView` 的公开属性（`canScroll` / `scrollPosition` /
/// `scrollThumbsize`），拖动走公开的 `scroll(toPosition:)`，不碰 SwiftTerm 的私有状态。
final class SSHTerminalView: TerminalView {

    private let scrollbar: TerminalScrollbarView

    override init(frame: CGRect, font: NSFont?) {
        scrollbar = TerminalScrollbarView()
        super.init(frame: frame, font: font)
        installScrollbar()
    }

    required init?(coder: NSCoder) {
        scrollbar = TerminalScrollbarView()
        super.init(coder: coder)
        installScrollbar()
    }

    override func layout() {
        super.layout()
        layoutScrollbar()
    }

    /// 终端一滚就重画滑块。
    ///
    /// 两条来源都要接：这条是**终端内容**滚动（输出顶动、缓冲切换）；
    /// 滚轮 / 触控板走的是 `TerminalViewDelegate.scrolled(source:position:)`，
    /// 那条在 `TerminalBridge` 里转给 `refreshScrollbar()`。少接一条，
    /// 滑块就只在拖动时动，用户会读成"没跟随"。
    override func scrolled(source terminal: Terminal, yDisp: Int) {
        super.scrolled(source: terminal, yDisp: yDisp)
        scrollbar.refresh()
    }

    override func bufferActivated(source: Terminal) {
        super.bufferActivated(source: source)
        scrollbar.refresh()
    }

    /// 给 `TerminalBridge` 用：视图滚了，滑块跟着重画。
    func refreshScrollbar() {
        scrollbar.refresh()
    }

    private func installScrollbar() {
        // 内置的这条只留它的宽度（列宽是按它算的，藏了也不会还回来），画由我们接管。
        for case let scroller as NSScroller in subviews {
            scroller.isHidden = true
        }
        scrollbar.terminal = self
        addSubview(scrollbar)
        layoutScrollbar()
    }

    /// 轨道 = 内置滚动条原本占的那 15pt（贴右边缘、通高）。
    private func layoutScrollbar() {
        let width = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let frame = NSRect(x: max(0, bounds.width - width), y: 0, width: width, height: bounds.height)
        if scrollbar.frame != frame {
            scrollbar.frame = frame
            scrollbar.refresh()
        }
    }
}

/// 终端右侧那根竖向滚动条：一条 4pt 圆角滑块，没有轨道底色、没有箭头。
///
/// 只在真的能滚（滚回行数 > 可见行数）时出现；比例与位置都在 `draw` 里实时读，
/// 所以不需要缓存任何状态 —— 唯一的刷新触发点是 `SSHTerminalView.scrolled` 和布局。
final class TerminalScrollbarView: NSView {

    weak var terminal: TerminalView?

    /// 统一成"y 向下"，算滑块位置时不用再分翻转方向。
    override var isFlipped: Bool { true }

    /// 竖向留白：滑块不顶到最上/最下边缘，免得和窗口圆角打架。
    private let verticalInset: CGFloat = 3
    private let thickness: CGFloat = 4

    func refresh() {
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let terminal, terminal.canScroll else { return }
        let track = bounds.insetBy(dx: (bounds.width - thickness) / 2, dy: verticalInset)
        guard track.height > 16 else { return }

        // 太短的滑块拖不动也看不见：给 20pt 下限，比系统滚动条短一点但能看清方向。
        let fraction = min(max(terminal.scrollThumbsize, 0.02), 1)
        let knobHeight = min(track.height, max(20, track.height * fraction))
        let travel = track.height - knobHeight
        let top = travel * CGFloat(min(max(terminal.scrollPosition, 0), 1))
        let knob = NSRect(x: track.minX, y: track.minY + top, width: thickness, height: knobHeight)

        NSColor.labelColor.withAlphaComponent(0.28).setFill()
        NSBezierPath(roundedRect: knob, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }

    override func mouseDown(with event: NSEvent) {
        scroll(to: event)
    }

    override func mouseDragged(with event: NSEvent) {
        scroll(to: event)
    }

    /// 点哪跳哪、拖哪跟哪：把轨道上的位置换算成 0…1 交给 SwiftTerm 自己滚。
    private func scroll(to event: NSEvent) {
        guard let terminal, terminal.canScroll else { return }
        let point = convert(event.locationInWindow, from: nil)
        let track = bounds.insetBy(dx: 0, dy: verticalInset)
        guard track.height > 0 else { return }
        let fraction = (point.y - track.minY) / track.height
        terminal.scroll(toPosition: Double(min(max(fraction, 0), 1)))
        refresh()
    }
}

/// `TerminalView` 的外壳：铺满终端底色，把孩子按内边距摆进去。
///
/// 关键在 `layout()`：几何变了就让终端**立刻重画一遍**。
/// 只设 `needsDisplay` 不够 —— SwiftTerm 的 `draw` 走的是图层 contents，
/// SwiftUI 的布局流程不会走到它那条 invalidation 上，内容会一直停在旧位置。
final class TerminalContainerView: NSView {

    let terminal: TerminalView

    init(terminal: TerminalView) {
        self.terminal = terminal
        super.init(frame: .zero)
        autoresizesSubviews = false
        clipsToBounds = true
        addSubview(terminal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layout() {
        super.layout()
        var target = bounds
        target.origin.x += TerminalMetrics.horizontalInset
        target.origin.y += TerminalMetrics.verticalInset
        target.size.width -= TerminalMetrics.horizontalInset + TerminalMetrics.rightInset
        target.size.height -= TerminalMetrics.verticalInset * 2
        guard target != terminal.frame else { return }
        terminal.frame = target
        // 见类型注释：不主动画一次，contents 会留在旧几何上。
        terminal.display()
    }

    /// 内边距那一圈也要是终端底色，否则会露出一圈窗口背景，像终端"浮在窗口里的一张纸"。
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
    }

    override var isOpaque: Bool { true }
}

enum TerminalFont {
    /// 12.5：Retina 上比 12 更清楚，又不至于一屏只放 30 行。
    static let defaultSize: Double = 12.5

    static func font(size: Double) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}
