// `@preconcurrency`：Citadel 的类型大多没有标 `Sendable`（它还在 Swift 5 语言模式下
// 编译）。这层是明确的"我们知道它在单连接上串行使用"，交给 actor 保证互斥。
@preconcurrency import Citadel
import Crypto
import Foundation
import NIOCore
import _CryptoExtras

/// 远端目录里的一项。
struct SFTPEntry: Identifiable, Hashable, Sendable {
    var id: String { path }
    let name: String
    let path: String
    let isDirectory: Bool
    let size: UInt64
    let modified: Date?
    /// 原始权限位（`st_mode`），用于 `rwxr-xr-x` 展示。
    let permissions: UInt32?

    var iconName: String {
        if isDirectory { return "folder.fill" }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg": return "photo"
        case "zip", "gz", "tgz", "bz2", "xz", "7z", "rar": return "archivebox"
        case "txt", "md", "log", "json", "yml", "yaml", "toml", "conf", "ini": return "doc.text"
        case "swift", "js", "ts", "py", "go", "rs", "c", "h", "cpp", "java", "sh": return "chevron.left.forwardslash.chevron.right"
        default: return "doc"
        }
    }
}

/// 一条 SFTP 连接（进程内，Citadel / swift-nio-ssh）。
///
/// 为什么不用系统 `sftp` 命令行：批处理模式没有进度、每批一个进程、
/// 错误只能靠解析文本猜。这里用协议层实现，错误是类型化的。
///
/// 所有方法都在 actor 里串行：两个面板同时 stat 会把一条连接打爆，
/// 而 SFTP 协议本身是单通道的，串行反而更快。
actor SFTPConnection {

    private let host: SSHHost
    /// 是否要求主机指纹已经在 `known_hosts` 里。只有 Debug 探针会传 false —— 界面上的
    /// 每一条连接都必须过这道检查，不许有"先连上再问"的路径。
    private let requiresKnownHost: Bool
    /// 与终端共用同一个设置项（「自动接受首次指纹」）。
    ///
    /// 打开时这道守卫放行：终端那边 ssh 用 `accept-new` 已经把这个策略定下了，
    /// 同一个 App 里两套信任标准会更让人困惑（"终端连上了，SFTP 却说要先确认指纹"）。
    /// 指纹**变了**的情况仍然由 Citadel 之外的链路（终端）负责报错，这里只放行"没有记录"。
    private let autoAcceptHostKey: Bool
    private var client: SSHClient?
    private var sftp: SFTPClient?

    init(host: SSHHost, requiresKnownHost: Bool = true, autoAcceptHostKey: Bool = false) {
        self.host = host
        self.requiresKnownHost = requiresKnownHost
        self.autoAcceptHostKey = autoAcceptHostKey
    }

    var isConnected: Bool { sftp != nil }

    /// 统一把 Citadel 的原始错误翻成"哪个动作 + 什么原因"。
    private func run<T>(_ step: String, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            throw SFTPFailure.message(CitadelFailure.message(for: error, step: step))
        }
    }

    // MARK: - 连接

    func connect() async throws {
        guard sftp == nil else { return }

        // 主机指纹必须已经在 known_hosts 里 —— 也就是用户先在终端标签里
        // 确认过一次。终端那条路走系统 ssh、这条路走 Citadel，两条共用同一份
        // 信任库，才不会出现"终端已经信了、SFTP 又问一遍"或者反过来静默信任。
        // 例外是打开了「自动接受首次指纹」：那说明用户接受"没有记录就直接连"，
        // 终端那边同样不问，两条路保持一致。
        let trusted = autoAcceptHostKey || KnownHosts.contains(host: host.host, port: host.port)
        guard !requiresKnownHost || trusted else {
            let entry = KnownHosts.query(host: host.host, port: host.port)
            throw SFTPFailure.message(
                """
                known_hosts 里还没有 \(entry) 的指纹，为安全起见不自动信任。

                先做一次真正的连接、看到 yes/no 时确认一次即可：
                在终端标签里连这台主机，或在终端里执行 ssh -p \(host.port) \(host.username)@\(host.host)
                """
            )
        }

        let auth = try authenticationMethod()
        nonisolated(unsafe) let method = auth
        var settings = SSHClientSettings(
            host: host.host,
            port: host.port,
            authenticationMethod: { method },
            hostKeyValidator: .acceptAnything()
        )
        settings.connectTimeout = .seconds(15)

        let probeCommand = "sftp -P \(host.port) \(host.username)@\(host.host)"
        let client: SSHClient
        do {
            client = try await SSHClient.connect(to: settings)
        } catch {
            throw SFTPFailure.message(
                CitadelFailure.message(for: error, step: "登录", sftpCommand: probeCommand)
            )
        }

        // 打开 sftp 子系统失败时重来一次：有些服务端（或中间的端口转发）会把
        // 新连接上的第一条 channel 掐掉，第二条就正常。只重试一次，不通就报错。
        do {
            self.sftp = try await client.openSFTP()
        } catch {
            try? await client.close()
            if case SFTPError.connectionClosed = error {
                if let retry = try? await Self.reopen(settings: settings) {
                    self.client = retry.client
                    self.sftp = retry.sftp
                    return
                }
            }
            throw SFTPFailure.message(
                CitadelFailure.message(for: error, step: "打开 sftp 子系统", sftpCommand: probeCommand)
            )
        }
        self.client = client
    }

    /// 用一条全新的 SSH 连接重开一次 sftp 子系统。
    private static func reopen(
        settings: SSHClientSettings
    ) async throws -> (client: SSHClient, sftp: SFTPClient) {
        let client = try await SSHClient.connect(to: settings)
        do {
            return (client, try await client.openSFTP())
        } catch {
            try? await client.close()
            throw error
        }
    }

    /// "自动"档能代替的默认私钥，按 OpenSSH 自己的优先级挑。
    ///
    /// 只做私钥、不做 agent：Citadel 是进程内协议实现，`SSH_AUTH_SOCK` 那套要自己
    /// 实现 agent 协议（RSA 签名 + 密钥列表），不在这一版的成本内。列出来是为了
    /// 能在自检里断言顺序，也方便以后加 ecdsa。
    static let defaultIdentityCandidates = ["~/.ssh/id_ed25519", "~/.ssh/id_rsa"]

    private func authenticationMethod() throws -> SSHAuthenticationMethod {
        switch host.authKind {
        case .automatic:
            for candidate in Self.defaultIdentityCandidates {
                let path = (candidate as NSString).expandingTildeInPath
                if FileManager.default.isReadableFile(atPath: path) {
                    return try keyAuthentication(path: path, passphrase: host.password)
                }
            }
            throw SFTPFailure.message(
                """
                这台主机用的是「自动」认证，但本机没有默认私钥（\(Self.defaultIdentityCandidates.joined(separator: "、"))。

                SFTP 走进程内协议实现，读不到 ssh-agent，所以「自动」只能代默认私钥。
                把认证改成「密码」或「密钥」即可；终端标签不受影响，仍可按 agent / 终端里输密码连接。
                """
            )
        case .password:
            return .passwordBased(username: host.username, password: host.password ?? "")
        case .key:
            guard let raw = host.identityPath, !raw.isEmpty else {
                throw SFTPFailure.message("没有选择私钥文件。")
            }
            return try keyAuthentication(path: (raw as NSString).expandingTildeInPath, passphrase: host.password)
        }
    }

    /// 读一个私钥文件并转成 Citadel 的认证方式。`.key` 与 `.automatic` 共用。
    private func keyAuthentication(path: String, passphrase rawPassphrase: String?) throws -> SSHAuthenticationMethod {
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw SFTPFailure.message("读不到私钥：\(path)")
        }
        // 私钥口令（若有）在表单里是同一个 password 字段。
        let passphrase = rawPassphrase.flatMap { $0.isEmpty ? nil : Data($0.utf8) }

        if contents.contains("BEGIN OPENSSH PRIVATE KEY") {
            if let key = try? Curve25519.Signing.PrivateKey(sshEd25519: contents, decryptionKey: passphrase) {
                return .ed25519(username: host.username, privateKey: key)
            }
            if let key = try? Insecure.RSA.PrivateKey(sshRsa: contents, decryptionKey: passphrase) {
                return .rsa(username: host.username, privateKey: key)
            }
        }
        // 老式 PEM（`BEGIN RSA PRIVATE KEY`）也走同一条解析。
        if let key = try? Insecure.RSA.PrivateKey(sshRsa: contents, decryptionKey: passphrase) {
            return .rsa(username: host.username, privateKey: key)
        }
        throw SFTPFailure.message(
            "这个私钥读不出来：格式还不支持（当前支持 ed25519 / RSA），或者它加了口令而这边的口令是空的。"
        )
    }

    func disconnect() async {
        if let client {
            try? await client.close()
        }
        client = nil
        sftp = nil
    }

    // MARK: - 目录

    func list(_ rawPath: String) async throws -> [SFTPEntry] {
        guard let sftp else { throw SFTPFailure.message("连接已断开。") }
        let path = rawPath.isEmpty ? "." : rawPath
        let names = try await run("读目录") { try await sftp.listDirectory(atPath: path) }

        var entries: [SFTPEntry] = []
        for item in names {
            for component in item.components {
                let name = component.filename
                // `.` / `..` 不展示：SFTP 面板有面包屑和"上一级"，多这两行只会让人误点。
                if name == "." || name == ".." || name.isEmpty { continue }
                let attributes = component.attributes
                let permissions = attributes.permissions
                let isDirectory = permissions.map { ($0 & 0o170000) == 0o040000 } ?? false
                entries.append(SFTPEntry(
                    name: name,
                    path: Self.join(path, name),
                    isDirectory: isDirectory,
                    size: attributes.size ?? 0,
                    modified: attributes.accessModificationTime?.modificationTime,
                    permissions: permissions
                ))
            }
        }
        return entries.sorted { left, right in
            if left.isDirectory != right.isDirectory { return left.isDirectory }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
    }

    /// 把相对路径解析成绝对路径（用于初始目录 `~` → `/home/user`）。
    func absolutePath(_ path: String) async -> String {
        guard let sftp else { return path }
        if let resolved = try? await sftp.getRealPath(atPath: path) {
            return resolved
        }
        return path
    }

    /// 主机表单里填的「默认目录」→ 可用的绝对路径。不可用（不存在 / 不是目录 / 没权限）返回 nil。
    ///
    /// 为什么不能直接 `getRealPath` 后就用：SFTP 的 realpath 对不存在的路径**也会**
    /// 返回一个拼好的字符串（服务端原样回声），照它进去只会得到一句"读目录失败"。
    /// 所以这里再 stat 一次确认它真的是目录。
    func resolveDirectory(_ rawPath: String) async -> String? {
        guard let sftp else { return nil }
        let candidate = Self.expand(rawPath)
        guard candidate != "." else {
            // 空 / `~`：直接问服务端"家目录在哪"，避免拿 "." 当路径到处传。
            return (try? await sftp.getRealPath(atPath: ".")) ?? "."
        }
        guard let resolved = try? await sftp.getRealPath(atPath: candidate),
              let attributes = try? await sftp.getAttributes(at: resolved) else { return nil }
        let mode = attributes.permissions ?? 0
        guard (mode & 0o170000) == 0o040000 else { return nil }
        return resolved
    }

    /// 把 `~` / `~/xxx` 折成 SFTP 认的写法。
    ///
    /// `~` 是 **shell** 的语法，SFTP 服务端不展开它 —— 直接把 `~/www` 发过去会得到
    /// "没有这个路径"。所以开头的 `~` 换成 `.`（服务端会把相对路径按登录目录解析），
    /// 其余原样保留。静态 + 内可见是为了能在自检里断言（联网那部分没法测）。
    static func expand(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "~" { return "." }
        if trimmed.hasPrefix("~/") { return "." + String(trimmed.dropFirst(1)) }
        return trimmed
    }

    func createDirectory(_ path: String) async throws {
        guard let sftp else { throw SFTPFailure.message("连接已断开。") }
        try await run("新建目录") { try await sftp.createDirectory(atPath: path) }
    }

    func delete(_ entry: SFTPEntry) async throws {
        guard let sftp else { throw SFTPFailure.message("连接已断开。") }
        try await run(entry.isDirectory ? "删除目录" : "删除文件") {
            if entry.isDirectory {
                try await sftp.rmdir(at: entry.path)
            } else {
                try await sftp.remove(at: entry.path)
            }
        }
    }

    func rename(_ path: String, to newPath: String) async throws {
        guard let sftp else { throw SFTPFailure.message("连接已断开。") }
        try await run("重命名") { try await sftp.rename(at: path, to: newPath) }
    }

    /// 新建一个空文件（"新建文件"比"新建目录"用得多：先建再下载/编辑）。
    func createFile(_ path: String) async throws {
        guard let sftp else { throw SFTPFailure.message("连接已断开。") }
        try await run("新建文件") {
            try await sftp.withFile(filePath: path, flags: [.write, .create, .truncate]) { _ in }
        }
    }

    // MARK: - 传输

    /// 下载到本地。`progress(done, total)` 大约每 256KB 回调一次（节流写在循环里）。
    func download(
        _ entry: SFTPEntry,
        to localURL: URL,
        progress: @escaping @Sendable (UInt64, UInt64) -> Void
    ) async throws {
        guard let sftp else { throw SFTPFailure.message("连接已断开。") }

        try await sftp.withFile(filePath: entry.path, flags: .read) { file in
            let total = (try? await file.readAttributes().size) ?? entry.size
            guard FileManager.default.createFile(atPath: localURL.path, contents: nil) else {
                throw SFTPFailure.message("无法写入本地文件：\(localURL.path)")
            }
            let handle = try FileHandle(forWritingTo: localURL)
            defer { try? handle.close() }

            var offset: UInt64 = 0
            while true {
                let chunk = try await file.read(from: offset, length: 32 * 1024)
                let count = chunk.readableBytes
                if count == 0 { break }
                try handle.write(contentsOf: chunk.readableBytesView)
                offset += UInt64(count)
                if offset % (256 * 1024) < UInt64(count) || offset == total {
                    try Task.checkCancellation()
                    progress(offset, total)
                }
            }
            progress(offset, max(total, offset))
        }
    }

    /// 从本地上传。已存在则覆盖（冲突策略留给 P1，v1 先保证"能传"）。
    func upload(
        _ localURL: URL,
        to remotePath: String,
        progress: @escaping @Sendable (UInt64, UInt64) -> Void
    ) async throws {
        guard let sftp else { throw SFTPFailure.message("连接已断开。") }
        let attributes = try? FileManager.default.attributesOfItem(atPath: localURL.path)
        let total = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0

        guard let handle = try? FileHandle(forReadingFrom: localURL) else {
            throw SFTPFailure.message("读不到本地文件：\(localURL.path)")
        }
        defer { try? handle.close() }

        try await sftp.withFile(
            filePath: remotePath,
            flags: [.write, .create, .truncate]
        ) { file in
            var offset: UInt64 = 0
            while let data = try handle.read(upToCount: 64 * 1024), !data.isEmpty {
                let buffer = ByteBuffer(bytes: data)
                try await file.write(buffer, at: offset)
                offset += UInt64(data.count)
                if offset % (256 * 1024) < UInt64(data.count) || offset == total {
                    try Task.checkCancellation()
                    progress(offset, max(total, offset))
                }
            }
            progress(offset, max(total, offset))
        }
    }

    // MARK: - 目录传输

    /// 递归上传一个目录。
    ///
    /// 分工：远端先照本地的层级建目录（SFTP 的 mkdir 不建父目录），再逐个文件走 `upload`。
    /// `progress` 报的是**整个目录**的累计字节数 —— 界面中间只有一个进度指示，
    /// 按单个文件报会让它在每个文件开头从 0 重新跳一次，看起来像传了很多遍。
    func uploadDirectory(
        _ localURL: URL,
        to remotePath: String,
        progress: @escaping @Sendable (UInt64, UInt64) -> Void
    ) async throws {
        guard sftp != nil else { throw SFTPFailure.message("连接已断开。") }
        try await upload(files: Self.localFiles(in: localURL), to: remotePath, progress: progress)
    }

    /// 递归上传一份已经列好的本地文件清单。
    ///
    /// 单独抽出来是为了**只扫一遍树**：拖一批东西进来时，外层要先算出总字节才能
    /// 给出整批进度，那次扫描的结果直接拿来传，不必再走一遍 `localFiles`。
    private func upload(
        files: [LocalFile],
        to remotePath: String,
        progress: @escaping @Sendable (UInt64, UInt64) -> Void
    ) async throws {
        guard sftp != nil else { throw SFTPFailure.message("连接已断开。") }

        let total = files.reduce(UInt64(0)) { $0 + $1.size }
        try await ensureDirectory(remotePath)

        var done: UInt64 = 0
        for file in files {
            // 被新的传输顶掉时能立刻停下：目录可能是几千个文件，
            // 只靠"外层 Task 取消"的话它会一直传到结束。
            try Task.checkCancellation()
            let target = Self.join(remotePath, file.relative)
            try await ensureDirectory(Self.parent(of: target))
            let base = done
            try await upload(file.url, to: target) { sent, _ in
                progress(base + sent, max(total, base + sent))
            }
            done += file.size
        }
        // 空目录 / 全是空文件：也要给一次收尾回调，否则进度停在 0 不动。
        progress(min(done, max(total, done)), max(total, done))
    }

    /// 一批本地项（文件 / 目录混着）传到同一个远端目录 —— 从访达拖进右栏走这里。
    ///
    /// 进度按**整批**累计字节算，不按单个文件报：一次拖 20 个文件时，
    /// 每换一个文件进度条就归零跳一次，看起来像传了 20 遍。
    func upload(
        items: [URL],
        to remoteDirectory: String,
        progress: @escaping @Sendable (UInt64, UInt64) -> Void
    ) async throws {
        guard sftp != nil else { throw SFTPFailure.message("连接已断开。") }

        // 先把每一项要传的东西点清：目录要递归列一遍才拿得到总字节，
        // 顺带这份清单就是后面要传的东西，不用下一轮再扫一遍。
        var plans: [Plan] = []
        for url in items {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            let destination = Self.join(remoteDirectory, url.lastPathComponent)
            if isDirectory {
                let files = Self.localFiles(in: url)
                plans.append(Plan(url: url, destination: destination,
                                  files: files, bytes: files.reduce(UInt64(0)) { $0 + $1.size }))
            } else {
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size]
                    .flatMap { ($0 as? NSNumber)?.uint64Value } ?? 0
                plans.append(Plan(url: url, destination: destination, files: nil, bytes: size))
            }
        }
        let total = plans.reduce(UInt64(0)) { $0 + $1.bytes }

        var done: UInt64 = 0
        for plan in plans {
            try Task.checkCancellation()
            let base = done
            if let files = plan.files {
                try await upload(files: files, to: plan.destination) { sent, _ in
                    progress(base + sent, max(total, base + sent))
                }
            } else {
                try await upload(plan.url, to: plan.destination) { sent, _ in
                    progress(base + sent, max(total, base + sent))
                }
            }
            done += plan.bytes
        }
        progress(min(done, max(total, done)), max(total, done))
    }

    /// 拖进来的一个本地项：`files` 非 nil 表示它是目录（已列好清单）。
    private struct Plan {
        let url: URL
        let destination: String
        let files: [LocalFile]?
        let bytes: UInt64
    }


    /// 递归下载一个目录。
    ///
    /// 先扫一遍远端树拿总大小，进度条才有分母；再逐个文件下载。
    /// 目录结构按需在本地 `createDirectory(withIntermediateDirectories:)` 建出来。
    func downloadDirectory(
        _ entry: SFTPEntry,
        to localURL: URL,
        progress: @escaping @Sendable (UInt64, UInt64) -> Void
    ) async throws {
        guard sftp != nil else { throw SFTPFailure.message("连接已断开。") }

        var files: [RemoteFile] = []
        try await collectFiles(at: entry.path, prefix: "", into: &files)
        let total = files.reduce(UInt64(0)) { $0 + $1.size }

        let manager = FileManager.default
        do {
            try manager.createDirectory(at: localURL, withIntermediateDirectories: true)
        } catch {
            throw SFTPFailure.message("无法在本地建目录：\(localURL.path)")
        }

        var done: UInt64 = 0
        for file in files {
            try Task.checkCancellation()
            let target = localURL.appendingPathComponent(file.relative)
            let parent = target.deletingLastPathComponent()
            do {
                try manager.createDirectory(at: parent, withIntermediateDirectories: true)
            } catch {
                throw SFTPFailure.message("无法在本地建目录：\(parent.path)")
            }
            let base = done
            let stub = SFTPEntry(
                name: file.name,
                path: file.path,
                isDirectory: false,
                size: file.size,
                modified: nil,
                permissions: nil
            )
            try await download(stub, to: target) { got, _ in
                progress(base + got, max(total, base + got))
            }
            done += file.size
        }
        progress(min(done, max(total, done)), max(total, done))
    }

    /// 远端建目录：已存在就跳过，父级逐级补齐。
    ///
    /// 不用"catch 掉已存在错误"来判断 —— SFTP v3 的失败只有 `SSH_FX_FAILURE` 这类
    /// 笼统状态码，拿不到 `EEXIST`。所以先 `stat`，不是目录就明确报错（否则后面
    /// 往里写文件会得到一串莫名其妙的失败）。
    private func ensureDirectory(_ path: String) async throws {
        guard let sftp else { throw SFTPFailure.message("连接已断开。") }
        guard !path.isEmpty, path != "/", path != "." else { return }

        if let attributes = try? await sftp.getAttributes(at: path) {
            let mode = attributes.permissions ?? 0
            guard (mode & 0o170000) == 0o040000 else {
                throw SFTPFailure.message("服务器上已经有同名文件「\(path)」，不能再建目录。")
            }
            return
        }

        let parent = Self.parent(of: path)
        if parent != path { try await ensureDirectory(parent) }

        do {
            try await sftp.createDirectory(atPath: path)
        } catch {
            // 刚才 stat 不到、现在又在了：别的进程抢先建了。再查一次，是目录就算成功。
            if (try? await sftp.getAttributes(at: path)) != nil { return }
            throw SFTPFailure.message(CitadelFailure.message(for: error, step: "新建目录"))
        }
    }

    /// 要上传的一个本地文件：真实路径 + 相对被选目录的路径 + 大小。
    struct LocalFile {
        let url: URL
        let relative: String
        let size: UInt64
    }

    private struct RemoteFile {
        let name: String
        let path: String
        let relative: String
        let size: UInt64
    }

    /// 本地目录下的全部普通文件（`relative` 相对被拖进来的那个目录）。
    ///
    /// **整目录上传时仍然跳过点文件**（左右列表里都能看到它们，`showsHiddenLocal` 控制）：
    /// 一次拖一个目录进去，跟着走的通常是 `.DS_Store`、`.git/` 这类本机状态，
    /// 到服务器上只会添乱。想传某个点文件，在左栏里**单独选中它**上传即可 ——
    /// 那条路走 `upload`，不经过这里。
    ///
    /// 静态 + 内可见是为了能在自检里断言相对路径算得对 —— 联网那部分没法测，
    /// 但"远端的目录层级从哪来"就靠这个 `relative`。
    static func localFiles(in root: URL) -> [LocalFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles],
            errorHandler: nil
        ) else { return [] }

        let rootPath = root.standardizedFileURL.path
        var result: [LocalFile] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            var relative = url.standardizedFileURL.path
            if relative.hasPrefix(rootPath + "/") {
                relative = String(relative.dropFirst(rootPath.count + 1))
            }
            result.append(LocalFile(url: url, relative: relative, size: UInt64(values?.fileSize ?? 0)))
        }
        return result
    }

    private func collectFiles(
        at path: String,
        prefix: String,
        into result: inout [RemoteFile]
    ) async throws {
        for entry in try await list(path) {
            let relative = prefix.isEmpty ? entry.name : prefix + "/" + entry.name
            if entry.isDirectory {
                try await collectFiles(at: entry.path, prefix: relative, into: &result)
            } else {
                result.append(RemoteFile(
                    name: entry.name,
                    path: entry.path,
                    relative: relative,
                    size: entry.size
                ))
            }
        }
    }

    // MARK: - 路径

    static func join(_ directory: String, _ name: String) -> String {        if directory == "/" { return "/" + name }
        if directory.hasSuffix("/") { return directory + name }
        return directory + "/" + name
    }

    /// 上一级。根目录返回自身。
    static func parent(of path: String) -> String {
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/") else { return "/" }
        if slash == trimmed.startIndex { return "/" }
        return String(trimmed[..<slash])
    }
}

enum SFTPFailure: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        }
    }
}

/// 把 Citadel / NIO 的错误翻成人话。
///
/// 为什么必须有这一层：`SFTPError` 是**没有 rawValue** 的枚举，它的
/// `localizedDescription` 只会拼出 `Citadel.SFTPError error 6.` 这种东西 ——
/// 那个 6 是编译器给 case 编的号（`connectionClosed` 恰好是 6），既不是协议里的
/// 状态码，也没有任何可读信息。用户看到它只能来问"这是什么意思"。
///
/// 所以这里按 case 展开，并把服务端回的状态码和原话一起带出来。
enum CitadelFailure {

    /// - Parameter sftpCommand: 出问题时给用户一条能自己验证的命令（形如 `sftp -P 55 root@1.2.3.4`）。
    static func message(for error: Error, step: String, sftpCommand: String? = nil) -> String {
        let text = rawMessage(for: error, step: step, sftpCommand: sftpCommand)
        #if DEBUG
        // Debug 构建多带一行原始类型：这个错误在界面上是给人看的，
        // 但排查时"到底是哪个 case"只有 `String(reflecting:)` 说得清。
        if !(error is SFTPFailure) {
            return text + "\n\n[\(String(reflecting: error))]"
        }
        #endif
        return text
    }

    private static func rawMessage(for error: Error, step: String, sftpCommand: String?) -> String {
        if let failure = error as? SFTPFailure {
            return failure.errorDescription ?? "\(step)失败"
        }
        if error is AuthenticationFailed {
            return "\(step)失败：用户名或密码不对，或者服务器不接受这种认证方式（比如只允许密钥 / keyboard-interactive）。"
        }
        if let clientError = error as? SSHClientError {
            return "\(step)失败：\(describe(clientError))"
        }
        if let sftpError = error as? SFTPError {
            return "\(step)失败：\(describe(sftpError, sftpCommand: sftpCommand))"
        }
        if let citadelError = error as? CitadelError {
            return "\(step)失败：\(describe(citadelError))"
        }
        let description = (error as NSError).localizedDescription
        return "\(step)失败：\(description.isEmpty ? String(describing: error) : description)"
    }

    private static func describe(_ error: SFTPError, sftpCommand: String?) -> String {
        switch error {
        case .connectionClosed:
            let check = sftpCommand.map { "\n\n在终端里执行 `\($0)` 就能验证这一层：" } ?? "\n\n"
            return """
            服务器收下了 sftp 子系统请求，却没回任何数据就把通道关掉了。
            这里是 SFTP 协议的第一帧（版本握手）就没走通，所以要么服务端的 SFTP 子系统没起来——sshd_config 里 `Subsystem sftp …` 的路径不对、chroot 目录属主/权限不对、或这个用户被 ForceCommand 限制住了；要么服务端回的握手报文不是标准 v3 格式。\(check)命令行 sftp 也进不去就是服务端配置问题；命令行能进、这里不能，那就是客户端要补兼容。
            """
        case .missingResponse:
            return "服务器 15 秒没有回应 sftp 请求，通道可能被防火墙或端口转发丢掉了。"
        case .unsupportedVersion(let version):
            return "服务端只支持 \(String(describing: version))，这个客户端按 v3 通信。"
        case .invalidResponse, .invalidPayload, .unknownMessage, .noResponseTarget:
            return "服务端返回了无法解析的 sftp 报文（实现可能不是 OpenSSH，或中间有代理改写了流量）。"
        case .fileHandleInvalid:
            return "文件句柄失效了，连接应该在传输过程中被重置过。"
        case .errorStatus(let status):
            return describe(status)
        }
    }

    private static func describe(_ status: SFTPMessage.Status) -> String {
        let reason: String
        switch status.errorCode {
        case .permissionDenied:
            reason = "权限不足（SSH_FX_PERMISSION_DENIED），服务端拒绝了这次操作。"
        case .noSuchFile:
            reason = "服务器上没有这个路径（SSH_FX_NO_SUCH_FILE）。"
        case .failure:
            reason = "服务器返回失败（SSH_FX_FAILURE）。"
        case .badMessage:
            reason = "服务端认为请求报文有问题（SSH_FX_BAD_MESSAGE）。"
        case .noConnection:
            reason = "服务端已经没有可用连接（SSH_FX_NO_CONNECTION）。"
        case .connectionLost:
            reason = "服务端那条连接已经断了（SSH_FX_CONNECTION_LOST）。"
        case .unsupportedOperation:
            reason = "服务端不支持这个操作（SSH_FX_OP_UNSUPPORTED）。"
        case .unknown(let code):
            reason = "服务端返回了未定义的状态码 \(code)。"
        case .ok, .eof:
            reason = "服务端返回 \(status.errorCode.debugDescription)。"
        }
        let detail = status.message.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? reason : "\(reason)\n服务端原话：\(detail)"
    }

    private static func describe(_ error: SSHClientError) -> String {
        switch error {
        case .allAuthenticationOptionsFailed:
            return "用户名或密码不对，或者服务器不接受这种认证方式（比如只允许密钥 / keyboard-interactive）。"
        case .unsupportedPasswordAuthentication:
            return "服务器不接受密码认证（sshd_config 里 PasswordAuthentication 是关的）。"
        case .unsupportedPrivateKeyAuthentication:
            return "服务器不接受这把私钥。"
        case .unsupportedHostBasedAuthentication:
            return "服务器不接受主机认证。"
        case .channelCreationFailed:
            return "服务器不允许打开新通道（可能限制了 MaxSessions，或这个用户被限制为只能执行命令）。"
        }
    }

    private static func describe(_ error: CitadelError) -> String {        switch error {
        case .unsupported:
            return "客户端和服务端没有共同支持的算法（KEX / 加密 / 主机密钥 / MAC）。"
        case .unauthorized:
            return "服务端拒绝了这次认证。"
        case .channelCreationFailed, .channelFailure:
            return "服务端不允许再开一个会话通道（可能限制了 MaxSessions，或这个用户被限制为只能执行命令）。"
        case .invalidMac, .invalidSignature, .signingError, .cryptographicError:
            return "加密 / 签名校验失败，多半是两端算法实现不兼容。"
        default:
            return String(describing: error)
        }
    }
}

/// 读系统 `known_hosts`，判断这台主机是否已经被信任过。
///
/// 用 `ssh-keygen -F` 而不是自己解析文件：它的匹配规则（含哈希化主机名）就是
/// OpenSSH 自己的那一套，自己实现必然有偏差。
enum KnownHosts {

    /// `ssh-keygen -F` 的查询串。
    ///
    /// 规则（跟 OpenSSH 写 known_hosts 的方式对齐）：
    /// - 22 端口的普通主机名 → 裸主机名；
    /// - 非 22 端口 → `[host]:port`；
    /// - IPv6 地址**一律**带方括号（22 端口也一样）。
    ///
    /// **`ssh-keygen` 没有 `-p` 参数**（传了会 "Too many arguments" 直接退回 1），
    /// 所以必须自己拼成这个形式。之前就是拿 `-F host -p port` 查的，于是只要端口
    /// 不是 22 就永远"还没确认过指纹"，哪怕终端里刚刚点过 yes。
    static func query(host: String, port: Int) -> String {
        let bare = host
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
        if port == 22, !bare.contains(":") { return bare }
        return "[\(bare)]:\(port)"
    }

    static func contains(host: String, port: Int) -> Bool {
        found(host: host, port: port) != nil
    }

    /// 命中时返回那一行（`host keytype base64`），没命中返回 nil。
    static func found(host: String, port: Int) -> String? {
        let query = query(host: host, port: port)
        let files = effectiveFiles(host: host, port: port)
        guard !files.isEmpty else {
            // 拿不到 `ssh -G`（配置有错、二进制缺失）时退回 ssh-keygen 的默认路径。
            return execute("/usr/bin/ssh-keygen", ["-F", query])
        }
        for file in files {
            if let line = execute("/usr/bin/ssh-keygen", ["-F", query, "-f", file]) {
                return line
            }
        }
        return nil
    }

    /// `ssh` 最终会用哪些 known_hosts 文件。
    ///
    /// 不硬编码 `~/.ssh/known_hosts`：用户可能通过 `Host` 段或 `Include` 改过
    /// `UserKnownHostsFile` / `GlobalKnownHostsFile`，这种情况下硬编码的路径
    /// 会得出"没确认过指纹"的错误结论。`ssh -G` 打印的是**最终生效**的配置。
    private static func effectiveFiles(host: String, port: Int) -> [String] {
        guard let output = execute("/usr/bin/ssh", ["-G", "-p", String(port), host]) else {
            return []
        }
        var files: [String] = []
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            for key in ["userknownhostsfile ", "globalknownhostsfile "] where trimmed.hasPrefix(key) {
                for raw in trimmed.dropFirst(key.count).split(separator: " ") {
                    let path = String(raw)
                    if path.isEmpty || path == "none" { continue }
                    // `-G` 输出的是配置里的原样写法（`~` 不展开）。
                    files.append((path as NSString).expandingTildeInPath)
                }
            }
        }
        return files
    }

    private static func execute(_ tool: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, !output.isEmpty else { return nil }
        return String(decoding: output, as: UTF8.self)
    }
}
