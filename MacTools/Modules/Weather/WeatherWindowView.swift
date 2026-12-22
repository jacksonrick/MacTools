import SwiftUI

/// 天气窗口：实时天气 + 未来 7 天预报。
///
/// 纯展示，不放任何按钮 / 开关 —— 点网格里的天气组件就打开这里，
/// 每次打开都会由 `WeatherWindowController.show()` 触发一次强制刷新，
/// 这里只负责把 store 里刚拿到的数据画出来。
struct WeatherWindowView: View {
    let store: WeatherStore

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        if let snapshot = store.snapshot, !store.forecast.isEmpty {
            forecastContent(snapshot: snapshot)
        } else if store.isRefreshing {
            loadingView
        } else if let error = store.refreshError {
            errorView(error)
        } else {
            loadingView
        }
    }

    // MARK: - 正常内容

    private func forecastContent(snapshot: WeatherSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 22)

            currentRow(snapshot: snapshot)
                .padding(.bottom, 24)

            Spacer(minLength: 0)

            sevenDayRow
        }
        .padding(.horizontal, 26)
        .padding(.top, 20)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(store.cityDisplayName)
                        .font(.system(size: 21, weight: .bold))
                        .lineLimit(1)
                    Text(Self.clockText(context.date))
                        .font(.system(size: 21, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.primary.opacity(0.9))
                    Spacer(minLength: 0)
                }
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(updateText(now: context.date))
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func updateText(now: Date) -> String {
        let updatedAt = store.forecastUpdatedAt ?? store.snapshot?.updatedAt
        guard let updatedAt else { return "" }
        let seconds = max(0, now.timeIntervalSince(updatedAt))
        if seconds < 60 { return "刚刚更新" }
        if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前更新" }
        if seconds < 86400 { return "\(Int(seconds / 3600)) 小时前更新" }
        return "\(Int(seconds / 86400)) 天前更新"
    }

    private func currentRow(snapshot: WeatherSnapshot) -> some View {
        HStack(alignment: .center, spacing: 18) {
            WeatherIconView(code: snapshot.iconCode, fontSize: 80)
                .frame(width: 96, height: 96)

            HStack(alignment: .top, spacing: 2) {
                Text("\(snapshot.tempC)")
                    .font(.system(size: 70, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.96))
                    .lineLimit(1)
                Text("°C")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.92))
                    .padding(.top, 10)
            }

            VStack(alignment: .leading, spacing: 7) {
                Text(snapshot.text)
                    .font(.system(size: 24, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 12) {
                    if let high = snapshot.highText {
                        Text("高温 \(high)")
                    }
                    if let low = snapshot.lowText {
                        Text("低温 \(low)")
                    }
                }
                .font(.system(size: 16, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            }
            .padding(.leading, 4)

            Spacer(minLength: 0)
        }
    }

    private var sevenDayRow: some View {
        HStack(spacing: 6) {
            ForEach(Array(store.forecast.enumerated()), id: \.element.id) { index, day in
                dayColumn(day, index: index)
            }
        }
    }

    private func dayColumn(_ day: WeatherForecastDay, index: Int) -> some View {
        VStack(spacing: 10) {
            Text(day.headerLabel(index: index))
                .font(.system(size: 13, weight: index == 0 ? .semibold : .medium))
                .foregroundStyle(index == 0 ? AnyShapeStyle(Color.primary) : AnyShapeStyle(Color.secondary))
                .lineLimit(1)

            WeatherIconView(code: day.iconCode, fontSize: 30)
                .frame(height: 34)

            HStack(spacing: 5) {
                Text(day.highText)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.92))
                Text(day.lowText)
                    .font(.system(size: 14, weight: .regular, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .padding(.horizontal, 2)
        .background {
            if index == 0 {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
            }
        }
    }

    // MARK: - 加载 / 错误

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text("正在获取最新天气…")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "cloud.sun")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.tertiary)
            Text(message)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary.opacity(0.88))
                .multilineTextAlignment(.center)
                .lineLimit(3)
            Text("请到设置 → 天气检查 API 地址、密钥与城市")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 时间格式

    /// 24 小时制 `HH:mm`，不跟随系统 12 小时制（与网格右下角一致）。
    private static func clockText(_ date: Date) -> String {
        clockFormatter.string(from: date)
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}
