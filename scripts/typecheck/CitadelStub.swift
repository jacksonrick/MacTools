// Citadel 的最小桩。
//
// 只覆盖 `SFTPConnection` 用到的 API：连接、认证方式、SFTP 文件句柄与目录操作。
// 真实 Citadel 还在 Swift 5 语言模式下编译，很多类型没有 `Sendable`；
// 桩里统一标 `@unchecked Sendable`，与源码里的 `@preconcurrency import` 对齐。
//
// 注意：桩**不实现任何语义**（连接会直接抛错）。它存在的唯一目的，
// 是让 `./scripts/typecheck.sh` 在断网 / 没有 SPM 缓存时也能检查我们的调用点。

import Foundation
import NIOCore

public enum CitadelStubUnavailable: Error {
    case notBuilt
}

// MARK: - 认证

// 刻意做成**非 Sendable** 的引用类型：真实 Citadel 里它是个 class，
// 这也是 `SFTPConnection` 里要写 `nonisolated(unsafe) let method` 的原因。
// 桩如果标成 Sendable，那句注解就会被判成多余，自检会冒出一条假警告。
public final class SSHAuthenticationMethod {
    let username: String
    let secret: Any?

    private init(username: String, secret: Any?) {
        self.username = username
        self.secret = secret
    }

    public static func passwordBased(username: String, password: String) -> SSHAuthenticationMethod {
        SSHAuthenticationMethod(username: username, secret: password)
    }

    public static func ed25519(username: String, privateKey: Any) -> SSHAuthenticationMethod {
        SSHAuthenticationMethod(username: username, secret: privateKey)
    }

    public static func rsa(username: String, privateKey: Any) -> SSHAuthenticationMethod {
        SSHAuthenticationMethod(username: username, secret: privateKey)
    }
}

// MARK: - 客户端设置

public struct SSHClientSettings: @unchecked Sendable {
    public struct HostKeyValidator: @unchecked Sendable {
        public static func acceptAnything() -> HostKeyValidator { HostKeyValidator() }
    }

    public var host: String
    public var port: Int
    public var authenticationMethod: @Sendable () -> SSHAuthenticationMethod
    public var hostKeyValidator: HostKeyValidator
    public var connectTimeout: TimeAmount

    public init(
        host: String,
        port: Int,
        authenticationMethod: @escaping @Sendable () -> SSHAuthenticationMethod,
        hostKeyValidator: HostKeyValidator
    ) {
        self.host = host
        self.port = port
        self.authenticationMethod = authenticationMethod
        self.hostKeyValidator = hostKeyValidator
        self.connectTimeout = .seconds(10)
    }
}

// MARK: - 客户端

public struct SSHClient: @unchecked Sendable {
    public static func connect(to settings: SSHClientSettings) async throws -> SSHClient {
        throw CitadelStubUnavailable.notBuilt
    }

    public func openSFTP() async throws -> SFTPClient {
        throw CitadelStubUnavailable.notBuilt
    }

    public func close() async throws {}
}

// MARK: - SFTP

public struct SFTPMessage: @unchecked Sendable {

    /// 服务端回的 SFTP 状态。真实实现里它自己也 conform `Error`
    /// （`promise.fail(status)`），所以这里同样标 `Error`。
    public struct Status: Error, @unchecked Sendable {
        public let requestId: UInt32
        public let errorCode: SFTPStatusCode
        public let message: String
        public let languageTag: String

        public var localizedDescription: String { message }
        public var debugDescription: String { "\(message)" }
    }

    public struct Name: @unchecked Sendable {
        public struct Component: @unchecked Sendable {
            public struct Attributes: @unchecked Sendable {
                public struct AccessTime: @unchecked Sendable {
                    public var modificationTime: Date
                }

                public var size: UInt64?
                public var permissions: UInt32?
                public var accessModificationTime: AccessTime?
            }

            public var filename: String
            public var attributes: Attributes
        }

        public var components: [Component]
    }
}

public struct SFTPFileAttributes: @unchecked Sendable {
    public var size: UInt64?
    public var permissions: UInt32?
}

public struct SFTPFile: @unchecked Sendable {
    public func read(from offset: UInt64, length: UInt32) async throws -> ByteBuffer {
        throw CitadelStubUnavailable.notBuilt
    }

    public func write(_ buffer: ByteBuffer, at offset: UInt64) async throws {
        throw CitadelStubUnavailable.notBuilt
    }

    public func readAttributes() async throws -> SFTPFileAttributes {
        throw CitadelStubUnavailable.notBuilt
    }
}

public struct SFTPClient: @unchecked Sendable {
    public struct OpenFlags: OptionSet, @unchecked Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static let read = OpenFlags(rawValue: 1 << 0)
        public static let write = OpenFlags(rawValue: 1 << 1)
        public static let create = OpenFlags(rawValue: 1 << 2)
        public static let truncate = OpenFlags(rawValue: 1 << 3)
    }

    public func listDirectory(atPath path: String) async throws -> [SFTPMessage.Name] {
        throw CitadelStubUnavailable.notBuilt
    }

    public func getRealPath(atPath path: String) async throws -> String {
        throw CitadelStubUnavailable.notBuilt
    }

    public func getAttributes(at filePath: String) async throws -> SFTPFileAttributes {
        throw CitadelStubUnavailable.notBuilt
    }

    public func createDirectory(atPath path: String) async throws {
        throw CitadelStubUnavailable.notBuilt
    }

    public func rmdir(at path: String) async throws {
        throw CitadelStubUnavailable.notBuilt
    }

    public func remove(at path: String) async throws {
        throw CitadelStubUnavailable.notBuilt
    }

    public func rename(at path: String, to newPath: String) async throws {
        throw CitadelStubUnavailable.notBuilt
    }

    public func withFile<T>(
        filePath: String,
        flags: OpenFlags,
        _ body: (SFTPFile) async throws -> T
    ) async throws -> T {
        throw CitadelStubUnavailable.notBuilt
    }
}

// MARK: - 错误类型

public struct AuthenticationFailed: Error {}

public enum SSHClientError: Error {
    case unsupportedPasswordAuthentication
    case unsupportedPrivateKeyAuthentication
    case unsupportedHostBasedAuthentication
    case channelCreationFailed
    case allAuthenticationOptionsFailed
}

public enum CitadelError: Error {
    case invalidKeySize
    case invalidEncryptedPacketLength
    case invalidDecryptedPlaintextLength
    case insufficientPadding
    case excessPadding
    case invalidMac
    case cryptographicError
    case invalidSignature
    case signingError
    case unsupported
    case unauthorized
    case commandOutputTooLarge
    case channelCreationFailed
    case channelFailure
}

public enum SFTPMessageType: UInt8, @unchecked Sendable {
    case initialize = 1
    case version = 2
    case openFile = 3
    case status = 101
}

public enum SFTPStatusCode: Sendable, CustomDebugStringConvertible {
    case ok
    case eof
    case noSuchFile
    case permissionDenied
    case failure
    case badMessage
    case noConnection
    case connectionLost
    case unsupportedOperation
    case unknown(UInt32)

    public var debugDescription: String {
        switch self {
        case .ok: "ok"
        case .eof: "eof"
        case .noSuchFile: "noSuchFile"
        case .permissionDenied: "permissionDenied"
        case .failure: "failure"
        case .badMessage: "badMessage"
        case .noConnection: "noConnection"
        case .connectionLost: "connectionLost"
        case .unsupportedOperation: "unsupportedOperation"
        case .unknown(let code): "unknown(\(code))"
        }
    }
}

public enum SFTPProtocolVersion: UInt32, @unchecked Sendable {
    case v3 = 3
}

public enum SFTPError: Error {
    case unknownMessage
    case invalidPayload(type: SFTPMessageType)
    case invalidResponse
    case noResponseTarget
    case connectionClosed
    case missingResponse
    case fileHandleInvalid
    case errorStatus(SFTPMessage.Status)
    case unsupportedVersion(SFTPProtocolVersion)
}
