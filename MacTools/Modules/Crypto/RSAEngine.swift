import Foundation
import Security

/// RSA：加密 / 解密 / 生成密钥。
///
/// **为什么走 Security 的 `SecKey` 而不用 `_CryptoExtras`**：
/// `_CryptoExtras` 的 RSA 加密只有 OAEP，没有 PKCS#1 v1.5。
/// 而对接后端时最常遇到的正是 `RSA/ECB/PKCS1Padding`（Java 默认那一套）。
/// `SecKeyAlgorithm.rsaEncryptionPKCS1` 两种都支持，所以运算走 Security。
///
/// PEM 解析也没引 `_CryptoExtras`：这里只需要处理四种常见封装
/// （PKCS#1 公私钥、SPKI 公钥、PKCS#8 私钥），一个 40 行的 DER 读取器就够，
/// 而且能独立验证 —— 引进来反而多一层版本风险。
enum RSAEngine {

    enum Padding: String, CaseIterable, Identifiable, Sendable {
        case pkcs1
        case oaep

        var id: String { rawValue }

        var title: String {
            switch self {
            case .pkcs1: "PKCS#1 v1.5"
            case .oaep: "OAEP-SHA256"
            }
        }

        var algorithm: SecKeyAlgorithm {
            switch self {
            case .pkcs1: .rsaEncryptionPKCS1
            case .oaep: .rsaEncryptionOAEPSHA256
            }
        }

        /// 单块可加密的明文字节上限 = 模长 - 填充开销。
        func maxPlaintextBytes(blockSize: Int) -> Int {
            switch self {
            case .pkcs1: blockSize - 11
            case .oaep: blockSize - 2 * 32 - 2
            }
        }
    }

    enum KeySize: Int, CaseIterable, Identifiable, Sendable {
        case bits2048 = 2048
        case bits4096 = 4096

        var id: Int { rawValue }
        var title: String { "\(rawValue) 位" }
    }

    struct KeyPair: Sendable {
        var publicPEM: String
        var privatePEM: String
    }

    // MARK: - 生成

    /// 4096 位要 1–3 秒，必须离开主线程 —— 否则浮层会整个卡住。
    static func generate(size: KeySize) async throws -> KeyPair {
        try await Task.detached(priority: .userInitiated) {
            try generateSync(size: size)
        }.value
    }

    private static func generateSync(size: KeySize) throws -> KeyPair {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: size.rawValue,
            kSecAttrIsPermanent: false,
            kSecPrivateKeyAttrs: [kSecAttrIsPermanent: false],
        ]

        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw CryptoError.rsaFailed(errorText(error) ?? "生成密钥失败")
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw CryptoError.rsaKeyGenerationFailed
        }

        return KeyPair(
            publicPEM: try pem(for: publicKey, label: "RSA PUBLIC KEY"),
            privatePEM: try pem(for: privateKey, label: "RSA PRIVATE KEY")
        )
    }

    // MARK: - 运算

    static func encrypt(
        _ text: String,
        publicPEM: String,
        padding: Padding,
        output: AESEngine.OutputFormat
    ) throws -> String {
        let key = try publicKey(fromPEM: publicPEM)
        let algorithm = padding.algorithm
        guard SecKeyIsAlgorithmSupported(key, .encrypt, algorithm) else {
            throw CryptoError.rsaFailed("这把密钥不支持 \(padding.title) 加密")
        }

        let data = Data(text.utf8)
        let limit = padding.maxPlaintextBytes(blockSize: SecKeyGetBlockSize(key))
        guard data.count <= limit else {
            throw CryptoError.rsaTooLong(limit: limit, actual: data.count)
        }

        var error: Unmanaged<CFError>?
        guard let encrypted = SecKeyCreateEncryptedData(key, algorithm, data as CFData, &error) else {
            throw CryptoError.rsaFailed(errorText(error) ?? "加密失败")
        }
        return AESEngine.encode(encrypted as Data, as: output)
    }

    static func decrypt(
        _ ciphertext: String,
        privatePEM: String,
        padding: Padding,
        input: AESEngine.OutputFormat
    ) throws -> String {
        let key = try privateKey(fromPEM: privatePEM)
        let algorithm = padding.algorithm
        guard SecKeyIsAlgorithmSupported(key, .decrypt, algorithm) else {
            throw CryptoError.rsaFailed("这把密钥不支持 \(padding.title) 解密")
        }

        let data = try AESEngine.decode(ciphertext, as: input)
        var error: Unmanaged<CFError>?
        guard let plain = SecKeyCreateDecryptedData(key, algorithm, data as CFData, &error) else {
            throw CryptoError.rsaFailed(errorText(error) ?? "解密失败")
        }

        let plainData = plain as Data
        if let text = String(data: plainData, encoding: .utf8) {
            return text
        }
        // 不是文本就给出十六进制，至少让人看得出"解得开、只是不是字符串"。
        return "0x" + CryptoFormat.hex(plainData)
    }

    /// 实时提示用：这把公钥在某种 padding 下单块最多能放多少字节。
    static func maxPlaintextBytes(publicPEM: String, padding: Padding) -> Int? {
        guard let key = try? publicKey(fromPEM: publicPEM) else { return nil }
        return padding.maxPlaintextBytes(blockSize: SecKeyGetBlockSize(key))
    }

    static func keySizeInBits(pem: String, isPrivate: Bool) -> Int? {
        guard let key = try? (isPrivate ? privateKey(fromPEM: pem) : publicKey(fromPEM: pem)) else {
            return nil
        }
        return SecKeyGetBlockSize(key) * 8
    }

    // MARK: - PEM

    private static func pem(for key: SecKey, label: String) throws -> String {
        var error: Unmanaged<CFError>?
        guard let data = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
            throw CryptoError.rsaFailed(errorText(error) ?? "导出密钥失败")
        }
        let base64 = data.base64EncodedString()
        var lines: [String] = []
        var cursor = base64.startIndex
        while cursor < base64.endIndex {
            let end = base64.index(cursor, offsetBy: 64, limitedBy: base64.endIndex) ?? base64.endIndex
            lines.append(String(base64[cursor..<end]))
            cursor = end
        }
        return "-----BEGIN \(label)-----\n"
            + lines.joined(separator: "\n")
            + "\n-----END \(label)-----"
    }

    static func publicKey(fromPEM text: String) throws -> SecKey {
        try makeKey(fromPEM: text, isPrivate: false)
    }

    static func privateKey(fromPEM text: String) throws -> SecKey {
        try makeKey(fromPEM: text, isPrivate: true)
    }

    private static func makeKey(fromPEM text: String, isPrivate: Bool) throws -> SecKey {
        let der = try pkcs1DER(from: text)
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: isPrivate ? kSecAttrKeyClassPrivate : kSecAttrKeyClassPublic,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error) else {
            throw CryptoError.rsaPEM(errorText(error) ?? "不是这把密钥对应的 DER")
        }
        return key
    }

    /// 把 PEM（或裸 Base64）还原成 **PKCS#1 DER** —— `SecKeyCreateWithData` 要的正是这个。
    ///
    /// 四种常见封装都要认：
    /// - `BEGIN RSA PUBLIC KEY`  → PKCS#1，直接用
    /// - `BEGIN PUBLIC KEY`      → SPKI，剥掉算法标识与 BIT STRING 头
    /// - `BEGIN RSA PRIVATE KEY` → PKCS#1，直接用
    /// - `BEGIN PRIVATE KEY`     → PKCS#8，剥掉版本号 + 算法标识，取 OCTET STRING
    static func pkcs1DER(from text: String) throws -> Data {
        let base64 = base64Body(of: text)
        guard let data = Data(base64Encoded: base64) else {
            throw CryptoError.rsaPEM("Base64 解不开，确认复制完整（含首尾的 ----- 行）")
        }

        var index = 0
        guard let outer = readTLV(data, &index), outer.tag == 0x30 else {
            throw CryptoError.rsaPEM("不是 DER SEQUENCE")
        }

        var inner = 0
        guard let first = readTLV(outer.content, &inner) else {
            throw CryptoError.rsaPEM("DER 内容为空")
        }

        // SPKI：SEQUENCE { SEQUENCE 算法, BIT STRING 密钥 }
        if first.tag == 0x30 {
            guard let bits = readTLV(outer.content, &inner), bits.tag == 0x03 else {
                throw CryptoError.rsaPEM("SPKI 结构不完整")
            }
            // BIT STRING 的第一个字节是「未使用位数」，对密钥恒为 0。
            return Data(bits.content.dropFirst())
        }

        guard first.tag == 0x02 else {
            throw CryptoError.rsaPEM("无法识别的开头标记 0x\(String(first.tag, radix: 16))")
        }

        // PKCS#8：SEQUENCE { INTEGER 版本, SEQUENCE 算法, OCTET STRING 密钥 }
        guard let second = readTLV(outer.content, &inner) else {
            throw CryptoError.rsaPEM("DER 内容被截断")
        }
        if second.tag == 0x30 {
            guard let octets = readTLV(outer.content, &inner), octets.tag == 0x04 else {
                throw CryptoError.rsaPEM("PKCS#8 结构不完整")
            }
            return octets.content
        }

        // PKCS#1（公私钥都是 INTEGER 开头）
        return data
    }

    private static func base64Body(of text: String) -> String {
        // 有 BEGIN/END 就取中间，没有就把整段当裸 Base64（很多人只复制了正文）。
        if let beginRange = text.range(of: "-----BEGIN"),
           let endRange = text.range(of: "-----END", range: beginRange.upperBound..<text.endIndex) {
            let body = text[beginRange.upperBound..<endRange.lowerBound]
            // 去掉 "RSA PRIVATE KEY-----" 这一行剩余部分
            let lines = body.split(separator: "\n", omittingEmptySubsequences: true)
            return lines.dropFirst().joined().filter { !$0.isWhitespace }
        }
        return text.filter { !$0.isWhitespace }
    }

    // MARK: - 最小 DER 读取器

    private struct TLV {
        let tag: UInt8
        let content: Data
    }

    private static func readTLV(_ data: Data, _ index: inout Int) -> TLV? {
        guard index < data.count else { return nil }
        let tag = data[index]
        index += 1
        guard index < data.count else { return nil }

        var length = Int(data[index])
        index += 1
        if length & 0x80 != 0 {
            let count = length & 0x7F
            guard count > 0, count <= 4, index + count <= data.count else { return nil }
            length = 0
            for _ in 0..<count {
                length = (length << 8) | Int(data[index])
                index += 1
            }
        }
        guard length >= 0, index + length <= data.count else { return nil }
        let content = data.subdata(in: index..<(index + length))
        index += length
        return TLV(tag: tag, content: content)
    }

    private static func errorText(_ error: Unmanaged<CFError>?) -> String? {
        guard let error else { return nil }
        return (error.takeRetainedValue() as Error).localizedDescription
    }
}
