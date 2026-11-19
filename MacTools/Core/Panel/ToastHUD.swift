import AppKit
import SwiftUI

/// 无浮层时的轻提示（取色复制完成、图片工具保存成功）。
///
/// 为什么需要它：`router.flashStatus` 只在 `ToolPageView` 的状态行里显示，
/// 而取色完成时浮层早就关了、网格也收着 —— 那条提示没有任何人能看到。
///
/// 三条硬要求：
/// - **不抢焦点**：`.nonactivatingPanel` + `ignoresMouseEvents`，复制完能让用户直接 ⌘V 粘回原应用。
/// - **不吃鼠标**：`ignoresMouseEvents = true`，鼠标从它身上划过不产生任何影响。
/// - **不常驻**：1.4s 后淡出，`panel` 保留复用但 `contentView` 置空。
@MainActor
final class ToastHUD {

    static let shared = ToastHUD()

    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    private init() {}

    /// 底部居中弹一条。`swatch` 给取色用：把刚取的色画成一个小方块。
    func show(
        _ message: String,
        symbol: String = "checkmark.circle.fill",
        swatch: NSColor? = nil,
        duration: Duration = .milliseconds(1400)
    ) {
        hideTask?.cancel()

        let panel = ensurePanel()
        let host = NSHostingView(rootView: ToastView(message: message, symbol: symbol, swatch: swatch))
        host.layoutSubtreeIfNeeded()

        let size = host.fittingSize
        let width = max(size.width, 1)
        let height = max(size.height, 1)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        panel.contentView = host
        panel.setContentSize(NSSize(width: width, height: height))

        if let screen = screenUnderMouse() {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(
                x: (frame.midX - width / 2).rounded(),
                y: (frame.minY + 72).rounded()
            ))
        } else {
            panel.center()
        }

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.fadeOut()
        }
    }

    private func fadeOut() {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            // 关窗与断视图都回到主线程做：这里收尾的是 AppKit 对象。
            Task { @MainActor in
                self?.panel?.orderOut(nil)
                self?.panel?.contentView = nil
            }
        }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.animationBehavior = .none
        self.panel = panel
        return panel
    }

    private func screenUnderMouse() -> NSScreen? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
    }
}

private struct ToastView: View {
    let message: String
    let symbol: String
    let swatch: NSColor?

    var body: some View {
        HStack(spacing: 8) {
            if let swatch {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: swatch))
                    .frame(width: 16, height: 16)
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)
                    }
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.9))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background {
            Capsule()
                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.97))
                .overlay {
                    Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.24), radius: 14, y: 5)
        }
        .fixedSize()
    }
}
