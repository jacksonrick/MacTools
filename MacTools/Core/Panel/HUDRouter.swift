import SwiftUI
import Observation
import AppKit

enum HUDKey: Equatable {
    case arrowUp
    case arrowDown
    case arrowLeft
    case arrowRight
    case tab
    case shiftTab
    case enter
    case escape
    case backspace
    /// ⌘ + 字符，如 "1"…"9"、"p"、"s"
    case command(String)
    /// ⌘⇧ + 字符。单独一档的理由：`⌘C` 必须留给系统（复制选中片段），
    /// 而「复制整个结果」需要另找一个不被占用的组合 —— 那就是 `⌘⇧C`。
    case commandShift(String)
}

/// 功能视图的键盘处理器。路由把按键按当前激活的功能派发给对应控制器。
@MainActor
protocol ModuleControlling: AnyObject {
    var moduleID: ModuleID { get }
    func handle(_ key: HUDKey, router: HUDRouter) -> Bool
    func didChangeText(_ text: String, router: HUDRouter)
    func didEnter(router: HUDRouter)
    func didLeave(router: HUDRouter)
}

extension ModuleControlling {
    func didChangeText(_ text: String, router: HUDRouter) {}
    func didEnter(router: HUDRouter) {}
    func didLeave(router: HUDRouter) {}
}

/// 窗口层能力。路由只管状态与键盘派发，窗口建销交给装配层。
@MainActor
protocol ToolPresenting: AnyObject {
    /// 建一个工具浮层（此时还未上屏）。
    func presentToolPanel(for tool: ModuleID) -> KeyboardHUDPanel
    /// 销毁当前工具浮层（摘 contentView + 释放窗口）。
    func dismissToolPanel()
    /// 无浮层的动作型工具（截图）。
    func launchAction(_ tool: ModuleID)
    /// 窗口型工具（SSH）：开常规 mac 窗口并前置，不复用 HUD 的焦点模型。
    func openToolWindow(_ tool: ModuleID)
    /// 收起网格（打开浮层前必须先收，否则两个窗口会叠在一起）。
    ///
    /// `animated`：功能页用 true —— 网格缩回刘海的同时面板从刘海垂下来，
    /// 两段动画叠在一起，才不像"先关一个窗、再开另一个窗"。
    /// 截图 / SSH 窗口用 false：它们和网格不是同一层，慢慢收反而挡事（还会被拍进去）。
    func dismissIsland(animated: Bool)
}

/// 顶层状态机：`hidden` ↔ `module(tool)`。
///
/// 重构后只剩两态：工具条（`bar`）与 Tab 循环都被网格取代，
/// 网格本身不归路由管（它常驻、纯鼠标驱动，见 `IslandGridController`）。
@Observable
@MainActor
final class HUDRouter {

    enum Level: Equatable {
        case hidden
        case module(ModuleID)
    }

    // MARK: 状态

    private(set) var level: Level = .hidden

    var clipboardQuery: String = ""
    var calcExpression: String = ""
    var translationSource: String = ""
    var jsonSource: String = ""
    var quickAppsQuery: String = ""

    private(set) var statusMessage: String?
    private(set) var isDismissing = false
    /// 每次需要把焦点交还给隐形输入框时递增。
    private(set) var focusToken: Int = 0
    /// 文本被外部改写（如划词预填）时递增，驱动输入框重新同步。
    private(set) var textToken: Int = 0

    // MARK: 依赖

    weak var panel: KeyboardHUDPanel?
    weak var keyField: NSTextField?
    var settings: SettingsStore?
    weak var presenter: ToolPresenting?

    private var controllers: [ModuleID: any ModuleControlling] = [:]
    private var statusTask: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?
    private var focusLossTask: Task<Void, Never>?

    var isVisible: Bool {
        level != .hidden && !isDismissing
    }

    var currentModule: ModuleID? {
        if case .module(let module) = level { return module }
        return nil
    }

    /// 当前浮层是否接收文本输入（截图 / 日历都不接收）。
    var acceptsText: Bool {
        currentModule?.usesTextInput ?? false
    }

    // MARK: 注册

    func register(_ controller: any ModuleControlling) {
        controllers[controller.moduleID] = controller
    }

    func controller(for module: ModuleID) -> (any ModuleControlling)? {
        controllers[module]
    }

    // MARK: 文本通道

    var text: String {
        switch level {
        case .hidden: ""
        case .module(.clipboard): clipboardQuery
        case .module(.calculator): calcExpression
        case .module(.translation): translationSource
        case .module(.json): jsonSource
        case .module(.quickApps): quickAppsQuery
        // 其余工具没有顶部输入条：输入区在自己的卡片里（编解码 / 加解密），
        // 或者根本没有浮层（截图 / 组件 / 窗口 / 取色）。
        case .module(.screenshot), .module(.calendar), .module(.systemMonitor),
             .module(.weather), .module(.ssh), .module(.codec), .module(.crypto),
             .module(.imageTools), .module(.colorPicker): ""
        }
    }

    /// 用户键入（来自隐形输入框）。会触发各层级联动。
    func applyText(_ value: String, fromField: Bool) {
        guard case .module(let module) = level else {
            // 没有浮层时打进来的字符要弹回去。
            if fromField { textToken += 1 }
            return
        }
        guard module.usesTextInput else {
            if fromField { textToken += 1 }
            return
        }
        switch module {
        case .clipboard:
            clipboardQuery = value
        case .calculator:
            calcExpression = value
        case .translation:
            translationSource = value
        case .json:
            jsonSource = value
        case .quickApps:
            quickAppsQuery = value
        case .screenshot, .calendar, .systemMonitor, .weather, .ssh,
             .codec, .crypto, .imageTools, .colorPicker:
            return
        }
        controllers[module]?.didChangeText(value, router: self)
    }

    /// 程序化写入当前层级的文本（划词预填等）。
    func setText(_ value: String) {
        applyText(value, fromField: false)
        textToken += 1
    }

    // MARK: 打开 / 关闭

    /// 打开工具浮层。
    ///
    /// - `.action`（截图）：不建窗，直接执行；
    /// - `.widget`（日历）：格子本身就是全部内容，点了什么都不做，**也不收起网格**；
    /// - `.window`（SSH）：交给装配层开真窗口，路由不进入 `module` 态（它没有浮层）；
    /// - `.page`：建窗、抢键盘、交给控制器。
    func open(_ tool: ModuleID, seed: String? = nil) {
        switch tool.presentation {
        case .widget:
            return
        case .window:
            presenter?.dismissIsland(animated: false)
            presenter?.openToolWindow(tool)
            return
        case .action:
            presenter?.dismissIsland(animated: false)
            presenter?.launchAction(tool)
            return
        case .page:
            break
        }

        // 已经停在这个工具上：只把焦点要回来，不重建窗口。
        if case .module(let current) = level, current == tool, !isDismissing {
            requestFocus()
            return
        }

        // 切换工具：旧窗必须先彻底销毁，否则会留下一个看不见却仍在的窗口。
        if level != .hidden {
            discardCurrentPanel()
        }

        dismissTask?.cancel()
        focusLossTask?.cancel()
        isDismissing = false
        // 只在这一条路上用动画：网格缩回刘海、面板同时垂下来，是同一件事的两半。
        presenter?.dismissIsland(animated: true)

        guard let panel = presenter?.presentToolPanel(for: tool) else { return }
        self.panel = panel
        resetText(for: tool, seed: seed)
        level = .module(tool)
        controllers[tool]?.didEnter(router: self)
        panel.engageKeyboard()
        requestFocus()
    }

    /// 关闭动画时长（Reduce Motion 时立即关闭）
    var dismissDuration: Double {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Motion.dismissDuration
    }

    /// 淡出关闭并销毁窗口。
    func close() {
        #if DEBUG
        HUDDebug.trace("close() level=\(level) dismissing=\(isDismissing)")
        #endif
        guard level != .hidden, !isDismissing else { return }
        isDismissing = true
        dismissTask?.cancel()

        if let panel {
            panel.releaseKeyboard()
            panel.fadeOutAndOrderOut(duration: dismissDuration) { [weak self] in
                self?.finishDismiss()
            }
        } else {
            finishDismiss()
        }
    }

    /// 供"动作型关闭"使用：先让出 key 并隐藏面板，再执行动作（粘贴时序的地基）。
    ///
    /// 顺序不可换：`orderOut` 是同步生效的唯一锚点，动作（合成 ⌘V）必须发生在它之后、
    /// `teardown` 之前 —— 提前拆窗会让动画回调里的窗口对象已经不存在。
    func closeForAction(duration: Double = 0.10, then action: @escaping @MainActor @Sendable () -> Void) {
        guard level != .hidden, !isDismissing else {
            action()
            return
        }
        isDismissing = true
        dismissTask?.cancel()

        let perform: @MainActor @Sendable () -> Void = { [weak self] in
            action()
            self?.finishDismiss()
        }

        if let panel {
            panel.releaseKeyboard()
            panel.fadeOutAndOrderOut(duration: duration, completion: perform)
        } else {
            perform()
        }
    }

    /// 立即离场（无动画）后执行动作。截图走这条：浮窗半透明也会被拍进去。
    func dismissImmediately(then action: @escaping @MainActor @Sendable () -> Void) {
        guard level != .hidden else {
            action()
            return
        }
        dismissTask?.cancel()
        statusTask?.cancel()
        statusMessage = nil
        isDismissing = true
        if let panel {
            panel.releaseKeyboard()
            panel.orderOut(nil)
        }
        action()
        finishDismiss()
    }

    /// 同步丢弃当前工具窗（切换工具时用，不带动画）。
    private func discardCurrentPanel() {
        if let module = currentModule {
            controllers[module]?.didLeave(router: self)
        }
        panel?.releaseKeyboard()
        panel?.orderOut(nil)
        panel = nil
        presenter?.dismissToolPanel()
        level = .hidden
    }

    private func finishDismiss() {
        statusTask?.cancel()
        statusMessage = nil
        if let module = currentModule {
            controllers[module]?.didLeave(router: self)
        }
        level = .hidden
        isDismissing = false
        panel = nil
        presenter?.dismissToolPanel()
    }

    /// 面板丢失 key：等价于「用户点了别处」，收起浮窗。
    ///
    /// 不能见到通知就关——自己让出 key（关闭、粘贴、截图）也会发这条通知，
    /// 时机还夹在淡出动画里。所以延后一拍再确认一次：仍在显示、且 key 确实没了，才收。
    func handleFocusLoss() {
        guard level != .hidden, !isDismissing else { return }
        focusLossTask?.cancel()
        focusLossTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !Task.isCancelled else { return }
            guard level != .hidden, !isDismissing else { return }
            guard let panel, !panel.isKeyWindow else { return }
            close()
        }
    }

    // MARK: 按键派发

    @discardableResult
    func handle(_ key: HUDKey) -> Bool {
        guard case .module(let module) = level else { return false }

        // 各控制器优先（↑↓、⌘P、回车粘贴等语义都由它自己定义）。
        if let controller = controllers[module], controller.handle(key, router: self) {
            return true
        }

        // ⇧ 组合没人接手时退回"不带 ⇧ 的同一字符"：
        // 既保住 `⌘⇧C 在 JSON 里也等于复制` 这类既有行为，
        // 又不用让每个控制器都写一遍两态。
        if case .commandShift(let character) = key {
            return handle(.command(character))
        }

        switch key {
        case .escape:
            close()
            return true
        case .enter:
            // 控制器没接管：动作型工具在这里执行（截图没有浮层，回车 = 开始截图）。
            if module == .screenshot {
                presenter?.launchAction(.screenshot)
                return true
            }
            return false
        case .backspace:
            return handleBackspaceFallback()
        case .tab, .shiftTab:
            // Tab 切工具已移除：交还系统（输入框内插入制表符）。
            return false
        default:
            return false
        }
    }

    /// 焦点不在隐形输入框时的退格兜底（保证任何情况下都能删字符）。
    @discardableResult
    func handleBackspaceFallback() -> Bool {
        let current = text
        guard !current.isEmpty else { return false }
        applyText(String(current.dropLast()), fromField: true)
        textToken += 1
        return true
    }

    /// 点击浮层内的空白区域：等价于 Esc。
    func clickOutside() {
        guard level != .hidden else { return }
        close()
    }

    // MARK: 焦点

    func requestFocus() {
        focusToken += 1
        guard let panel, let keyField else { return }
        panel.makeFirstResponder(keyField)
    }

    private func resetText(for module: ModuleID, seed: String?) {
        switch module {
        case .clipboard:
            clipboardQuery = ""
        case .calculator:
            calcExpression = seed ?? ""
        case .translation:
            translationSource = seed ?? ""
        case .json:
            jsonSource = seed ?? ""
        case .quickApps:
            quickAppsQuery = ""
        case .screenshot, .calendar, .systemMonitor, .weather, .ssh,
             .codec, .crypto, .imageTools, .colorPicker:
            break
        }
        textToken += 1
    }

    // MARK: 状态行提示

    func flashStatus(_ message: String, duration: Duration = .seconds(2.4)) {
        statusTask?.cancel()
        statusMessage = message
        statusTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }
}
