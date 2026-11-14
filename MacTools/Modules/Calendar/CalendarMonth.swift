import Foundation

/// 月历排版：当月格子、中文标题、星期行、农历。
///
/// 全部用中文输出（不跟随系统语言）：这个组件在网格里只有 244×160，
/// 中英混排会立刻挤成一团。
struct CalendarMonth {

    let anchor: Date
    private let calendar: Calendar

    init(anchor: Date, calendar: Calendar = .current) {
        self.anchor = anchor
        self.calendar = calendar
    }

    // MARK: - 标题与星期

    /// `2026年11月`
    var title: String {
        let year = calendar.component(.year, from: anchor)
        let month = calendar.component(.month, from: anchor)
        return "\(year)年\(month)月"
    }

    /// 星期表头：固定从**周一**开始（一 二 三 四 五 六 日）。
    ///
    /// 不再跟随系统首周日：中文语境里周历通常以周一为第一列，
    /// 而且固定下来后，同一张月历换台机器看也不会跳版。
    var weekdaySymbols: [String] {
        ["一", "二", "三", "四", "五", "六", "日"]
    }

    /// 本组件固定以周一为一周第一天。
    private static let firstWeekday = 2   // `Calendar.Component.weekday` 里 1 = 周日

    // MARK: - 格子

    /// 当月所有格子（前后补 nil 让每行 7 格）。
    var slots: [Date?] {
        guard let interval = calendar.dateInterval(of: .month, for: anchor),
              let days = calendar.range(of: .day, in: .month, for: anchor) else { return [] }
        let weekdayOfFirst = calendar.component(.weekday, from: interval.start)
        let leading = (weekdayOfFirst - Self.firstWeekday + 7) % 7
        var result: [Date?] = Array(repeating: nil, count: leading)
        for day in days {
            result.append(calendar.date(byAdding: .day, value: day - 1, to: interval.start))
        }
        while result.count % 7 != 0 { result.append(nil) }
        return result
    }

    /// 按周切好的格子，直接给 `ForEach` 用。
    var weeks: [[Date?]] {
        let all = slots
        return stride(from: 0, to: all.count, by: 7).map {
            Array(all[$0..<min($0 + 7, all.count)])
        }
    }

    func isToday(_ date: Date) -> Bool {
        calendar.isDateInToday(date)
    }

    func isCurrentMonth(_ date: Date) -> Bool {
        calendar.isDate(date, equalTo: anchor, toGranularity: .month)
    }

    // MARK: - 农历

    private static let lunarCalendar: Calendar = {
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = .current
        return chinese
    }()

    private static let lunarDays = [
        "初一", "初二", "初三", "初四", "初五", "初六", "初七", "初八", "初九", "初十",
        "十一", "十二", "十三", "十四", "十五", "十六", "十七", "十八", "十九", "二十",
        "廿一", "廿二", "廿三", "廿四", "廿五", "廿六", "廿七", "廿八", "廿九", "三十",
    ]

    private static let lunarMonths = [
        "正月", "二月", "三月", "四月", "五月", "六月",
        "七月", "八月", "九月", "十月", "冬月", "腊月",
    ]

    /// 农历小字。初一出月名（正月 / 二月 …），其余出日名（十五 / 廿三 …）。
    func lunarLabel(for date: Date) -> String {
        let comps = Self.lunarCalendar.dateComponents([.month, .day, .isLeapMonth], from: date)
        guard let day = comps.day, let month = comps.month else { return "" }
        if day == 1 {
            let name = Self.lunarMonths[min(max(month - 1, 0), 11)]
            return comps.isLeapMonth == true ? "闰\(name)" : name
        }
        return Self.lunarDays[min(max(day - 1, 0), 29)]
    }
}
