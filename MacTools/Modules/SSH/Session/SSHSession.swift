import AppKit
import Observation
import SwiftTerm

/// SwiftTerm 的委托转发。
///
/// 为什么单独一个类而不是让 `SSHSession` 直接遵循协议：
/// `TerminalViewDelegate` 在 SwiftTerm 1.10 里是**非隔离**协议，而 `SSHSession`
/// 是 `@MainActor`。让 session 自己遵循会被编译器拒绝（隔离不匹配）。
/// 这里用 `nonisolated` 方法 + `MainActor.assumeIsolated` 过渡 —— 安全前提是
/// SwiftTerm 从主线程回调（它的所有调用点都在 `NSView` 的 UI 事件里）。
@MainActor
final class TerminalBridge: NSObject, TerminalViewDelegate {

    weak var session: SSHSession?

    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        MainActor.assumeIsolated { session?.send(data) }
    }

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { session?.sizeChanged(cols: newCols, rows: newRows) }
    }

    nonisolated func setTerminalTitle(source: TerminalView, title: String) {
        MainActor.assumeIsolated { session?.remoteTitleChanged(title) }
    }

    /// OSC 7：远端报告 shell 的当前目录。
    ///
    /// 协议里是**必需**方法，但界面不用它 —— 状态栏原来跟着它显示，
    /// 拿到的是 `file://主机名/路径` 这种原始 URL，读起来像一条报错。
    /// 现在状态栏只留 `user@host · 状态`。
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    /// 滚轮 / 触控板 / 键盘翻页都会走这条回调。
    ///
    /// SwiftTerm 的滚动有两条通知路径，别混：
    /// - `TerminalDelegate.scrolled(source:yDisp:)`——终端自己滚（输出顶动、`setViewYDisp`）；
    /// - `TerminalViewDelegate.scrolled(source:position:)`——**视图**滚（`scrollTo(row:)` 里发的），
    ///   滚轮和触控板走的正是这一条。
    ///
    /// 这里空着的话，我们自己画的滑块只在拖动时重画（`TerminalScrollbarView.scroll(to:)`
    /// 自己调了 refresh），滚轮滚半天它纹丝不动——用户看到的就是"滑块不跟随"。
    nonisolated func scrolled(source: TerminalView, position: Double) {
        MainActor.assumeIsolated { (source as? SSHTerminalView)?.refreshScrollbar() }
    }

    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    /// OSC 52：远端程序请求写本机剪贴板。
    ///
    /// 明确不实现：让远端静默改写剪贴板是个没必要的能力（粘贴到别处可能带毒）。
    /// 用户要复制内容，选中 + ⌘C 就够了。
    nonisolated func clipboardCopy(source: TerminalView, content: Data) {}
}

/// 一个终端标签：一台主机 + 一条 ssh 进程 + 一个 SwiftTerm 视图。
///
/// 生命周期：视图先创建（`attach`），首次拿到真实尺寸时才拉起 ssh（`sizeChanged`）。
/// 这个顺序很重要 —— 先启动再布局会让 ssh 以 80×24 开局，远端 `vim` 收到
/// 一次 resize 后重排，用户会看到屏幕闪一下。
@Observable
@MainActor
final class SSHSession: SSHTab {

    enum Phase: Equatable {
        case idle
        case connecting
        case ready
        /// 正常退出（用户敲了 `exit`）。关联值是退出码。
        case detached(Int32)
        case failed(String)

        var isAlive: Bool {
            switch self {
            case .connecting, .ready: true
            case .idle, .detached, .failed: false
            }
        }
    }

    let id = UUID()
    let host: SSHHost
    /// 滚回行数，取自设置（见 `SettingsStore.sshScrollback`），开标签时定下。
    let scrollback: Int

    /// 标签上显示的名字。**固定用主机名**，不跟远端标题走：
    /// `vim` 会把标题改成文件名，标签跟着跳会让"第 3 个标签是什么"变得不可预测。
    let title: String
    /// 远端 OSC 0/2 设置的标题，只在 tooltip 与窗口标题里用。
    var remoteTitle: String?
    var phase: Phase = .idle

    @ObservationIgnored private var process: SSHTerminalProcess?
    @ObservationIgnored private(set) weak var view: TerminalView?
    @ObservationIgnored let bridge = TerminalBridge()
    @ObservationIgnored private var started = false
    /// 用户主动关标签造成的退出，不要当成"连接失败"。
    @ObservationIgnored private var shuttingDown = false
    /// "首次连接自动接受指纹"的开关来源。存引用而不是快照：用户在设置里改完，
    /// 下一次重连（按 ↵ 或重开标签）就按新值走，不用重启 App。
    @ObservationIgnored private let settings: SettingsStore?

    init(host: SSHHost, scrollback: Int = 2000, settings: SettingsStore? = nil) {
        self.host = host
        self.scrollback = scrollback
        self.settings = settings
        self.title = host.name.isEmpty ? host.host : host.name
    }

    #if DEBUG
    /// 抓版式快照用的滚回内容。只在 `preview` 里赋，正常路径永远是空。
    @ObservationIgnored var previewLines: [String] = []
    @ObservationIgnored private var previewFed = false

    /// 一条不联网、但"已连上且有滚回"的终端标签。
    ///
    /// 滚动条只有在 `canScroll`（滚回行数 > 可见行数）为真时才会画出来，
    /// 所以核对滚动条外观必须有真内容 —— 真连一台服务器又截不到稳定画面。
    static func preview(host: SSHHost, lines: Int = 400) -> SSHSession {
        let session = SSHSession(host: host)
        session.started = true          // 拦住 start()，别真去 ssh
        session.phase = .ready
        session.previewLines = (1...lines).map { index in
            "\(String(format: "%03d", index))  the quick brown fox jumps over the lazy dog"
        }
        return session
    }
    #endif

    var subtitle: String { host.endpoint }
    var failureReason: String? {
        if case .failed(let reason) = phase { return reason }
        return nil
    }

    var tabPhase: SSHTabPhase {
        switch phase {
        case .idle: .idle
        case .connecting: .connecting
        case .ready: .ready
        case .detached: .detached
        case .failed: .failed
        }
    }

    /// 关标签前的确认文案。`detached`（远端已经自己退了）不拦 ——
    /// 那说明没什么可断的，再弹一次窗只是添乱。
    var closingWarning: String? {
        switch phase {
        case .ready:
            return "会话还连着，关闭后 ssh 进程会立即结束，远端正在跑的命令也会一起停。"
        case .connecting:
            return "会话正在连接，关闭会取消这次连接。"
        case .idle, .detached, .failed:
            return nil
        }
    }

    // MARK: - 视图接入

    func attach(_ view: TerminalView) {
        bridge.session = self
        guard self.view !== view else { return }
        self.view = view
        view.terminalDelegate = bridge
        view.optionAsMetaKey = true

        // 默认滚回只有 500 行，`tail -f` 或者一次编译输出就吃满。
        // 改 options 不会重建缓冲，要跟着 reset 一次（此时还没输出，无感）。
        // 所以「滚回行数」只对新开的标签生效，改设置不会打断正在跑的会话。
        let terminal = view.getTerminal()
        terminal.options.scrollback = scrollback
        terminal.resetToInitialState()
        view.configureNativeColors()
    }

    func sizeChanged(cols: Int, rows: Int) {
        guard cols > 0, rows > 0 else { return }
        #if DEBUG
        // 预览内容要在拿到真实列数之后再喂，否则会按默认 80 列折行，
        // 之后再怎么拉宽都是断的（快照里那堆竖着排的单词就是这么来的）。
        if !previewLines.isEmpty, !previewFed {
            previewFed = true
            view?.feed(text: previewLines.joined(separator: "\r\n") + "\r\n")
            return
        }
        #endif
        if !started {
            started = true
            start(cols: cols, rows: rows)
        } else {
            process?.resize(cols: cols, rows: rows)
        }
    }

    // MARK: - 进程

    private func start(cols: Int, rows: Int) {
        phase = .connecting
        let autoAcceptHostKey = settings?.sshAutoAcceptHostKey ?? false
        do {
            let process = try SSHTerminalProcess.start(
                host: host,
                cols: cols,
                rows: rows,
                // 密钥认证走 agent / 口令提示，密码认证用保存的密码静默登录。
                password: host.authKind == .password ? host.password : nil,
                autoAcceptHostKey: autoAcceptHostKey,
                onData: { [weak self] data in self?.receive(data) },
                onExit: { [weak self] code in self?.processExited(code) }
            )
            self.process = process
            if process.deferredPassword {
                // 指纹没确认过、又关掉了「自动接受首次指纹」时，我们主动放弃了
                // askpass（否则 ssh 会静默空转），得说清楚这次为什么还要手输密码，
                // 不然会像"密码没保存上"。
                // 手动断成两行：一行放不下会折在词中间（"生效。"单独占一行），更难看。
                appendNotice(
                    "\u{1B}[2m这台主机还没确认过指纹：在下面的提示里输入 yes，之后会记住。\u{1B}[0m\r\n"
                    + "\u{1B}[2m这次密码需要手输，保存的密码从下次起生效。\u{1B}[0m\r\n"
                )
            }
        } catch {
            phase = .failed(error.localizedDescription)
            appendNotice("\u{1B}[31m\(error.localizedDescription)\u{1B}[0m")
        }
    }

    private func receive(_ data: ArraySlice<UInt8>) {
        if phase == .connecting { phase = .ready }
        view?.feed(byteArray: data)
    }

    private func processExited(_ code: Int32) {
        process = nil
        guard !shuttingDown else { return }
        if code == 0 {
            phase = .detached(0)
            appendNotice("\n\u{1B}[2m会话已结束（exit 0）。按 ↵ 重新连接。\u{1B}[0m\n")
        } else {
            // ssh 的报错本身已经打在终端里了，这里只补一句"怎么继续"。
            phase = .failed("ssh 退出码 \(code)")
            appendNotice("\n\u{1B}[2m连接已断开。按 ↵ 重新连接。\u{1B}[0m\n")
        }
    }

    /// 断线后按回车即重连 —— 比"右键找重连"少两步，也是这类工具最常用的动作。
    func send(_ data: ArraySlice<UInt8>) {
        if process == nil, data.count == 1, data.first == 0x0D || data.first == 0x0A {
            reconnect()
            return
        }
        process?.write(data)
    }

    func reconnect() {
        guard process == nil else { return }
        let terminal = view?.getTerminal()
        terminal?.resetToInitialState()
        phase = .idle
        started = false
        shuttingDown = false
        start(cols: terminal?.cols ?? 80, rows: terminal?.rows ?? 24)
    }

    #if DEBUG
    /// 快照钩子：把视口往上滚几行。
    ///
    /// `scrollUp(lines:)` 和滚轮走的是同一条路（`scrollTo(row:)` → 视图委托的
    /// `scrolled(position:)`），所以它能验证"滑块跟不跟随"，而不只是能截图。
    func debugScrollUp(lines: Int) {
        view?.scrollUp(lines: lines)
    }
    #endif

    func remoteTitleChanged(_ title: String) {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        remoteTitle = cleaned.isEmpty ? nil : cleaned
    }

    /// 主动断开。关标签 / 关窗口时调用。
    func close() {
        shuttingDown = true
        process?.close()
        process = nil
        if phase.isAlive { phase = .detached(0) }
    }

    // MARK: - 局部输出

    /// 让本机文本走同一条渲染路径（保留 ANSI 语义，颜色才会跟主题一致）。
    private func appendNotice(_ text: String) {
        view?.feed(text: text)
    }
}
