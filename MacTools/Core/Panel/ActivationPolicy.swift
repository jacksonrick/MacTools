import AppKit

/// `.accessory` ↔ `.regular` 的唯一开关。
///
/// 本应用常态是 `.accessory`（菜单栏应用，没有 Dock 图标）。但设置窗口与 SSH 窗口是
/// **真正的 mac 窗口**：需要主菜单（⌘C / ⌘V / ⌘W 全靠菜单的 key equivalent）、需要抢键盘焦点。
///
/// 用"持有者集合"而不是各窗口自己 `setActivationPolicy`，一次解决三个真问题：
/// 1. 两个真窗口同时开着时，先关一个不能把策略还回去 —— 否则另一个会变成没有菜单的孤儿；
/// 2. 反复 set 同一策略会让 Dock 图标闪（系统会把"策略未变"也当成一次切换提示）；
/// 3. 从菜单栏动作里 `activate()` 会被菜单跟踪吞掉，窗口停在原来的 app 后面（见 `present`）。
@MainActor
final class ActivationPolicy {

    static let shared = ActivationPolicy()

    private init() {
        // 应用还活跃时不能立刻切回 `.accessory`：那次切换会连带把应用失活，
        // 而浮层的 key 正好依赖应用处于激活态 —— 表现就是"关掉设置后开浮层，浮层闪一下就收"。
        // 所以只登记一个"待人走空了再还"，等 `didResignActive` 到了再动手。
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreIfPending() }
        }
    }

    private var holders: Set<ObjectIdentifier> = []
    /// 切 `.regular` 之前的策略。非 nil = 是我们切过去的，最后一个持有者释放时还回去。
    private var previous: NSApplication.ActivationPolicy?
    /// 最后一个持有者已释放，但应用还活跃 —— 等失活再还（见 `restorePolicy`）。
    private var pendingRestore = false

    // MARK: - 持有

    func acquire(_ holder: AnyObject) {
        pendingRestore = false
        holders.insert(ObjectIdentifier(holder))
        if previous == nil {
            let current = NSApp.activationPolicy()
            if current != .regular { previous = current }
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
    }

    /// 释放持有权。`closing` 传正在关闭的窗口：`windowWillClose` 回调里它还没从
    /// `NSApp.windows` 消失，不排除掉就会误判成"还有别的真窗口"。
    func release(_ holder: AnyObject, closing window: NSWindow?) {
        holders.remove(ObjectIdentifier(holder))
        // 还有别的真窗口（不是浮层）可见时不还：浮层都是 non-activating panel，
        // 不需要主菜单；`.titled` + `canBecomeKey` 才能把它和 HUD 区分开。
        let hasOtherRealWindow = NSApp.windows.contains { candidate in
            candidate !== window
                && candidate.isVisible
                && candidate.styleMask.contains(.titled)
                && candidate.canBecomeKey
        }
        guard holders.isEmpty, !hasOtherRealWindow, previous != nil else { return }
        // 应用还活跃（设置窗口刚关、或浮层正占着键盘）→ 等失活再还。
        guard !NSApp.isActive else {
            pendingRestore = true
            return
        }
        restorePolicy()
    }

    private func restoreIfPending() {
        guard pendingRestore else { return }
        restorePolicy()
    }

    private func restorePolicy() {
        guard holders.isEmpty, let previous else { return }
        // 只有确认应用已经不在最前时才切：切策略本身会触发失活，
        // 在激活状态下切等于主动和浮层抢 key。
        guard !NSApp.isActive else { return }
        pendingRestore = false
        NSApp.setActivationPolicy(previous)
        self.previous = nil
    }

    // MARK: - 前置

    /// 把窗口提到最前并让它成为 key window。
    ///
    /// 两步激活是必须的：从状态栏菜单项触发时，菜单还开着（`performClick` 尚未返回），
    /// 此时 `activate()` 会被系统忽略 —— 表现就是"点设置，窗口有时候不出来在最上层"。
    /// 同步一次先尽量快，再补一拍（60ms 后菜单已关）保证最终状态正确。
    func present(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak window] in
            MainActor.assumeIsolated {
                guard let window, window.isVisible else { return }
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
        }
    }
}
