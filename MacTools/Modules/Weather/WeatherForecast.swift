import Foundation

/// 和风 7 天预报里的一天（只留界面要用的字段）。
///
/// `date` 保持接口原样的 `yyyy-MM-dd`：它是**城市当地日期**，转成 `Date` 再转回来
/// 会因为时区差一天。星期和几号都在这里算好，视图只管排版。
struct WeatherForecastDay: Codable, Equatable, Sendable, Identifiable {
    var date: String
    var highC: Int
    var lowC: Int
    /// 白天图标代码（和风 iconDay）。
    var iconCode: String
    /// 白天天气现象文字（"晴" / "多云"）。
    var text: String

    var id: String { date }

    /// "22" —— 日期字符串的后两位。
    var dayOfMonth: String {
        let suffix = date.split(separator: "-").last.map(String.init) ?? date
        return String(suffix.suffix(2))
    }

    /// "周二" / "周三"；解析失败返回空串。
    var weekdayName: String {
        guard let index = Self.weekdayIndex(for: date), (1...7).contains(index) else { return "" }
        return Self.weekdayNames[index - 1]
    }

    /// 列表第一项是今天（7d 接口固定从今天开始）。
    func headerLabel(index: Int) -> String {
        if index == 0 { return "今天" }
        let weekday = weekdayName
        return weekday.isEmpty ? "\(dayOfMonth)日" : "\(weekday) \(dayOfMonth)"
    }

    var highText: String { "\(highC)°" }
    var lowText: String { "\(lowC)°" }

    private static let weekdayNames = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]

    /// `yyyy-MM-dd` → 周日=1 … 周六=7。用固定日历与时区解析，避免用户系统地区影响。
    private static func weekdayIndex(for date: String) -> Int? {
        guard let parsed = dateFormatter.date(from: date) else { return nil }
        return calendar.component(.weekday, from: parsed)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        return calendar
    }()
}

/// 一次「实时 + 未来 7 天」的完整报告。窗口打开时拿的就是它。
struct WeatherReport: Sendable {
    let snapshot: WeatherSnapshot
    let days: [WeatherForecastDay]
}
