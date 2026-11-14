import SwiftUI

/// 系统监控组件（2×2）：CPU / 内存 / 磁盘 / 网络四格。
///
/// 每格"小图标 + 名称 + 数字"：图标是识别锚点（同一排四个数字，光看数字分不清谁是谁），
/// 名称放小字，数字放到最大 —— 网格是扫一眼的界面，先看到的是数值。
///
/// 每一格的内容**整组居中**（横竖都居中）：格子只有 80pt，靠左上角对齐时右边和下边
/// 会各留一大块空，看着像内容漏在了角上。
///
/// 网络格要放两个方向，所以拆成两行 `↑ / ↓`，其余三格是单个百分比。
/// 数字统一用等宽字形：每两秒刷新一次，比例字体会让整格左右微跳。
struct SystemMonitorWidgetView: View {
    let monitor: SystemMonitor

    @Environment(\.colorScheme) private var colorScheme

    /// 两行网速共用一列箭头，值文本再给个最小宽度 —— 否则 `0K/s` 和 `12.3M/s`
    /// 宽度不同，箭头每次刷新都会左右挪一格。
    private let speedValueWidth: CGFloat = 38

    var body: some View {
        let stats = monitor.stats
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                metricCell(icon: "cpu", label: "CPU", value: stats.cpuText, tint: .orange)
                divider(vertical: true)
                metricCell(icon: "memorychip", label: "内存", value: stats.memoryText, tint: .purple)
            }
            divider(vertical: false)
            HStack(spacing: 0) {
                metricCell(icon: "internaldrive", label: "磁盘", value: stats.diskText, tint: .teal)
                divider(vertical: true)
                networkCell(stats)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 单值格

    private func metricCell(icon: String, label: String, value: String, tint: Color) -> some View {
        // 名称在上、数字在下，作为**一组**居中：名称和数字各自居中对齐，
        // 外面的 `frame` 不给 alignment 就是四边居中（默认 `.center`）。
        VStack(spacing: 3) {
            title(icon: icon, label: label, tint: tint)
            Text(value)
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary.opacity(0.92))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 网络格

    private func networkCell(_ stats: SystemStats) -> some View {
        // 三行内部左对齐（箭头成一列），整块再居中：整块宽度取最宽的一行。
        VStack(alignment: .leading, spacing: 1) {
            title(icon: "wifi", label: "网络", tint: .blue)
            speedRow("arrow.up", stats.uploadText)
            speedRow("arrow.down", stats.downloadText)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func speedRow(_ symbol: String, _ value: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Color.blue.opacity(0.85))
                .frame(width: 9)
            Text(value)
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(minWidth: speedValueWidth, alignment: .leading)
        }
    }

    // MARK: - 零件

    private func title(icon: String, label: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    /// 四格之间的细线。用 `primary` 的极低透明度，深浅色都自动成立。
    private func divider(vertical: Bool) -> some View {
        Rectangle()
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07))
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}
