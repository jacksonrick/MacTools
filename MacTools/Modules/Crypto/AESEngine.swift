import CommonCrypto
import CryptoKit
import Foundation

/// AES：CBC / ECB 走 CommonCrypto，GCM 走 CryptoKit。
///
/// **为什么不是全用 CryptoKit**：`CryptoKit` 的 `AES` 只有 GCM，
/// 没有 CBC / ECB。而对接老后端、对接 openssl 命令行时 CBC 是绕不开的
/// （`openssl enc -aes-128-cbc`）。CommonCrypto 的 `CCCrypt` 在 Swift 里可用且未弃用，
/// 也不引入第三方库。
enum AESEngine {

    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case cbc
        case gcm
        case ecb

        var id: String { rawValue }

        var title: String {
            switch self {
            case .cbc: "CBC"
            case .gcm: "GCM"
            case .ecb: "ECB"
            }
        }

        /// GCM 自带认证，不需要填充；ECB 不需要 IV。
        var needsIV: Bool { self != .ecb }
        var usesPadding: Bool { self != .gcm }
    }

    enum KeyFormat: String, CaseIterable, Identifiable, Sendable {
        case text
        case hex
        case base64

        var id: String { rawValue }

        var title: String {
            switch self {
            case .text: "文本"
            case .hex: "Hex"
            case .base64: "Base64"
            }
        }
    }

    enum OutputFormat: String, CaseIterable, Identifiable, Sendable {
        case base64
        case hex

        var id: String { rawValue }

        var title: String {
            switch self {
            case .base64: "Base64"
            case .hex: "Hex"
            }
        }
    }

    // MARK: - 对外

    static func encrypt(
        _ plaintext: String,
        keyText: String,
        keyFormat: KeyFormat,
        ivText: String,
        mode: Mode,
        usesPadding: Bool,
        output: OutputFormat
    ) throws -> String {
        let key = try resolveKey(keyText, format: keyFormat)
        let data = Data(plaintext.utf8)

        if mode == .gcm {
            let nonce = try resolveNonce(ivText)
            let sealed = try AES.GCM.seal(data, using: SymmetricKey(data: key), nonce: nonce)
            return encode(sealed.ciphertext + sealed.tag, as: output)
        }

        let iv = try resolveIV(ivText, mode: mode)
        guard let result = crypt(
            data,
            key: key,
            iv: iv,
            mode: mode,
            padding: usesPadding,
            decrypt: false
        ) else {
            throw CryptoError.aesFailed
        }
        return encode(result, as: output)
    }

    static func decrypt(
        _ ciphertext: String,
        keyText: String,
        keyFormat: KeyFormat,
        ivText: String,
        mode: Mode,
        usesPadding: Bool,
        output: OutputFormat
    ) throws -> String {
        let key = try resolveKey(keyText, format: keyFormat)
        let data = try decode(ciphertext, as: output)

        if mode == .gcm {
            let nonce = try resolveNonce(ivText)
            let plain = try openGCM(data, key: key, nonce: nonce)
            guard let text = String(data: plain, encoding: .utf8) else {
                throw CryptoError.notUTF8
            }
            return text
        }

        let iv = try resolveIV(ivText, mode: mode)
        if !usesPadding, data.count % kCCBlockSizeAES128 != 0 {
            throw CryptoError.notBlockAligned(data.count)
        }
        guard let result = crypt(
            data,
            key: key,
            iv: iv,
            mode: mode,
            padding: usesPadding,
            decrypt: true
        ) else {
            throw CryptoError.aesFailed
        }
        guard let text = String(data: result, encoding: .utf8) else {
            throw CryptoError.notUTF8
        }
        return text
    }

    /// 随机 IV / nonce：CBC 16 字节，GCM 12 字节。
    static func randomIV(for mode: Mode, asText format: KeyFormat) -> String {
        let count = mode == .gcm ? 12 : kCCBlockSizeAES128
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        let data = Data(bytes)
        switch format {
        case .hex: return CryptoFormat.hex(data)
        case .base64: return data.base64EncodedString()
        case .text: return CryptoFormat.hex(data)
        }
    }

    // MARK: - GCM

    private static func openGCM(_ data: Data, key: Data, nonce: AES.GCM.Nonce) throws -> Data {
        // 先按 nonce + 密文 + tag 的合并格式解（我们自己的输出就是这个格式）。
        if let box = try? AES.GCM.SealedBox(combined: data),
           let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key)) {
            return plain
        }
        // 再按「密文 + tag，nonce 由用户单独给」解 —— 大多数后端走的是这条。
        guard data.count > 16 else { throw CryptoError.gcmAuthFailed }
        let tag = data.suffix(16)
        let ciphertext = data.dropLast(16)
        do {
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: SymmetricKey(data: key))
        } catch {
            throw CryptoError.gcmAuthFailed
        }
    }

    // MARK: - 密钥 / IV

    private static func resolveKey(_ text: String, format: KeyFormat) throws -> Data {
        let data: Data
        switch format {
        case .text: data = Data(text.utf8)
        case .hex: data = try CryptoFormat.data(fromHex: text)
        case .base64: data = try CryptoFormat.data(fromBase64: text)
        }
        guard [16, 24, 32].contains(data.count) else {
            throw CryptoError.badKeyLength(data.count)
        }
        return data
    }

    private static func resolveIV(_ text: String, mode: Mode) throws -> Data? {
        guard mode.needsIV else { return nil }
        guard !text.isEmpty else { throw CryptoError.missingIV }
        // IV 与密钥共用「编码」下拉：文本 / hex / base64 三种输入都认。
        let data: Data
        if let hex = CryptoFormat.dataIfHex(text), hex.count == kCCBlockSizeAES128 {
            data = hex
        } else if let base64 = Data(base64Encoded: text), base64.count == kCCBlockSizeAES128 {
            data = base64
        } else {
            data = Data(text.utf8)
        }
        guard data.count == kCCBlockSizeAES128 else {
            throw CryptoError.badIVLength(data.count)
        }
        return data
    }

    private static func resolveNonce(_ text: String) throws -> AES.GCM.Nonce {
        guard !text.isEmpty else { throw CryptoError.missingIV }
        let data: Data
        if let hex = CryptoFormat.dataIfHex(text), hex.count == 12 {
            data = hex
        } else if let base64 = Data(base64Encoded: text), base64.count == 12 {
            data = base64
        } else {
            data = Data(text.utf8)
        }
        guard data.count == 12 else {
            throw CryptoError.badNonceLength(data.count)
        }
        return try AES.GCM.Nonce(data: data)
    }

    // MARK: - CBC / ECB

    private static func crypt(
        _ data: Data,
        key: Data,
        iv: Data?,
        mode: Mode,
        padding: Bool,
        decrypt: Bool
    ) -> Data? {
        var options = CCOptions(0)
        if padding { options |= CCOptions(kCCOptionPKCS7Padding) }
        if mode == .ecb { options |= CCOptions(kCCOptionECBMode) }

        let outputCapacity = data.count + kCCBlockSizeAES128
        var output = [UInt8](repeating: 0, count: outputCapacity)
        var moved = 0
        // ECB 不用 IV，但 `CCCrypt` 的参数位必须给：传空 Data，指针自然为 nil。
        // 注意不能写成 `iv?.withUnsafeBytes { $0.baseAddress }` ——
        // 那个指针出了闭包就失效了，属于典型的悬垂指针。
        let ivData = iv ?? Data()

        let status = output.withUnsafeMutableBytes { outBuffer -> CCCryptorStatus in
            data.withUnsafeBytes { inBuffer -> CCCryptorStatus in
                key.withUnsafeBytes { keyBuffer -> CCCryptorStatus in
                    ivData.withUnsafeBytes { ivBuffer -> CCCryptorStatus in
                        CCCrypt(
                            CCOperation(decrypt ? kCCDecrypt : kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            options,
                            keyBuffer.baseAddress,
                            key.count,
                            ivBuffer.baseAddress,
                            inBuffer.baseAddress,
                            data.count,
                            outBuffer.baseAddress,
                            outputCapacity,
                            &moved
                        )
                    }
                }
            }
        }

        guard status == CCCryptorStatus(kCCSuccess) else { return nil }
        return Data(output.prefix(moved))
    }

    // MARK: - 编解码

    static func encode(_ data: Data, as format: OutputFormat) -> String {
        switch format {
        case .base64: data.base64EncodedString()
        case .hex: CryptoFormat.hex(data)
        }
    }

    static func decode(_ text: String, as format: OutputFormat) throws -> Data {
        switch format {
        case .base64:
            return try CryptoFormat.data(fromBase64: text)
        case .hex:
            return try CryptoFormat.data(fromHex: text)
        }
    }
}

// MARK: - 公共编解码

enum CryptoFormat {

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// 只有「全是十六进制字符且长度为偶数」才算 hex，否则返回 nil 交给别的解释方式。
    static func dataIfHex(_ text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count % 2 == 0 else { return nil }
        guard trimmed.allSatisfy({ $0.isHexDigit }) else { return nil }
        return try? data(fromHex: trimmed)
    }

    static func data(fromHex text: String) throws -> Data {
        let cleaned = text.filter { !$0.isWhitespace }
        guard cleaned.count % 2 == 0 else { throw CryptoError.badHex }
        var bytes = [UInt8]()
        bytes.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else {
                throw CryptoError.badHex
            }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    static func data(fromBase64 text: String) throws -> Data {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let comma = body.firstIndex(of: ","), body.lowercased().hasPrefix("data:") {
            body = String(body[body.index(after: comma)...])
        }
        // URL-safe 变体与缺失的填充都认：从 JWT / 分享链接里抠出来的密文经常是这样。
        var cleaned = body
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .filter { !$0.isWhitespace }
        while cleaned.count % 4 != 0 { cleaned += "=" }
        guard let data = Data(base64Encoded: cleaned) else { throw CryptoError.badBase64 }
        return data
    }
}

// MARK: - 错误

enum CryptoError: LocalizedError {
    case badKeyLength(Int)
    case badIVLength(Int)
    case badNonceLength(Int)
    case missingIV
    case notBlockAligned(Int)
    case aesFailed
    case gcmAuthFailed
    case notUTF8
    case badHex
    case badBase64
    case missingKey
    case missingInput
    case rsaPEM(String)
    case rsaFailed(String)
    case rsaTooLong(limit: Int, actual: Int)
    case rsaKeyGenerationFailed

    var errorDescription: String? {
        switch self {
        case .badKeyLength(let count):
            "密钥必须是 16 / 24 / 32 字节（AES-128 / 192 / 256），当前 \(count) 字节"
        case .badIVLength(let count):
            "CBC 的 IV 必须是 16 字节，当前 \(count) 字节"
        case .badNonceLength(let count):
            "GCM 的 nonce 标准长度是 12 字节，当前 \(count) 字节"
        case .missingIV:
            "这个模式需要 IV / nonce，请点右侧的随机生成按钮"
        case .notBlockAligned(let count):
            "关闭填充时，密文长度必须是 16 的倍数，当前 \(count) 字节"
        case .aesFailed:
            "AES 运算失败 —— 密钥、IV 或密文有一项不匹配"
        case .gcmAuthFailed:
            "GCM 校验失败 —— 密钥不对、nonce 不对，或密文被改动过"
        case .notUTF8:
            "解密结果不是 UTF-8 文本（可能密钥不对，或原文是二进制）"
        case .badHex:
            "不是合法的 Hex（应为偶数个十六进制字符）"
        case .badBase64:
            "不是合法的 Base64"
        case .missingKey:
            "先填密钥"
        case .missingInput:
            "先填要处理的文本"
        case .rsaPEM(let detail):
            "密钥解析失败：\(detail)"
        case .rsaFailed(let detail):
            "RSA 运算失败：\(detail)"
        case .rsaTooLong(let limit, let actual):
            "超出单块上限：这把密钥最多 \(limit) 字节，当前 \(actual) 字节（RSA 不能分块自动拼接，请改用 AES 传长文本）"
        case .rsaKeyGenerationFailed:
            "密钥生成失败"
        }
    }
}
