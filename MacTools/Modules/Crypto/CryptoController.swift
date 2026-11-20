import AppKit
import Foundation
import Observation

/// 加解密：三页（摘要 / AES / RSA）。
///
/// **窗口型**（与 JSON / 编解码同一套外壳）。RSA 要同时摊开密钥、明文与结果，
/// AES 的密钥 / IV 也要对着看，浮层那 430pt 的卡片一直挤。
///
/// 安全相关的界面决策（不要被"优化"掉）：
/// - **密钥不落盘**：只在内存里，**关窗即清空**（编解码关窗保留内容，这里刻意不保留）。
///   不写 `SettingsStore`、不写数据库。
/// - **不做"密码 → 密钥"的隐式派生**：看起来贴心，实际会让人误以为随手一个密码就安全。
/// - **IV 必须显式给**，另配随机生成按钮：CBC 用复用 IV 就等于把明文结构暴露出去。
/// - **RSA 超长明确报错，不静默截断**：截断出来的密文解不回原文，比报错难查一百倍。
@Observable
@MainActor
final class CryptoController {

    enum Tab: String, CaseIterable, Identifiable {
        case hash
        case aes
        case rsa

        var id: String { rawValue }

        var title: String {
            switch self {
            case .hash: "摘要"
            case .aes: "AES"
            case .rsa: "RSA"
            }
        }

        var badge: String {
            switch self {
            case .hash: "⌘1"
            case .aes: "⌘2"
            case .rsa: "⌘3"
            }
        }
    }

    enum RSAMode: String, CaseIterable, Identifiable {
        case encrypt
        case decrypt
        case generate

        var id: String { rawValue }

        var title: String {
            switch self {
            case .encrypt: "加密"
            case .decrypt: "解密"
            case .generate: "生成密钥"
            }
        }
    }

    // MARK: - 状态

    var tab: Tab = .hash {
        didSet { guard tab != oldValue else { return }; refresh() }
    }

    // 摘要
    var hashInput = "" { didSet { recomputeHash() } }
    var hashUppercase = false { didSet { recomputeHash() } }
    private(set) var hashes: HashEngine.Result?
    private(set) var hashError: String?

    // AES
    var aesInput = "" { didSet { recomputeAES() } }
    var aesKey = "" { didSet { recomputeAES() } }
    var aesIV = "" { didSet { recomputeAES() } }
    var aesMode: AESEngine.Mode = .cbc { didSet { recomputeAES() } }
    var aesKeyFormat: AESEngine.KeyFormat = .text { didSet { recomputeAES() } }
    var aesOutput: AESEngine.OutputFormat = .base64 { didSet { recomputeAES() } }
    var aesUsesPadding = true { didSet { recomputeAES() } }
    var aesIsEncrypting = true { didSet { recomputeAES() } }
    private(set) var aesResult = ""
    private(set) var aesError: String?

    // RSA
    var rsaMode: RSAMode = .encrypt { didSet { guard rsaMode != oldValue else { return }; recomputeRSA() } }
    var rsaPadding: RSAEngine.Padding = .pkcs1 { didSet { recomputeRSA() } }
    var rsaOutput: AESEngine.OutputFormat = .base64 { didSet { recomputeRSA() } }
    var rsaInput = "" { didSet { recomputeRSA() } }
    var rsaPublicPEM = "" { didSet { recomputeRSA() } }
    var rsaPrivatePEM = "" { didSet { recomputeRSA() } }
    private(set) var rsaResult = ""
    private(set) var rsaError: String?
    private(set) var isGenerating = false

    private(set) var toast: String?
    private var toastTask: Task<Void, Never>?

    // MARK: - 派生状态

    var statusText: String {
        switch tab {
        case .hash:
            if let hashError { return hashError }
            if let toast { return toast }
            guard hashes != nil else { return "输入原文后结算结果" }
            return "本地计算"
        case .aes:
            if let aesError { return aesError }
            if let toast { return toast }
            guard !aesResult.isEmpty else { return "填密钥与 IV 后自动转换" }
            return "已\(aesIsEncrypting ? "加密" : "解密") · \(aesResult.count) 字符 · \(aesDescription)"
        case .rsa:
            if let rsaError { return rsaError }
            if let toast { return toast }
            switch rsaMode {
            case .generate:
                return isGenerating ? "正在生成密钥…4096 位约 1–3 秒" : "选位数后点「生成」"
            case .encrypt:
                guard let limit = rsaLimit else { return "粘贴公钥后自动加密" }
                return "单块上限 \(limit) 字节 · 当前 \(Data(rsaInput.utf8).count) 字节"
            case .decrypt:
                guard !rsaResult.isEmpty else { return "粘贴私钥与密文后自动解密" }
                return "已解密 · \(rsaResult.count) 字符"
            }
        }
    }

    var isError: Bool {
        switch tab {
        case .hash: hashError != nil
        case .aes: aesError != nil
        case .rsa: rsaError != nil
        }
    }

    /// 页脚常驻提示。
    ///
    /// 页签上的 `⌘1/2/3` 已经把切换摆明了，这里不再重复；单块上限已由状态行给出，
    /// 也不再写第二遍（同一句话出现两次，第二次就只是噪音）。
    ///
    /// 不再写 `⇧↩ 换行`：窗口里的编辑器本来就收回车，写出来只会让人以为另有玄机。
    var hintText: String {
        switch tab {
        case .hash:
            "⌘1–3 切换 · ⌘⇧C 复制 SHA-256"
        case .aes, .rsa:
            "⌘1–3 切换 · ⌘⇧C 复制"
        }
    }

    /// 当前页有没有可复制的结果（工具栏那颗按钮用）。
    var canCopy: Bool {
        switch tab {
        case .hash: hashes != nil
        case .aes: !aesResult.isEmpty
        case .rsa: !rsaResult.isEmpty
        }
    }

    /// AES 密钥长度描述（用于状态行）。
    var aesDescription: String {
        let bytes: Int
        switch aesKeyFormat {
        case .text: bytes = Data(aesKey.utf8).count
        case .hex: bytes = aesKey.filter(\.isHexDigit).count / 2
        case .base64: bytes = Data(base64Encoded: aesKey)?.count ?? 0
        }
        let bits = bytes * 8
        let size = [128, 192, 256].contains(bits) ? "AES-\(bits)" : "密钥 \(bytes) 字节"
        return "\(size)-\(aesMode.title)"
    }

    /// RSA 单块明文上限（公钥有效时才有值）。
    var rsaLimit: Int? {
        guard rsaMode == .encrypt, !rsaPublicPEM.isEmpty else { return nil }
        return RSAEngine.maxPlaintextBytes(publicPEM: rsaPublicPEM, padding: rsaPadding)
    }

    // MARK: - 窗口内按键

    /// 由 `CryptoWindowController` 的局部监视器转发进来。
    func handle(_ key: HUDKey) -> Bool {
        switch key {
        case .command(let character):
            switch character {
            case "1": tab = .hash; return true
            case "2": tab = .aes; return true
            case "3": tab = .rsa; return true
            default: return false
            }

        case .commandShift(let character):
            guard character == "c" else { return false }
            copyPrimary()
            return true

        default:
            return false
        }
    }

    /// 关窗时调用：密钥、明文、中间结果一个都不留在内存里。
    ///
    /// 页签也回到「摘要」：下次开窗看到的是一张干净的白纸，
    /// 而不是上次那页填了一半的 AES 表单（密钥已清空，却像是还能接着用）。
    func clearSensitiveContent() {
        tab = .hash
        clearEverything()
        toastTask?.cancel()
        toast = nil
    }

    // MARK: - 动作

    func copyPrimary() {
        switch tab {
        case .hash:
            guard let hashes else { flashToast("还没有结果"); return }
            PasteService.copy(hashes.sha256)
            flashToast("已复制 SHA-256")
        case .aes:
            guard !aesResult.isEmpty else { flashToast("还没有结果"); return }
            PasteService.copy(aesResult)
            flashToast("已复制 \(aesResult.count) 字符")
        case .rsa:
            guard !rsaResult.isEmpty else { flashToast("还没有结果"); return }
            PasteService.copy(rsaResult)
            flashToast("已复制 \(rsaResult.count) 字符")
        }
    }

    func copy(_ text: String, label: String) {
        guard !text.isEmpty else { return }
        PasteService.copy(text)
        flashToast(label)
    }

    func paste(into target: PasteTarget) {
        guard let string = NSPasteboard.general.string(forType: .string), !string.isEmpty else {
            flashToast("剪贴板里没有文本")
            return
        }
        switch target {
        case .hash: hashInput = string
        case .aesInput: aesInput = string
        case .aesKey: aesKey = string
        case .rsaInput: rsaInput = string
        case .rsaPublic: rsaPublicPEM = string
        case .rsaPrivate: rsaPrivatePEM = string
        }
    }

    enum PasteTarget {
        case hash
        case aesInput
        case aesKey
        case rsaInput
        case rsaPublic
        case rsaPrivate
    }

    func randomizeIV() {
        aesIV = AESEngine.randomIV(for: aesMode, asText: aesKeyFormat)
    }

    func generateRSAKey(size: RSAEngine.KeySize) {
        guard !isGenerating else { return }
        isGenerating = true
        rsaError = nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let pair = try await RSAEngine.generate(size: size)
                self.rsaPublicPEM = pair.publicPEM
                self.rsaPrivatePEM = pair.privatePEM
                self.rsaMode = .encrypt
                self.flashToast("已生成 \(size.rawValue) 位密钥对")
            } catch {
                self.rsaError = (error as? LocalizedError)?.errorDescription ?? "生成失败"
            }
            self.isGenerating = false
        }
    }

    // MARK: - 计算

    private func refresh() {
        switch tab {
        case .hash: recomputeHash()
        case .aes: recomputeAES()
        case .rsa: recomputeRSA()
        }
    }

    private func recomputeHash() {
        hashError = nil
        guard !hashInput.isEmpty else {
            hashes = nil
            return
        }
        hashes = HashEngine.hash(hashInput, uppercase: hashUppercase)
    }

    private func recomputeAES() {
        aesError = nil
        guard !aesInput.isEmpty else {
            aesResult = ""
            return
        }
        guard !aesKey.isEmpty else {
            aesResult = ""
            aesError = CryptoError.missingKey.errorDescription
            return
        }

        let padding = aesMode.usesPadding ? aesUsesPadding : false
        do {
            aesResult = try aesIsEncrypting
                ? AESEngine.encrypt(
                    aesInput,
                    keyText: aesKey,
                    keyFormat: aesKeyFormat,
                    ivText: aesIV,
                    mode: aesMode,
                    usesPadding: padding,
                    output: aesOutput
                )
                : AESEngine.decrypt(
                    aesInput,
                    keyText: aesKey,
                    keyFormat: aesKeyFormat,
                    ivText: aesIV,
                    mode: aesMode,
                    usesPadding: padding,
                    output: aesOutput
                )
        } catch {
            aesResult = ""
            aesError = (error as? LocalizedError)?.errorDescription ?? "AES 运算失败"
        }
    }

    private func recomputeRSA() {
        rsaError = nil

        guard rsaMode != .generate else {
            rsaResult = ""
            return
        }
        guard !rsaInput.isEmpty else {
            rsaResult = ""
            return
        }

        do {
            if rsaMode == .encrypt {
                guard !rsaPublicPEM.isEmpty else { return }
                rsaResult = try RSAEngine.encrypt(
                    rsaInput,
                    publicPEM: rsaPublicPEM,
                    padding: rsaPadding,
                    output: rsaOutput
                )
            } else {
                guard !rsaPrivatePEM.isEmpty else { return }
                rsaResult = try RSAEngine.decrypt(
                    rsaInput,
                    privatePEM: rsaPrivatePEM,
                    padding: rsaPadding,
                    input: rsaOutput
                )
            }
        } catch {
            rsaResult = ""
            rsaError = (error as? LocalizedError)?.errorDescription ?? "RSA 运算失败"
        }
    }

    private func clearEverything() {
        hashInput = ""
        hashUppercase = false
        hashes = nil
        hashError = nil

        aesInput = ""
        aesKey = ""
        aesIV = ""
        aesMode = .cbc
        aesKeyFormat = .text
        aesOutput = .base64
        aesUsesPadding = true
        aesIsEncrypting = true
        aesResult = ""
        aesError = nil

        rsaMode = .encrypt
        rsaPadding = .pkcs1
        rsaOutput = .base64
        rsaInput = ""
        rsaPublicPEM = ""
        rsaPrivatePEM = ""
        rsaResult = ""
        rsaError = nil
    }

    private func flashToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}
