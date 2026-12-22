import SwiftUI
import AppKit
import Observation

/// 依赖容器：所有长生命周期对象在此装配，避免视图层持有可变全局状态。
@Observable
@MainActor
final class AppEnvironment: ToolPresenting {

    let database: AppDatabase
    let settings: SettingsStore
    let hotkeys: HotkeyManager
    let router: HUDRouter
    let grid: IslandGridController
    let sensor: NotchSensor
    let drag: IslandDragController
    let permissions: PermissionCoordinator
    let calculationHistory: CalculationHistory
    let calculator: CalculatorController
    let clipboardLimits: ClipboardLimits
    let clipboardStore: ClipboardStore
    let clipboard: ClipboardController
    let translationService: TranslationService
    let translationHistory: TranslationHistory
    let translation: TranslationController
    let json: JSONController
    let devTools: DevToolsController
    let devToolsWindow: DevToolsWindowController
    let quickApps: QuickAppsController
    let systemMonitor: SystemMonitor
    let weather: WeatherStore
    let weatherWindow: WeatherWindowController
    let screenshot: ScreenshotController
    let ssh: SSHWindowController
    let sshStore: SSHStore
    let codec: CodecController
    let crypto: CryptoController
    let imageTools: ImageToolsWindowController
    let colorPicker: ColorPickerController
    private let clipboardMonitor: ClipboardMonitor

    /// 当前工具浮层。0..1 个，关闭即置 nil。
    private var toolPanel: ToolPanel?

    /// 悬停展开的抑制截止时间。
    ///
    /// 截图 / 取色在「收起网格 → 冻结画面上屏」之间有一段几百毫秒的空窗期：
    /// 这段时间里 `router.level` 还是 `.hidden`，`showIsland` 的两道闸门（悬停开、
    /// 没有浮层）都拦不住它。光标本来就停在刘海附近（刚点完格子），于是网格又被
    /// 叫回来 —— 而这时正好在抓屏，网格会被拍进冻结画面：表现就是"点取色，
    /// 网格闪一下"或者"取色画面里卡着一块网格"。
    ///
    /// 用截止时间而不是布尔值：任何一条异常路径（权限弹窗、抓屏失败、覆盖层被系统
    /// 收走）漏掉解除，也只会让悬停最多哑掉几秒，不会永久失效。
    private var hoverSuspendedUntil: Date = .distantPast

    @ObservationIgnored weak var menuBar: MenuBarController?
    @ObservationIgnored private var localKeyMonitor: Any?
    private var settingsWindow: SettingsWindowController?

    /// 调试入口用：当前在屏的窗口。
    var activeWindow: NSWindow { toolPanel ?? grid.panel }

    init() {
        // 单一存储：所有数据与设置共用 settings.sqlite，首次启动顺带搬迁旧数据。
        let database: AppDatabase
        do {
            database = try AppDatabase()
        } catch {
            assertionFailure("settings.sqlite 打开失败：\(error)")
            database = try! AppDatabase.inMemory()
        }
        LegacyImporter.run(on: database)

        let settings = SettingsStore(database: database)
        let hotkeys = HotkeyManager()
        let router = HUDRouter()
        let grid = IslandGridController()
        let sensor = NotchSensor()
        let drag = IslandDragController()

        self.database = database
        self.settings = settings
        self.hotkeys = hotkeys
        self.router = router
        self.grid = grid
        self.sensor = sensor
        self.drag = drag
        self.permissions = PermissionCoordinator()

        let calculationHistory = CalculationHistory(database: database)
        let calculator = CalculatorController(
            history: calculationHistory,
            engine: CalculatorEngine()
        )
        self.calculationHistory = calculationHistory
        self.calculator = calculator

        let clipboardLimits = ClipboardLimits(
            maxChars: settings.maxClipChars,
            minChars: settings.minClipChars,
            maxClips: settings.maxClips
        )
        let clipboardStore = ClipboardStore(database: database, limits: clipboardLimits)
        let clipboard = ClipboardController(store: clipboardStore, settings: settings)
        let clipboardMonitor = ClipboardMonitor(
            store: clipboardStore,
            initialChangeCount: NSPasteboard.general.changeCount
        )
        self.clipboardLimits = clipboardLimits
        self.clipboardStore = clipboardStore
        self.clipboard = clipboard
        self.clipboardMonitor = clipboardMonitor

        let translationService = TranslationService(database: database, activeEngine: settings.translationEngine)
        let translationHistory = TranslationHistory(database: database)
        let translation = TranslationController(
            service: translationService,
            settings: settings,
            history: translationHistory
        )
        self.translationService = translationService
        self.translationHistory = translationHistory
        self.translation = translation

        let quickApps = QuickAppsController(settings: settings)
        self.quickApps = quickApps

        self.systemMonitor = SystemMonitor(settings: settings)
        let weather = WeatherStore(settings: settings, database: database)
        self.weather = weather
        self.weatherWindow = WeatherWindowController(store: weather)

        let screenshot = ScreenshotController(settings: settings, permissions: permissions)
        self.screenshot = screenshot

        // 只建 store 与 controller，不建窗口：窗口在第一次 show() 时才构造，
        // 避免拖慢菜单栏启动（AGENTS.md §1 第 6 条）。
        let sshStore = SSHStore(database: database)
        self.sshStore = sshStore
        self.ssh = SSHWindowController(store: sshStore, settings: settings)

        // 开发工具：JSON / 编解码 / 加解密聚合在一扇窗口里，只建子模型与聚合控制器，
        // 窗口在第一次 show() 时才构造。
        // - 图片工具：常规窗口（要拖拽，浮层的"失焦即收"会毁掉拖到一半的手势）
        // - 取色：动作型，点一下直接进全屏覆盖层
        let json = JSONController()
        let codec = CodecController()
        let crypto = CryptoController()
        let devTools = DevToolsController(json: json, codec: codec, crypto: crypto)
        self.json = json
        self.codec = codec
        self.crypto = crypto
        self.devTools = devTools
        self.devToolsWindow = DevToolsWindowController(model: devTools)

        self.imageTools = ImageToolsWindowController()
        self.colorPicker = ColorPickerController(screenshot: screenshot, permissions: permissions)

        router.register(calculator)
        router.register(clipboard)
        router.register(translation)
        router.register(quickApps)
        router.register(ScreenshotController.Module(controller: screenshot))
        router.settings = settings
        router.presenter = self

        installIsland()
        wireHotkeys()
        installKeyMonitor()
        startClipboardMonitor()
        installLayoutObserver()
        screenshot.warmUpIfAuthorized()
        wireActionLifecycle()

        // 下调存储上限要立刻淘汰，但滑杆拖动时 didSet 跟着刷新率走：
        // 每一下都是一次「DELETE … WHERE id NOT IN (SELECT … LIMIT n)」全表扫描。
        // 攒 200ms 跑一次，观感一样（用户还在拖），数据库少挨几十次。
        // 三个上限值（条数 / 最多字符 / 最少字符）最终都汇到同一个可变快照里：
        // 后台写入线程只认 `ClipboardLimits`，不读设置对象。
        func syncClipboardLimits() {
            clipboardLimits.update(
                maxChars: settings.maxClipChars,
                minChars: settings.minClipChars,
                maxClips: settings.maxClips
            )
        }
        let eviction = EvictionDebouncer()
        settings.onMaxClipsReduced = { newValue in
            syncClipboardLimits()
            if settings.displayCount > newValue {
                settings.setDisplayCount(newValue)
            }
            eviction.schedule {
                do { try await clipboardStore.enforceLimit() } catch { /* 淘汰失败不影响设置生效 */ }
            }
        }
        settings.onClipLengthLimitsChanged = { _, _ in
            syncClipboardLimits()
        }
        // 设置页改完地址 / 密钥 / 城市：清掉 10 分钟冷却，网格开着就立刻重拉。
        settings.onWeatherConfigChanged = { [weak weather] in
            weather?.reload()
        }

        // 上限从 1000 收口到 500：老库里可能已经存了上千条，而 `maxClips` 是在
        // `SettingsStore.init` 里被 clamp 的——没走 setter，上面那个回调接不到，
        // 库会一直胖着，直到用户下次复制才顺带淘汰。开机补一次，后台队列跑，不挡启动。
        Task.detached(priority: .utility) {
            do { try await clipboardStore.enforceLimit() } catch { /* 淘汰失败不影响启动 */ }
        }
    }

    // MARK: - 灵动岛

    private func installIsland() {
        grid.install(rootView: islandRoot(), rows: settings.islandLayout.rowCount)

        sensor.hoverDelay = settings.islandHoverDelay
        sensor.isEnabled = settings.islandHoverEnabled
        sensor.isInsideIsland = { [weak self] point in
            guard let self,
                  let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) else {
                return false
            }
            if IslandGeometry.triggerRect(for: screen).contains(point) { return true }
            return IslandGeometry.islandFrame(for: screen, rows: settings.islandLayout.rowCount).contains(point)
        }
        sensor.onTrigger = { [weak self] in
            self?.showIsland()
        }
        sensor.onExit = { [weak self] in
            self?.hideIsland()
        }
        // 系统监控只在网格可见时采样：开合全部收敛在窗口层，
        // 所以"可见"这个信号也从窗口层发出，不去猜视图有没有 body。
        // 天气同一条信号：展开时检查要不要刷新（内部还有 10 分钟冷却）。
        grid.onVisibilityChanged = { [weak self] visible in
            self?.systemMonitor.setVisible(visible)
            self?.weather.setVisible(visible)
        }
        sensor.start()
    }

    /// 动作型工具（截图 / 取色）的收尾回调：一结束就解除悬停抑制。
    private func wireActionLifecycle() {
        screenshot.onOverlayEnd = { [weak self] in
            self?.hoverSuspendedUntil = .distantPast
        }
        colorPicker.onEnd = { [weak self] in
            self?.hoverSuspendedUntil = .distantPast
        }
    }

    /// 抓屏前先收网格并**钉住**：这段空窗期里悬停闸门是失效的（见 `hoverSuspendedUntil`）。
    /// 3 秒只是兜底上限，正常路径由 `onOverlayEnd` / `onEnd` 提前解除。
    private func suspendHoverForCapture() {
        hoverSuspendedUntil = Date().addingTimeInterval(3)
        dismissIsland(animated: false)
    }

    /// 布局变化 → 窗口高度跟着变（唯一需要重新布局的时机）。
    private func installLayoutObserver() {
        settings.onIslandLayoutChanged = { [weak self] rows in
            self?.grid.syncRows(rows)
        }
        settings.onMenuBarIconChanged = { [weak self] in
            self?.menuBar?.refreshIcon()
        }
    }

    /// 悬停展开。工具浮层开着、或用户关掉了悬停时不响应。
    func showIsland() {
        guard settings.islandHoverEnabled else { return }
        guard router.level == .hidden else { return }
        // 动作型工具抓屏期间不许复活（见 `hoverSuspendedUntil`）。
        guard Date() >= hoverSuspendedUntil else { return }
        if settings.islandDisableInFullScreen,
           let screen = PanelPositioner.activeScreen(),
           IslandGeometry.isMenuBarHidden(on: screen) {
            return
        }
        grid.syncRows(settings.islandLayout.rowCount)
        grid.show()
        sensor.expanded = true
    }

    func hideIsland() {
        grid.hide()
        sensor.expanded = false
    }

    /// 菜单栏点击：不受"悬停已关闭"影响。
    func toggleIsland() {
        if grid.isOpen {
            hideIsland()
        } else {
            guard router.level == .hidden else { return }
            grid.syncRows(settings.islandLayout.rowCount)
            grid.show()
            sensor.expanded = true
        }
    }

    /// 点格子：动作型直接执行，其余开浮层（`router.open` 会先收网格）。
    private func activate(_ module: ModuleID) {
        // 组件型格子（日历 / 快捷应用）自己就是内容，点空白不该跳到别的窗口。
        guard module.opensPageFromGrid else { return }
        sensor.expanded = false
        router.open(module)
    }

    private func relocate(_ target: IslandPlacement) {
        var layout = settings.islandLayout
        guard layout.move(target.module, toCol: target.col, row: target.row) else { return }
        settings.islandLayout = layout
    }

    private func islandRoot() -> AnyView {
        let root = IslandGridView(
            settings: settings,
            drag: drag,
            onActivate: { [weak self] module in self?.activate(module) },
            onRelocate: { [weak self] target in self?.relocate(target) },
            onDismiss: { [weak self] in self?.hideIsland() }
        ) { [weak self] module in
            self?.islandTileContent(module) ?? AnyView(EmptyView())
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["MACTOOLS_DEBUG_SOLID"] == "1" {
            return AnyView(root.environment(\.forceSolidSurfaces, true))
        }
        #endif
        return AnyView(root)
    }

    private func islandTileContent(_ module: ModuleID) -> AnyView {
        switch module {
        case .calendar:
            return AnyView(CalendarWidgetView())
        case .quickApps:
            return AnyView(QuickAppsWidgetView(controller: quickApps, router: router))
        case .systemMonitor:
            return AnyView(SystemMonitorWidgetView(monitor: systemMonitor))
        case .weather:
            return AnyView(WeatherWidgetView(store: weather))
        case .ssh:
            // 卡片只读：快捷位的数据在 M2 接入，这里先只给入口。
            return AnyView(SSHIslandCard(
                store: sshStore,
                onOpen: { [weak self] in self?.openSSHWindow() },
                onOpenHost: { [weak self] host in self?.openSSHWindow(selecting: host.id) }
            ))
        default:
            return AnyView(IslandIconContent(module: module))
        }
    }

    // MARK: - ToolPresenting

    func presentToolPanel(for tool: ModuleID) -> KeyboardHUDPanel {
        dismissToolPanel()

        let panel = ToolPanel(tool: tool)
        panel.router = router

        let page = ToolPageView(tool: tool, router: router, settings: settings) { [weak self] in
            self?.toolContent(tool) ?? AnyView(EmptyView())
        }
        let hosting = NSHostingView(rootView: AnyView(debugStyled(page)))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.frame = NSRect(origin: .zero, size: PanelPositioner.panelSize)

        // 用一层翻转容器托住 hosting，且**关掉自动调整子视图**：
        // 入场动画把窗口从 6pt 拉到全高，期间 contentView 会被窗口改小，
        // 如果 hosting 跟着缩，SwiftUI 就会重新布局（卡片被压扁、内容居中裁切）。
        // 现在 hosting 尺寸永远是最终值，窗口变矮只裁掉下半截 —— 这正是"从上往下展开"。
        let container = ToolPanelContainer()
        container.addSubview(hosting)
        panel.contentView = container

        // 按内容量高度：列表类卡片本身是固定 400，量出来仍是 530+；
        // 计算器 / 翻译这类内容矮的会明显收窄，不再留一大片空白。
        hosting.layoutSubtreeIfNeeded()
        let fitted = hosting.fittingSize.height
        let height = min(max(fitted, PanelPositioner.minPanelHeight), PanelPositioner.maxPanelHeight)
        hosting.frame = NSRect(
            x: 0, y: 0,
            width: PanelPositioner.panelWidth, height: height
        )
        panel.setContentSize(NSSize(width: PanelPositioner.panelWidth, height: height))

        // 顶边不动、只长高度：面板从菜单栏下沿垂下来，和网格收起是同一套节奏。
        panel.playEntrance()

        toolPanel = panel
        return panel
    }

    func dismissToolPanel() {
        toolPanel?.teardown()
        toolPanel = nil
    }

    func openToolWindow(_ tool: ModuleID) {
        switch tool {
        case .devTools:
            devToolsWindow.show()
        case .weather:
            weatherWindow.show()
        case .ssh:
            openSSHWindow()
        case .imageTools:
            imageTools.show()
        default:
            break
        }
    }

    func launchAction(_ tool: ModuleID) {
        switch tool {
        case .screenshot:
            beginScreenshot()
        case .colorPicker:
            beginColorPicker()
        default:
            break
        }
    }

    func dismissIsland(animated: Bool) {
        // 动画版：网格窗口缩回刘海（0.16s），与此同时功能页正从刘海垂下来。
        // 截图 / SSH 窗口走同步版 —— 半透明网格会被拍进截图里。
        if animated {
            grid.hide()
        } else {
            grid.hideImmediately()
        }
        sensor.expanded = false
    }

    /// 正常是实时玻璃；`MACTOOLS_DEBUG_SOLID=1`（仅 DEBUG）时强制实体材质，
    /// 便于无屏幕录制权限的机器用窗口位图检查版式。
    @ViewBuilder
    private func debugStyled<Content: View>(_ content: Content) -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MACTOOLS_DEBUG_SOLID"] == "1" {
            content.environment(\.forceSolidSurfaces, true)
        } else {
            content
        }
        #else
        content
        #endif
    }

    private func toolContent(_ tool: ModuleID) -> AnyView {
        switch tool {
        case .clipboard:
            return AnyView(ClipboardModuleView(controller: clipboard, router: router))
        case .translation:
            return AnyView(TranslationModuleView(controller: translation, router: router))
        case .calculator:
            return AnyView(CalculatorModuleView(controller: calculator, router: router))
        case .quickApps:
            return AnyView(QuickAppsModuleView(controller: quickApps, router: router))
        // 动作型、组件型、窗口型都没有浮层，理论上到不了这里。
        case .screenshot, .calendar, .systemMonitor, .weather, .ssh,
             .devTools, .imageTools, .colorPicker:
            return AnyView(EmptyView())
        }
    }

    // MARK: - 热键

    private func wireHotkeys() {
        hotkeys.onTrigger = { [weak self] action in
            self?.perform(action)
        }
        for action in HotkeyManager.Action.allCases {
            guard let shortcut = settings.hotkeys[action] else { continue }
            try? hotkeys.register(action, shortcut: shortcut)
        }
    }

    /// 设置页修改快捷键后即时重注册。失败原地抛给调用方展示。
    func applyShortcut(_ action: HotkeyManager.Action, shortcut: HotkeyManager.Shortcut?) throws {
        if let shortcut {
            // 应用内入口互斥
            for (other, existing) in settings.hotkeys where other != action && existing == shortcut {
                throw HotkeyManager.HotkeyError.conflict
            }
        }
        hotkeys.unregister(action)
        guard let shortcut else {
            settings.hotkeys[action] = nil
            return
        }
        try hotkeys.register(action, shortcut: shortcut)
        settings.hotkeys[action] = shortcut
    }

    func perform(_ action: HotkeyManager.Action) {
        if let module = action.targetModule {
            // 已经停在这个工具上：再按一次收起。
            if router.isVisible, router.currentModule == module {
                router.close()
            } else {
                router.open(module)
            }
            return
        }
        switch action {
        case .screenshot:
            beginScreenshot()
        case .colorPicker:
            // 动作型：不建浮层，直接进全屏覆盖层（会先收网格、并钉住防止它复活）。
            beginColorPicker()
        case .selectionTranslate:
            beginSelectionTranslate()
        default:
            break
        }
    }

    // MARK: - 模块入口

    private func openSSHWindow(selecting hostID: String? = nil) {
        dismissIsland(animated: false)
        ssh.show(selecting: hostID)
    }

    private func beginScreenshot() {
        screenshot.onStatus = { [weak self] message in
            self?.router.flashStatus(message)
        }
        // 抓屏失败（冷启动时 SCK 偶尔拿不到画面）不能静默：把网格叫回来并说明原因。
        screenshot.onCaptureFailed = { [weak self] message in
            guard let self else { return }
            // 先解除抑制再叫回网格，否则 `showIsland` 会把这次恢复也拦掉。
            self.hoverSuspendedUntil = .distantPast
            self.showIsland()
            self.router.flashStatus(message, duration: .seconds(6))
        }

        // 网格哪怕半透明也会被拍进去；`orderOut` 是同步的，随后立刻抓屏既不入镜也无竞态。
        suspendHoverForCapture()
        screenshot.beginCapture()
    }

    private func beginColorPicker() {
        suspendHoverForCapture()
        colorPicker.begin()
    }

    /// ⌥T：取词 → 直达翻译浮层 → 自动发起翻译。
    private func beginSelectionTranslate() {
        Task { @MainActor in
            let result = await TextSelectionService.readSelection()
            switch result {
            case .success(let text):
                router.open(.translation, seed: text)
                translation.translate(router: router)
            case .failure(.accessibilityNotGranted):
                // 系统授权弹窗只会弹一次，而且只有主动调用过它，MacTools 才会出现在
                // 「辅助功能」列表里 —— 否则用户连勾选的入口都找不到（安装到别的路径后
                // 签名变了、旧授权失效，就是这个状态）。所以这里既弹窗也直接把设置页打开。
                permissions.requestAccessibilityIfNeeded()
                permissions.openAccessibilitySettings()
                router.open(.translation)
                router.flashStatus(
                    "取词需要「辅助功能」权限：在「隐私与安全性 → 辅助功能」里勾选 MacTools（不在列表就点 + 添加），然后重新按 ⌥T",
                    duration: .seconds(10)
                )
            case .failure(let failure):
                router.open(.translation)
                router.flashStatus(failure.errorDescription ?? "取词失败")
            }
        }
    }

    private func startClipboardMonitor() {
        Task { [clipboardMonitor] in
            await clipboardMonitor.start()
        }
    }

    // MARK: - 按键监视

    private func installKeyMonitor() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return event }
            let consumed = MainActor.assumeIsolated { self.handlePanelKey(event) }
            return consumed ? nil : event
        }
    }

    private func handlePanelKey(_ event: NSEvent) -> Bool {
        guard let toolPanel,
              event.window === toolPanel,
              router.level != .hidden,
              !router.isDismissing else { return false }

        // 输入法正在拼字时，回车 / Esc 属于输入法自己的语义（上屏 / 取消候选），不能抢。
        let markedText = (toolPanel.firstResponder as? NSTextView)?.hasMarkedText() ?? false

        // 回车 / Esc 在监视器里直接接管，不依赖隐形输入框的 doCommandBy 回调：
        // 焦点一旦被 SwiftUI 的按钮或列表拿走，那条回调就没了，回车会石沉大海。
        //
        // 这条通道只服务浮层。工作台窗口（JSON / 编解码 / 加解密）里的编辑器要正常换行，
        // 由各自的窗口控制器接管组合键，不经过这里。
        switch event.keyCode {
        case 36, 76:
            guard !markedText else { return false }
            return router.handle(.enter)
        case 53:
            guard !markedText else { return false }
            return router.handle(.escape)
        default:
            break
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command), !flags.contains(.option), !flags.contains(.control) {
            if let characters = event.charactersIgnoringModifiers, characters.count == 1 {
                let character = characters.lowercased()
                // ⇧ 单独一档：`⌘C` 交给系统复制选区，`⌘⇧C` 才是复制整个结果。
                if flags.contains(.shift) {
                    return router.handle(.commandShift(character))
                }
                return router.handle(.command(character))
            }
        }
        return false
    }

    // MARK: - 设置窗口

    func openSettings(page: SettingsPage = .general) {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(environment: self)
        }
        settingsWindow?.show(page: page)
    }
}

/// 把连续触发的动作合并成一次（200ms 静默窗口）。
///
/// 用在「下调存储上限 → 触发淘汰」上：滑杆拖动时每秒会来几十次回调，
/// 而每次淘汰都是一条全表扫描的 DELETE。攒一下再跑，行为不变、数据库少挨几十次。
@MainActor
private final class EvictionDebouncer {

    private var task: Task<Void, Never>?
    private static let delay = 200

    func schedule(_ work: @escaping @MainActor () async -> Void) {
        task?.cancel()
        task = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Self.delay))
            guard !Task.isCancelled else { return }
            await work()
        }
    }
}
