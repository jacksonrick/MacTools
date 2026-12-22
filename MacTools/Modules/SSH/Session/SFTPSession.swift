import AppKit
import Foundation

/// 本地目录里的一项。
struct LocalItem: Identifiable, Hashable, Sendable {
    var id: String { url.path }
    let url: URL
    let name: String
    let isDirectory: Bool
    let size: UInt64
    let modified: Date?

    var iconName: String {
        if isDirectory { return "folder.fill" }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg": return "photo"
        case "zip", "gz", "tgz", "bz2", "xz", "7z", "rar": return "archivebox"
        case "txt", "md", "log", "json", "yml", "yaml", "toml", "conf", "ini": return "doc.text"
        case "swift", "js", "ts", "py", "go", "rs", "c", "h", "cpp", "java", "sh": return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }
}

/// 标签页的公共外壳。终端标签和 SFTP 标签混在同一条标签栏里，
/// 所以状态点、标题、关闭这些必须有一个统一入口。
@MainActor
protocol SSHTab: AnyObject, Identifiable {
    /// 显式写死成 `UUID`：`Identifiable` 的 `id` 是关联类型，
    /// 通过 `any SSHTab` 访问会退化成 `any Hashable`，没法当字典键/比较。
    var id: UUID { get }
    var host: SSHHost { get }
    var title: String { get }
    /// 状态栏左侧的副标题：统一用 `user@host:port`，两种会话看起来是一回事。
    var subtitle: String { get }
    var tabPhase: SSHTabPhase { get }
    /// 失败原因，状态栏直接展示。终端给 ssh 的 stderr 摘要；
    /// SFTP 返回 nil —— 它的详情由面板自己的失败态承担（见 `SFTPSession.failureReason`）。
    var failureReason: String? { get }
    /// 关标签前要不要二次确认（连着 / 正在传输），返回的是要给人看的那句话；
    /// nil = 可以直接关（会话已经断了、或者本来就没连上）。
    var closingWarning: String? { get }
    var remoteTitle: String? { get }
    func reconnect()
    func close()
}

enum SSHTabPhase: Equatable {
    case idle
    case connecting
    case ready
    case detached
    case failed

    var isAlive: Bool { self == .connecting || self == .ready }
}

/// 一条 SFTP 标签：本地目录 ↔ 远端目录。
///
/// 为什么是"标签"而不是"终端里的一个面板"：最终形态是 SSH/SFTP 混排的多标签
/// （决策 3），而且 SFTP 需要整块横向空间做双栏，塞进终端侧边会两边都难用。
@Observable
@MainActor
final class SFTPSession: SSHTab {

    enum Transfer: Equatable {
        case idle
        case running(name: String, fraction: Double)
        case finished(String)
        case failed(String)
    }

    let id = UUID()
    let host: SSHHost
    let title: String

    var phase: SSHTabPhase = .connecting
    var remoteTitle: String? { nil }
    var tabPhase: SSHTabPhase { phase }
    var subtitle: String { host.endpoint }

    /// 关标签前的确认文案。传输中 / 已连接都要拦一下：
    /// 标签上的 × 只有 13pt，误点一下就断了，传到一半的文件也会留在那儿。
    var closingWarning: String? {
        if case .running(let name, let fraction) = transfer {
            return "正在传输「\(name)」（\(Int(fraction * 100))%），关闭会中断传输，已传的部分可能不完整。"
        }
        switch phase {
        case .ready:
            return "SFTP 连接还开着，关闭会断开。"
        case .connecting:
            return "正在连接服务器，关闭会取消这次连接。"
        case .idle, .detached, .failed:
            return nil
        }
    }
    /// SFTP 的失败原因**不给状态栏**：SFTP 面板右栏有一整块失败态，能折行、能整段选中
    /// 复制（命令都在里面）。窗口底部状态栏只留「连接失败」四个字，
    /// 否则同一段错误会在两处各说一遍（用户报过这个重复）。
    var failureReason: String? { nil }

    var localPath: URL
    var remotePath: String = "."
    var localItems: [LocalItem] = []
    var remoteItems: [SFTPEntry] = []
    var localSelection: URL?
    var remoteSelection: String?

    /// 本地那栏是否显示隐藏文件。
    ///
    /// 默认**显示**：真正要传到服务器上的常常就是 `.env`、`.htaccess`、`.github/`
    /// 这类点文件，藏起来的结果是"我明明有这个文件，工具里却找不到"。
    /// 开关写在 `UserDefaults` 里，跨标签、跨启动都是同一个选择。
    var showsHiddenLocal: Bool = SFTPSession.storedShowsHidden {
        didSet {
            guard showsHiddenLocal != oldValue else { return }
            SFTPSession.storedShowsHidden = showsHiddenLocal
            loadLocal()
        }
    }

    private static let showsHiddenKey = "ssh.sftp.showsHiddenLocal"
    private static var storedShowsHidden: Bool {
        get { UserDefaults.standard.object(forKey: showsHiddenKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: showsHiddenKey) }
    }

    var transfer: Transfer = .idle
    /// 一行的错误提示（目录没权限、删除失败……），不弹窗。
    var notice: String?
    /// 本地那栏自己的问题（读不出来 / 没权限）。
    ///
    /// **不能和 `notice` 共用**：`reloadRemote()` 成功时会 `notice = nil`，而它在
    /// `connect()` 里紧跟着 `loadLocal()` 跑 —— 本地那栏的"没有权限"刚写进去就被抹掉，
    /// 用户看到的只剩"这个目录是空的"（`~/Documents` 明明有一堆文件）。两件事分开存。
    var localNotice: String?
    /// 目录里其实有东西，只是全是点文件、被「隐藏点文件」挡掉了。
    /// 空列表要能说清是哪一种"空"，否则用户第一反应是工具坏了。
    var localOnlyHiddenFiles: Bool = false
    /// 常用目录来自 store（全局一份、落库），这里只读。
    var bookmarks: [String] { store.bookmarks }

    @ObservationIgnored private let store: SSHStore
    @ObservationIgnored private let connection: SFTPConnection
    @ObservationIgnored private var started = false
    @ObservationIgnored private var transferTask: Task<Void, Never>?

    init(host: SSHHost, store: SSHStore, autoAcceptHostKey: Bool = false) {
        self.host = host
        self.title = host.name.isEmpty ? host.host : host.name
        self.store = store
        self.connection = SFTPConnection(host: host, autoAcceptHostKey: autoAcceptHostKey)
        self.localPath = FileManager.default.homeDirectoryForCurrentUser
    }

    #if DEBUG
    /// 只给抓版式快照用：不连服务器，直接编一个"已连上"的状态。
    /// 走同一条渲染路径，所以版式和真实 SFTP 面板一致（除了数据是假的）。
    static func preview(host: SSHHost, store: SSHStore) -> SFTPSession {
        let session = SFTPSession(host: host, store: store)
        session.started = true          // 拦住 start()，别真去联网
        session.phase = .ready
        session.remotePath = "/var/www/mactools"
        session.loadLocal()             // 本地那栏用真实家目录，反正不联网
        let base = session.remotePath
        // 时间各不相同：三列（名称 / 更新时间 / 大小）的版式与排序箭头一眼就能核出来。
        let now = Date()
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        session.remoteItems = [
            SFTPEntry(name: "releases", path: "\(base)/releases", isDirectory: true, size: 0, modified: ago(2), permissions: nil),
            SFTPEntry(name: "shared", path: "\(base)/shared", isDirectory: true, size: 0, modified: ago(30), permissions: nil),
            SFTPEntry(name: "current", path: "\(base)/current", isDirectory: true, size: 0, modified: ago(0.5), permissions: nil),
            SFTPEntry(name: "deploy.sh", path: "\(base)/deploy.sh", isDirectory: false, size: 2_418, modified: ago(0.2), permissions: nil),
            SFTPEntry(name: "nginx.conf.example", path: "\(base)/nginx.conf.example", isDirectory: false, size: 19_604, modified: ago(73), permissions: nil),
            SFTPEntry(name: "mactools-1.4.2.tar.gz", path: "\(base)/mactools-1.4.2.tar.gz", isDirectory: false, size: 8_734_208, modified: ago(26 * 24), permissions: nil),
        ]
        session.remoteSelection = "\(base)/mactools-1.4.2.tar.gz"
        session.transfer = .running(name: "mactools-1.4.2.tar.gz", fraction: 0.62)
        return session
    }
    #endif

    // MARK: - 生命周期

    func start() {
        guard !started else { return }
        started = true
        Task { await connect() }
    }

    private func connect() async {
        phase = .connecting
        // 本地那一栏不依赖网络，先列出来，用户能立刻看到东西。
        loadLocal()

        do {
            try await connection.connect()
            // 主机设了「默认目录」就直接进去（SFTP 最常见的用途是往固定站点传文件，
            // 每次都从家目录点三四层很烦）。目录不存在 / 不是目录时回落到登录目录，
            // 并且明确说一句 —— 静默换目录会让人以为连错了机器。
            var fallbackNotice: String?
            let wanted = (host.defaultRemotePath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !wanted.isEmpty, let resolved = await connection.resolveDirectory(wanted) {
                remotePath = resolved
            } else {
                remotePath = await connection.absolutePath(".")
                if !wanted.isEmpty {
                    fallbackNotice = "默认目录「\(wanted)」在服务器上不存在或不可读，已回到登录目录。"
                }
            }
            phase = .ready
            await reloadRemote()
            // `reloadRemote` 成功时会把 notice 清空，所以这句要在它之后写。
            if let fallbackNotice { notice = fallbackNotice }
        } catch {
            phase = .failed
            notice = readable(error)
        }
    }

    func close() {
        transferTask?.cancel()
        let connection = self.connection
        Task { await connection.disconnect() }
    }

    func reconnect() {
        phase = .connecting
        notice = nil
        Task {
            await connection.disconnect()
            await connect()
        }
    }

    // MARK: - 本地

    func loadLocal() {
        let url = localPath
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        var options: FileManager.DirectoryEnumerationOptions = []
        if !showsHiddenLocal { options.insert(.skipsHiddenFiles) }

        // 不再用 `try?` 把错误吞成空数组：`~/Documents`、`~/Desktop`、`~/Downloads`
        // 是 TCC（隐私与安全性 › 文件与文件夹）保护的目录，被拒时 `contentsOfDirectory`
        // 直接抛 EPERM，吞掉之后界面上和"空目录"完全一样，用户只会以为工具坏了。
        do {
            let items = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: keys,
                options: options
            )
            localItems = items.compactMap { itemURL -> LocalItem? in
                let values = try? itemURL.resourceValues(forKeys: Set(keys))
                let isDirectory = values?.isDirectory ?? false
                return LocalItem(
                    url: itemURL,
                    name: itemURL.lastPathComponent,
                    isDirectory: isDirectory,
                    size: UInt64(values?.fileSize ?? 0),
                    modified: values?.contentModificationDate
                )
            }
            .sorted { left, right in
                if left.isDirectory != right.isDirectory { return left.isDirectory }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
            localNotice = nil
            localOnlyHiddenFiles = localItems.isEmpty
                && !showsHiddenLocal
                && Self.hasOnlyHiddenEntries(at: url)
        } catch {
            localItems = []
            localOnlyHiddenFiles = false
            localNotice = Self.describeLocalFailure(error, at: url)
        }
    }

    /// 打开「隐私与安全性 › 文件与文件夹」。
    ///
    /// 直接用系统给的深链落到那一页，比让用户自己在设置里找三级目录靠谱。
    func openFilesAndFoldersSettings() {
        if let deepLink = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"),
           NSWorkspace.shared.open(deepLink) { return }
        // 极少数系统版本上这个锚点会被忽略：退回隐私与安全性首页，至少还在那一层。
        if let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(fallback)
        }
    }

    /// 目录里是不是"只有点文件"（`.env` / `.gitignore` 之类）。
    private static func hasOnlyHiddenEntries(at url: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return false }
        return !names.isEmpty && names.allSatisfy { $0.hasPrefix(".") }
    }

    /// 本地目录读不出来时，给一句能照着做的话。
    ///
    /// 关键是把"被系统拦了"和"真的读不到"分开：
    /// - 被 TCC 拦（EPERM）：说清是哪个文件夹、去哪个开关、要不要重启；
    /// - 其它错误：原文照搬，附上 domain + code，复现时能对上号。
    static func describeLocalFailure(_ error: Error, at url: URL) -> String {
        let nsError = error as NSError
        let protected = ProtectedFolder.title(for: url)
        // POSIX 兜底：外置卷 / 网络卷有时直接抛 EPERM 而不是 Cocoa 的 257。
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        let rootDomain = underlying?.domain ?? nsError.domain
        let rootCode = underlying?.code ?? nsError.code
        let denied = (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoPermissionError)
            || (rootDomain == NSPOSIXErrorDomain && (rootCode == EPERM || rootCode == EACCES))

        guard denied else {
            return "读不出「\(url.lastPathComponent)」：\(nsError.localizedDescription)（\(nsError.domain) \(nsError.code)）"
        }

        let subject = protected ?? "这个目录"
        return """
        系统没有允许 MacTools 读取\(subject)。

        去 系统设置 › 隐私与安全性 › 文件与文件夹，把 MacTools 的\(subject)打开，再点「重试」。
        开关本来就是开的就退出重开一次 MacTools —— 授权可能记在了换签名之前的旧副本上。

        （\(nsError.domain) \(nsError.code)）
        """
    }

    /// 受「文件与文件夹」保护的那几个目录，只用来把错误说成人话。
    private enum ProtectedFolder {
        static func title(for url: URL) -> String? {
            let path = url.standardizedFileURL.path
            let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
            if path == home + "/Documents" { return "「文稿」文件夹" }
            if path == home + "/Desktop" { return "「桌面」文件夹" }
            if path == home + "/Downloads" { return "「下载」文件夹" }
            if path.hasPrefix("/Volumes/") { return "外置卷宗" }
            return nil
        }
    }


    func openLocal(_ item: LocalItem) {
        if item.isDirectory {
            localPath = item.url
            localSelection = nil
            loadLocal()
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([item.url])
        }
    }

    func localUp() {
        let parent = localPath.deletingLastPathComponent()
        guard parent.path != localPath.path else { return }
        localPath = parent
        localSelection = nil
        loadLocal()
    }

    func addBookmark() {
        store.addBookmark(path: localPath.path)
    }

    func removeBookmark(_ path: String) {
        store.removeBookmark(path: path)
    }

    // MARK: - 远端

    func reloadRemote() async {
        guard phase == .ready else { return }
        do {
            remoteItems = try await connection.list(remotePath)
            notice = nil
            // 刷新后旧选中项可能已经不存在了。
            if let selection = remoteSelection,
               !remoteItems.contains(where: { $0.path == selection }) {
                remoteSelection = nil
            }
        } catch {
            notice = readable(error)
        }
    }

    func openRemote(_ entry: SFTPEntry) {
        if entry.isDirectory {
            remotePath = entry.path
            remoteSelection = nil
            Task { await reloadRemote() }
        }
    }

    func remoteUp() {
        remotePath = SFTPConnection.parent(of: remotePath)
        remoteSelection = nil
        Task { await reloadRemote() }
    }

    func goRemote(to path: String) {
        remotePath = path
        remoteSelection = nil
        Task { await reloadRemote() }
    }

    func createRemoteFolder(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let path = SFTPConnection.join(remotePath, trimmed)
        Task {
            do {
                try await connection.createDirectory(path)
                await reloadRemote()
            } catch {
                notice = readable(error)
            }
        }
    }

    func deleteRemoteSelection() {
        guard let path = remoteSelection,
              let entry = remoteItems.first(where: { $0.path == path }) else { return }
        Task {
            do {
                try await connection.delete(entry)
                remoteSelection = nil
                await reloadRemote()
            } catch {
                notice = readable(error)
            }
        }
    }

    // MARK: - 传输

    /// 把选中的本地项传到远端当前目录。目录会连子目录一起传。
    func uploadSelection() {
        guard let url = localSelection else { return }
        let destination = SFTPConnection.join(remotePath, url.lastPathComponent)
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        runTransfer(name: url.lastPathComponent) { [connection] progress in
            if isDirectory {
                try await connection.uploadDirectory(url, to: destination, progress: progress)
            } else {
                try await connection.upload(url, to: destination, progress: progress)
            }
        } onFinish: { [weak self] in
            await self?.reloadRemote()
        }
    }

    /// 从访达拖到右栏：把这些文件 / 目录传到当前远端目录。
    ///
    /// 和 `uploadSelection` 只差"从哪儿知道要传什么"：拖拽一次可能带进来好几个
    /// （文件、目录混着），所以整批算一次进度、报一次完成，不按单个文件刷。
    /// 目录合并策略和单条上传一致：远端有同名目录就往里补，有同名文件就覆盖。
    func upload(dropped urls: [URL]) {
        let items = urls.filter(\.isFileURL)
        guard !items.isEmpty else { return }
        guard phase == .ready else {
            notice = "连接已断开，先重连再上传。"
            return
        }
        let destination = remotePath
        let name = items.count == 1 ? items[0].lastPathComponent : "\(items.count) 项"
        runTransfer(name: name) { [connection] progress in
            try await connection.upload(items: items, to: destination, progress: progress)
        } onFinish: { [weak self] in
            await self?.reloadRemote()
        }
    }

    /// 把选中的远端项下载到当前本地目录。目录会连子目录一起下。
    /// `reveal: true` 时下载完在访达里选中它（右键「下载并打开所在位置」用）。
    func downloadSelection(reveal: Bool = false) {
        guard let path = remoteSelection,
              let entry = remoteItems.first(where: { $0.path == path }) else { return }
        let destination = localPath.appendingPathComponent(entry.name)

        // 同名就直接盖太粗暴：先问一句。目录是"合并覆盖"，措辞要分开说。
        guard confirmOverwrite(entry) else { return }

        runTransfer(name: entry.name) { [connection] progress in
            if entry.isDirectory {
                try await connection.downloadDirectory(entry, to: destination, progress: progress)
            } else {
                try await connection.download(entry, to: destination, progress: progress)
            }
        } onFinish: { [weak self] in
            self?.loadLocal()
            if reveal {
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            }
        }
    }

    /// 本地已有同名项时问一句。没有就直接放行。
    private func confirmOverwrite(_ entry: SFTPEntry) -> Bool {
        let destination = localPath.appendingPathComponent(entry.name)
        guard FileManager.default.fileExists(atPath: destination.path) else { return true }

        let alert = NSAlert()
        alert.messageText = "本地已存在「\(entry.name)」"
        alert.informativeText = entry.isDirectory
            ? "继续会把目录里同名的文件覆盖掉，本地多出来的文件不动。"
            : "继续会覆盖这个文件。"
        alert.addButton(withTitle: "继续")
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func runTransfer(
        name: String,
        _ body: @escaping @Sendable (@escaping @Sendable (UInt64, UInt64) -> Void) async throws -> Void,
        onFinish: @escaping @MainActor () async -> Void
    ) {
        guard phase == .ready else {
            notice = "连接已断开，先重连再传文件。"
            return
        }
        transferTask?.cancel()
        transfer = .running(name: name, fraction: 0)
        let startedAt = Date()

        transferTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await body { done, total in
                    // 这里不再用 `[weak self]`：外层 `guard let self` 已经把它强引用住了，
                    // 内层再来一次 weak 只会让编译器报「捕获所有权不一致」。
                    Task { @MainActor in
                        // 太小/太快的传输不刷进度：一闪而过的进度条比没有更烦。
                        guard Date().timeIntervalSince(startedAt) > 0.15 else { return }
                        let fraction = total > 0 ? Double(done) / Double(total) : 0
                        self.transfer = .running(name: name, fraction: min(max(fraction, 0), 1))
                    }
                }
                transfer = .finished(name)
                await onFinish()
                // 完成状态保留 3 秒，让用户看到"确实传完了"。
                try? await Task.sleep(for: .seconds(3))
                if case .finished = transfer { transfer = .idle }
            } catch is CancellationError {
                // 被新的传输顶掉：不要标成失败，新任务已经在跑了。
                return
            } catch {
                transfer = .failed(readable(error))
            }
        }
    }

    // MARK: - 工具

    private func readable(_ error: Error) -> String {
        if let failure = error as? SFTPFailure {
            return failure.errorDescription ?? "操作失败"
        }
        // 走到这里说明错误不是 `SFTPConnection` 包装过的（例如传输中途断了），
        // 交给同一套翻译，界面上的文案才一致。
        return CitadelFailure.message(for: error, step: "传输")
    }
}

/// 人类可读的大小。
///
/// `ByteCountFormatter` 初始化要走一遍 ICU 本地化，列表里每行每帧新建一个纯属浪费
/// （几百个文件时滚动会发涩）。这里缓存一个实例，只在主线程用。
@MainActor
func formatByteSize(_ bytes: UInt64) -> String {
    ByteSizeFormatter.shared.string(fromByteCount: Int64(bytes))
}

@MainActor
private enum ByteSizeFormatter {
    static let shared: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.isAdaptive = true
        return formatter
    }()
}
