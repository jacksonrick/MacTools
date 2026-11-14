import Foundation
import Observation

/// 一刻的系统指标。`nil` = 还没算出来（缺基线 / 读取失败），界面显示占位符。
struct SystemStats: Equatable, Sendable {
    var cpu: Double?
    var memory: Double?
    var disk: Double?
    /// 字节/秒。
    var upload: Double?
    var download: Double?
}

extension SystemStats {

    /// 百分比文案。四舍五入到整数：监控块只有 80pt 宽，小数位挤不下也没有意义。
    static func percentText(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return "\(Int((min(max(value, 0), 1) * 100).rounded()))%"
    }

    /// 速度文案：一律 `K/s` 或 `M/s`。
    ///
    /// 小数点只在"小于 100"时保留一位 —— 网速是个量级差异极大的数字，
    /// 几十兆时保留小数有意义（24.4M/s），几百兆时就是噪声（1024.7M/s）。
    static func speedText(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond, bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "0K/s" }
        let kilobytes = bytesPerSecond / 1024
        if kilobytes < 1024 {
            return kilobytes < 10
                ? String(format: "%.1fK/s", kilobytes)
                : String(format: "%.0fK/s", kilobytes)
        }
        let megabytes = kilobytes / 1024
        return megabytes < 100
            ? String(format: "%.1fM/s", megabytes)
            : String(format: "%.0fM/s", megabytes)
    }

    var cpuText: String { Self.percentText(cpu) }
    var memoryText: String { Self.percentText(memory) }
    var diskText: String { Self.percentText(disk) }
    var uploadText: String { Self.speedText(upload) }
    var downloadText: String { Self.speedText(download) }
}

/// 系统监控采样器。
///
/// 生命周期只有一条规则：**网格可见才采样**。网格的展开/收起完全在窗口层
/// （`IslandGridController`），所以这里不去猜"视图有没有 body"，而是由
/// `IslandGridController.onVisibilityChanged` 直接驱动 `setVisible(_:)`。
///
/// 采样全部在主线程执行：`host_statistics` / `getifaddrs` 单次都是微秒级，
/// 而两秒才跑一次 —— 为这点开销开线程反而要处理跨线程回灌 UI 的时序问题。
@Observable
@MainActor
final class SystemMonitor {

    private(set) var stats = SystemStats()
    /// 已完成的采样次数（自检用来验证"隐藏时不采样"）。
    private(set) var sampleCount = 0

    private let settings: SettingsStore
    private var task: Task<Void, Never>?
    /// 上一次的原始计数。CPU 与网速都是差值，没有基线就算不出第一个值。
    private var baseline: Sample?

    /// 首个采样不必等满一个间隔：基线在 `start()` 里就落好了，
    /// 200ms 的窗口足够算出可信的 CPU 与瞬时网速，用户展开网格时数字已经在了。
    private static let firstSampleDelay: Duration = .milliseconds(200)

    init(settings: SettingsStore) {
        self.settings = settings
    }

    var isRunning: Bool { task != nil }

    var interval: TimeInterval { settings.islandMonitorInterval }

    // MARK: - 生命周期

    func setVisible(_ visible: Bool) {
        visible ? start() : stop()
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            guard let self else { return }
            // 基线和磁盘首读都放在任务体里，不占展开路径：展开耗时有硬指标
            // （自检「网格再展开 ≤5ms」），`getifaddrs` 这一下不该算在开合动画里。
            self.baseline = Sample.capture()
            // 磁盘只读一次：容量不随秒变化。首次展开时立刻拿到，后续采样不再碰它。
            if self.stats.disk == nil {
                self.stats.disk = SystemProbe.diskUsage()
            }
            try? await Task.sleep(for: Self.firstSampleDelay)
            while !Task.isCancelled {
                self.sample()
                let interval = self.interval
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        baseline = nil
        // 保留最后一次数字：下次展开的首帧直接显示旧值，200ms 后刷新成新值，
        // 比先闪一屏 "—" 要稳。
    }

    // MARK: - 采样

    private func sample() {
        let now = Sample.capture()
        var next = stats

        if let baseline {
            let elapsed = now.at.timeIntervalSince(baseline.at)
            if elapsed > 0.05 {
                let busy = now.cpuBusy - baseline.cpuBusy
                let total = now.cpuTotal - baseline.cpuTotal
                if total > 0, busy >= 0 {
                    next.cpu = min(max(busy / total, 0), 1)
                }
                if let sent = now.sentBytes, let sentBefore = baseline.sentBytes {
                    next.upload = max((sent - sentBefore) / elapsed, 0)
                }
                if let received = now.receivedBytes, let receivedBefore = baseline.receivedBytes {
                    next.download = max((received - receivedBefore) / elapsed, 0)
                }
            }
        }

        next.memory = SystemProbe.memoryUsage()
        if next.disk == nil {
            // 万一首次读失败（卷刚挂载/卸载），下一次采样再试一次；
            // 成功之后就不再读了。
            next.disk = SystemProbe.diskUsage()
        }

        stats = next
        baseline = now
        sampleCount += 1
    }

    private struct Sample {
        var cpuBusy: Double
        var cpuTotal: Double
        var sentBytes: Double?
        var receivedBytes: Double?
        var at: Date

        static func capture() -> Sample {
            let ticks = SystemProbe.cpuTicks()
            let traffic = SystemProbe.traffic()
            return Sample(
                cpuBusy: ticks.busy,
                cpuTotal: ticks.total,
                sentBytes: traffic?.sent,
                receivedBytes: traffic?.received,
                at: Date()
            )
        }
    }
}
