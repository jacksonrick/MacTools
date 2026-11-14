import AppKit
import SwiftUI

/// 网格窗口的生命周期与开合动画。
///
/// 「每次激活不重新渲染」的唯一正确解法在这里：**SwiftUI 视图树恒定，开合只发生在窗口层**。
/// 只要视图 body 里读了"是否展开"，展开就是一次全量 diff，跟重不重渲染就没关系了。
/// 所以开合只做三件事：`orderFrontRegardless()` + CALayer 形变 + 图层透明度。
@MainActor
final class IslandGridController {

    let panel = IslandGridPanel()

    private(set) var isOpen = false
    private var hosting: NSHostingView<AnyView>?
    private var currentSize: CGSize = .zero
    /// 当前布局行数。显式记着，别从高度反推 —— 反推公式一改尺寸常量就悄悄失准。
    private var rows: Int = 1
    /// 开合代次。收起的 completion 是异步的，它必须能判断"这一轮收起是否已经被
    /// 之后的一次展开接管"，否则 orderOut 会把刚打开的窗口收掉。
    private var generation = 0

    /// 展开时窗口从一条细边开始长，收起时缩回同一条细边。
    private static let collapsedHeight: CGFloat = 6
    private static let openDuration: TimeInterval = 0.26
    private static let closeDuration: TimeInterval = 0.16

    /// 网格是否真的在屏幕上（`true` = 刚展开并上屏，`false` = 已收起/隐藏）。
    ///
    /// 给"只在网格可见时才该跑"的逻辑用（系统监控采样）。开合全部收敛在这个类里，
    /// 所以这个信号也由此发出 —— 视图层没有任何"当前是否展开"的状态。
    var onVisibilityChanged: ((Bool) -> Void)?

    /// 是否开启「减弱动态效果」。
    var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    // MARK: - 装配

    /// 只调用一次：建 hosting、装内容、算初始尺寸。
    func install(rootView: AnyView, rows: Int) {
        let size = CGSize(
            width: IslandMetrics.islandWidth,
            height: IslandMetrics.islandHeight(rows: rows)
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.setFrame(NSRect(origin: panel.frame.origin, size: size), display: false)
        self.hosting = hosting
        currentSize = size
        self.rows = max(rows, 1)
    }

    /// 布局行数变化时才动窗口尺寸（这是唯一需要重新布局的时机）。
    func syncRows(_ rows: Int) {
        let size = CGSize(
            width: IslandMetrics.islandWidth,
            height: IslandMetrics.islandHeight(rows: rows)
        )
        guard size != currentSize else { return }
        currentSize = size
        self.rows = max(rows, 1)
        hosting?.frame = NSRect(origin: .zero, size: size)
        panel.setFrame(NSRect(origin: panel.frame.origin, size: size), display: true)
        // 窗口投影是按 alpha 形状算的，尺寸变了要让它重算，否则阴影还停在旧轮廓上。
        panel.invalidateShadow()
        if isOpen {
            positionOnActiveScreen()
        }
    }

    // MARK: - 开合

    func show() {
        guard let screen = PanelPositioner.activeScreen() else { return }

        // 注意这里的判断不是 `guard !isOpen`：收起的 completion 可能在新一次展开之后
        // 才跑完（见 hide），`isOpen` 于是会和"窗口是否真的在屏幕上"不一致。
        // 一旦不一致就重新展开，否则会出现"悬停再也不出网格、只有点菜单栏图标才恢复"。
        if isOpen, panel.isVisible, panel.alphaValue > 0.5 { return }

        generation &+= 1
        let current = generation
        isOpen = true

        let target = IslandGeometry.islandFrame(for: screen, rows: rows)
        let start = reduceMotion ? target : collapsedFrame(of: target)

        if panel.isVisible {
            // 有正在跑的收起动画：先用零时长动画就地终结，
            // 否则它会在下面这次 setFrame 之后继续把窗口往回收。
            cancelAnimations(at: start)
        } else {
            // 常规路径：窗口本来就不在屏幕上，没有任何动画要取消，
            // 直接设 frame 即可（少一次 NSAnimationContext 分组，展开延迟少一半）。
            panel.setFrame(start, display: false)
        }
        panel.alphaValue = reduceMotion ? 1 : 0
        panel.orderFrontRegardless()
        onVisibilityChanged?(true)
        guard !reduceMotion else { return }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.openDuration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        } completionHandler: {
            MainActor.assumeIsolated {
                guard self.generation == current, self.isOpen else { return }
                self.panel.alphaValue = 1
            }
        }
    }

    func hide() {
        guard isOpen else { return }
        generation &+= 1
        let current = generation
        isOpen = false
        onVisibilityChanged?(false)
        guard !reduceMotion else {
            panel.orderOut(nil)
            panel.alphaValue = 1
            positionOnActiveScreen()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.closeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(collapsedFrame(of: panel.frame), display: true)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            // NSAnimationContext 的 completion 不在主 actor 上标注，这里显式声明。
            MainActor.assumeIsolated {
                guard let self else { return }
                // 这一轮收起如果已经被后续的展开/收起接管，就什么都不做 ——
                // 特别是别 orderOut，那会把别人刚打开的窗口关掉。
                guard self.generation == current, !self.isOpen else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                // 收完把 frame 还原成完整高度：下次展开仍从"贴着屏幕顶的一条边"开始，
                // 而不是从一个已经被压扁的 frame 上继续。
                if let screen = PanelPositioner.activeScreen() {
                    self.panel.setFrame(
                        IslandGeometry.islandFrame(for: screen, rows: self.rows),
                        display: false
                    )
                }
            }
        }
    }

    func toggle() {
        if isOpen { hide() } else { show() }
    }

    /// 同步离场（截图前必须：半透明的网格也会被拍进去）。
    func hideImmediately() {
        guard isOpen else { return }
        generation &+= 1
        isOpen = false
        onVisibilityChanged?(false)
        cancelAnimations(at: nil)
        panel.alphaValue = 1
        panel.orderOut(nil)
        positionOnActiveScreen()
    }

    // MARK: - 内部

    /// 用一次零时长动画把"正在进行的 frame/透明度动画"就地提交掉。
    ///
    /// `NSWindow` 的 animator 动画没有公开的取消接口，但只要在同一属性上再发一条
    /// duration = 0 的动画，旧动画就会被替换并立刻结束 —— 这是唯一稳定的做法：
    /// 少了它，收起动画会在展开之后继续跑，把窗口收回去。
    private func cancelAnimations(at frame: CGRect?) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            if let frame {
                panel.animator().setFrame(frame, display: false)
            } else {
                panel.animator().setFrame(panel.frame, display: false)
            }
            panel.animator().alphaValue = panel.alphaValue
        }
    }

    /// 展开动画的起点：一条贴着屏幕顶的细边。
    ///
    /// 为什么动画窗口高度而不是给 layer 加缩放：`NSView` 的 backing layer 等效朝向
    /// 取决于祖先链上的 `isGeometryFlipped`，用锚点做「从上往下长」在实测里方向是反的
    /// （内容从底部往上顶）。窗口 frame 用的是屏幕坐标（y 向上，定义明确），
    /// 固定顶边、只增加高度，方向由几何本身保证 —— 而且网格视图有固定 frame，
    /// 窗口变矮只会裁剪它，SwiftUI 不会重新布局。
    private func collapsedFrame(of frame: CGRect) -> CGRect {
        var collapsed = frame
        collapsed.size.height = Self.collapsedHeight
        collapsed.origin.y = frame.maxY - Self.collapsedHeight
        return collapsed
    }

    private func positionOnActiveScreen() {
        guard let screen = PanelPositioner.activeScreen() else { return }
        let frame = IslandGeometry.islandFrame(for: screen, rows: rows)
        panel.setFrame(frame, display: false)
    }
}
