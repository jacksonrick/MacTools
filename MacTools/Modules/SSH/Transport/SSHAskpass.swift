import Foundation

/// 临时 `SSH_ASKPASS` 脚本：让"表单里存了密码"真的能静默登录。
///
/// 为什么需要它：`ssh` 只在**没有** tty 时才用 askpass；我们这条路径有 tty
/// （PTY），所以必须同时设 `SSH_ASKPASS_REQUIRE=force` 强制走 askpass。
/// 若只设 `SSH_ASKPASS`，密码提示仍然会打在终端里，用户会以为"密码没保存上"。
///
/// 为什么用临时脚本而不是独立 helper 可执行文件：
/// 后者要配 `SMAppService` / 签名 / 本地 socket 取密码，是一整套工程。
/// 这里的文件放在 `$TMPDIR/mactools-askpass-<uuid>/`（目录 0700、脚本 0700、
/// 内容只有一行 `printf`），进程退出即删除，安全边界与"密码明文存 SQLite"
/// 同级 —— 用户已经明确接受后者，所以这个方案不构成降级。
///
/// 后续要换成 helper 时，只需要改 `path` 的构造方式，调用方不用动。
final class SSHAskpass: @unchecked Sendable {

    /// 脚本绝对路径。构造失败时为 nil（调用方退回"终端里手打密码"）。
    let path: String?

    private let directory: URL?
    private let lock = NSLock()
    private var cleaned = false

    init(password: String) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mactools-askpass-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            let script = directory.appendingPathComponent("askpass.sh")
            try Self.scriptBody(password: password).write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            self.directory = directory
            self.path = script.path
        } catch {
            self.directory = nil
            self.path = nil
        }
    }

    /// 单引号包裹 + 把内部的 `'` 转成 `'\''`，避免密码里的 shell 元字符生效。
    private static func scriptBody(password: String) -> String {
        let escaped = password.replacingOccurrences(of: "'", with: "'\\''")
        return """
        #!/bin/sh
        # MacTools 临时 askpass：只在本次 ssh 进程生命周期内存在。
        printf '%s\\n' '\(escaped)'
        """
    }

    /// 可重复调用（`reap` 与 `close` 都会调）。
    func cleanup() {
        lock.lock()
        guard !cleaned else {
            lock.unlock()
            return
        }
        cleaned = true
        lock.unlock()

        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    deinit {
        cleanup()
    }
}
