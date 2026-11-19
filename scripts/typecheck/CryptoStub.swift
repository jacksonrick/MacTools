import Foundation

// swift-crypto 的最小桩。
//
// MacTools 只用它做一件事：把 OpenSSH 格式的私钥解析成签名密钥
// （见 `SFTPConnection.authenticationMethod()`）。桩里只保留初始化器签名，
// 密钥本身是空壳 —— 离线自检不跑加密，语义由 Debug 构建验证。

public enum CryptoStubUnavailable: Error {
    case notBuilt
}

public enum Curve25519 {
    public enum Signing {
        public struct PrivateKey: Sendable {
            public init(sshEd25519: String, decryptionKey: Data? = nil) throws {
                throw CryptoStubUnavailable.notBuilt
            }
        }
    }
}
