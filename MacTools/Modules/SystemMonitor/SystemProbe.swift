import Foundation
import Darwin

/// 系统指标的原始读取。
///
/// 全部是 mach / POSIX 调用，不依赖第三方库、不需要任何权限，单次耗时在微秒级
/// （这些调用本身很快，真正贵的只有调用频率 —— 所以采样频率必须由"网格是否可见"决定）。
///
/// 放在 `enum` 里当命名空间：没有状态，全部是纯函数，便于单测与自检。
enum SystemProbe {

    // MARK: - CPU

    /// CPU 累计滴答。**本身不是百分比** —— 要两次采样做差才有意义。
    struct CPUTicks: Equatable {
        var busy: Double
        var total: Double
    }

    /// 所有核合起来的时间片计数（user / system / nice / idle）。
    ///
    /// 用 `HOST_CPU_LOAD_INFO` 而不是 `host_processor_info`：要的是整机占用率，
    /// 逐核列表既没必要也多一次内存释放。
    static func cpuTicks() -> CPUTicks {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return CPUTicks(busy: 0, total: 0) }

        // cpu_ticks 的顺序由 CPU_STATE_* 决定：user / system / idle / nice。
        let user = Double(info.cpu_ticks.0)
        let system = Double(info.cpu_ticks.1)
        let idle = Double(info.cpu_ticks.2)
        let nice = Double(info.cpu_ticks.3)
        return CPUTicks(busy: user + system + nice, total: user + system + idle + nice)
    }

    // MARK: - 内存

    /// 内存占用率（0…1）。
    ///
    /// `active + wired + compressed` 是最接近活动监视器"已用内存"的口径：
    /// App 内存（active）、内核联动（wired）、已压缩（compressed）之和。
    /// 含 inactive 会把"缓存文件"也算成已用，数字常年 90%+，没有参考价值。
    static func memoryUsage() -> Double? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let pageSize = Double(sysconf(_SC_PAGESIZE))
        let used = (
            Double(stats.active_count)
            + Double(stats.wire_count)
            + Double(stats.compressor_page_count)
        ) * pageSize
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        guard total > 0 else { return nil }
        return min(max(used / total, 0), 1)
    }

    // MARK: - 磁盘

    /// 根卷占用率（0…1）。
    ///
    /// 只读一次就够：磁盘容量不会在两秒里变化，反复 `statfs` 只是白白多一次系统调用。
    static func diskUsage() -> Double? {
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: "/"),
              let total = (attributes[.systemSize] as? NSNumber)?.doubleValue, total > 0,
              let free = (attributes[.systemFreeSize] as? NSNumber)?.doubleValue else {
            return nil
        }
        return min(max((total - free) / total, 0), 1)
    }

    // MARK: - 网络

    /// 累计收发字节。同样是累计值，要两次做差才知道"每秒多少"。
    struct Traffic: Equatable {
        var sent: Double
        var received: Double
    }

    /// 所有"已启用且非回环"接口的累计字节。
    ///
    /// 只认 `AF_LINK`：同一个接口会在 `getifaddrs` 里出现多次（IPv4 / IPv6 / link 各一条），
    /// 按地址族全加一遍就是好几倍的重复计数。回环（lo0）也要排掉，
    /// 否则本机进程间通信会把"网速"顶到几百兆。
    static func traffic() -> Traffic? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var sent: Double = 0
        var received: Double = 0
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            let flags = entry.pointee.ifa_flags
            let isUp = (flags & UInt32(IFF_UP)) != 0
            let isLoopback = (flags & UInt32(IFF_LOOPBACK)) != 0
            if isUp, !isLoopback,
               entry.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
               let raw = entry.pointee.ifa_data {
                let data = raw.assumingMemoryBound(to: if_data.self).pointee
                sent += Double(data.ifi_obytes)
                received += Double(data.ifi_ibytes)
            }
            cursor = entry.pointee.ifa_next
        }
        return Traffic(sent: sent, received: received)
    }
}
