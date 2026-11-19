// swift-nio 的最小桩：只声明 MacTools 真正用到的那几个符号。
//
// 为什么不用真包：`typecheck.sh` 的定位是**离线自检**，`swiftc -typecheck`
// 不去解析 SPM 包图；真包又依赖 C 目标（CNIO*），编译一次要几十秒。
// 桩只保证"我们的调用点类型正确"，不保证 Citadel 的语义 —— 语义靠 Debug 构建验。

public struct ByteBuffer: Sendable {
    private var storage: [UInt8]

    public init() {
        storage = []
    }

    public init<C: Collection>(bytes: C) where C.Element == UInt8 {
        storage = Array(bytes)
    }

    public var readableBytes: Int { storage.count }

    public var readableBytesView: [UInt8] { storage }
}

public struct TimeAmount: Sendable {
    public let nanoseconds: Int64

    private init(nanoseconds: Int64) {
        self.nanoseconds = nanoseconds
    }

    public static func seconds(_ count: Int64) -> TimeAmount {
        TimeAmount(nanoseconds: count * 1_000_000_000)
    }

    public static func milliseconds(_ count: Int64) -> TimeAmount {
        TimeAmount(nanoseconds: count * 1_000_000)
    }
}
