import Foundation

/// 一次天气快照。字段全部是"已经格式化好的成品"：网格里没有第二次加工的余地，
/// 把单位、取整、空值兜底都收在这里，视图只管画。
struct WeatherSnapshot: Codable, Equatable, Sendable {
    /// 当前温度（摄氏度，已取整）。
    var tempC: Int
    /// 体感温度。和风的 `feelsLike` 有时是空串，所以是可选。
    var feelsLikeC: Int?
    /// 天气现象文字（"多云" / "小雨"），直接用和风给的中文，不再自己维护映射表。
    var text: String
    /// 天气图标代码（和风的 icon，如 "100" / "305"）。
    var iconCode: String
    /// 今日最高 / 最低。3 天预报接口失败时允许为空，界面会隐藏这一列。
    var highC: Int?
    var lowC: Int?
    var humidity: Int?
    var updatedAt: Date
    /// 城市名，取 GeoAPI 返回的原样中文名（"上海"）。
    ///
    /// 存在快照里而不是每次去读设置：网格右下角是一行 "上海 · 22:13"，
    /// 城市和更新时间描述的是**同一时刻**的这份数据，拆成两个来源就会出现
    /// "名字已经换成新城市、温度还是旧的"。旧存档没有这个字段，解码为 nil。
    var cityName: String? = nil

    var tempText: String { "\(tempC)°" }
    var highText: String? { highC.map { "\($0)°" } }
    var lowText: String? { lowC.map { "\($0)°" } }

    /// 超过 3 小时没更新就算过期：网格里要能看出来这是旧数据，
    /// 否则网络断了也照样显示一个看起来很新鲜的 26°。
    var isStale: Bool { Date().timeIntervalSince(updatedAt) > Self.staleAfter }
    static let staleAfter: TimeInterval = 3 * 3600
}

/// 天气图标代码 → SF Symbol。
///
/// 和风的代码是**分段**的：1xx 晴/云、3xx 雨、4xx 雪、5xx 雾霾沙尘、900/901 极值。
/// 只按区间取代表符号，不做一一对应 —— 160×76 的格子里，
/// "中雨" 和 "大雨" 用同一个 `cloud.rain.fill` 完全够用，分辨它们靠下面的文字。
enum WeatherGlyph {

    static func symbol(for code: String) -> String {
        guard let value = Int(code) else { return "cloud.fill" }
        switch value {
        case 100: return "sun.max.fill"
        case 150: return "moon.stars.fill"
        case 101, 102: return "cloud.sun.fill"
        case 151, 152: return "cloud.moon.fill"
        case 103, 104: return "cloud.fill"
        case 300, 301, 302: return "cloud.sun.rain.fill"
        case 303, 304: return "cloud.bolt.rain.fill"
        case 305, 309: return "cloud.drizzle.fill"
        case 306...308, 310, 311, 312, 315...318: return "cloud.rain.fill"
        case 313, 314, 399: return "cloud.sleet.fill"
        case 350, 351, 456, 457: return "cloud.moon.rain.fill"
        case 400...403, 407, 408, 499: return "cloud.snow.fill"
        case 404...406, 409, 410: return "cloud.sleet.fill"
        case 500, 501, 509, 510, 514, 515: return "cloud.fog.fill"
        case 502, 511...513: return "cloud.fog.fill"
        case 503, 504, 507, 508: return "sun.dust.fill"
        case 900: return "sun.max.fill"
        case 901: return "snowflake"
        default: return "cloud.fill"
        }
    }

    /// 图标配色。多色渲染下太阳要暖、雨要冷，纯灰的云在深色底上会糊成一团。
    static func isPrecipitation(_ code: String) -> Bool {
        guard let value = Int(code) else { return false }
        return (300...399).contains(value) || (400...499).contains(value)
    }
}

/// 和风的错误码 → 人话。
///
/// 这几个码是接入时最容易踩的：`401` 是 Key 写错，`403` 八成是 **Host 和 Key 不匹配**
/// （新账号必须用自己的专属 Host），`402` 是额度用完 —— 三条都只在文档里写了一句，
/// 界面上不翻译成中文的话用户只能看到一个数字。
enum QWeatherCode {
    static func message(for code: String) -> String {
        switch code {
        case "204": return "该地区暂无数据"
        case "400": return "请求参数有误"
        case "401": return "API Key 无效（鉴权失败）"
        case "402": return "额度或余额不足"
        case "403": return "无访问权限，请确认 API Host 与 Key 属于同一账号"
        case "404": return "查询的城市不存在"
        case "429": return "请求过于频繁，请稍后再试"
        case "500": return "和风服务器错误"
        default: return "和风返回错误码 \(code)"
        }
    }
}
