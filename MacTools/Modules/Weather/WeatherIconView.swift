import SwiftUI

/// 天气图标：统一的配色与渲染模式。
///
/// 不用 `.multicolor`：多色里云是白色，浅色玻璃上会整个糊掉；单色 `hierarchical`
/// 在"云 + 太阳"这种组合符号上会把太阳也画成灰的。所以只有单层符号用单色，
/// 多层符号用 `palette`：第一层（云）走主色淡，第二层（太阳 / 雨滴 / 雪）给暖色或冷色。
struct WeatherIconView: View {
    let code: String?
    let fontSize: CGFloat

    var body: some View {
        let style = Self.style(for: code)
        Image(systemName: code.map { WeatherGlyph.symbol(for: $0) } ?? "cloud.fill")
            .symbolRenderingMode(style.isPalette ? .palette : .hierarchical)
            .foregroundStyle(style.primary, style.secondary)
            .font(.system(size: fontSize, weight: .regular))
    }

    static func style(for code: String?) -> (primary: Color, secondary: Color, isPalette: Bool) {
        guard let code else {
            return (.secondary, .secondary, false)
        }
        let cloud = Color.primary.opacity(0.5)
        switch code {
        case "100": return (.orange, .orange, false)
        case "150": return (.indigo, .indigo, false)
        case "101", "102": return (cloud, .orange, true)
        case "151", "152", "350", "351", "456", "457": return (cloud, .indigo, true)
        case "104": return (.secondary, .secondary, false)
        case "500", "501", "502", "509", "510", "511", "512", "513", "514", "515":
            return (.secondary, .secondary, false)
        case "503", "504", "507", "508": return (.brown, .brown, false)
        default:
            break
        }
        if (400...499).contains(Int(code) ?? 0) {
            return (cloud, .cyan, true)
        }
        if WeatherGlyph.isPrecipitation(code) {
            return (cloud, .blue, true)
        }
        return (.primary.opacity(0.75), .primary.opacity(0.75), false)
    }
}
