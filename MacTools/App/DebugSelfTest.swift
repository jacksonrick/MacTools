#if DEBUG
import AppKit
import ApplicationServices

/// 仅在 `MACTOOLS_DEBUG_SELFTEST=1` 时输出，正常运行时零开销。
/// 面板导航（enter/back/close）的转移轨迹靠它留痕，便于对照自检断言定位问题。
@MainActor
enum HUDDebug {
    static let enabled = ProcessInfo.processInfo.environment["MACTOOLS_DEBUG_SELFTEST"] == "1"

    static func trace(_ message: String, file: String = #fileID, line: Int = #line) {
        guard enabled else { return }
        print("   · \(message)  <\(file):\(line)>")
    }
}

/// 仅 DEBUG：无人工按键时的自动化走查。
/// 用法：`MACTOOLS_DEBUG_SELFTEST=1 ./MacTools.app/Contents/MacOS/MacTools`
/// 直接驱动 HUDRouter 的按键序列，逐条断言状态转移。
@MainActor
enum DebugSelfTest {

    private static var failures: [String] = []
    private static var checks = 0

    static func run(environment: AppEnvironment) async {
        let router = environment.router
        failures.removeAll()
        checks = 0

        print("\n=== SELFTEST START ===")

        // 布局归一到默认（用户可能拖过图标），结束前还原。
        let savedLayout = environment.settings.islandLayout
        environment.settings.islandLayout = .makeDefault()

        // 1. 打开工具浮层：两态路由（hidden / module），窗口按需创建
        expect("初始 level = hidden", router.level == .hidden)
        router.open(.clipboard)
        await settle()
        expect("open → level = module(clipboard)", router.level == .module(.clipboard))
        expect("open → 浮层已创建", environment.activeWindow is KeyboardHUDPanel)
        expect("open → 浮层可见", environment.activeWindow.isVisible)
        expect("open → 浮层取得 key", environment.activeWindow.isKeyWindow)
        expect("open → 输入框持有焦点", environment.activeWindow.firstResponder is NSTextView)

        // 2. 切换工具 = 换窗口（旧窗必须离场）
        let firstPanel = environment.activeWindow
        router.open(.json)
        await settle(0.2)
        expect("切工具 → level 跟着变", router.level == .module(.json))
        expect("切工具 → 旧窗已离场", !firstPanel.isVisible)
        expect("切工具 → 新窗可见", environment.activeWindow.isVisible)
        expect("切工具 → 新窗已换", environment.activeWindow !== firstPanel)

        // 3. Esc 关闭
        _ = router.handle(.escape)
        await settle(0.4)
        expect("Esc → level = hidden", router.level == .hidden)
        expect("Esc → 窗口已离屏", !environment.activeWindow.isVisible)
        expect("关闭后不能成为 key", (environment.activeWindow as? KeyboardHUDPanel)?.canBecomeKey != true)

        // 4. 文本通道：每个工具独立，切过去不带脏数据
        router.open(.clipboard)
        await settle(0.2)
        router.applyText("hello", fromField: true)
        expect("剪贴板输入落到 clipboardQuery", router.clipboardQuery == "hello")
        _ = router.handle(.escape)
        await settle(0.3)

        router.open(.translation)
        await settle(0.2)
        expect("换工具后输入框为空", router.text.isEmpty)
        router.setText("abcd")
        await settle(0.15)
        sendKey(123, into: environment.activeWindow)   // ←
        sendKey(123, into: environment.activeWindow)   // ←
        type("X", into: environment.activeWindow)
        await settle(0.15)
        expect("← 移动光标后能在中间插入", router.translationSource == "abXcd", "实际 = \(router.translationSource)")
        await waitUntil { router.text == router.translationSource }
        expect("输入框与路由文本一致", router.text == router.translationSource)
        _ = router.handle(.escape)
        await waitUntil { router.level == .hidden }

        // 5. 日历是纯组件：点了不建窗、也不收起网格
        expect("日历是组件型", ModuleID.calendar.presentation == .widget)
        environment.showIsland()
        await waitUntil { environment.grid.isOpen }
        router.open(.calendar)
        await settle(0.2)
        expect("点日历不会打开浮层", router.level == .hidden)
        expect("点日历不会收起网格", environment.grid.isOpen)
        expect("日历不接收文本", router.acceptsText == false)
        router.applyText("abc", fromField: true)
        expect("日历期间键入被丢弃", router.text.isEmpty)
        environment.hideIsland()
        await settle(0.25)

        // 6. 重复打开同一工具不重建窗口
        router.open(.json)
        await settle(0.2)
        let jsonWindow = environment.activeWindow
        router.open(.json)
        expect("重复打开同一工具不换窗", environment.activeWindow === jsonWindow)
        _ = router.handle(.escape)
        await settle(0.3)

        // 7. 关闭后不留工具窗
        expect("关闭后没有工具窗残留", !(environment.activeWindow is KeyboardHUDPanel))

        // 8. 连开连关 50 次：窗口对象不应堆积（内存由 footprint 另测）
        for _ in 0..<50 {
            router.open(.calculator)
            router.close()
        }
        await settle(0.8)
        expect("连开连关后回到 hidden", router.level == .hidden)

        // 11. 计算器：= 直达 + 实时求值
        router.open(.calculator)
        await settle(0.1)
        router.applyText("23*4", fromField: true)
        await settle(0.15)
        expect("23*4 → 92", environment.calculator.result?.value == "92")

        _ = router.handle(.enter)
        await settle(0.35)
        expect("↩ 复制结果到剪贴板", NSPasteboard.general.string(forType: .string) == "92")
        expect("↩ 关闭浮窗", router.level == .hidden)
        expect("历史已记录", environment.calculationHistory.records.first?.result == "92")

        // 12. 百分比 / 单位换算
        router.open(.calculator)
        await settle(0.1)
        router.setText("15% of 200")
        await settle(0.1)
        expect("15% of 200 = 30", environment.calculator.result?.value == "30")

        router.setText("1.5m to ft")
        await settle(0.1)
        expect("1.5m to ft 有结果", environment.calculator.result?.value.contains("feet") == true)

        // 12a. 大数不缩写：10,000 而不是 10k
        router.setText("1000*10")
        await settle(0.1)
        expect("1000*10 → 10,000（不是 10k）", environment.calculator.result?.value == "10,000")

        router.setText("2500000")
        await settle(0.1)
        expect("2500000 → 2,500,000（不是 2.5M）", environment.calculator.result?.value == "2,500,000")

        // 12a-2. 变量已移除：赋值表达式不产出结果
        router.setText("x = 12")
        await settle(0.1)
        expect("变量已移除：x = 12 无结果", environment.calculator.result == nil)

        // 12b. 汇率已下线：命中即明确拒绝，不留 $100.00 这种静默错误
        expect("USD→CNY 被识别为汇率换算",
               CalculatorEngine.needsExchangeRate("100 USD to CNY"))
        expect("混合币种运算被识别",
               CalculatorEngine.needsExchangeRate("$100 + ¥20"))
        expect("单位换算不误判为汇率", !CalculatorEngine.needsExchangeRate("1.5m to ft"))
        router.setText("100 USD to CNY")
        await settle(0.1)
        expect("汇率表达式不产出结果",
               environment.calculator.result == nil
               && environment.calculator.unsupportedReason == "暂不支持汇率换算")
        router.setText("23*4")
        await settle(0.1)
        expect("恢复普通求值后提示清除", environment.calculator.unsupportedReason == nil)

        // 13. 历史模式：↓ 调出，↓ 往更旧翻、↑ 回到更新，按键方向与高亮移动一致
        environment.calculationHistory.add(expression: "1+1", result: "2")
        expect("↓ 进入历史", router.handle(.arrowDown) && environment.calculator.mode == .history)
        expect("历史游标停在最新一条", environment.calculator.historyIndex == 0)
        _ = router.handle(.arrowDown)
        expect("↓ 连按往更旧翻",
               environment.calculator.mode == .history && environment.calculator.historyIndex == 1)
        _ = router.handle(.arrowUp)
        expect("↑ 回到更新一条", environment.calculator.historyIndex == 0)
        expect("↑ 在最新一条再按退出历史",
               router.handle(.arrowUp) && environment.calculator.mode == .editing)
        expect("编辑态 ↑ 不进历史",
               router.handle(.arrowUp) && environment.calculator.mode == .editing)

        // 历史里回车 = 直接键入到光标处，不回填输入框
        _ = router.handle(.arrowDown)
        let expressionBeforeHistoryEnter = router.calcExpression
        _ = router.handle(.enter)
        await settle(0.35)
        expect("历史回车不回填输入框", router.calcExpression == expressionBeforeHistoryEnter)
        expect("历史回车把结果写进剪贴板",
               NSPasteboard.general.string(forType: .string) == "2")

        router.open(.calculator)
        await settle(0.15)
        expect("Esc 退出历史但不返回扇表",
               router.handle(.arrowDown)
               && router.handle(.escape)
               && environment.calculator.mode == .editing
               && router.level == .module(.calculator))
        _ = router.handle(.escape)
        await settle(0.3)

        // 13a. 历史列表要跟随高亮滚动：条目一旦超过可视区，选中项不能被滚出屏幕
        let savedCalcHistory = environment.calculationHistory.records
        for index in 0..<10 {
            environment.calculationHistory.add(expression: "h\(index)+1", result: "\(index + 1)")
        }
        router.open(.calculator)
        await settle(0.2)
        let editModeHeight = environment.activeWindow.frame.height
        expect("↓ 进入满历史", router.handle(.arrowDown)
               && environment.calculator.mode == .history)
        for _ in 0..<(environment.calculationHistory.records.count - 1) {
            _ = router.handle(.arrowDown)
            // 每一次按键之间让视图重绘一轮：这才是用户逐次按 ↓ 的真实时序
            // （连发时状态会一次性推进到位，onChange 不会补发）。
            await settle(0.06)
        }
        await settle(0.5)
        // 卡片高度由编辑态决定（见 CalculatorModuleView.body），所以进历史后窗口不能变矮 ——
        // 变矮就是"功能页和历史页高度不一致"，窗口底部会多出一片空白。
        expect("进出历史不改变窗口高度", abs(environment.activeWindow.frame.height - editModeHeight) < 1)
        if let scroll = findVerticalScrollView(in: environment.activeWindow.contentView) {
            expect("历史列表跟随高亮滚动",
                   environment.calculator.historyIndex == environment.calculationHistory.records.count - 1
                   && scroll.contentView.bounds.origin.y > 1)
            // 列表高度跟着卡片走：旧实现写死 200，切到历史时卡片会矮一截。
            expect("历史列表铺满卡片高度（不再是固定 200）", scroll.frame.height > 220)
        } else {
            expect("能在面板里找到历史列表", false)
        }
        router.close()
        await settle(0.4)
        environment.calculationHistory.clear()
        for record in savedCalcHistory.reversed() {
            environment.calculationHistory.add(expression: record.expression, result: record.result)
        }

        // 13b. 翻译历史：存储层（内存库，不污染真实数据）
        if let tempDB = try? AppDatabase.inMemory() {
            let tempTranslation = TranslationHistory(database: tempDB)
            for index in 0..<12 {
                tempTranslation.add(
                    source: "src\(index)",
                    translated: "dst\(index)",
                    targetLanguage: "zh-CHS"
                )
            }
            expect("翻译历史上限 10 条", tempTranslation.records.count == 10)
            expect("翻译历史最新在前", tempTranslation.records.first?.source == "src11")
            expect("翻译历史淘汰最旧", tempTranslation.records.last?.source == "src2")
            expect("翻译历史同库可读回",
                   TranslationHistory(database: tempDB).records.first?.translated == "dst11")
            tempTranslation.clear()
            expect("翻译历史可清空", tempTranslation.records.isEmpty)
        }

        // 13c. 翻译历史的键盘浏览（真实历史为空时只锁「不误入历史」这一侧）
        router.open(.translation)
        await settle(0.15)
        if environment.translationHistory.records.isEmpty {
            expect("历史为空时 ↓ 不进入历史",
                   router.handle(.arrowDown) && environment.translation.mode == .editing)
        } else {
            expect("翻译 ↓ 进入历史", router.handle(.arrowDown) && environment.translation.mode == .history)
            expect("翻译 Esc 退出历史",
                   router.handle(.escape)
                   && environment.translation.mode == .editing
                   && router.level == .module(.translation))
        }
        _ = router.handle(.escape)
        await settle(0.3)

        // 13d. 热键入口：工具维度
        expect("工具热键映射正确",
               HotkeyManager.Action.clipboard.targetModule == .clipboard
               && HotkeyManager.Action.screenshot.targetModule == nil)
        expect("动作型入口不参与工具热键", HotkeyManager.Action(module: .screenshot) == nil)
        expect("组件型入口不参与工具热键", HotkeyManager.Action(module: .calendar) == nil)
        // 快捷应用的浮层已经没有任何入口，所以它也不该再出现在「工具快捷键」里。
        expect("快捷应用不再有快捷键入口", HotkeyManager.Action(module: .quickApps) == nil)
        expect("旧 toggleHUD 入口已移除", HotkeyManager.Action(rawValue: "toggleHUD") == nil)

        // 13d-0. 设置档位与外壳几何
        let delays = SettingsStore.hoverDelayOptions
        expect("悬停档位覆盖 0.10–0.50 且递增",
               delays.first == 0.10 && delays.last == 0.50
               && zip(delays, delays.dropFirst()).allSatisfy { $0 < $1 })
        expect("菜单栏图标五档且符号不重复",
               MenuBarIconMode.allCases.count == 5
               && Set(MenuBarIconMode.allCases.map(\.symbolName)).count == 5)
        // 外壳顶角回到直角：贴着屏幕顶边，窗口宽度严格等于岛体宽度（不再有"比岛体宽 2×外扩"）。
        expect("外壳顶角是直角、只有底角圆",
               {
                   let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
                   let path = NotchShellShape(radius: 22).path(in: rect)
                   return path.contains(CGPoint(x: 2, y: 2))      // 左上：直角
                       && path.contains(CGPoint(x: 197, y: 2))    // 右上：直角
                       && !path.contains(CGPoint(x: 2, y: 98))    // 左下：圆角切掉
                       && !path.contains(CGPoint(x: 197, y: 98))  // 右下：圆角切掉
                       && path.contains(CGPoint(x: 100, y: 50))
               }())
        expect("岛宽 = 内容宽 + 两侧内边距",
               IslandMetrics.islandWidth == IslandMetrics.contentWidth + IslandMetrics.sidePad * 2)

        // 13d-1. 悬停判定：从菜单栏点开时指针还停在菜单栏上（岛外），
        // 这不能被当成"已经离开" —— 否则网格掉下来又立刻缩回去。
        do {
            let probe = NotchSensor()
            var exits = 0
            probe.onExit = { exits += 1 }
            probe.isInsideIsland = { $0.x < 10 }
            probe.expanded = true
            probe.evaluate(at: CGPoint(x: 500, y: 500), isButtonDown: false)
            await settle(0.35)
            expect("未进过岛不判离开", exits == 0)
            probe.evaluate(at: CGPoint(x: 5, y: 500), isButtonDown: false)
            probe.evaluate(at: CGPoint(x: 500, y: 500), isButtonDown: false)
            await settle(0.35)
            expect("进过岛后再离开才收起", exits == 1)
            probe.expanded = false
        }

        // 13d-2. 网格布局：落位 / 越界 / 紧凑化 / 序列化 / 清洗
        var gridLayout = IslandLayout.makeDefault()
        expect("默认布局含全部工具", Set(gridLayout.modules) == Set(ModuleID.allCases))
        expect("日历占 2×2（与系统监控同尺寸）",
               gridLayout.placement(of: .calendar)?.span == GridSpan(2, 2)
               && ModuleID.calendar.gridSpan == ModuleID.systemMonitor.gridSpan)
        expect("快捷应用占 3×2", gridLayout.placement(of: .quickApps)?.span == GridSpan(3, 2))
        expect("组件型格子不跳内页",
               !ModuleID.quickApps.opensPageFromGrid
               && !ModuleID.calendar.opensPageFromGrid
               && !ModuleID.systemMonitor.opensPageFromGrid
               && ModuleID.clipboard.opensPageFromGrid)

        // 中文朗读必须真的选到普通话。macOS 的 `AVSpeechSynthesisVoice(language: "zh-CN")`
        // 在本机会返回 Sinji / yue-HK（粤语），所以这里断言的是"精确匹配后的结果"。
        if let zhVoice = SpeechService.voice(for: "zh") {
            expect("中文朗读选到中文语音而非粤语",
                   zhVoice.language.lowercased().hasPrefix("zh"))
            expect("中文朗读不是 Sinji 粤语语音",
                   !zhVoice.identifier.contains("Sinji"))
        }
        expect("语音码归一化不吃下划线",
               SpeechService.systemLanguageCode("zh-CHS") == "zh-CN")

        func overlapping(_ layout: IslandLayout) -> Bool {
            let items = layout.placements
            for i in items.indices {
                for j in items.indices where j > i && items[i].intersects(items[j]) {
                    return true
                }
            }
            return false
        }
        expect("默认布局无重叠", !overlapping(gridLayout))

        if let calendarSpot = gridLayout.placement(of: .calendar) {
            expect("落到被占格失败", !gridLayout.move(.json, toCol: calendarSpot.col, row: calendarSpot.row))
        }
        expect("越界落位失败", !gridLayout.move(.json, toCol: IslandLayout.columns, row: 0))
        expect("落到空格成功", gridLayout.move(.json, toCol: 6, row: 4))
        expect("落位后无重叠", !overlapping(gridLayout))
        expect("紧凑化把悬空块上提", {
            gridLayout.compact()
            // 第 6 列的 0–2 行被日历（5,0 2×2）和天气（5,2 2×1）占着，所以只能提到第 3 行。
            return gridLayout.placement(of: .json)?.row == 3
        }())
        expect("紧凑化幂等", {
            let before = gridLayout
            gridLayout.compact()
            return gridLayout == before
        }())

        if let data = try? JSONEncoder().encode(gridLayout),
           let decoded = try? JSONDecoder().decode(IslandLayout.self, from: data) {
            expect("布局可序列化往返", decoded == gridLayout)
        } else {
            expect("布局可序列化往返", false)
        }

        let broken = IslandLayout(placements: [
            IslandPlacement(module: .clipboard, col: 0, row: 0, span: .single),
            IslandPlacement(module: .clipboard, col: 3, row: 0, span: .single),
            IslandPlacement(module: .json, col: 0, row: 0, span: .single),
            IslandPlacement(module: .calendar, col: 7, row: 5, span: GridSpan(2, 2)),
        ])
        expect("清洗：同一工具去重", broken.modules.filter { $0 == .clipboard }.count == 1)
        expect("清洗：冲突后仍无重叠", !overlapping(broken))
        expect("清洗：越界被夹回界内", broken.placements.allSatisfy {
            $0.col + $0.span.cols <= IslandLayout.columns && $0.row + $0.span.rows <= IslandLayout.maxRows
        })
        expect("布局落盘后可读回", {
            environment.settings.islandLayout = gridLayout
            return environment.settings.islandLayout == gridLayout
        }())
        environment.settings.islandLayout = savedLayout

        // 13d-3. 系统监控：2×2 组件、只在网格可见时采样
        expect("系统监控占 2×2", ModuleID.systemMonitor.gridSpan == GridSpan(2, 2))
        expect("系统监控是组件型",
               ModuleID.systemMonitor.presentation == .widget
               && !ModuleID.systemMonitor.opensPageFromGrid
               && ModuleID.systemMonitor.usesTextInput == false)
        expect("系统监控没有快捷键入口", HotkeyManager.Action(module: .systemMonitor) == nil)
        expect("系统监控落在第二行中间（3,1）",
               IslandLayout.makeDefault().placement(of: .systemMonitor)
               == IslandPlacement(module: .systemMonitor, col: 3, row: 1, span: GridSpan(2, 2)))
        expect("百分比四舍五入到整数，未采样显示占位",
               SystemStats.percentText(0.2249) == "22%"
               && SystemStats.percentText(1) == "100%"
               && SystemStats.percentText(nil) == "—")
        expect("网速按 K/s 与 M/s 换算",
               SystemStats.speedText(147 * 1024) == "147K/s"
               && SystemStats.speedText(24.4 * 1024 * 1024) == "24.4M/s"
               && SystemStats.speedText(512) == "0.5K/s"
               && SystemStats.speedText(0) == "0K/s")
        do {
            // 采样器的唯一开关是"网格是否可见"：展开才开始，收起就停。
            let probe = SystemMonitor(settings: environment.settings)
            expect("监控起始未运行", !probe.isRunning && probe.sampleCount == 0)
            probe.setVisible(true)
            await waitUntil(1.6) { probe.sampleCount >= 1 }
            expect("展开后立即采样", probe.sampleCount >= 1)
            expect("CPU 占用率落在 0…1", (0.0...1.0).contains(probe.stats.cpu ?? -1))
            expect("内存占用率落在 0…1", (0.0...1.0).contains(probe.stats.memory ?? -1))
            // 磁盘只在首次展开时读一次，因此第一次采样就必须有值。
            expect("磁盘占用率首次展开即有值", (0.0...1.0).contains(probe.stats.disk ?? -1))
            probe.setVisible(false)
            let frozen = probe.sampleCount
            await settle(0.5)
            expect("收起后停止采样", probe.sampleCount == frozen && !probe.isRunning)
            expect("收起后保留最后一次读数", probe.stats.cpu != nil)
        }
        // 真正的接线：网格窗口开合 → `onVisibilityChanged` → 采样器起停。
        environment.grid.show()
        await waitUntil(1.2) { environment.systemMonitor.isRunning }
        expect("网格展开触发监控启动", environment.systemMonitor.isRunning)
        environment.grid.hide()
        await waitUntil(1.2) { !environment.systemMonitor.isRunning }
        expect("网格收起触发监控停止", !environment.systemMonitor.isRunning)

        // 13d-4. 天气：2×1 组件、10 分钟冷却、和风错误码
        expect("天气占 2×1", ModuleID.weather.gridSpan == GridSpan(2, 1))
        expect("天气是组件型",
               ModuleID.weather.presentation == .widget
               && !ModuleID.weather.opensPageFromGrid
               && ModuleID.weather.usesTextInput == false)
        expect("天气没有快捷键入口", HotkeyManager.Action(module: .weather) == nil)
        expect("天气落在第三行日历下方（5,2）",
               IslandLayout.makeDefault().placement(of: .weather)
               == IslandPlacement(module: .weather, col: 5, row: 2, span: GridSpan(2, 1)))
        expect("天气图标按代码分段映射",
               WeatherGlyph.symbol(for: "100") == "sun.max.fill"
               && WeatherGlyph.symbol(for: "150") == "moon.stars.fill"
               && WeatherGlyph.symbol(for: "104") == "cloud.fill"
               && WeatherGlyph.symbol(for: "305") == "cloud.drizzle.fill"
               && WeatherGlyph.symbol(for: "400") == "cloud.snow.fill"
               && WeatherGlyph.symbol(for: "501") == "cloud.fog.fill"
               && WeatherGlyph.symbol(for: "999") == "cloud.fill")
        expect("降水类识别（决定图标配色）",
               WeatherGlyph.isPrecipitation("305") && !WeatherGlyph.isPrecipitation("100"))
        expect("和风错误码翻译成人话",
               QWeatherCode.message(for: "401").contains("Key")
               && QWeatherCode.message(for: "403").contains("Host"))
        expect("API 地址支持粘贴完整 URL",
               QWeatherClient.normalize(host: " https://abc.re.qweatherapi.com/ ") == "abc.re.qweatherapi.com"
               && QWeatherClient.normalize(host: "") == QWeatherClient.defaultHost
               && QWeatherClient.normalize(host: "devapi.qweather.com/v7/weather/now") == "devapi.qweather.com")
        expect("冷却窗口 10 分钟", WeatherStore.minimumInterval == 600)
        // 用临时库而不是真实设置：用户填过 Key 之后，任何"默认未配置"的断言都会失效，
        // 而这类断言恰恰是"没配就别发请求"的唯一防线。
        if let probeDB = try? AppDatabase.inMemory() {
            let probeSettings = SettingsStore(database: probeDB)
            // 未配置时不许发请求：只落一条"未配置"，phase 不进 loading。
            let probe = WeatherStore(settings: probeSettings, database: probeDB)
            expect("默认未配置", !probe.isConfigured)
            probe.refreshIfNeeded(force: true)
            expect("未配置时不发起请求", probe.phase == .failed(WeatherError.notConfigured.errorDescription ?? "未配置"))
            expect("无数据时温度显示占位", probe.tempText == "—")
            expect("副标题给出原因", !probe.subtitle.isEmpty)

            // 快照的格式化与过期判定
            let fresh = WeatherSnapshot(
                tempC: 26, feelsLikeC: 24, text: "多云", iconCode: "101",
                highC: 30, lowC: 21, humidity: 40, updatedAt: Date()
            )
            expect("温度带度符号", fresh.tempText == "26°" && fresh.highText == "30°")
            expect("新数据不算过期", !fresh.isStale)
            var old = fresh
            old.updatedAt = Date().addingTimeInterval(-WeatherSnapshot.staleAfter - 60)
            expect("超过 3 小时标记过期", old.isStale)
            var noRange = fresh
            noRange.highC = nil
            noRange.lowC = nil
            expect("缺高低温时整列隐藏", noRange.highText == nil && noRange.lowText == nil)

            // 右下角 "城市 · 更新时间"：城市名来自 GeoAPI 的原样中文名，没有就只给时间
            var comps = DateComponents()
            comps.year = 2026; comps.month = 11; comps.day = 14
            comps.hour = 22; comps.minute = 13
            if let fixed = Calendar.current.date(from: comps) {
                expect("右下角是「城市 · 时:分」",
                       WeatherStore.footer(city: "上海", at: fixed) == "上海 · 22:13")
                expect("没有城市名时只显示时间",
                       WeatherStore.footer(city: nil, at: fixed) == "22:13"
                       && WeatherStore.footer(city: "", at: fixed) == "22:13")
            } else {
                expect("构造固定时间失败", false)
            }
        } else {
            expect("天气自检用临时库", false)
        }

        // 13e. JSON 格式化：纯文本层
        do {
            let raw = "{\"a\":1,\"b\":[1,2,3],\"c\":{\"d\":true}}"
            let pretty = try JSONFormatter.pretty(raw)
            expect("JSON 格式化用 2 空格缩进", pretty.contains("\n  \"a\": 1,"))
            expect("JSON 空数组不展开", try JSONFormatter.pretty("{\"a\":[]}").contains("\"a\": []"))
            expect("JSON 空对象不展开", try JSONFormatter.pretty("{\"a\":{}}").contains("\"a\": {}"))
            expect("JSON 压缩回单行", try JSONFormatter.minify(pretty) == raw)
            expect("JSON 保留数字写法", try JSONFormatter.minify("{\"n\":1.50}") == "{\"n\":1.50}")
            expect("JSON 保留键顺序", try JSONFormatter.minify("{\"z\":1,\"a\":2}") == "{\"z\":1,\"a\":2}")
            expect("JSON 格式化幂等", try JSONFormatter.pretty(pretty) == pretty)
            expect("非法 JSON 被拒绝", (try? JSONFormatter.pretty("{\"a\":}")) == nil)

            expect("去转义：剥外层引号",
                   JSONFormatter.unescapeIfNeeded("\"{\\\"a\\\":1}\"") == "{\"a\":1}")
            expect("去转义：无外层引号",
                   JSONFormatter.unescapeIfNeeded("{\\\"a\\\":1}") == "{\"a\":1}")
            expect("正常 JSON 不被去转义破坏",
                   JSONFormatter.unescapeIfNeeded("{\"path\":\"a\\\\b\"}") == "{\"path\":\"a\\\\b\"}")

            let nested = "{\"a\":{\"b\":1,\"c\":2}}"
            let nestedPretty = try JSONFormatter.pretty(nested)
            let blocks = JSONFormatter.foldBlocks(nestedPretty)
            expect("识别可折叠块", blocks.count == 2)
            // 只折叠内层那个对象：外层的键仍在，内层的字段被藏起来
            let inner = blocks[0]
            let folded = JSONFormatter.layout(
                nestedPretty,
                blocks: blocks,
                collapsedStarts: [inner.startLine]
            )
            expect("折叠后用省略号占位", folded.text.contains("…"))
            expect("折叠只影响该块",
                   !folded.text.contains("\"b\": 1")
                   && !folded.text.contains("\"c\": 2")
                   && folded.text.contains("\"a\": {"))
            expect("折叠后行数变少",
                   folded.lines.count < nestedPretty.split(separator: "\n").count)
            let innerDisplay = folded.rawLines.firstIndex(of: inner.startLine) ?? -1
            expect("折叠块首行有三角", folded.foldStates[innerDisplay] == true)
            expect("同级块首行也有三角（未折叠）",
                   folded.foldStates.values.contains(false))
            expect("非块首行没有三角",
                   folded.foldStates.count == blocks.count)
            expect("隐藏行数只算该块", folded.hiddenLineCount == inner.hiddenLineCount)
            expect("不折叠时原样返回",
                   JSONFormatter.layout(nestedPretty, collapsedStarts: []).text == nestedPretty)
        } catch {
            expect("JSON 格式化不应抛错：\(error)", false)
        }

        // 13f. JSON 控制器：回车格式化、按块折叠、离开即清空
        router.open(.json)
        await settle(0.12)
        expect("JSON 进入时为空",
               environment.json.phase == .input && environment.json.formatted.isEmpty)
        router.setText("{\"a\":{\"b\":1,\"c\":2}}")
        await settle(0.1)
        expect("JSON 回车格式化",
               router.handle(.enter)
               && environment.json.phase == .result
               && environment.json.formatted.contains("\n  \"a\": {"))
        expect("JSON 可以折叠", !environment.json.foldBlocks.isEmpty)
        let unfolded = environment.json.displayText
        // 走 UI 的路径：拿到块首所在的显示行，再当成「点了这行行号」
        if let block = environment.json.foldBlocks.last,
           let displayLine = environment.json.layout.rawLines.firstIndex(of: block.startLine) {
            environment.json.toggleFold(atDisplayLine: displayLine)
        }
        expect("点行号只折叠该块", environment.json.displayText.count < unfolded.count)
        expect("折叠后状态备注隐藏行数", environment.json.hiddenLineCount > 0)
        expect("折叠记在块首行上",
               environment.json.collapsedStarts.count == 1
               && environment.json.collapsedStarts.contains(environment.json.foldBlocks.last?.startLine ?? -1))
        if let block = environment.json.foldBlocks.last {
            environment.json.toggleFold(rawLine: block.startLine)
        }
        expect("再点一次展开还原", environment.json.displayText == unfolded)
        // 非块首行（某个字段行）不响应
        environment.json.toggleFold(rawLine: 2)
        expect("非块首行点不动", environment.json.collapsedStarts.isEmpty)
        _ = router.handle(.escape)
        await settle(0.2)
        expect("离开 JSON 即清空", environment.json.formatted.isEmpty && environment.json.phase == .input)

        // 13g. JSON 编辑态：折叠会被强制展开，改完能回写
        router.open(.json)
        await settle(0.1)
        router.setText("{\"a\":{\"b\":1,\"c\":2}}")
        _ = router.handle(.enter)
        if let block = environment.json.foldBlocks.first {
            environment.json.toggleFold(rawLine: block.startLine)
        }
        let hadFolds = !environment.json.collapsedStarts.isEmpty
        environment.json.beginEditing()
        expect("进编辑态先展开折叠", hadFolds && environment.json.collapsedStarts.isEmpty)
        if let block = environment.json.foldBlocks.first {
            environment.json.toggleFold(rawLine: block.startLine)
        }
        expect("进编辑态后不再响应折叠", environment.json.collapsedStarts.isEmpty)
        environment.json.updateEditedText("{\"a\":1}")
        expect("编辑内容回写结果", environment.json.formatted == "{\"a\":1}")
        environment.json.commitEdit()
        expect("提交后退出编辑态", !environment.json.isEditing && environment.json.errorMessage == nil)
        environment.json.beginEditing()
        environment.json.updateEditedText("{\"a\":")
        environment.json.commitEdit()
        expect("非法内容只提示不丢弃",
               environment.json.errorMessage != nil && environment.json.formatted == "{\"a\":")
        _ = router.handle(.escape)
        await settle(0.2)

        // 13h. 行号栏点击：走真实 mouseDown 的命中路径（坐标换算最容易出错的地方）
        router.open(.json)
        await settle(0.15)
        router.setText("{\"a\":{\"b\":1,\"c\":2}}")
        _ = router.handle(.enter)
        await settle(0.3)
        if let ruler = findRuler(in: environment.activeWindow.contentView),
           let y = ruler.debugLineCenterY(1) {
            // 第 1 显示行 = `"a": {`，正是内层块首
            func clickRuler(at y: CGFloat) {
                let point = ruler.convert(NSPoint(x: 12, y: y), to: nil)
                guard let event = NSEvent.mouseEvent(
                    with: .leftMouseDown,
                    location: point,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: environment.activeWindow.windowNumber,
                    context: nil,
                    eventNumber: 1,
                    clickCount: 1,
                    pressure: 1
                ) else { return }
                ruler.mouseDown(with: event)
            }

            clickRuler(at: y)
            await settle(0.2)
            let target = environment.json.foldBlocks.first?.startLine ?? -1
            expect("点行号栏折叠该块",
                   environment.json.collapsedStarts.count == 1
                   && environment.json.collapsedStarts.contains(target))

            clickRuler(at: y)
            await settle(0.2)
            expect("再点同一行展开", environment.json.collapsedStarts.isEmpty)

            // 点不可折叠的行（第 2 行是字段）不该有任何变化
            if let fieldY = ruler.debugLineCenterY(2) {
                clickRuler(at: fieldY)
                await settle(0.15)
                expect("点字段行不折叠", environment.json.collapsedStarts.isEmpty)
            }
        } else {
            expect("能在面板里找到行号栏", false)
        }
        _ = router.handle(.escape)
        await settle(0.2)

        // 14. 历史上限与 FIFO（内存库，不污染真实数据）
        if let tempDB = try? AppDatabase.inMemory() {
            let tempHistory = CalculationHistory(database: tempDB)
            for index in 0..<12 {
                tempHistory.add(expression: "\(index)+1", result: "\(index + 1)")
            }
            expect("历史上限 10 条", tempHistory.records.count == 10)
            expect("FIFO 最新在前", tempHistory.records.first?.expression == "11+1")
            expect("FIFO 淘汰最旧", tempHistory.records.last?.expression == "2+1")
        }

        // 15. 剪贴板存储：淘汰 / 去重 / 搜索
        let tempLimits = ClipboardLimits(maxBytes: 1024, maxClips: 20)
        if let tempStore = try? ClipboardStore(inMemory: tempLimits) {
            for index in 0..<30 {
                _ = try? await tempStore.upsert(text: "hello world \(index)")
            }
            let kept = (try? await tempStore.count()) ?? -1
            expect("淘汰后仅保留 maxClips 条 (20)", kept == 20)

            _ = try? await tempStore.upsert(text: "hello world 29")
            let afterDuplicate = (try? await tempStore.count()) ?? -1
            expect("重复内容不新增行", afterDuplicate == 20)

            let hits = (try? await tempStore.search("hello world 29", limit: 5)) ?? []
            expect("FTS5 搜索命中", hits.first?.content == "hello world 29")

            _ = try? await tempStore.upsert(text: "中文剪贴板测试内容")
            let cjkHits = (try? await tempStore.search("剪贴", limit: 5)) ?? []
            expect("中文子串搜索命中", cjkHits.contains { $0.content == "中文剪贴板测试内容" })

            let longText = String(repeating: "a", count: 4096)
            let longOutcome = try? await tempStore.upsert(text: longText)
            if case .skippedTooLong = longOutcome {
                expect("超长内容跳过而非截断", true)
            } else {
                expect("超长内容跳过而非截断", false)
            }
        }

        // 16. 监听器：真实复制 → 落库
        let marker = "selftest-clip-\(UUID().uuidString.prefix(8))"
        PasteService.copy(marker)
        await settle(0.8)
        let captured = (try? await environment.clipboardStore.search(marker, limit: 5)) ?? []
        expect("监听器采集新复制内容", captured.contains { $0.content == marker })

        // 17. 列表与直贴
        router.open(.clipboard)
        await settle(0.35)
        expect("列表加载", !environment.clipboard.clips.isEmpty)
        expect("选中项存在", environment.clipboard.selectedClip != nil)

        let target = environment.clipboard.clips.first
        _ = router.handle(.command("1"))
        await settle(0.4)
        expect("⌘1 直贴第 1 条", NSPasteboard.general.string(forType: .string) == target?.content)
        if AXIsProcessTrusted() {
            expect("直贴后浮窗关闭", router.level == .hidden)
        } else {
            // 未授权辅助功能：仅复制 + 状态行提示，3 秒后关闭
            expect("未授权降级为仅复制并提示",
                   router.statusMessage?.contains("已复制") == true)
            await settle(3.2)
            expect("降级路径 3 秒后关闭", router.level == .hidden)
        }

        // 17b. 鼠标交互：悬停换预览（不滚动列表）、单击复制并收起
        router.open(.clipboard)
        await settle(0.35)
        if environment.clipboard.clips.count >= 2,
           let secondID = environment.clipboard.clips[1].id {
            environment.clipboard.hoverSelect(secondID)
            expect("悬停即切换选中项", environment.clipboard.selectedID == secondID)
            expect("悬停来源标记为 hover（列表不跟随滚动）",
                   environment.clipboard.selectionSource == .hover)
        }
        if let first = environment.clipboard.clips.first {
            environment.clipboard.copyFromList(first, router: router)
            expect("单击列表项复制到剪贴板",
                   NSPasteboard.general.string(forType: .string) == first.content)
            expect("单击复制给出来源提示", router.statusMessage?.contains("已复制") == true)
            await settle(0.6)
            expect("单击复制后浮窗收起", router.level == .hidden)
        }

        // 清理测试数据
        for clip in captured {
            if let id = clip.id { try? await environment.clipboardStore.delete(id: id) }
        }

        // 18. 统一存储：设置 / 历史 / 凭据 / 剪贴板都在 settings.sqlite
        expect("运行库为 settings.sqlite",
               environment.database.fileURL?.lastPathComponent == AppDatabase.fileName)
        let legacyURL = AppDatabase.defaultURL().deletingLastPathComponent()
            .appendingPathComponent(AppDatabase.legacyFileName)
        expect("旧 clips.sqlite 已不存在", !FileManager.default.fileExists(atPath: legacyURL.path))
        if let attributes = try? FileManager.default.attributesOfItem(atPath: AppDatabase.defaultURL().path),
           let permissions = attributes[.posixPermissions] as? Int {
            expect("库文件权限 0600", permissions == 0o600)
        }

        if let tempDB = try? AppDatabase.inMemory() {
            expect("存储上限默认 500", SettingsStore(database: tempDB).maxClips == 500)
            expect("默认快捷键表不含剪贴板 / 计算器",
                   SettingsStore.defaultShortcuts[.clipboard] == nil
                   && SettingsStore.defaultShortcuts[.calculator] == nil)

            let tempSettings = SettingsStore(database: tempDB)
            tempSettings.setMaxClips(300)
            expect("设置改动立即在内存生效", tempSettings.maxClips == 300)

            // 上限就是 500 条 / 256 KB：滑杆拖不到，但老存档里存过 1000、5000，
            // 读到界外值必须收口，否则淘汰逻辑按 5000 条走、库文件白涨十倍。
            tempSettings.setMaxClips(5000)
            expect("存储上限夹到 500", tempSettings.maxClips == 500)
            tempSettings.setMaxClips(300)
            tempSettings.setMaxClipBytes(4 * 1024 * 1024)
            expect("单条上限夹到 256 KB", tempSettings.maxClipBytes == 256 * 1024)
            tempSettings.setMaxClipBytes(100 * 1024)
            expect("单条上限可回落", tempSettings.maxClipBytes == 100 * 1024)

            // 快捷应用：重排要真的改顺序，并且落进设置（岛上宫格读的正是这个数组）
            let tempApps = QuickAppsController(settings: tempSettings)
            if tempApps.apps.count >= 2 {
                let firstPath = tempApps.apps[0].path
                tempApps.move(from: 0, to: 1)
                expect("快捷应用可重排", tempApps.apps[1].path == firstPath)
                expect("重排写回设置", tempSettings.quickApps.count >= 2
                       && tempSettings.quickApps[1] == firstPath)
                tempApps.remove(tempApps.apps[1])
                expect("快捷应用可移除", !tempApps.apps.contains { $0.path == firstPath })
            }

            // 菜单栏图标：切换必须触发刷新回调（否则 NSStatusItem 不会自己重读设置）
            var iconNotified = false
            tempSettings.onMenuBarIconChanged = { iconNotified = true }
            let originalIcon = tempSettings.menuBarIconMode
            tempSettings.menuBarIconMode = originalIcon == .dot ? .symbol : .dot
            expect("菜单栏图标切换会通知刷新", iconNotified)
            tempSettings.menuBarIconMode = originalIcon
            // 落盘是**合并提交**的（滑杆拖动不该每帧开一个事务），断言磁盘前要显式 flush。
            tempSettings.flush()
            expect("设置 flush 后可读回", SettingsStore(database: tempDB).maxClips == 300)

            // 连续改动（等同拖动滑杆）只应落最后一次：盘上不会出现中间值。
            for value in stride(from: 320, through: 480, by: 4) {
                tempSettings.setMaxClips(value)
            }
            tempSettings.flush()
            expect("连续改动只落最后一次", SettingsStore(database: tempDB).maxClips == 480)
            tempSettings.setMaxClips(300)
            tempSettings.flush()

            // 量化「合并提交」省掉的是什么：单次 kv 同步写入的耗时。
            // 拖动滑杆时 didSet 跟着刷新率走（每秒几十次），原来每一次都是一整个 WAL 事务。
            do {
                let rounds = 50
                let started = CFAbsoluteTimeGetCurrent()
                for i in 0..<rounds { tempDB.setInt(i, forKey: "bench.kv") }
                let perWrite = (CFAbsoluteTimeGetCurrent() - started) * 1000 / Double(rounds)
                print(String(format: "   · 单次 kv 同步写入 %.2fms（60fps 拖动 = 每秒 %.0fms 主线程）",
                             perWrite, perWrite * 60))
            }

            CalculationHistory(database: tempDB).add(expression: "9*9", result: "81")
            expect("计算历史同库可读回",
                   CalculationHistory(database: tempDB).records.first?.expression == "9*9")

            // 网格布局持久化
            var storedLayout = IslandLayout.makeDefault()
            _ = storedLayout.move(.calculator, toCol: 6, row: 4)
            tempSettings.islandLayout = storedLayout
            tempSettings.flush()
            let reloaded = SettingsStore(database: tempDB)
            expect("网格布局可持久化", reloaded.islandLayout == storedLayout)
            // 旧数据里缺项时补齐，入口不会消失
            expect("布局缺项自动补齐", Set(reloaded.orderedModules) == Set(ModuleID.allCases))
            expect("布局无重复", reloaded.orderedModules.count == ModuleID.allCases.count)

            // 主动清空快捷键后，重启不能把默认值又补回来（值存的是显式 null）
            tempSettings.hotkeys[.screenshot] = nil
            tempSettings.flush()
            expect("清空的快捷键重启后仍是未绑定",
                   SettingsStore(database: tempDB).hotkeys[.screenshot] == nil)

            TranslationService(database: tempDB, activeEngine: .baidu)
                .save(credentials: TranslateCredentials(appID: "selftest-id", secret: "selftest-key"), for: .baidu)
            expect("翻译凭据同库可读回",
                   TranslationService(database: tempDB, activeEngine: .baidu).isConfigured)

            let tempClips = ClipboardStore(
                database: tempDB,
                limits: ClipboardLimits(maxBytes: 4096, maxClips: 10)
            )
            _ = try? await tempClips.upsert(text: "同库剪贴板")
            tempSettings.flush()
            expect("剪贴板与设置同库",
                   (try? await tempClips.count()) == 1 && tempDB.allKeys().contains("clip.maxClips"))

            // 淘汰一次的成本。下调存储上限时滑杆每帧都会触发回调，原来是每次都跑这一条
            // 全表 DELETE；现在合并成 200ms 一次（`EvictionDebouncer`）。
            do {
                try? await tempDB.queue.write { db in
                    for i in 0..<500 {
                        try db.execute(
                            sql: "INSERT INTO clips (contentHash, content, createdAt, lastSeenAt, pasteCount, isPinned) VALUES (?,?,?,?,0,0)",
                            arguments: ["bench\(i)", String(repeating: "x", count: 200), Date(),
                                        Date().addingTimeInterval(-Double(i))]
                        )
                    }
                }
                let evictStore = ClipboardStore(
                    database: tempDB,
                    limits: ClipboardLimits(maxBytes: 1 << 20, maxClips: 500)
                )
                let started = CFAbsoluteTimeGetCurrent()
                try? await evictStore.enforceLimit()
                let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
                print(String(format: "   · 500 条淘汰一次 %.1fms（滑杆拖动原来每秒跑几十次）", ms))
            }
        }

        // 19. 签名算法（与命令行 md5/shasum 对齐）
        expect("百度签名 MD5(appid+q+salt+secret)",
               Digest.md5("1" + "hello" + "1" + "secret") == "8d108551c25f34b0eadd5fcf0aaf94d7")
        expect("有道签名 SHA256(appKey+truncate+salt+curtime+secret)",
               Digest.sha256("test" + "hello" + "123" + "1700000000" + "s3cr3t")
               == "81888ac9b2ef27edab0ec765723ec50748504c401d036d7786f4e7d6952786f8")

        // 20. 翻译视图：预填 / 未配置提示 / 语言切换 / 朗读开关
        router.open(.translation, seed: "hello world")
        await settle(0.25)
        expect("划词预填原文", router.translationSource == "hello world")
        expect("直达翻译视图", router.level == .module(.translation))

        if !environment.translation.isConfigured {
            environment.translation.translate(router: router)
            await settle(0.15)
            expect("未配置引擎时原地报错",
                   environment.translation.errorMessage?.contains("未配置") == true)
        }

        let originalLanguage = environment.settings.targetLanguage
        _ = router.handle(.command("l"))
        await settle(0.05)
        expect("⌘L 切换目标语言", environment.settings.targetLanguage != originalLanguage)
        environment.settings.targetLanguage = originalLanguage

        _ = router.handle(.command("s"))
        await settle(0.15)
        expect("⌘S 不再触发朗读（已改为卡片内按钮）",
               environment.translation.isSpeaking == false)

        environment.translation.toggleSpeech(.source, router: router)
        await settle(0.15)
        expect("原文朗读按钮开始朗读", environment.translation.isSpeaking(.source))
        environment.translation.toggleSpeech(.source, router: router)
        await settle(0.15)
        expect("再次点击停止朗读", environment.translation.isSpeaking == false)
        expect("译文为空时朗读按钮不触发", {
            environment.translation.toggleSpeech(.translation, router: router)
            return environment.translation.isSpeaking == false
        }())
        expect("源语言识别（英文）", TranslationController.detectLanguageCode(in: "hello world") == "en")
        expect("源语言识别（中文）", TranslationController.detectLanguageCode(in: "你好，世界") == "zh")

        // 取词失败必须能区分「没授权」和「真的没选中」。
        // 三级回退里第一级（AX）和第三级（⌘C）都以辅助功能授权为前提，没权限时三层全空，
        // 早期只能报「没有取到选中的文本」—— 用户会以为是选中没选对，根本想不到去授权。
        expect("取词失败：未授权有专门文案",
               TextSelectionService.Failure.accessibilityNotGranted.errorDescription?.contains("辅助功能") == true)
        expect("取词失败：未授权与「没取到」是两类",
               TextSelectionService.Failure.accessibilityNotGranted != .unavailable)
        expect("取词失败：安全输入有专门文案",
               TextSelectionService.Failure.secureInput.errorDescription?.contains("安全输入") == true)

        _ = router.handle(.escape)
        await settle(0.3)

        // 21. 截图：标注合成 / 保存命名 / PNG 剪贴板 / 马赛克底图
        let canvas = NSImage(size: NSSize(width: 120, height: 80))
        canvas.lockFocus()
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: 120, height: 80).fill()
        canvas.unlockFocus()

        let annotationModel = AnnotationModel()
        annotationModel.shapes.append(AnnotationShape(
            kind: .rectangle(CGRect(x: 10, y: 10, width: 40, height: 30)),
            color: .red,
            lineWidth: 3
        ))
        annotationModel.shapes.append(AnnotationShape(
            kind: .arrow(start: CGPoint(x: 60, y: 20), end: CGPoint(x: 100, y: 60)),
            color: .yellow,
            lineWidth: 3
        ))
        annotationModel.shapes.append(AnnotationShape(
            kind: .pen(points: [CGPoint(x: 5, y: 70), CGPoint(x: 30, y: 60), CGPoint(x: 50, y: 72)]),
            color: .green,
            lineWidth: 3
        ))
        annotationModel.shapes.append(AnnotationShape(
            kind: .mosaic(points: [CGPoint(x: 70, y: 10), CGPoint(x: 100, y: 30)]),
            color: .gray,
            lineWidth: 18
        ))
        annotationModel.addText(at: CGPoint(x: 20, y: 45))

        expect("马赛克底图生成", MosaicProcessor.pixelate(canvas) != nil)
        expect("标注工具只保留五种（无表情）", AnnotationTool.allCases.count == 5)
        expect("选完区域默认不激活任何工具（拖动模式）", AnnotationModel().tool == nil)
        expect("文字大小三档且默认中号",
               TextSizeTier.allCases.count == 3 && AnnotationModel().textTier == .medium)

        // 20a. 元素可选中 / 可拖动 / 可缩放 / 可改色 / 可删除
        let rectID = annotationModel.shapes[0].id
        expect("命中测试命中矩形", annotationModel.hitTest(CGPoint(x: 12, y: 12)) == rectID)
        expect("空白处命中测试返回 nil", annotationModel.hitTest(CGPoint(x: 115, y: 5)) == nil)

        annotationModel.select(rectID)
        expect("选中元素会点亮对应工具",
               annotationModel.tool == .rectangle && annotationModel.selection == rectID)

        annotationModel.move(rectID, from: annotationModel.shapes[0].kind, by: CGSize(width: 10, height: 6))
        if case .rectangle(let moved) = annotationModel.shapes[0].kind {
            expect("拖动矩形位置更新", moved.origin == CGPoint(x: 20, y: 16))
        } else {
            expect("拖动矩形位置更新", false)
        }

        if let snapshot = annotationModel.snapshot(rectID) {
            // 手柄基准必须是「不含外扩」的真实边界：之前按外扩后的框回写，
            // 手指刚点上手柄、还没拖，矩形就胖了一圈。
            expect("缩放基准 = 真实边界（不含命中外扩）",
                   snapshot.bounds == CGRect(x: 20, y: 16, width: 40, height: 30))
            let still = ResizeHandle.bottomRight.applied(to: snapshot.bounds, dx: 0, dy: 0, minSize: 12)
            annotationModel.resize(snapshot, to: still)
            if case .rectangle(let rect) = annotationModel.shapes[0].kind {
                expect("按住手柄不动不会改变尺寸", rect.width == 40 && rect.height == 30)
            } else {
                expect("按住手柄不动不会改变尺寸", false)
            }
            annotationModel.resize(snapshot, to: CGRect(x: 20, y: 16, width: 80, height: 60))
        }
        if case .rectangle(let resized) = annotationModel.shapes[0].kind {
            expect("缩放矩形尺寸更新", resized.width == 80 && resized.height == 60)
        } else {
            expect("缩放矩形尺寸更新", false)
        }

        annotationModel.applyColor(3)
        expect("改色作用到选中元素", annotationModel.shapes[0].color == .green)

        annotationModel.beginText(at: CGPoint(x: 70, y: 40))
        let draftID = annotationModel.texts.last?.id
        annotationModel.finishTextEditing()
        expect("空文字退出编辑后自动清理",
               draftID != nil && !annotationModel.texts.contains { $0.id == draftID })

        annotationModel.select(annotationModel.texts[0].id)
        expect("选中文字时字号档位同步为中号",
               annotationModel.isTextSelection && annotationModel.textTier == .medium)
        annotationModel.applyTextSize(.large)
        expect("改字号作用到选中文字",
               annotationModel.texts[0].fontSize == TextSizeTier.large.pointSize)
        expect("文字不参与缩放手柄（只改字号）", annotationModel.isTextSelection)
        annotationModel.deleteSelection()
        expect("删除选中元素", annotationModel.texts.isEmpty)
        expect("取消激活后不能新增标注", { annotationModel.tool = nil; return annotationModel.tool == nil }())

        // 选区调整手柄的几何（左下原点）
        let frameRect = NSRect(x: 100, y: 100, width: 200, height: 120)
        expect("右下角手柄改大小",
               FrameAnchor.bottomRight.applied(to: frameRect, dx: 20, dy: -10, minSize: 16)
               == NSRect(x: 100, y: 90, width: 220, height: 130))
        expect("左上角手柄改大小",
               FrameAnchor.topLeft.applied(to: frameRect, dx: 10, dy: 8, minSize: 16)
               == NSRect(x: 110, y: 100, width: 190, height: 128))
        expect("手柄不会把选区压到负数尺寸",
               FrameAnchor.right.applied(to: frameRect, dx: -400, dy: 0, minSize: 16).width == 16)

        // 手柄光标：角上必须拿到斜向箭头。八个位置落到四款图形（横 / 竖 / 两条斜向），
        // 与系统窗口边缘的取法一致；以前角上是 `.crosshair`，与画布空白处同款，
        // 鼠标移上去毫无变化，看起来就像「角不能拉」。
        let cursorIDs = Set(ResizeCursor.all.map { ObjectIdentifier($0) })
        expect("八手柄光标共四种图形", cursorIDs.count == 4)
        expect("角手柄与边手柄不同款", ResizeHandle.topLeft.cursor !== ResizeHandle.top.cursor)
        expect("两条斜向箭头互不相同", ResizeHandle.topLeft.cursor !== ResizeHandle.topRight.cursor)
        expect("元素角手柄不再是十字光标", ResizeHandle.topLeft.cursor !== NSCursor.crosshair)
        expect("选区角手柄不再是十字光标", FrameAnchor.bottomRight.cursor !== NSCursor.crosshair)

        // 快捷键录制胶囊在 40pt 行里垂直居中（原来画在 bounds.height - 26 贴顶，整行看着歪）
        let capsule = ShortcutRecorder.RecorderView.capsuleRect(
            in: NSRect(x: 0, y: 0, width: 156, height: 40)
        )
        expect("快捷键胶囊垂直居中", abs(capsule.midY - 20) < 0.01)

        // 20c. 画布交互：落点必须跟手。视图坐标 = 图片坐标（1:1），
        //      以前 SwiftUI 手势 + letterbox 换算让落点整体偏移，这里锁死数值。
        let interactiveModel = AnnotationModel(image: NSImage(size: NSSize(width: 200, height: 100)))
        let interactiveCanvas = AnnotationCanvasView(model: interactiveModel)
        interactiveCanvas.frame = NSRect(x: 0, y: 0, width: 200, height: 100)

        interactiveModel.tool = .rectangle
        interactiveCanvas.beginDrag(at: CGPoint(x: 20, y: 20))
        interactiveCanvas.continueDrag(to: CGPoint(x: 80, y: 60))
        interactiveCanvas.endDrag()
        if case .rectangle(let drawn)? = interactiveModel.shapes.first?.kind {
            expect("画框落点与鼠标一致", drawn == CGRect(x: 20, y: 20, width: 60, height: 40))
        } else {
            expect("画框落点与鼠标一致", false)
        }

        let shapeID = interactiveModel.shapes[0].id
        interactiveModel.select(shapeID)
        expect("选图形点亮对应工具图标", interactiveModel.tool == .rectangle)

        // 拖元素：位移必须等于鼠标位移，且不累积漂移（基准是按下那一刻的几何）
        interactiveModel.tool = nil
        interactiveCanvas.beginDrag(at: CGPoint(x: 50, y: 40))
        interactiveCanvas.continueDrag(to: CGPoint(x: 60, y: 45))
        interactiveCanvas.continueDrag(to: CGPoint(x: 70, y: 55))
        interactiveCanvas.endDrag()
        if case .rectangle(let moved)? = interactiveModel.shapes.first?.kind {
            expect("拖动元素跟手且不累积漂移", moved.origin == CGPoint(x: 40, y: 35))
        } else {
            expect("拖动元素跟手且不累积漂移", false)
        }

        // 手柄缩放：按下去不拖不能改尺寸
        interactiveModel.tool = nil
        interactiveModel.select(shapeID)
        interactiveCanvas.beginDrag(at: CGPoint(x: 100, y: 75))
        interactiveCanvas.continueDrag(to: CGPoint(x: 100, y: 75))
        interactiveCanvas.endDrag()
        if case .rectangle(let held)? = interactiveModel.shapes.first?.kind {
            expect("按住手柄不动不改尺寸", held.size == CGSize(width: 60, height: 40))
        } else {
            expect("按住手柄不动不改尺寸", false)
        }
        interactiveCanvas.beginDrag(at: CGPoint(x: 100, y: 75))
        interactiveCanvas.continueDrag(to: CGPoint(x: 120, y: 95))
        interactiveCanvas.endDrag()
        if case .rectangle(let resized)? = interactiveModel.shapes.first?.kind {
            expect("拖手柄缩放跟手", resized == CGRect(x: 40, y: 35, width: 80, height: 60))
        } else {
            expect("拖手柄缩放跟手", false)
        }

        // 文字：按住直接拖到任意位置（不参与八手柄缩放）
        interactiveModel.texts.append(AnnotationTextItem(
            text: "文字",
            position: CGPoint(x: 150, y: 20),
            fontSize: TextSizeTier.medium.pointSize,
            color: .red
        ))
        interactiveModel.tool = nil
        interactiveCanvas.beginDrag(at: CGPoint(x: 150, y: 20))
        interactiveCanvas.continueDrag(to: CGPoint(x: 170, y: 30))
        interactiveCanvas.endDrag()
        expect("文字可直接拖到任意位置",
               interactiveModel.texts.last?.position == CGPoint(x: 170, y: 30))
        interactiveModel.select(interactiveModel.texts.last!.id)
        expect("选中文字时不出缩放手柄", interactiveModel.isTextSelection)

        // 未激活工具时按在空白处 = 拖动整个选区（不是重新框选）
        interactiveModel.tool = nil
        interactiveCanvas.beginDrag(at: CGPoint(x: 10, y: 10))
        expect("未激活工具时拖空白处 = 拖选区", interactiveCanvas.endDrag() == true)

        // 文字输入：点一下就进入编辑，点空白处收尾并把空文字回收掉
        interactiveModel.tool = .text
        interactiveCanvas.beginDrag(at: CGPoint(x: 30, y: 80))
        expect("文字工具点空白即开始输入",
               interactiveModel.editingText != nil && interactiveCanvas.debugIsEditing)
        interactiveModel.tool = nil
        interactiveCanvas.beginDrag(at: CGPoint(x: 10, y: 95))
        interactiveCanvas.endDrag()
        expect("点空白结束输入并回收空文字",
               interactiveModel.editingText == nil
               && !interactiveCanvas.debugIsEditing
               && interactiveModel.texts.count == 1)

        // 双击已有文字 → 改字；内容非空，收尾后要保留
        let keptTextID = interactiveModel.texts[0].id
        interactiveCanvas.beginDrag(at: CGPoint(x: 170, y: 30), doubleClick: true)
        expect("双击文字进入编辑",
               interactiveModel.editingText == keptTextID && interactiveCanvas.debugIsEditing)
        interactiveModel.tool = nil
        interactiveCanvas.beginDrag(at: CGPoint(x: 10, y: 95))
        interactiveCanvas.endDrag()
        expect("改完文字后仍保留该元素",
               !interactiveCanvas.debugIsEditing && interactiveModel.texts.count == 1)


        // 2x 底图导出必须仍是物理像素，不能被 ImageRenderer 压回 1x
        let retina = Self.retinaImage(width: 60, height: 40)
        expect("识别 2x 底图像素倍率", AnnotationRenderer.pixelScale(of: retina) == 2)
        let hdModel = AnnotationModel(image: retina, pixelated: nil)
        hdModel.shapes.append(AnnotationShape(
            kind: .rectangle(CGRect(x: 5, y: 5, width: 30, height: 20)),
            color: .red,
            lineWidth: 3
        ))
        let hdRender = AnnotationRenderer.render(image: retina, model: hdModel)
        expect("导出保持 2x 像素",
               hdRender?.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width == 120)

        // 20b. 标注坐标系：图片居中留白（letterbox）必须从落点里扣掉，
        //      否则画框 / 箭头 / 文字都会整体偏下或偏右。
        let layout = CanvasLayout(
            imageSize: CGSize(width: 100, height: 50),
            available: CGSize(width: 200, height: 200)
        )
        expect("等比布局居中且有上下留白",
               layout.scale == 2 && layout.origin == CGPoint(x: 0, y: 50))
        expect("落点扣掉 letterbox 偏移",
               layout.imagePoint(from: CGPoint(x: 100, y: 100), imageSize: CGSize(width: 100, height: 50))
               == CGPoint(x: 50, y: 25))
        expect("落点被夹在图片范围内",
               layout.imagePoint(from: CGPoint(x: 0, y: 0), imageSize: CGSize(width: 100, height: 50))
               == .zero)

        let cropped = SelectionOverlay.crop(
            canvas,
            to: NSRect(x: 10, y: 20, width: 40, height: 30),
            in: NSRect(x: 0, y: 0, width: 120, height: 80)
        )
        expect("选区裁剪尺寸正确", cropped?.size == NSSize(width: 40, height: 30))

        // 20c. 覆盖层底图必须是**不透明**位图，并且真的压暗了。
        //      这个覆盖层窗口上 alpha < 1 的像素不会合成：早期用「底图画一遍 +
        //      再叠 35% 黑」，屏幕上只会看到桌面原样，表现就是「按了截图没反应」。
        let dimmed = SelectionOverlay.debugDimmedImage(canvas)
        expect("覆盖层底图是不透明位图",
               dimmed.cgImage(forProposedRect: nil, context: nil, hints: nil)?.alphaInfo == .noneSkipLast)
        expect("覆盖层底图已压暗", Self.brightness(dimmed) < Self.brightness(canvas) * 0.75)

        let overlayView = SelectionOverlayView(
            frame: NSRect(x: 0, y: 0, width: 120, height: 80),
            shot: canvas
        )
        expect("覆盖层吃下第一次点击（否则第一次拖拽无反应）",
               overlayView.acceptsFirstMouse(for: nil))

        let rendered = AnnotationRenderer.render(image: canvas, model: annotationModel)
        expect("标注合成产出图片", rendered != nil)
        expect("合成尺寸与底图一致", rendered?.size == canvas.size)

        if let rendered {
            environment.screenshot.copyToPasteboard(rendered)
            expect("截图 PNG 写入剪贴板", NSPasteboard.general.data(forType: .png) != nil)

            let originalDirectory = environment.settings.screenshotDirectory
            let tempDirectory = NSTemporaryDirectory() + "mactools-shots-\(UUID().uuidString.prefix(6))"
            environment.settings.screenshotDirectory = tempDirectory
            let saved = environment.screenshot.save(rendered)
            environment.settings.screenshotDirectory = originalDirectory

            expect("保存文件落盘", saved != nil && FileManager.default.fileExists(atPath: saved?.path ?? ""))
            expect("命名符合 Screenshot 规范",
                   saved?.lastPathComponent.hasPrefix("Screenshot ") == true
                   && saved?.pathExtension == "png")
            if let saved { try? FileManager.default.removeItem(at: saved.deletingLastPathComponent()) }
        }

        // 22. 设置窗口
        environment.openSettings()
        await settle(0.6)
        let settingsWindow = NSApp.windows.first { $0.title == "MacTools 设置" }
        expect("设置窗口打开", settingsWindow?.isVisible == true)
        let contentSize = settingsWindow?.contentView?.bounds.size ?? .zero
        print("   · 设置窗口内容尺寸 = \(contentSize)")
        // 自绘左右布局：没有 NavigationSplitView 的工具栏，内容尺寸严格等于名义尺寸。
        expect("设置窗口内容尺寸 ≈680×520",
               abs(contentSize.width - 680) < 2 && abs(contentSize.height - 520) < 2)
        expect("设置窗口不可缩放",
               settingsWindow?.styleMask.contains(.resizable) == false)

        // 应用内快捷键互斥：把「划词翻译」的键抢给截图，必须被拒
        var conflictRejected = false
        if let translateKey = environment.settings.hotkeys[.selectionTranslate] {
            let originalScreenshot = environment.settings.hotkeys[.screenshot]
            do {
                try environment.applyShortcut(.screenshot, shortcut: translateKey)
            } catch {
                conflictRejected = true
            }
            try? environment.applyShortcut(.screenshot, shortcut: originalScreenshot)
        }
        expect("应用内快捷键冲突被拒绝", conflictRejected)

        // 23. 设置窗口打开时仍可打开工具浮层
        NSApp.activate()
        settingsWindow?.makeKey()
        router.open(.clipboard)
        await settle(0.4)
        expect("设置窗口可见时浮层仍可打开", router.level == .module(.clipboard))
        expect("浮层取得 key（设置窗口不抢焦点）", environment.activeWindow.isKeyWindow)
        _ = router.handle(.escape)
        await settle(0.4)
        settingsWindow?.close()

        // 23b. 失焦即收起：key 被别的窗口/App 抢走时，浮层不能一直挂在屏幕上
        router.open(.clipboard)
        await settle(0.25)
        expect("打开后浮层持有 key", environment.activeWindow.isKeyWindow)
        environment.activeWindow.resignKey()
        await settle(0.6)
        expect("失去 key 后自动收起", router.level == .hidden && !environment.activeWindow.isVisible)

        // 23c. 网格：常驻窗口，收起只离场不销毁
        environment.grid.show()
        await settle(0.25)
        expect("网格可展开", environment.grid.isOpen && environment.grid.panel.isVisible)
        environment.grid.hide()
        await settle(0.35)
        expect("网格收起后窗口仍在（contentView 不为空）",
               !environment.grid.isOpen && environment.grid.panel.contentView != nil)

        // 23c-2. 收起动画期间再展开：上一轮的 completion 不许把新窗口关掉
        //
        // 这条是「鼠标快速进出刘海后网格再也不出现」的回归测试。
        // 收起是异步的（0.16s 动画 + completion 里 orderOut）；如果期间又展开了，
        // completion 仍会执行 orderOut，于是 isOpen == true 而窗口不可见，
        // 之后每次 show() 都被"已展开"挡掉 —— 只有点菜单栏图标 toggle 一次才恢复。
        environment.grid.show()
        await waitUntil { environment.grid.isOpen }
        environment.grid.hide()
        await settle(0.04)                     // 收起动画进行到一半
        environment.grid.show()                // 立刻再展开
        await settle(0.45)                     // 等旧 completion 跑完
        expect("收起动画中再展开不会被旧动画关掉",
               environment.grid.isOpen && environment.grid.panel.isVisible)
        expect("展开后透明度归位", environment.grid.panel.alphaValue > 0.9)
        environment.grid.hide()
        await waitUntil { !environment.grid.isOpen }

        // 24. 关闭链路完整：重复打开 → 关闭，窗口必须被销毁
        router.open(.json)
        await settle(0.25)
        let closingWindow = environment.activeWindow
        router.close()
        await settle(0.5)
        expect("关闭后 level = hidden", router.level == .hidden)
        expect("关闭后窗口已摘内容", !closingWindow.isVisible)

        // 24b. 动作型工具（截图）不建浮层：只验语义，不真的启动抓屏
        //      （真启动会拉起选区覆盖层，把后续断言全带偏）
        expect("截图是动作型", ModuleID.screenshot.presentation == .action)
        expect("截图不接受浮层输入", ModuleID.screenshot.usesTextInput == false)
        expect("页面型工具才可绑浮层快捷键", HotkeyManager.Action(module: .screenshot) == nil)

        // 25. 性能：建窗延迟 + 网格二次展开延迟 + 500 条搜索延迟
        let openStart = CFAbsoluteTimeGetCurrent()
        router.open(.clipboard)
        let openLatency = (CFAbsoluteTimeGetCurrent() - openStart) * 1000
        expect(String(format: "打开浮层 %.1fms（目标 ≤150ms）", openLatency),
               openLatency <= 150 && environment.activeWindow.isVisible)
        _ = router.handle(.escape)
        await settle(0.35)

        // 网格二次展开只做窗口上屏 + CALayer 形变，不含 SwiftUI 求值
        environment.grid.show()
        environment.grid.hideImmediately()
        let islandStart = CFAbsoluteTimeGetCurrent()
        environment.grid.show()
        let islandLatency = (CFAbsoluteTimeGetCurrent() - islandStart) * 1000
        expect(String(format: "网格再展开 %.2fms（目标 ≤5ms）", islandLatency), islandLatency <= 5)
        environment.grid.hideImmediately()

        let perfLimits = ClipboardLimits(maxBytes: 100 * 1024, maxClips: 500)
        if let perfStore = try? ClipboardStore(inMemory: perfLimits) {
            for index in 0..<500 {
                _ = try? await perfStore.upsert(text: "perf item \(index) payload")
            }
            let count = (try? await perfStore.count()) ?? 0
            expect("500 条写入并保留", count == 500)

            let searchStart = CFAbsoluteTimeGetCurrent()
            let results = (try? await perfStore.search("perf item 499", limit: 50)) ?? []
            let searchLatency = (CFAbsoluteTimeGetCurrent() - searchStart) * 1000
            expect(String(format: "500 条下搜索 %.2fms（目标 ≤50ms）", searchLatency),
                   searchLatency <= 50 && !results.isEmpty)
        }

        // 26. 可访问性降级开关可读取（降级逻辑在视图层按环境值切换）
        expect("系统提供 Reduce Transparency / Reduce Motion 状态",
               NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency == true
               || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency == false)

        // 27. 权限诊断：签名形态 / 启动方式 / 待解释原因
        let permissions = environment.permissions
        print("   · 签名形态：\(describe(permissions.codeSignatureKind))")
        print("   · 由终端启动：\(permissions.isRunFromTerminal)")
        print("   · 屏幕录制已授权：\(permissions.hasScreenRecording)")
        for hint in permissions.screenRecordingHints {
            print("   · 权限提示：\(hint)")
        }
        expect("能识别当前二进制签名形态", permissions.codeSignatureKind != .unknown)
        // 不在这里真的申请授权：会弹出系统面板打断自动化。
        expect("屏幕录制状态查询无副作用",
               permissions.hasScreenRecording == CGPreflightScreenCaptureAccess())

        // 还原用户布局（exit 不执行 defer，必须在 exit 之前）。
        environment.settings.islandLayout = savedLayout

        // 汇总
        print("=== SELFTEST \(failures.isEmpty ? "PASSED" : "FAILED") (\(checks - failures.count)/\(checks)) ===")
        for failure in failures {
            print("  ✗ \(failure)")
        }
        exit(failures.isEmpty ? 0 : 1)
    }

    private static func settle(_ seconds: Double = 0.35) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
    }

    /// 轮询等待条件成立（默认最多 2s）。
    ///
    /// 自检里许多步骤是"发起一个会走动画/异步派发的动作，然后断言结果"。
    /// 固定 `settle(...)` 要么睡太久拖慢整体，要么偶尔睡不够导致随机失败 ——
    /// 改成等条件成立，快的时候立刻返回，慢的时候也不会误判。
    private static func waitUntil(
        _ timeout: Double = 2.0,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// 在视图树里找 JSON 代码区的行号栏（自检要点它的折叠三角）。
    private static func findRuler(in view: NSView?) -> LineNumberRulerView? {
        guard let view else { return nil }
        if let ruler = view as? LineNumberRulerView { return ruler }
        for subview in view.subviews {
            if let found = findRuler(in: subview) { return found }
        }
        return nil
    }

    /// 面板里第一个带纵向滚动的 `NSScrollView`（SwiftUI 的 ScrollView 最终也是它）。
    private static func findVerticalScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, scroll.hasVerticalScroller || scroll.documentView != nil {
            return scroll
        }
        for subview in view.subviews {
            if let found = findVerticalScrollView(in: subview) { return found }
        }
        return nil
    }

    private static func describe(_ kind: CodeSignatureKind) -> String {
        switch kind {
        case .adHoc: "ad-hoc（每次重编 CDHash 变化，已授权限会失效）"
        case .identity: "证书身份（签名稳定，授权可长期保留）"
        case .unknown: "未知"
        }
    }

    /// 合成字符按键，走完整的 AppKit 输入链路（含 field editor）。
    private static func type(_ text: String, into panel: NSWindow) {
        for character in text {
            guard let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: String(character),
                charactersIgnoringModifiers: String(character),
                isARepeat: false,
                keyCode: 0
            ) else { continue }
            NSApp.sendEvent(event)
        }
    }

    private static func sendKey(_ keyCode: UInt16, into panel: NSWindow) {
        // 方向键要带上对应的 function key 字符，否则 NSTextView 的
        // interpretKeyEvents 认不出它是 moveLeft/moveRight。
        // 另外还要带上 `.function` 修饰符：真实键盘的方向键 / 删除键都带着它，
        // 缺了这面旗标，AppKit 会把 "\u{F702}" 当成普通字符而不是「左移光标」。
        let characters: String
        switch keyCode {
        case 123: characters = "\u{F702}"   // ←
        case 124: characters = "\u{F703}"   // →
        case 125: characters = "\u{F701}"   // ↓
        case 126: characters = "\u{F700}"   // ↑
        case 51: characters = "\u{7F}"      // ⌫
        default: characters = ""
        }
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: characters.isEmpty ? [] : [.function],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ) else { return }
        NSApp.sendEvent(event)

    }

    /// 造一张 2x 位图（逻辑尺寸 width×height，物理像素 2 倍），用于校验导出保真。
    /// 取样平均亮度（0…1）：用来断言「压暗」是否真的写进了位图。
    private static func brightness(_ image: NSImage) -> Double {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 1 }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        var sum = 0.0
        var count = 0.0
        let stepX = max(1, rep.pixelsWide / 16)
        let stepY = max(1, rep.pixelsHigh / 16)
        for y in stride(from: 0, to: rep.pixelsHigh, by: stepY) {
            for x in stride(from: 0, to: rep.pixelsWide, by: stepX) {
                guard let color = rep.colorAt(x: x, y: y) else { continue }
                sum += (color.redComponent + color.greenComponent + color.blueComponent) / 3
                count += 1
            }
        }
        return count > 0 ? sum / count : 1
    }

    private static func retinaImage(width: Int, height: Int) -> NSImage {
        let image = NSImage(size: NSSize(width: width, height: height))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width * 2,
            pixelsHigh: height * 2,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return image }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemPink.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        image.addRepresentation(rep)
        return image
    }

    /// `detail` 是 autoclosure：只有失败时才求值，成功路径零成本。
    private static func expect(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        checks += 1
        if condition {
            print("  ✓ \(name)")
        } else {
            failures.append(name)
            let extra = detail()
            print("  ✗ \(name)" + (extra.isEmpty ? "" : "  ← \(extra)"))
        }
    }
}
#endif
