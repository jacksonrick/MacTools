import SwiftUI

/// 天气组件（2×1）：图标主导。
///
/// 160×76 只放得下三样东西，取舍是"先看状况、再看温度、最后看今天范围"：
/// - 左边一个大图标 —— 天气是唯一适合用图形表达的指标，扫一眼就知道要不要带伞；
/// - 中间当前温度 + 天气文字（"26°" / "多云"）；
/// - 右边今天的高低温竖排，最高在上；
/// - 最底下一行右对齐 "上海 · 22:13"：城市名用接口返回的中文名，时间是上次成功刷新的时刻。
///
/// 图标不用 `.multicolor`：多色里云是白色，浅色玻璃上会整个糊掉。
/// 改成单色 + `.hierarchical`，按天气类型给色相（太阳橙、降水蓝、云用主色），
/// 深浅色都成立。
struct WeatherWidgetView: View {
    let store: WeatherStore

    var body: some View {
        ZStack(alignment: .topTrailing) {
            // 竖排：上面是图标 + 温度 + 高低温，下面一行城市 / 时间。
            //
            // 两块之间不再用 `Spacer` 撑到底：76 高的横条里，撑开会让中间空出 15pt，
            // 上半截飘在顶上、城市那行孤零零贴着底边，读起来像两件不相干的东西。
            // 改成固定 4pt 间距、整块垂直居中并略往下压 3pt —— 空洞没了，重心也稳了。
            //
            // 早先把城市放在右侧那一列里，结果 "上海 · 22:13" 要 50pt 宽，
            // 温度列被挤到只剩 30 出头，"26°" 开始缩字号 —— 横条里最该大的字反而最先瘦。
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 10) {
                    Image(systemName: store.iconName)
                        .symbolRenderingMode(iconStyle.isPalette ? .palette : .hierarchical)
                        .foregroundStyle(iconStyle.primary, iconStyle.secondary)
                        .font(.system(size: 28, weight: .regular))
                        .frame(width: 32)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(store.tempText)
                            .font(.system(size: 22, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.primary.opacity(0.95))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(store.subtitle)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    // 温度列优先级最高：城市名再长也不许压它。
                    .layoutPriority(1)

                    Spacer(minLength: 0)

                    if let high = store.snapshot?.highText {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(high)
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.primary.opacity(0.85))
                            if let low = store.snapshot?.lowText {
                                Text(low)
                                    .font(.system(size: 11, weight: .regular, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if let footer = store.footerText {
                    Text(footer)
                        .font(.system(size: 9, weight: .regular, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .padding(.horizontal, 12)
            // 只留 3pt 上边距，其余靠居中分配：整块比原来低约 5pt，下方不再空一块。
            .padding(.top, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)

            // 旧数据角标：网络断了还显示一个"看起来很新鲜"的温度，比显示不出来更糟。
            if showsStaleMark {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 5, height: 5)
                    .padding(9)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 只标"数据过期"，不标"这次刷新失败"：刷新失败但数据只有 10 分钟时，
    /// 那个温度依然准确，角上多个点反而是噪声。真正的过期（3 小时）才值得提示。
    private var showsStaleMark: Bool {
        store.snapshot?.isStale ?? false
    }

    /// 图标的配色与渲染模式。
    ///
    /// 单色的 `hierarchical` 在"云 + 太阳"这种组合符号上会把太阳也画成灰的，
    /// 一眼分不出晴天还是阴天；`multicolor` 又会把云画成白色，浅色玻璃上直接消失。
    /// 所以只有单层符号用单色，多层符号用 `palette`：第一层（云）走主色淡，
    /// 第二层（太阳 / 雨滴 / 雪）给暖色或冷色。
    private var iconStyle: (primary: Color, secondary: Color, isPalette: Bool) {
        guard let code = store.snapshot?.iconCode else {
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
