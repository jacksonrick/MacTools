import Darwin
import Foundation

/// 一条 `ssh` 子进程 + 一对 PTY：启动、读、写、改窗口大小、退出。
///
/// 为什么用系统 `/usr/bin/ssh` 而不是自己实现 SSH 协议：
/// `~/.ssh/config`、ssh-agent、FIDO 安全密钥、`keyboard-interactive`（2FA）、
/// `known_hosts` 交互、ProxyJump、算法协商、locale —— 自己实现等于重写一个 ssh 客户端。
/// 用系统 ssh 一行都不用写，行为与「终端.app」完全一致，这正是产品定义里
/// "与 macOS 自带终端类似即可"。代价是密码提示发生在终端里（也和自带终端一样）。
///
/// 三条实现纪律，全都是"流畅与否"的分水岭：
///
/// 1. **子进程必须拿到控制终端**：`fork` + `setsid` + `TIOCSCTTY`（`login_tty` 的做法）。
///    只 `setsid` 不设 ctty 的话 pty 只是三个 fd，不是"这个会话的终端" ——
///    `ssh` 打不开 `/dev/tty`，主机指纹确认、密码提示这些走 tty 的交互全废。
///    细节见 `launch` 的注释。
/// 2. **输出必须合批**：`cat` 一个大文件时 PTY 以几 KB 为粒度狂刷，逐包 `feed`
///    会把主线程打到掉帧。这里攒 8ms 或 64KB 再一次性交出去。
/// 3. **master 不能被 ssh 继承**：子进程持有 master 时父进程永远读不到 EOF，
///    标签会一直停在"已连接"，用户等不到任何断线提示。
///
/// 并发模型：所有 fd 操作都在 `queue`（串行）上；回调切回主线程。
/// 对外接口可以从任意线程调用。
final class SSHTerminalProcess: @unchecked Sendable {

    /// 一次 flush 最多交给 UI 的字节数。超过就立刻冲刷，不等 8ms 节流。
    private static let flushThreshold = 64 * 1024
    /// 合批窗口。8ms ≈ 半帧，再长就能被眼睛看出来（`vim` 翻页会"顿一下"）。
    private static let flushInterval = DispatchTimeInterval.milliseconds(8)
    private static let readChunk = 65536

    private let queue = DispatchQueue(label: "dev.mactools.ssh.pty", qos: .userInitiated)

    private var master: Int32 = -1
    private var pid: pid_t = 0
    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var exitSource: DispatchSourceProcess?

    /// 待交给 UI 的字节。只在 `queue` 上访问。
    private var batch: [UInt8] = []
    private var flushScheduled = false
    /// 待写入 ssh 的字节（写不进去时攒着，等可写事件）。只在 `queue` 上访问。
    private var outbox: [UInt8] = []
    private var closed = false

    private let onData: @MainActor @Sendable (ArraySlice<UInt8>) -> Void
    private let onExit: @MainActor @Sendable (Int32) -> Void

    /// 临时 askpass 脚本（有保存密码时才有），退出时删除。
    private let askpass: SSHAskpass?

    /// 这次连接是否因为"主机指纹还没确认"而没能用上保存的密码。
    /// UI 拿它在终端里先说一句，否则用户会以为"密码没保存上"。
    let deferredPassword: Bool

    private init(
        master: Int32,
        pid: pid_t,
        askpass: SSHAskpass?,
        deferredPassword: Bool,
        onData: @escaping @MainActor @Sendable (ArraySlice<UInt8>) -> Void,
        onExit: @escaping @MainActor @Sendable (Int32) -> Void
    ) {        self.master = master
        self.pid = pid
        self.askpass = askpass
        self.deferredPassword = deferredPassword
        self.onData = onData
        self.onExit = onExit
    }

    // MARK: - 启动

    /// 拉起 `ssh`。`cols`/`rows` 是终端初始尺寸，之后用 `resize` 同步。
    ///
    /// - Parameter password: 非空时通过 SSH_ASKPASS 自动应答密码提示；
    ///   为空则密码提示留在终端里由用户手打（与自带终端一致）。
    /// - Parameter autoAcceptHostKey: 首次连接（`known_hosts` 里没有这台机器）
    ///   时自动接受指纹，等价 ssh 的 `StrictHostKeyChecking=accept-new`。
    ///   打开后 askpass 就永远可用 —— 这正是"一次连接不再手动两遍"的关键：
    ///   ssh 自己把指纹写进 known_hosts，密码由 askpass 递进去，用户什么也不用敲。
    static func start(
        host: SSHHost,
        cols: Int,
        rows: Int,
        password: String?,
        autoAcceptHostKey: Bool,
        onData: @escaping @MainActor @Sendable (ArraySlice<UInt8>) -> Void,
        onExit: @escaping @MainActor @Sendable (Int32) -> Void
    ) throws -> SSHTerminalProcess {
        var win = winsize(
            ws_row: UInt16(clamping: max(rows, 1)),
            ws_col: UInt16(clamping: max(cols, 1)),
            ws_xpixel: 0,
            ws_ypixel: 0
        )

        var askpass: SSHAskpass?
        // 主机指纹没确认过、又没开 `accept-new` 时**不能用** askpass：
        // `SSH_ASKPASS_REQUIRE=force` 会把"是否确认主机指纹"那句也交给 askpass，
        // 而它只会回答密码 —— ssh 拿到不合法的答案后在内部反复重问，一个字节都不往
        // 终端写。表现就是标签永远停在"连接中"，既看不到指纹提示、也没有任何报错
        // （本地实测 25 秒零输出）。
        //
        // 开了 `accept-new` 就没有这个 yes/no 了（ssh 直接接受并写盘），
        // 于是 askpass 可以照用，密码自动填、指纹自动记 —— 一次连接零交互。
        let hostKeyKnown = KnownHosts.contains(host: host.host, port: host.port)
        let useAskpass = Self.shouldUseAskpass(
            password: password,
            hostKeyKnown: hostKeyKnown,
            autoAcceptHostKey: autoAcceptHostKey
        )
        let deferredPassword = !useAskpass && !(password?.isEmpty ?? true)
        if useAskpass {
            askpass = SSHAskpass(password: password ?? "")
            if askpass?.path == nil { askpass = nil }
        }

        let (executable, arguments) = command(for: host, autoAcceptHostKey: autoAcceptHostKey)
        var environment = baseEnvironment()
        if let path = askpass?.path {
            environment["SSH_ASKPASS"] = path
            // force：即使有 tty 也走 askpass，否则 ssh 会优先读 /dev/tty 把提示打到终端里。
            environment["SSH_ASKPASS_REQUIRE"] = "force"
            environment["DISPLAY"] = environment["DISPLAY"] ?? ":0"
        }

        // fork 之后不能再分配内存，参数、环境、要关的 fd 上限全部先备好。
        let launch = CLaunch(executable: executable, arguments: arguments, environment: environment)
        defer { launch.freeAll() }

        var limit = rlimit()
        var maxFD: Int32 = 256
        if getrlimit(RLIMIT_NOFILE, &limit) == 0 {
            maxFD = Int32(clamping: min(limit.rlim_cur, 65_536))
        }

        // `forkpty` 一步到位：开 pty + fork + 子进程里 `login_tty`
        // （setsid → TIOCSCTTY → dup2 0/1/2）。**控制终端就是在这里拿到的** ——
        // 只 `setsid` 的话 pty 只是三个 fd，`ssh` 打不开 `/dev/tty`，
        // 主机指纹确认写不出来也读不到，见 `launch` 的注释。
        var master: Int32 = -1
        let pid = forkpty(&master, nil, nil, &win)

        if pid == 0 {
            // —— 子进程：只允许 async-signal-safe 调用 ——
            var fd: Int32 = 3
            while fd < maxFD {
                _ = Darwin.close(fd)
                fd += 1
            }
            _ = launch.argv.withUnsafeBufferPointer { argv in
                launch.envp.withUnsafeBufferPointer { envp in
                    execve(launch.path, argv.baseAddress, envp.baseAddress)
                }
            }
            _exit(127)
        }

        guard pid > 0 else {
            if master >= 0 { Darwin.close(master) }
            askpass?.cleanup()
            throw SSHTerminalError.ptyUnavailable(errno)
        }

        // master 设为非阻塞：读用 DispatchSourceRead 循环读到 EAGAIN，
        // 写走"能写多少写多少，剩下的等可写事件"。
        _ = fcntl(master, F_SETFL, O_NONBLOCK)

        let process = SSHTerminalProcess(
            master: master,
            pid: pid,
            askpass: askpass,
            deferredPassword: deferredPassword,
            onData: onData,
            onExit: onExit
        )
        process.attachSources()
        return process
    }

    /// 保存的密码要不要走 askpass 静默登录。
    ///
    /// 两条路都行：
    /// - **指纹已经确认过**（`known_hosts` 里有记录）：askpass 只会被问到密码；
    /// - **开了自动接受首次指纹**：ssh 用 `accept-new` 自己把指纹写盘，不会问 yes/no，
    ///   askpass 同样只会被问到密码。
    ///
    /// 只有"指纹没记录 + 没开 accept-new"这一种组合不能用：那时 ssh 会问
    /// "是否信任这台主机"，askpass 把密码当答案递过去，ssh 在内部反复重问、
    /// 终端上一个字节都没有，标签永远停在"连接中"。
    /// 这条判据单独抽出来是为了能在自检里断言（联网那部分没法测）。
    static func shouldUseAskpass(password: String?, hostKeyKnown: Bool, autoAcceptHostKey: Bool) -> Bool {
        guard let password, !password.isEmpty else { return false }
        return hostKeyKnown || autoAcceptHostKey
    }

    /// 真正要跑的程序。
    ///
    /// DEBUG 下允许用登录 shell 顶替 ssh（`MACTOOLS_DEBUG_PTY_SHELL=1`）：
    /// PTY 这一层的问题（中文宽字符、`vim` 翻页、resize、输出合批）与 ssh 无关，
    /// 但没有一台能连的机器时就完全测不了。生产构建里这段被 `#if` 掉。
    private static func command(for host: SSHHost, autoAcceptHostKey: Bool) -> (String, [String]) {
        #if DEBUG
        // 值为 `1` 时给一个普通登录 shell；给具体路径时直接执行那个脚本
        // （脚本里可以先打印中文/颜色/跑 vim，再 exec 一个交互 shell，方便截图核对）。
        if let raw = ProcessInfo.processInfo.environment["MACTOOLS_DEBUG_PTY_SHELL"] {
            return raw == "1" ? ("/bin/zsh", ["-l"]) : (raw, [])
        }
        #endif
        return ("/usr/bin/ssh", commandArguments(for: host, autoAcceptHostKey: autoAcceptHostKey))
    }

    private static func commandArguments(for host: SSHHost, autoAcceptHostKey: Bool) -> [String] {
        var args = [
            "-p", String(host.port),
            // 30s 一次心跳：能发现"网线拔了"这种半死连接（TCP 本身要等很久）。
            "-o", "ServerAliveInterval=30",
            "-o", "ServerAliveCountMax=3",
            "-o", "TCPKeepAlive=yes",
            // 握手阶段的超时，避免标签一直转圈。
            "-o", "ConnectTimeout=15",
            "-o", "NumberOfPasswordPrompts=3",
        ]
        // `accept-new` 不是 `no`：**已记录**的指纹照旧严格比对，指纹变了直接报错。
        // 只有"这台主机完全没有记录"才自动接受，并由 ssh 自己写进 known_hosts。
        // 不加这一项时退回系统默认（ask），首次连接要在终端里手打 yes。
        if autoAcceptHostKey {
            args += ["-o", "StrictHostKeyChecking=accept-new"]
        }
        if host.authKind == .key,
           let raw = host.identityPath,
           !raw.isEmpty {
            args += ["-i", (raw as NSString).expandingTildeInPath]
        }
        args.append("\(host.username)@\(host.host)")
        return args
    }

    private static func baseEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // 终端类型必须是我们真正支持的：SwiftTerm 是 xterm 家族。
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "MacTools"
        env["LC_TERMINAL"] = "MacTools"
        // GUI 应用从 launchd 继承的 locale 是坏的：这台机器上是 `LANG=UTC-8` 加
        // 一串 `LC_TIME=UTC-8`、`LC_COLLATE=UTC-8`。`UTC-8` 不是合法 locale 名，
        // `setlocale(LC_ALL, "")` 因此失败并整体退回 "C"，于是 `vim` 的
        // `encoding` 变成 latin1，UTF-8 中文被当成不可打印字节显示成 `~@~L`。
        //
        // 处理方式：只要有一项不含 UTF，就把整组 locale 清掉重设。
        // 混合的 locale 变量本身就是坏配置，统一到 UTF-8 比逐个修补可靠。
        // 顺带一提，这也影响远端：ssh 会把 LANG/LC_* 发给对端（sshd 开了 AcceptEnv 时）。
        let localeKeys = [
            "LANG", "LC_ALL", "LC_CTYPE", "LC_COLLATE", "LC_MESSAGES", "LC_TIME",
            "LC_NUMERIC", "LC_MONETARY", "LC_PAPER", "LC_NAME", "LC_ADDRESS",
            "LC_TELEPHONE", "LC_MEASUREMENT", "LC_IDENTIFICATION",
        ]
        let present = localeKeys.compactMap { env[$0] }.filter { !$0.isEmpty }
        let allUTF8 = !present.isEmpty && present.allSatisfy { $0.uppercased().contains("UTF") }
        if !allUTF8 {
            for key in env.keys where key.hasPrefix("LC_") || key == "LANG" {
                env.removeValue(forKey: key)
            }
            env["LANG"] = "en_US.UTF-8"
        }
        // 让远端的 ssh 也能复用本机 agent（跳板机场景）。
        // SSH_AUTH_SOCK 由系统注入，这里只是确认它不被覆盖掉。
        return env
    }

    /// 子进程要执行的命令行：已经转成 C 字符串，`forkpty` 之后可以直接交给 `execve`。
    ///
    /// 分出来只为一件事：**所有分配都发生在 fork 之前**。fork 出来的子进程里
    /// 再去 `strdup`/拼字符串就会踩 malloc 锁 —— GUI 进程是多线程的，那把锁
    /// 可能正被另一个线程拿着，子进程会直接卡死。
    private struct CLaunch {
        let path: UnsafeMutablePointer<CChar>?
        let argv: [UnsafeMutablePointer<CChar>?]
        let envp: [UnsafeMutablePointer<CChar>?]

        init(executable: String, arguments: [String], environment: [String: String]) {
            path = strdup(executable)
            var list: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
            list.insert(strdup(executable), at: 0)
            list.append(nil)
            argv = list
            var vars: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") }
            vars.append(nil)
            envp = vars
        }

        /// 父进程用完就放。子进程是独立的地址空间（写时复制），彼此不影响。
        func freeAll() {
            free(path)
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }
    }

    // MARK: - IO

    private func attachSources() {
        let readSource = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        readSource.setEventHandler { [weak self] in self?.drainInput() }
        readSource.setCancelHandler { [weak self] in
            guard let self, self.master >= 0 else { return }
            Darwin.close(self.master)
            self.master = -1
        }
        readSource.resume()
        self.readSource = readSource

        // 写事件源按需创建（见 `ensureWriteSource`），这里不建。

        let exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        exitSource.setEventHandler { [weak self] in self?.reap() }
        exitSource.resume()
        self.exitSource = exitSource
    }

    private func drainInput() {
        guard !closed, master >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: Self.readChunk)
        while true {
            let count = read(master, &buffer, buffer.count)
            if count > 0 {
                batch.append(contentsOf: buffer[0..<count])
                if batch.count >= Self.flushThreshold { flush() }
            } else if count == 0 {
                handleEOF()
                return
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                break
            } else if errno == EINTR {
                continue
            } else {
                handleEOF()
                return
            }
        }
        scheduleFlush()
    }

    /// EOF 与"进程已退出"是同一个意思，走同一条收尾路径。
    private func handleEOF() {
        guard !closed else { return }
        closed = true
        flush()
        readSource?.cancel()
        readSource = nil
    }

    private func scheduleFlush() {
        guard !flushScheduled, !batch.isEmpty else { return }
        flushScheduled = true
        queue.asyncAfter(deadline: .now() + Self.flushInterval) { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            self.flush()
        }
    }

    /// 把攒下的字节一次性交给 UI。只在 `queue` 上调用。
    private func flush() {
        guard !batch.isEmpty else { return }
        let payload = batch
        batch = []
        let handler = onData
        // `ArraySlice` 与 `payload` 共享存储，不再复制一次。
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler(ArraySlice(payload)) }
        }
    }

    private func reap() {
        guard pid > 0 else { return }
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        let pid = self.pid
        self.pid = 0
        guard result == pid else { return }

        exitSource?.cancel()
        exitSource = nil
        handleEOF()

        // `WIFEXITED` / `WEXITSTATUS` 是 C 宏，Swift 里不可见，只能自己拆 status。
        // 低 7 位是终止信号（0 表示正常退出），次 8 位是退出码。
        let code: Int32
        let terminationSignal = status & 0x7F
        if terminationSignal == 0 {
            code = (status >> 8) & 0xFF
        } else {
            // 用负的信号值表示"被信号杀掉"，UI 侧翻成"已断开"。
            code = -terminationSignal
        }
        askpass?.cleanup()
        let handler = onExit
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler(code) }
        }
    }

    // MARK: - 对外

    /// 键盘输入。可以从主线程调用。
    func write(_ bytes: ArraySlice<UInt8>) {
        guard !bytes.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            self.outbox.append(contentsOf: bytes)
            self.pumpWrites()
        }
    }

    private func pumpWrites() {
        guard master >= 0 else { return }
        while !outbox.isEmpty {
            let written = outbox.withUnsafeBytes { buffer -> Int in
                guard let base = buffer.baseAddress else { return 0 }
                return Darwin.write(master, base, buffer.count)
            }
            if written > 0 {
                outbox.removeFirst(written)
            } else if written < 0, errno == EINTR {
                continue
            } else if written < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                ensureWriteSource()
                return
            } else {
                // EPIPE 等：连接已经断了，接下来的 EOF 会统一收尾。
                outbox.removeAll(keepingCapacity: true)
                break
            }
        }
        dropWriteSource()
    }

    /// 写事件源按需创建：只在写撞上 EAGAIN 时挂一个，写空就取消。
    ///
    /// **刻意不用 `suspend()` 常驻一个写源。** 之前就是那么写的：平时挂起、
    /// 有数据再 resume。但被挂起的 `DispatchSource` 一旦随对象释放，
    /// libdispatch 会直接 abort（`BUG IN CLIENT OF LIBDISPATCH:
    /// Release of an inactive object`）—— 用户敲 `Ctrl-D` 退出 ssh、或者手动
    /// 关标签时会走到"对象被释放但写源还悬着"这条路径，表现就是整个 App 闪退。
    /// 按需创建/取消没有 suspend 计数，怎么释放都不会踩这个断言。
    private func ensureWriteSource() {
        guard writeSource == nil, master >= 0 else { return }
        let source = DispatchSource.makeWriteSource(fileDescriptor: master, queue: queue)
        source.setEventHandler { [weak self] in self?.pumpWrites() }
        writeSource = source
        source.resume()
    }

    private func dropWriteSource() {
        guard let source = writeSource else { return }
        writeSource = nil
        // 已 resume 的源取消是安全的；取消后不会再回调。
        source.cancel()
    }

    /// 同步窗口大小到 PTY。内核会给前台进程组发 `SIGWINCH`，
    /// 远端 `vim`/`htop` 靠它重排。
    func resize(cols: Int, rows: Int) {
        let columns = UInt16(clamping: max(cols, 1))
        let lines = UInt16(clamping: max(rows, 1))
        queue.async { [weak self] in
            guard let self, self.master >= 0 else { return }
            var size = winsize(ws_row: lines, ws_col: columns, ws_xpixel: 0, ws_ypixel: 0)
            _ = ioctl(self.master, TIOCSWINSZ, &size)
        }
    }

    /// 主动断开。SIGHUP 是 ssh 对"终端关了"的正常反应，会去清理远端会话。
    func terminate() {
        queue.async { [weak self] in
            guard let self else { return }
            if self.pid > 0 {
                kill(self.pid, SIGHUP)
            }
            self.handleEOF()
        }
    }

    /// 关标签时调用：断开、取消所有事件源、删临时文件。可重复调用。
    func close() {
        terminate()
        // 这里**强引用** self 而不是 `[weak self]`：调用方（`SSHSession`）在
        // close() 之后会立刻把引用置空，用 weak 的话清理块可能拿到 nil，
        // 于是 fd 没人关、临时 askpass 没人删。强引用让对象活到清理跑完。
        queue.async {
            self.finishClose()
        }
    }

    private func finishClose() {
        closed = true
        readSource?.cancel()
        readSource = nil
        exitSource?.cancel()
        exitSource = nil
        writeSource?.cancel()
        writeSource = nil
        if master >= 0 {
            Darwin.close(master)
            master = -1
        }
        askpass?.cleanup()
    }

    deinit {
        // 兜底路径：ssh 自己退了（Ctrl-D / 断网）之后会话被丢弃，
        // 排队的清理可能还没跑。dispatch source 必须先 cancel 再释放，
        // 否则 libdispatch 会 abort。
        readSource?.cancel()
        exitSource?.cancel()
        writeSource?.cancel()
        if master >= 0 {
            Darwin.close(master)
            master = -1
        }
        askpass?.cleanup()
    }
}

enum SSHTerminalError: LocalizedError {
    case ptyUnavailable(Int32)
    case spawnFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .ptyUnavailable(let code):
            "无法创建伪终端（errno \(code)）。"
        case .spawnFailed(let code):
            "无法启动 ssh 进程（errno \(code)：\(String(cString: strerror(code)))。"
        }
    }
}
