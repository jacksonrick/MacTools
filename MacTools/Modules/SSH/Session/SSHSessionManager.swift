import Foundation
import Observation

/// 标签集合。整个窗口只有一份，窗口关闭时 `closeAll()`。
///
/// 关于"重复连接同一台主机"：默认复用已有标签并激活（点卡片的本意是"回到那个会话"），
/// 想开第二个会话就按住 ⌥ 双击。这条规则同时避免了"点五次卡片开了五个 ssh 进程"。
@Observable
@MainActor
final class SSHSessionManager {

    /// SFTP 标签需要 store 来读写"常用目录"。会话本身不碰主机列表。
    @ObservationIgnored private let store: SSHStore
    /// 「首次连接自动接受指纹」等连接策略从这里读，保证设置改完立刻生效。
    @ObservationIgnored private let settings: SettingsStore?

    init(store: SSHStore, settings: SettingsStore? = nil) {
        self.store = store
        self.settings = settings
    }

    /// 终端与 SFTP 混排在同一条标签栏里，所以这里存协议而不是具体类型。
    private(set) var tabs: [any SSHTab] = []
    var activeID: UUID?

    var active: (any SSHTab)? {
        guard let activeID else { return nil }
        return tabs.first { $0.id == activeID }
    }

    var terminalTabs: [SSHSession] { tabs.compactMap { $0 as? SSHSession } }
    var sftpTabs: [SFTPSession] { tabs.compactMap { $0 as? SFTPSession } }

    var isEmpty: Bool { tabs.isEmpty }

    func tab(id: UUID) -> (any SSHTab)? {
        tabs.first { $0.id == id }
    }

    /// 有会话处于活动状态 —— 卡片上的状态点用它（每台主机是否"正在连着"）。
    func isConnected(hostID: String) -> Bool {
        tabs.contains { $0.host.id == hostID && $0.tabPhase.isAlive }
    }

    /// 这台主机当前"最该说的一个状态"，给侧栏那一行的小点用。
    ///
    /// 同一台机器可以同时开着终端和 SFTP，状态不一定一致：只要有一个连着就报绿。
    /// 反过来（取最后一个标签的状态）会让刚连上的绿灯被一个断掉的旧标签压成灰色，
    /// 用户会以为连接没成功。
    func phase(hostID: String) -> SSHTabPhase? {
        Self.dominant(tabs.filter { $0.host.id == hostID }.map(\.tabPhase))
    }

    /// 多个标签合成一个状态时的优先级：已连接 > 连接中 > 失败 > 已断开 > 准备中。
    /// 同优先级取先出现的那个。空数组 = 这台主机没开会话。
    static func dominant(_ phases: [SSHTabPhase]) -> SSHTabPhase? {
        var best: SSHTabPhase?
        for phase in phases where rank(phase) > (best.map(rank) ?? -1) {
            best = phase
        }
        return best
    }

    /// 按 case 打分而不是拿 `[.ready, .connecting, ...]` 数组做 `contains`：
    /// 这样以后 `detached` 要带上退出码之类的附加信息，也不用回来改这里。
    private static func rank(_ phase: SSHTabPhase) -> Int {
        switch phase {
        case .ready: 4
        case .connecting: 3
        case .failed: 2
        case .detached: 1
        case .idle: 0
        }
    }

    // MARK: - 打开

    @discardableResult
    func openTerminal(for host: SSHHost, forceNew: Bool = false, scrollback: Int = 2000) -> SSHSession {
        if !forceNew, let existing = terminalTabs.first(where: { $0.host.id == host.id }) {
            activeID = existing.id
            return existing
        }
        let session = SSHSession(host: host, scrollback: scrollback, settings: settings)
        tabs.append(session)
        activeID = session.id
        return session
    }

    @discardableResult
    func openSFTP(for host: SSHHost) -> SFTPSession {
        // SFTP 与终端是两种用途，不复用：同一台机器同时开终端和 SFTP 是常态。
        let session = SFTPSession(
            host: host,
            store: store,
            autoAcceptHostKey: settings?.sshAutoAcceptHostKey ?? false
        )
        tabs.append(session)
        activeID = session.id
        session.start()
        return session
    }

    #if DEBUG
    /// 抓版式快照用：开一个"假已连接"的 SFTP 标签，不联网。
    @discardableResult
    func openSFTPPreview(for host: SSHHost) -> SFTPSession {
        let session = SFTPSession.preview(host: host, store: store)
        tabs.append(session)
        activeID = session.id
        return session
    }

    /// 抓版式快照用：开一个"假已连接 + 有滚回"的终端标签，不联网。
    @discardableResult
    func openTerminalPreview(for host: SSHHost) -> SSHSession {
        let session = SSHSession.preview(host: host)
        tabs.append(session)
        activeID = session.id
        return session
    }
    #endif

    // MARK: - 关闭

    /// 直接关（不问）。**界面不要直接调它** —— 连着 / 正在传输的标签要先确认，
    /// 那条路是 `SSHRootView.requestClose`：它按 `SSHTab.closingWarning` 决定要不要弹窗，
    /// 确认之后才落在这里。这里之所以保留一个不问的入口，是因为确认逻辑属于 UI 层，
    /// 会话层只该提供"关掉"这个动作本身。
    func close(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[index]
        tab.close()
        tabs.remove(at: index)

        guard activeID == id else { return }
        // 关掉的是当前标签：优先选它右边那个（和 Safari/终端一致），没有就选左边。
        if tabs.indices.contains(index) {
            activeID = tabs[index].id
        } else {
            activeID = tabs.last?.id
        }
    }

    func closeAll() {
        for tab in tabs { tab.close() }
        tabs = []
        activeID = nil
    }

    // MARK: - 切换

    func select(_ id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        activeID = id
    }

    /// ⌘1–9：按顺序选第 n 个；⌘0 选最后一个（和浏览器一致）。
    func select(index: Int) {
        guard !tabs.isEmpty else { return }
        let clamped = index < 0 ? tabs.count - 1 : min(index, tabs.count - 1)
        activeID = tabs[clamped].id
    }

    /// ⌘⇧[ / ⌘⇧]：左右切。
    func select(offset: Int) {
        guard let activeID,
              let index = tabs.firstIndex(where: { $0.id == activeID }),
              !tabs.isEmpty else { return }
        let count = tabs.count
        let next = ((index + offset) % count + count) % count
        self.activeID = tabs[next].id
    }
}
