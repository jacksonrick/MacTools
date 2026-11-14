import SwiftUI

/// 工具标识。网格、热键、设置、路由全部以它为唯一键。
///
/// 分成三类：
/// - `page`：有独立浮层（剪贴板 / 翻译 / 计算器 / JSON / 快捷应用）
/// - `action`：点一下直接执行，没有浮层（截图直接进入选区）
/// - `widget`：自身就是完整内容，点它没有第二层（日历只显示本月月历、系统监控只显示读数）
enum ModuleID: String, CaseIterable, Codable, Identifiable, Sendable {
    case clipboard
    case screenshot
    case translation
    case calculator
    case json
    case calendar
    case quickApps
    case systemMonitor
    case weather

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clipboard: "剪贴板"
        case .screenshot: "截图"
        case .translation: "翻译"
        case .calculator: "计算器"
        case .json: "JSON"
        case .calendar: "日历"
        case .quickApps: "快捷应用"
        case .systemMonitor: "系统监控"
        case .weather: "天气"
        }
    }

    var symbol: String {
        switch self {
        case .clipboard: "doc.on.clipboard"
        case .screenshot: "camera.viewfinder"
        case .translation: "character.bubble"
        case .calculator: "equal.square"
        case .json: "curlybraces"
        case .calendar: "calendar"
        case .quickApps: "square.grid.2x2"
        case .systemMonitor: "gauge.with.dots.needle.33percent"
        case .weather: "cloud.sun.fill"
        }
    }

    /// 设置页与网格 tooltip 用的一句话说明。
    var subtitle: String {
        switch self {
        case .clipboard: "历史与搜索"
        case .screenshot: "直接进入选区"
        case .translation: "划词即译"
        case .calculator: "实时求值"
        case .json: "格式化与折叠"
        case .calendar: "本月月历"
        case .quickApps: "一键启动"
        case .systemMonitor: "CPU · 内存 · 磁盘 · 网速"
        case .weather: "当前天气与高低温"
        }
    }

    /// 图标底色（Liquid Glass 上的单色渲染，深浅色由系统反相）。
    var tint: Color {
        switch self {
        case .clipboard: .blue
        case .screenshot: .indigo
        case .translation: .teal
        case .calculator: .orange
        case .json: .purple
        case .calendar: .red
        case .quickApps: .green
        case .systemMonitor: .cyan
        case .weather: .blue
        }
    }

    var presentation: ModulePresentation {
        switch self {
        case .screenshot: .action
        case .calendar, .systemMonitor, .weather: .widget
        default: .page
        }
    }

    /// 网格占用格数。1×1 是圆角图标，大尺寸是组件。
    ///
    /// 日历的尺寸走过一段回头路：3×2（行高 22pt 太挤）→ 3×3（244×244，行高 30pt）→
    /// **2×2（160×160）**。2×2 和系统监控一样大，八个格子看起来才是一套东西；
    /// 月历靠"字号按能放下取、不按面积比例缩"挤进 160 见方（见 `CalendarWidgetView`）。
    var gridSpan: GridSpan {
        switch self {
        case .calendar, .systemMonitor: GridSpan(2, 2)
        case .quickApps: GridSpan(3, 2)
        /// 天气是 2×1 的横条：160×76，正好放"图标 + 温度 + 高低温"。
        case .weather: GridSpan(2, 1)
        default: GridSpan(1, 1)
        }
    }

    /// 在网格里点一下它，是否打开工具浮层。
    ///
    /// 组件型格子（日历）本来就没有第二层；快捷应用的格子本身就是启动器 ——
    /// 点空白处跳到一个"同样的东西"的窗口没有意义，还会和格子里的应用图标抢点击。
    /// 这两类都只让内部控件自己处理点击。
    ///
    /// 快捷应用的浮层代码仍在（布局留给了以后可能接的搜索式启动），但目前**没有任何入口**：
    /// 网格不跳、快捷键已移除。所以它也不该出现在「工具快捷键」里。
    var opensPageFromGrid: Bool {
        switch self {
        case .calendar, .quickApps, .systemMonitor, .weather: false
        default: true
        }
    }

    /// 浮层顶部是否显示输入框。截图与日历都没有浮层，这里只为取值为 false 的语义。
    var usesTextInput: Bool {
        switch self {
        case .clipboard, .translation, .calculator, .json, .quickApps: true
        case .screenshot, .calendar, .systemMonitor, .weather: false
        }
    }
}

enum ModulePresentation: Sendable {
    /// 有独立浮层。
    case page
    /// 动作型：点击直接执行。
    case action
    /// 组件型：网格里的格子本身就是完整内容，没有第二层，也不绑快捷键。
    case widget
}
