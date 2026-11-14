import SwiftUI

/// 日历组件（2×2）：**只显示本月**的月历，带星期与农历。
///
/// 它是纯展示组件（`ModulePresentation.widget`）：没有浮层、没有日程、没有快捷键。
/// 因此也不再依赖 EventKit —— 不申请日历权限，也就不需要 `NSCalendarsFullAccessUsageDescription`。
///
/// 尺寸一路在缩：3×2（244×160）→ 3×3（244×244，行高才够 30pt）→ 现在是 **2×2（160×160）**。
/// 160 见方里要放下"标题 + 星期 + 6 周 × (日 + 农历)"，可用的只有 ~143pt：
/// 标题 13、星期 9、六行每行 ~18.5。于是所有字号按"能放下且还认得出"取，不再按比例缩
/// （按面积比例缩到 0.65 倍会得到 7pt 的日期，等于看不见）：
/// 日期 9.5、农历 6、星期 7.5、标题 10.5。四周留白也从 12 收到 9。
struct CalendarWidgetView: View {

    /// 只用来跨零点时自动换月。每天最多重算一次，不装轮询定时器。
    @State private var now = Date()

    /// 四周留白。日历是"一整块内容"，不像图标格那样可以贴着边缘；
    /// 但 160 见方的格子每一点都金贵，横竖分开取。
    private let hInset: CGFloat = 9
    private let vInset: CGFloat = 8

    var body: some View {
        let month = CalendarMonth(anchor: now)

        VStack(alignment: .leading, spacing: 0) {
            Text(month.title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.8))
                .lineLimit(1)
                // 标题居中：格子只有 160 宽，左上角起排会显得整块内容朝左下坠；
                // 下面星期行与日期格本来就是铺满宽度的，居中后三者是同一条中轴。
                .frame(maxWidth: .infinity, alignment: .center)

            weekdayRow(month)
                .padding(.top, 4)
                .padding(.bottom, 3)

            VStack(spacing: 1) {
                ForEach(Array(month.weeks.enumerated()), id: \.offset) { _, week in
                    HStack(spacing: 0) {
                        ForEach(Array(week.enumerated()), id: \.offset) { _, date in
                            dayCell(date, month: month)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    // 每一行都抢一份剩余高度 → 行数少时行高变大、行数多时自动收窄。
                    .frame(maxHeight: .infinity)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, hInset)
        .padding(.vertical, vInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await rollOverAtMidnight() }
    }

    private func weekdayRow(_ month: CalendarMonth) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(month.weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                Text(symbol)
                    .font(.system(size: 7.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func dayCell(_ date: Date?, month: CalendarMonth) -> some View {
        if let date {
            let today = month.isToday(date)
            let inMonth = month.isCurrentMonth(date)
            VStack(spacing: 0) {
                Text("\(Calendar.current.component(.day, from: date))")
                    .font(.system(size: 9.5, weight: today ? .bold : .regular, design: .rounded))
                    .foregroundStyle(today ? Color.white : (inMonth ? Color.primary.opacity(0.88) : Color.secondary.opacity(0.42)))
                Text(month.lunarLabel(for: date))
                    .font(.system(size: 6, weight: .regular))
                    .foregroundStyle(today ? Color.white.opacity(0.85) : Color.secondary.opacity(inMonth ? 0.7 : 0.34))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            // 高亮贴着内容走（而不是铺满整格）：格子越高，铺满的色块越像一块补丁。
            .padding(.horizontal, 2)
            .padding(.vertical, 1)
            .background {
                if today {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.accentColor)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Color.clear
        }
    }

    /// 睡到下一个零点后刷新一次 `now`。跨零点只重算一次，不会每天多次重绘。
    private func rollOverAtMidnight() async {
        while !Task.isCancelled {
            let calendar = Calendar.current
            let nextMidnight = calendar.nextDate(
                after: Date(),
                matching: DateComponents(hour: 0, minute: 0, second: 5),
                matchingPolicy: .nextTime
            ) ?? Date().addingTimeInterval(3600)
            let seconds = max(nextMidnight.timeIntervalSinceNow, 60)
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            now = Date()
        }
    }
}
