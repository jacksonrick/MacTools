import SwiftUI

/// 工具标识。网格、热键、设置、路由全部以它为唯一键。
///
/// 分成四类（见 AGENTS.md §3.2）：
/// - `page`：有独立浮层（剪贴板 / 翻译 / 计算器 / JSON / 编解码 / 加解密）
/// - `action`：点一下直接执行，没有浮层（截图直接进入选区、取色直接进全屏取色）
/// - `widget`：自身就是完整内容，点它没有第二层（日历只显示本月月历、系统监控只显示读数）
/// - `window`：需要常规 mac 窗口与键盘，抢焦点、有主菜单、人工关闭（SSH / 图片工具）
///
/// 新增模块只能**追加在末尾**：`makeDefault` 按 `allCases` 顺序落位，
/// 插在中间会让所有老用户的默认布局位移。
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
    case ssh
    case codec
    case crypto
    case imageTools
    case colorPicker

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
        case .ssh: "SSH"
        case .codec: "编解码"
        case .crypto: "加解密"
        case .imageTools: "图片工具"
        case .colorPicker: "取色"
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
        case .ssh: "terminal"
        case .codec: "arrow.left.arrow.right"
        case .crypto: "lock.shield"
        case .imageTools: "photo"
        case .colorPicker: "eyedropper"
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
        case .ssh: "主机 · 终端 · SFTP"
        case .codec: "URL · Base64 · Unicode · JWT"
        case .crypto: "摘要 · AES · RSA"
        case .imageTools: "格式转换 · Base64 还原"
        case .colorPicker: "全屏取色即复制"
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
        case .ssh: .blue
        case .codec: .mint
        case .crypto: .pink
        case .imageTools: .yellow
        case .colorPicker: .orange
        }
    }

    var presentation: ModulePresentation {
        switch self {
        case .screenshot, .colorPicker: .action
        case .calendar, .systemMonitor, .weather: .widget
        case .ssh, .imageTools: .window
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
        case .ssh: GridSpan(3, 1)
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
    /// 网格不跳、快捷键已移除。所以它也不该出现在「快捷键」页里。
    ///
    /// 注意 `.window` **不必然**是 `false`：SSH 是 3×1 组件卡（卡片自己渲染，点击由卡片内部
    /// 处理）所以 false；图片工具是 1×1 图标卡，点击必须转发给 `activate` → `router.open`，
    /// 所以是 **true**。写成 false 的表现是「点了图标什么都不发生」，且不报错。
    var opensPageFromGrid: Bool {
        switch self {
        case .calendar, .quickApps, .systemMonitor, .weather, .ssh: false
        case .imageTools: true
        default: true
        }
    }

    /// 浮层顶部是否显示输入框。
    ///
    /// 新增的 4 个工具全是 false：取色与图片工具没有浮层；编解码 / 加解密的输入在
    /// 卡片内的多行编辑器里，顶部那条单行 `NSTextField` 装不下（也装不下 JWT 那种 1KB 串）。
    var usesTextInput: Bool {
        switch self {
        case .clipboard, .translation, .calculator, .json, .quickApps: true
        default: false
        }
    }

    /// 卡片里有自己的多行编辑器。
    ///
    /// 只影响一件事：`⇧↩` 要不要放行给编辑器换行。
    /// `AppEnvironment.handlePanelKey` 在窗口层截获回车（不依赖隐形输入框的 doCommandBy），
    /// 所以对这类工具必须把 ⇧ 那一支漏过去，否则用户永远打不出第二行。
    var usesInlineEditor: Bool {
        switch self {
        case .codec, .crypto: true
        default: false
        }
    }

    /// 默认布局里是否参与「1×1 先铺首行」。
    ///
    /// `makeDefault` 原来把「所有 1×1」排在组件之前 —— 加进 4 个新单格后，
    /// 9 个 1×1 会占满首行、把日历 / 快捷应用 / 监控 / 天气整体推下去，
    /// 默认布局变成 5 行 6 个洞。
    ///
    /// 所以老的 5 个标 true（照旧占首行），新增的 4 个标 false，让它们排在组件之后、
    /// 补进第 4 行 SSH 右侧的空位 —— 现有 9 个格子的落位一格都不用动。
    var prefersLeadingRow: Bool {
        switch self {
        case .clipboard, .screenshot, .translation, .calculator, .json: true
        case .codec, .crypto, .imageTools, .colorPicker: false
        // 组件型不参与这条分支（`cellCount > 1` 已被过滤），返回值无实际作用。
        case .calendar, .quickApps, .systemMonitor, .weather, .ssh: true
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
    /// 窗口型：需要常规 mac 窗口与键盘（抢焦点、有主菜单、人工关闭）。
    /// 与 `.widget` 的区别只在点击结果：一个不开窗，一个开真窗口。
    case window
}
