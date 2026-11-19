import Foundation

// _CryptoExtras 的最小桩：只需要 `Insecure.RSA.PrivateKey` 的 OpenSSH 解析入口。

public enum CryptoExtrasStubUnavailable: Error {
    case notBuilt
}

public enum Insecure {
    public enum RSA {
        public struct PrivateKey: Sendable {
            public init(sshRsa: String, decryptionKey: Data? = nil) throws {
                throw CryptoExtrasStubUnavailable.notBuilt
            }
        }
    }
}
