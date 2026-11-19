#if DEBUG
@preconcurrency import Citadel
import Foundation

/// SFTP 连通性探针（只在 Debug 构建里存在）。
///
/// 走的是 App 里**真实**那条 Citadel 代码路径（`SFTPConnection`），所以能用来判断
/// "是服务端不接受、还是我们自己的代码写错了"。用法：
///
/// ```
/// CFFIXED_USER_HOME=/tmp/probe \
/// MACTOOLS_DEBUG_SFTP_PROBE="test.rebex.net:22:demo:password" \
/// ./build/Build/Products/Debug/MacTools.app/Contents/MacOS/MacTools
/// ```
///
/// 先把目标主机的指纹写进临时 HOME 的 `known_hosts`，否则会停在我们自己的
/// 指纹校验上（那一步是故意不给跳过的）。
enum SFTPProbe {

    /// 有环境变量就接管整个进程：跑完打印结果并退出。
    static func runIfRequested() -> Bool {
        guard let raw = ProcessInfo.processInfo.environment["MACTOOLS_DEBUG_SFTP_PROBE"] else {
            return false
        }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4, let port = Int(parts[1]) else {
            print("[probe] 用法：host:port:user:password")
            exit(2)
        }
        let host = SSHHost(
            name: String(parts[0]),
            host: String(parts[0]),
            port: port,
            username: String(parts[2]),
            password: String(parts[3])
        )
        print("[probe] target=\(host.endpoint) known_hosts=\(KnownHosts.contains(host: host.host, port: host.port))")
        dumpErrorCodes()

        Task {
            let connection = SFTPConnection(host: host, requiresKnownHost: false)
            let started = Date()
            do {
                try await connection.connect()
                print("[probe] connect OK  (\(Int(Date().timeIntervalSince(started) * 1000)) ms)")
                let real = await connection.absolutePath(".")
                print("[probe] realpath=\(real)")
                let entries = try await connection.list(real)
                print("[probe] list OK  count=\(entries.count)")
                for entry in entries.prefix(12) {
                    print("    \(entry.isDirectory ? "d" : "-") \(entry.name)  \(entry.size)")
                }
            } catch {
                print("[probe] FAILED: \(String(reflecting: error))")
                let ns = error as NSError
                print("[probe] domain=\(ns.domain) code=\(ns.code)")
                print("[probe] desc=\(ns.localizedDescription)")
                if let status = error as? SFTPMessage.Status {
                    print("[probe] sftp-status=\(status.debugDescription)")
                }
            }
            await connection.disconnect()
            exit(0)
        }
        return true
    }

    /// 把 `SFTPError` 每个 case 桥接成 `NSError` 之后的 code 打出来。
    /// 用户只能看到 "Citadel.SFTPError error 6." 这种没有信息量的字符串，
    /// 靠这张表才能把它翻译回具体的 case。
    private static func dumpErrorCodes() {
        let cases: [(String, SFTPError)] = [
            ("unknownMessage", .unknownMessage),
            ("invalidPayload", .invalidPayload(type: .version)),
            ("invalidResponse", .invalidResponse),
            ("noResponseTarget", .noResponseTarget),
            ("connectionClosed", .connectionClosed),
            ("missingResponse", .missingResponse),
            ("fileHandleInvalid", .fileHandleInvalid),
            // `errorStatus` 需要一个 `SFTPMessage.Status`，它的 init 不是 public，
            // 这里造不出来；它排在 fileHandleInvalid 之后，即 7。
            ("unsupportedVersion", .unsupportedVersion(.v3)),
        ]
        for (name, error) in cases {
            print("[probe] SFTPError.\(name) -> code \((error as NSError).code)")
        }
    }
}
#endif
