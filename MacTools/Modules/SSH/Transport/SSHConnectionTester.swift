import Foundation
import Network

/// "测试连接"：不建会话，只回答"这台机器的 SSH 现在能不能用"。
///
/// 分三段，每段都可能失败，报错要能定位到底卡在哪一层：
/// 1. **TCP 能不能通**（DNS + 端口）→ 失败就是网络/防火墙/端口写错；
/// 2. **对面是不是 SSH**（读服务端 banner）→ 端口开着但不是 sshd，是另一个常见坑；
/// 3. **能不能认证**（跑一次 `ssh ... true`）→ 密钥没配、密码错、账号被锁都在这一段。
///
/// 第 3 段刻意不写 `known_hosts`：测试不该改变信任库，否则用户第一次真连接时
/// 就"已经信任过了"，反而失去了确认指纹的机会。
enum SSHConnectionTester {

    enum Outcome: Equatable {
        /// 全部通过。
        case ok(String)
        /// 网络通、SSH 通，但认证没过（仍然是有价值的信息）。
        case warning(String)
        case failure(String)
    }

    /// 表单里改了一半也能测 —— 这正是这个功能最常用的时机。
    ///
    /// - Parameter autoAcceptHostKey: 与设置里的「自动接受首次指纹」同步。
    ///   只影响**提示文案**：测试和普通连接的口径不能打架，否则用户会看到
    ///   "测试通过、却说要再确认一次指纹"，而实际上不会再有那一步。
    static func test(_ host: SSHHost, password: String?, autoAcceptHostKey: Bool = false) async -> Outcome {
        let address = host.host.trimmingCharacters(in: .whitespaces)
        let user = host.username.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty, !user.isEmpty else {
            return .failure("地址和用户名都要填。")
        }
        guard (1...65535).contains(host.port) else {
            return .failure("端口要在 1–65535 之间。")
        }

        // 第 1、2 段
        switch await probe(host: address, port: host.port) {
        case .failure(let reason):
            return .failure(reason)
        case .notSSH:
            return .failure("\(address):\(host.port) 能连上，但对面不是 SSH 服务。")
        case .banner(let banner):
            let server = banner.isEmpty ? "SSH 服务" : banner.trimmingCharacters(in: .whitespacesAndNewlines)
            // 第 3 段
            let auth = await authenticate(host, password: password)
            if auth.success {
                // 测试这一步刻意不写 known_hosts（见文件头），所以"测试通过"
                // 不等于"终端标签能直接连上"：真正连接时还要过主机指纹那一关。
                // 说清楚这一步差在哪，用户才不至于把"测试通过、双击连不上"当 bug。
                if !KnownHosts.contains(host: address, port: host.port) {
                    let tail = autoAcceptHostKey
                        ? "首次连接会自动记录主机指纹"
                        : "首次连接，终端里还需确认一次主机指纹"
                    return .ok("\(server) · 认证成功（\(tail)）")
                }
                return .ok("\(server) · 认证成功")
            }
            return .warning("\(server) · \(auth.message)")
        }
    }

    // MARK: - 网络探测

    private enum Probe {
        case banner(String)
        case notSSH
        case failure(String)
    }

    private static func probe(host: String, port: Int) async -> Probe {
        guard let rawPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            return .failure("端口号不合法。")
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: rawPort)
        let connection = NWConnection(to: endpoint, using: .tcp)
        let queue = DispatchQueue(label: "dev.mactools.ssh.probe")

        return await withCheckedContinuation { (continuation: CheckedContinuation<Probe, Never>) in
            let once = OnceBox()
            let finish: @Sendable (Probe) -> Void = { result in
                guard once.claim() else { return }
                connection.cancel()
                continuation.resume(returning: result)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    // sshd 一接上就先发版本串（`SSH-2.0-OpenSSH_9.x`）。
                    // 连上却半天没有 banner，基本可以断定是别的服务占着端口。
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 256) { data, _, _, _ in
                        guard let data, !data.isEmpty else {
                            finish(.notSSH)
                            return
                        }
                        let text = String(decoding: data, as: UTF8.self)
                        finish(text.hasPrefix("SSH-") ? .banner(text) : .notSSH)
                    }
                case .failed(let error):
                    finish(.failure(describe(error)))
                case .waiting(let error):
                    // `.waiting` 在场路径不可达时会一直挂着，直接判失败，别让用户等 30 秒。
                    finish(.failure(describe(error)))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 6) {
                finish(.failure("连接超时（6 秒没有响应）。"))
            }
        }
    }

    private static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED: "连接被拒绝：端口没有服务在监听。"
            case .ETIMEDOUT: "连接超时：地址可达但没有响应（防火墙？）。"
            case .EHOSTUNREACH, .ENETUNREACH: "网络不可达：地址或路由不对。"
            default: "连接失败：\(String(cString: strerror(code.rawValue)))"
            }
        case .dns:
            "域名解析失败。"
        default:
            "连接失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 认证探测

    private static func authenticate(_ host: SSHHost, password: String?) async -> (success: Bool, message: String) {
        let askpass = password.flatMap { $0.isEmpty ? nil : SSHAskpass(password: $0) }
        defer { askpass?.cleanup() }

        var arguments = [
            "-p", String(host.port),
            "-o", "ConnectTimeout=8",
            // 探测不落盘、不校验指纹：这不是一次真正的连接。
            "-o", "StrictHostKeyChecking=no",
            "-o", "UserKnownHostsFile=/dev/null",
            "-o", "LogLevel=ERROR",
            "-T",
        ]
        if host.authKind == .key, let raw = host.identityPath, !raw.isEmpty {
            arguments += ["-i", (raw as NSString).expandingTildeInPath, "-o", "IdentitiesOnly=yes"]
        }
        if askpass != nil {
            // 有密码就真的登一次 —— 这是"测试连接"最有价值的结果。
            arguments += ["-o", "NumberOfPasswordPrompts=1"]
        } else {
            arguments += ["-o", "BatchMode=yes"]
        }
        arguments += ["\(host.username)@\(host.host)", "true"]

        var environment = ProcessInfo.processInfo.environment
        if let path = askpass?.path {
            environment["SSH_ASKPASS"] = path
            environment["SSH_ASKPASS_REQUIRE"] = "force"
            environment["DISPLAY"] = environment["DISPLAY"] ?? ":0"
        }

        let result = await run("/usr/bin/ssh", arguments, environment: environment, timeout: 12)
        if result.code == 0 {
            return (true, "认证成功")
        }

        let text = result.output.lowercased()
        if text.contains("permission denied") {
            if askpass != nil {
                return (false, "服务器拒绝了密码（也可能是该账号不允许密码登录）。")
            }
            if host.authKind == .automatic {
                // 「自动」档没给凭据是正常的，别让人误以为配置错了。
                return (false, "服务器要凭据，但本机没有可用的密钥（agent / 默认私钥）；连接时在终端里输入密码即可。")
            }
            return (false, "服务器要求密码或密钥认证，但本机没有可用的凭据。")
        }
        if text.contains("host key verification failed") {
            return (false, "主机密钥校验失败：服务器指纹变了，先确认是不是换过机器。")
        }
        if text.contains("no such identity") || text.contains("identity file") {
            return (false, "密钥文件读不到或格式不对。")
        }
        if result.code < 0 {
            return (false, "ssh 没有在 12 秒内结束，已中止。")
        }
        let firstLine = result.output
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        return (false, firstLine ?? "认证失败（退出码 \(result.code)）。")
    }

    // MARK: - 跑一条命令

    private struct CommandResult {
        var code: Int32
        var output: String
    }

    private static func run(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        return await withCheckedContinuation { (continuation: CheckedContinuation<CommandResult, Never>) in
            let once = OnceBox()
            // 输出缓冲交给一个带锁的小盒子：`readabilityHandler` 在后台队列，
            // `terminationHandler` 在另一个队列，闭包之间不能共享 `var`。
            let collected = DataBox()

            pipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else { return }
                collected.append(chunk)
            }

            let finish: @Sendable (Int32) -> Void = { code in
                guard once.claim() else { return }
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: CommandResult(
                    code: code,
                    output: String(decoding: collected.value, as: UTF8.self)
                ))
            }

            process.terminationHandler = { finished in
                // 让 readabilityHandler 把最后一段读完再交结果。
                usleep(20_000)
                finish(finished.terminationStatus)
            }

            do {
                try process.run()
            } catch {
                finish(-1)
                return
            }

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeout) {
                if process.isRunning {
                    process.terminate()
                    finish(-1)
                }
            }
        }
    }
}

/// 跨队列累积命令输出。
private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    var value: Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

/// 保证 continuation 只被 resume 一次。超时、失败、成功三条路径会竞争。
private final class OnceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !used else { return false }
        used = true
        return true
    }
}
