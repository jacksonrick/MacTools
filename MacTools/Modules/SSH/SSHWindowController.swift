import AppKit
import SwiftUI

/// SSH 窗口的生命周期。
///
/// SSH 终端必须抢焦点、必须有主菜单，否则 ⌘C / ⌘V / ⌘W 全部失效 —— 这靠
/// `ActivationPolicy` 切到 `.regular` 实现（和设置窗口共用同一把开关，谁最后关谁还策略）。
/// 代价是打开期间 Dock 多一个图标，关闭即消失。
///
/// 不要复用 `HUDRouter`：它的 `Level` 只有 `hidden / module`，`close()` 会把窗口整个拆掉，
/// 而这里需要"人工点 × 才关、关就断开会话"的语义。
/// 窗口与 SwiftUI 树之间的共享状态。
///
/// 窗口只建一次，而"从卡片点某台主机进来"要求把选中项传进去 ——
/// 用引用类型而不是给 rootView 传初值，否则第二次点卡片时窗口已经存在，初值不会生效。
@Observable
@MainActor
final class SSHWindowModel {
    var selection: String?
    /// 标签集合跟着窗口走：窗口关掉就 `closeAll()`，不跨窗口共享会话。
    let sessions: SSHSessionManager

    init(store: SSHStore, settings: SettingsStore) {
        self.sessions = SSHSessionManager(store: store, settings: settings)
    }
}

@MainActor
final class SSHWindowController: NSObject, NSWindowDelegate {

    private static let defaultSize = NSSize(width: 1080, height: 680)
    private static let minSize = NSSize(width: 860, height: 520)

    private let store: SSHStore
    private let settings: SettingsStore
    private let model: SSHWindowModel
    private var window: NSWindow?

    init(store: SSHStore, settings: SettingsStore) {
        self.store = store
        self.settings = settings
        self.model = SSHWindowModel(store: store, settings: settings)
        super.init()
    }

    /// 已开则前置，未开则建窗。菜单栏、热键、卡片空白区都走这里。
    /// `selecting` 用于"在卡片上点了某台主机"：开窗并把它选中。
    func show(selecting hostID: String? = nil) {
        if let hostID {
            model.selection = hostID
        }
        if window == nil {
            build()
        }
        guard let window else { return }
        ActivationPolicy.shared.acquire(self)
        ActivationPolicy.shared.present(window)
    }

    /// 开窗并立刻连一台主机。卡片上的"点击即连"、菜单栏的"最近连接"都走这里。
    func openTerminal(for host: SSHHost) {
        show(selecting: host.id)
        model.sessions.openTerminal(for: host)
    }

    #if DEBUG
    /// 抓 SFTP 双栏版式用：假会话，不联网。
    func previewSFTP(for host: SSHHost) {
        model.sessions.openSFTPPreview(for: host)
    }

    /// 抓终端版式 / 滚动条外观用：假会话 + 400 行滚回，不联网。
    func previewTerminal(for host: SSHHost) {
        model.selection = host.id
        model.sessions.openTerminalPreview(for: host)
    }

    /// 核对"滑块跟不跟随滚轮"：滚动的入口与滚轮相同。
    func debugScrollActiveTerminal(lines: Int) {
        (model.sessions.active as? SSHSession)?.debugScrollUp(lines: lines)
    }

    /// 真去连一次，用来核对"连不上"的版式（不联网就看不到失败态）。
    func connectSFTP(for host: SSHHost) {
        show(selecting: host.id)
        model.sessions.openSFTP(for: host)
    }

    /// 自检要看标签复用规则，但不该为了测试把窗口开出来。
    var sessionsForTesting: SSHSessionManager { model.sessions }
    #endif

    private func build() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "MacTools SSH"
        window.minSize = Self.minSize
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.tabbingMode = .disallowed
        window.setFrameAutosaveName("MacTools.SSHWindow")
        window.delegate = self

        let hosting = NSHostingView(rootView: SSHRootView(store: store, model: model, settings: settings))
        hosting.frame = NSRect(origin: .zero, size: Self.defaultSize)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        window.center()

        self.window = window
    }

    func windowWillClose(_ notification: Notification) {
        // 关窗即断开全部会话（决策 4）。先断再销毁，避免 ssh 进程变成孤儿。
        model.sessions.closeAll()
        let closing = window
        window = nil
        closing?.delegate = nil

        // 只把 `window` 置 nil 是不够的：NSWindow 关掉之后不一定会马上 dealloc
        // （AppKit / SwiftUI 的窗口注册表还会多留它一段时间），而它挂着整棵
        // SwiftUI 树，树里是每个标签一个 `TerminalView`、每个终端 2000 行回滚。
        // 实测残留：关窗后 heap 里仍有 4 个 `Terminal` + 8144 条 `BufferLine`
        // （20.8MB），而且只有重启才会掉。
        //
        // 所以关闭完成后主动断开视图树，把这块钱立刻还回去。
        // 不用就地置 nil：`windowWillClose` 是"即将关闭"，那一刻换掉 contentView
        // 会少一帧关闭画面；放到下一轮 runloop，窗口已经不在屏幕上了。
        Task { @MainActor in
            closing?.contentView = nil
        }

        ActivationPolicy.shared.release(self, closing: closing)
    }
}
