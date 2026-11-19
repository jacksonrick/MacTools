import Foundation
import Observation

/// 菜单栏图标样式。
///
/// 五档里有三档直接用**工具自己的符号**（剪贴板 / 截图 / 计算器）——
/// 菜单栏那一格只有 16pt 宽，抽象图标（魔杖、圆点）辨识度低，
/// 而工具图标一眼就能和「这个 App 是干什么的」对上。
enum MenuBarIconMode: String, Codable, CaseIterable, Sendable {
    case symbol
    case dot
    case clipboard
    case camera
    case calculator

    /// SF Symbol 名。
    var symbolName: String {
        switch self {
        case .symbol: "wand.and.stars"
        case .dot: "circle.fill"
        case .clipboard: "doc.on.clipboard"
        case .camera: "camera.viewfinder"
        case .calculator: "equal.square"
        }
    }

    /// 设置页里的名字。
    var title: String {
        switch self {
        case .symbol: "魔杖"
        case .dot: "圆点"
        case .clipboard: "剪贴板"
        case .camera: "截图"
        case .calculator: "计算器"
        }
    }
}

/// 唯一状态源：所有设置即时生效、无保存按钮。
/// 全部落在 `settings.sqlite` 的 `kv` 表（与剪贴板同库，不再使用 UserDefaults）。
@Observable
@MainActor
final class SettingsStore {

    enum Key {
        static let maxClips = "clip.maxClips"
        static let displayCount = "clip.displayCount"
        static let maxClipBytes = "clip.maxClipBytes"
        static let hotkeys = "hud.hotkeys"
        /// 旧版的工具条顺序，仅用于把老用户的排列迁移到网格布局。
        static let moduleOrder = "hud.moduleOrder"
        static let launchAtLogin = "general.launchAtLogin"
        static let menuBarIcon = "general.menuBarIcon"
        static let engine = "translation.engine"
        static let targetLanguage = "translation.targetLanguage"
        static let providerTTS = "translation.providerTTS"
        static let screenshotDir = "screenshot.directory"
        static let islandLayout = "island.layout"
        /// 布局"尺寸改版"的版本号。格子尺寸变了，旧落位就必须上提一次（见 `loadIslandLayout`）。
        static let islandLayoutVersion = "island.layoutVersion"
        static let islandHoverEnabled = "island.hoverEnabled"
        static let islandHoverDelay = "island.hoverDelay"
        static let islandDisableFullScreen = "island.disableFullScreen"
        static let islandMonitorInterval = "island.monitorInterval"
        static let quickApps = "quickApps.items"
        static let islandMigrated = "meta.islandMigratedV2"
        // 天气（和风）
        static let weatherAPIHost = "weather.apiHost"
        static let weatherAPIKey = "weather.apiKey"
        static let weatherCity = "weather.city"
        /// 城市名解析出来的 LocationID 与展示名，都是缓存：解析一次能用很久。
        static let weatherResolvedID = "weather.resolvedID"
        static let weatherResolvedLabel = "weather.resolvedLabel"
        /// GeoAPI 返回的**纯城市名**（"上海"，不含省份）。网格右下角只放得下这个，
        /// 带省份的 `resolvedLabel` 是给设置页看的。
        static let weatherResolvedName = "weather.resolvedName"
        static let weatherResolvedCity = "weather.resolvedCity"
        /// 最后一次成功的天气快照（冷启动先显示它，避免一上来是 "—°"）。
        static let weatherSnapshot = "weather.snapshot"
        // SSH
        static let sshFontSize = "ssh.fontSize"
        static let sshScrollback = "ssh.scrollback"
        static let sshAutoAcceptHostKey = "ssh.autoAcceptHostKey"
    }

    /// 剪贴板上限：最多 500 条、单条最多 256 KB。
    ///
    /// 500 条 × 256 KB 是这两个滑杆的物理边界：再往上滑，库文件的体积和
    /// 全量 FTS 索引的写入开销都不划算（而且历史本来就是"最近用过的东西"，
    /// 翻到第 500 条以外的概率极低）。
    static let defaultsRange = (
        maxClips: 100...500,
        displayCount: 10...100,
        maxClipBytes: 8 * 1024...(256 * 1024)
    )

    /// 条数滑杆的步长（100–500 之间分 9 档，太少会跳得难受）。
    static let maxClipsStep = 50
    /// 单条字节滑杆的步长。4 KB 一档：上限 256 KB 和默认的 100 KB 都正好落在档位上
    /// （10 KB 的步长到不了 256，8 KB 的步长又踩不到 100）。
    static let maxClipBytesStep = 4 * 1024

    /// 功能在网格里的默认顺序（= 声明顺序）。
    static var defaultOrder: [ModuleID] { ModuleID.allCases }

    /// 悬停触发延迟档位（秒）。0 = 进岛即展开。
    /// 触发区已经收到岛体本身（见 `IslandGeometry.triggerRect`），"路过"这件事由
    /// "有没有进岛"来挡，所以默认 0；其余档位留给"拖动经过顶部时不想被弹"的场景。
    static let hoverDelayOptions: [Double] = [0, 0.10, 0.15, 0.20, 0.25, 0.30, 0.40, 0.50]

    /// 系统监控刷新间隔（秒）。1–5 秒、整秒：再短就是每秒一次 mach 调用（岛还开着时
    /// 每秒唤醒一次 CPU 采样没必要），再长数字就成了"历史值"。
    static let monitorIntervalRange: ClosedRange<Double> = 1...5
    static let defaultMonitorInterval: Double = 2

    /// SSH 终端字号档位。等宽系统字体在这些档位上都对得上像素网格。
    static let sshFontSizeOptions: [Double] = [10, 11, 11.5, 12, 12.5, 13, 14, 15, 16, 18]
    static let defaultSSHFontSize: Double = 12.5
    /// SSH 滚回行数档位。
    static let sshScrollbackOptions: [Int] = [500, 2000, 5000, 10000]
    static let defaultSSHScrollback: Int = 2000
    /// 首次连接要不要自动接受主机指纹（等价 `StrictHostKeyChecking=accept-new`）。
    ///
    /// 默认**开**：不开的话，第一次连一台新机器必须在终端里手打 `yes`，
    /// 而且接下来那次密码也只能手输（askpass 会把 yes/no 也当成密码回答，
    /// 见 `SSHTerminalProcess.shouldUseAskpass`）—— 一次连接要手动两遍，
    /// 这是用户明确要求去掉的重复操作。
    ///
    /// 打开后的行为仍然**不是** `StrictHostKeyChecking=no`：指纹**变了**（换机器、
    /// 或者中间人）照样拒绝并报错，`known_hosts` 里已有的记录依然严格比对。
    /// 只有"这台主机完全没有记录"这一种情况才自动放行，并写进 known_hosts。
    static let defaultSSHAutoAcceptHostKey = true

    /// 和风天气默认 API 地址。
    ///
    /// 2025 年之后注册的账号都改成了账号专属 Host（`xxx.re.qweatherapi.com`），
    /// 这个公共域名只对老账号有效 —— 所以它是**默认值**而不是写死的地址，
    /// 设置页里可以改。填错时 `403` 会明确提示"Host 与 Key 不匹配"。
    /// `nonisolated`：网络层（非主线程）也要读它拼地址。
    nonisolated static let defaultWeatherHost = "devapi.qweather.com"

    static let defaultShortcuts: [HotkeyManager.Action: HotkeyManager.Shortcut] = [
        .screenshot: .init(keyCode: 21, modifiers: HotkeyManager.carbonOption | HotkeyManager.carbonShift),   // ⌥⇧4
        .selectionTranslate: .init(keyCode: 17, modifiers: HotkeyManager.carbonOption), // ⌥T
        .ssh: .init(keyCode: 1, modifiers: HotkeyManager.carbonOption),                  // ⌥S
    ]

    @ObservationIgnored private let database: AppDatabase

    /// 剪贴板存储上限下调后立即触发淘汰。
    @ObservationIgnored var onMaxClipsReduced: ((Int) -> Void)?
    /// 单条最大字节变化（不回溯删除已有数据）。
    @ObservationIgnored var onMaxClipBytesChanged: ((Int) -> Void)?
    /// 网格布局变化（行数可能变了，窗口高度要跟着调）。
    @ObservationIgnored var onIslandLayoutChanged: ((Int) -> Void)?
    /// 菜单栏图标样式变化：`NSStatusItem` 不会自己重读设置，必须显式刷新。
    @ObservationIgnored var onMenuBarIconChanged: (() -> Void)?
    /// 天气配置（地址 / 密钥 / 城市）变化：清冷却，网格开着就重拉一次。
    @ObservationIgnored var onWeatherConfigChanged: (() -> Void)?

    var maxClips: Int {
        didSet {
            persist(Key.maxClips) { [database, maxClips] in database.setInt(maxClips, forKey: Key.maxClips) }
            // 回调必须立即：下调上限要马上触发淘汰，攒着写会让用户看到「条数没少」。
            onMaxClipsReduced?(maxClips)
        }
    }

    var displayCount: Int {
        didSet {
            persist(Key.displayCount) { [database, displayCount] in
                database.setInt(displayCount, forKey: Key.displayCount)
            }
        }
    }

    var maxClipBytes: Int {
        didSet {
            persist(Key.maxClipBytes) { [database, maxClipBytes] in
                database.setInt(maxClipBytes, forKey: Key.maxClipBytes)
            }
            onMaxClipBytesChanged?(maxClipBytes)
        }
    }

    // MARK: - 灵动岛

    /// 网格布局。尺寸由 `ModuleID.gridSpan` 决定，这里只存落位。
    var islandLayout: IslandLayout {
        didSet {
            saveIslandLayout()
            onIslandLayoutChanged?(islandLayout.rowCount)
        }
    }

    /// 鼠标移到刘海附近是否展开网格。
    var islandHoverEnabled: Bool {
        didSet {
            persist(Key.islandHoverEnabled) { [database, islandHoverEnabled] in
                database.setBool(islandHoverEnabled, forKey: Key.islandHoverEnabled)
            }
        }
    }

    /// 悬停停留多久才展开（见 `hoverDelayOptions`）。
    var islandHoverDelay: Double {
        didSet {
            persist(Key.islandHoverDelay) { [database, islandHoverDelay] in
                database.setDouble(islandHoverDelay, forKey: Key.islandHoverDelay)
            }
        }
    }

    /// 全屏应用里禁用悬停：看视频时鼠标扫过顶部不该弹东西。
    var islandDisableInFullScreen: Bool {
        didSet {
            persist(Key.islandDisableFullScreen) { [database, islandDisableInFullScreen] in
                database.setBool(islandDisableInFullScreen, forKey: Key.islandDisableFullScreen)
            }
        }
    }

    /// 系统监控的刷新间隔（秒，1–5），只在网格展开时生效。
    var islandMonitorInterval: Double {
        didSet {
            persist(Key.islandMonitorInterval) { [database, islandMonitorInterval] in
                database.setDouble(islandMonitorInterval, forKey: Key.islandMonitorInterval)
            }
        }
    }

    /// 快捷应用的 .app 路径，顺序即九宫格顺序。
    var quickApps: [String] {
        didSet { saveQuickApps() }
    }

    // MARK: - SSH

    /// 终端字号。10–18pt，0.5 一档：等宽字体每档 1px 差，再细就滑不准。
    var sshFontSize: Double {
        didSet {
            persist(Key.sshFontSize) { [database, sshFontSize] in
                database.setDouble(sshFontSize, forKey: Key.sshFontSize)
            }
        }
    }

    /// 终端滚回行数。档位见 `sshScrollbackOptions`：
    /// 行数越多，SwiftTerm 那边一次性分配的环形缓冲越大（每行约 2KB），
    /// 10000 行 ≈ 20MB —— 所以给上限，不开放无限。
    var sshScrollback: Int {
        didSet {
            persist(Key.sshScrollback) { [database, sshScrollback] in
                database.setInt(sshScrollback, forKey: Key.sshScrollback)
            }
        }
    }

    /// 首次连接自动接受主机指纹。见 `defaultSSHAutoAcceptHostKey`。
    var sshAutoAcceptHostKey: Bool {
        didSet {
            persist(Key.sshAutoAcceptHostKey) { [database, sshAutoAcceptHostKey] in
                database.setBool(sshAutoAcceptHostKey, forKey: Key.sshAutoAcceptHostKey)
            }
        }
    }

    // MARK: - 天气（和风）

    /// 和风 API 地址。默认 `devapi.qweather.com`，新账号要换成控制台给的专属 Host。
    var weatherAPIHost: String {
        didSet {
            persist(Key.weatherAPIHost) { [database, weatherAPIHost] in
                database.setString(weatherAPIHost, forKey: Key.weatherAPIHost)
            }
            onWeatherConfigChanged?()
        }
    }

    /// 和风 API Key。
    var weatherAPIKey: String {
        didSet {
            persist(Key.weatherAPIKey) { [database, weatherAPIKey] in
                database.setString(weatherAPIKey, forKey: Key.weatherAPIKey)
            }
            onWeatherConfigChanged?()
        }
    }

    /// 用户填的城市名（"北京"），也可以直接填 LocationID（"101010100"）。
    var weatherCity: String {
        didSet {
            persist(Key.weatherCity) { [database, weatherCity] in
                database.setString(weatherCity, forKey: Key.weatherCity)
            }
            onWeatherConfigChanged?()
        }
    }

    /// 城市名解析出来的 LocationID。由 `WeatherStore` 写，不触发配置回调
    /// （否则解析本身又会被当成"用户改了配置"，来回打转）。
    var weatherResolvedID: String {
        didSet {
            persist(Key.weatherResolvedID) { [database, weatherResolvedID] in
                database.setString(weatherResolvedID, forKey: Key.weatherResolvedID)
            }
        }
    }

    var weatherResolvedLabel: String {
        didSet {
            persist(Key.weatherResolvedLabel) { [database, weatherResolvedLabel] in
                database.setString(weatherResolvedLabel, forKey: Key.weatherResolvedLabel)
            }
        }
    }

    /// 接口返回的城市名（"上海"）。网格右下角拿它跟更新时间拼成 "上海 · 22:13"。
    var weatherResolvedName: String {
        didSet {
            persist(Key.weatherResolvedName) { [database, weatherResolvedName] in
                database.setString(weatherResolvedName, forKey: Key.weatherResolvedName)
            }
        }
    }

    /// 上一次解析时用的城市名。和 `weatherCity` 不一致就说明换了城市，需要重新解析。
    var weatherResolvedCity: String {
        didSet {
            persist(Key.weatherResolvedCity) { [database, weatherResolvedCity] in
                database.setString(weatherResolvedCity, forKey: Key.weatherResolvedCity)
            }
        }
    }

    var hotkeys: [HotkeyManager.Action: HotkeyManager.Shortcut] {
        didSet { saveHotkeys() }
    }

    var launchAtLogin: Bool {
        didSet {
            persist(Key.launchAtLogin) { [database, launchAtLogin] in
                database.setBool(launchAtLogin, forKey: Key.launchAtLogin)
            }
        }
    }

    var menuBarIconMode: MenuBarIconMode {
        didSet {
            persist(Key.menuBarIcon) { [database, menuBarIconMode] in
                database.setString(menuBarIconMode.rawValue, forKey: Key.menuBarIcon)
            }
            onMenuBarIconChanged?()
        }
    }

    var translationEngine: TranslationEngineID {
        didSet {
            persist(Key.engine) { [database, translationEngine] in
                database.setString(translationEngine.rawValue, forKey: Key.engine)
            }
        }
    }

    var targetLanguage: String {
        didSet {
            persist(Key.targetLanguage) { [database, targetLanguage] in
                database.setString(targetLanguage, forKey: Key.targetLanguage)
            }
        }
    }

    var prefersProviderTTS: Bool {
        didSet {
            persist(Key.providerTTS) { [database, prefersProviderTTS] in
                database.setBool(prefersProviderTTS, forKey: Key.providerTTS)
            }
        }
    }

    var screenshotDirectory: String {
        didSet {
            persist(Key.screenshotDir) { [database, screenshotDirectory] in
                database.setString(screenshotDirectory, forKey: Key.screenshotDir)
            }
        }
    }

    init(database: AppDatabase) {
        self.database = database

        // 老存档里可能是 1000 / 5000，一律夹回 500（上面那条一次性迁移已经没用：
        // 现在的默认值就是上限，旧值全部落在界外，`min/max` 会替我们收口）。
        let savedMax = database.int(forKey: Key.maxClips) ?? Self.defaultsRange.maxClips.upperBound
        maxClips = min(max(savedMax, Self.defaultsRange.maxClips.lowerBound), Self.defaultsRange.maxClips.upperBound)

        let savedDisplay = database.int(forKey: Key.displayCount) ?? 50
        displayCount = min(max(savedDisplay, Self.defaultsRange.displayCount.lowerBound), Self.defaultsRange.displayCount.upperBound)

        let savedBytes = database.int(forKey: Key.maxClipBytes) ?? 100 * 1024
        maxClipBytes = min(max(savedBytes, Self.defaultsRange.maxClipBytes.lowerBound), Self.defaultsRange.maxClipBytes.upperBound)

        let legacyOrder = Self.loadModuleOrder(from: database)
        islandLayout = Self.loadIslandLayout(from: database, legacyOrder: legacyOrder)
        hotkeys = Self.loadHotkeys(from: database)

        islandHoverEnabled = database.bool(forKey: Key.islandHoverEnabled) ?? true
        // 旧存档里的 0.16 已经不在档位里 → 落到默认 0（进岛即展开）。
        let savedDelay = database.double(forKey: Key.islandHoverDelay) ?? 0
        islandHoverDelay = Self.hoverDelayOptions.contains(savedDelay) ? savedDelay : 0
        islandDisableInFullScreen = database.bool(forKey: Key.islandDisableFullScreen) ?? true
        // 老存档没有这一项 → 默认 2 秒；越界值（手改过库）夹回 1–5。
        let savedInterval = database.double(forKey: Key.islandMonitorInterval) ?? Self.defaultMonitorInterval
        islandMonitorInterval = min(max(savedInterval.rounded(), Self.monitorIntervalRange.lowerBound),
                                    Self.monitorIntervalRange.upperBound)
        quickApps = Self.loadQuickApps(from: database)

        // 手改过库时落到最近的合法档位，而不是把奇怪的字号直接塞给终端。
        let savedFont = database.double(forKey: Key.sshFontSize) ?? Self.defaultSSHFontSize
        sshFontSize = Self.sshFontSizeOptions.contains(savedFont) ? savedFont : Self.defaultSSHFontSize
        let savedScrollback = database.int(forKey: Key.sshScrollback) ?? Self.defaultSSHScrollback
        sshScrollback = Self.sshScrollbackOptions.contains(savedScrollback)
            ? savedScrollback : Self.defaultSSHScrollback
        sshAutoAcceptHostKey = database.bool(forKey: Key.sshAutoAcceptHostKey)
            ?? Self.defaultSSHAutoAcceptHostKey

        weatherAPIHost = database.string(forKey: Key.weatherAPIHost) ?? Self.defaultWeatherHost
        weatherAPIKey = database.string(forKey: Key.weatherAPIKey) ?? ""
        weatherCity = database.string(forKey: Key.weatherCity) ?? ""
        weatherResolvedID = database.string(forKey: Key.weatherResolvedID) ?? ""
        weatherResolvedLabel = database.string(forKey: Key.weatherResolvedLabel) ?? ""
        weatherResolvedName = database.string(forKey: Key.weatherResolvedName) ?? ""
        weatherResolvedCity = database.string(forKey: Key.weatherResolvedCity) ?? ""

        launchAtLogin = database.bool(forKey: Key.launchAtLogin) ?? false
        menuBarIconMode = MenuBarIconMode(rawValue: database.string(forKey: Key.menuBarIcon) ?? "") ?? .symbol
        translationEngine = TranslationEngineID(rawValue: database.string(forKey: Key.engine) ?? "") ?? .baidu
        targetLanguage = database.string(forKey: Key.targetLanguage) ?? "zh-CHS"
        prefersProviderTTS = database.bool(forKey: Key.providerTTS) ?? true
        screenshotDirectory = database.string(forKey: Key.screenshotDir)
            ?? (NSHomeDirectory() as NSString).appendingPathComponent("Pictures/Screenshots")
    }

    // MARK: - 派生值

    /// 当前布局里的工具顺序（保证非空：数据库被写坏时回落到默认顺序）。
    var orderedModules: [ModuleID] {
        islandLayout.modules.isEmpty ? Self.defaultOrder : islandLayout.modules
    }

    /// 某个工具当前绑定的快捷键（动作型入口直接读 `hotkeys`）。
    func shortcut(for module: ModuleID) -> HotkeyManager.Shortcut? {
        guard let action = HotkeyManager.Action(module: module) else { return nil }
        return hotkeys[action]
    }

    /// 设置刷新间隔（滑杆走这里，值会被夹到 1–5 的整秒）。
    func setIslandMonitorInterval(_ value: Double) {
        islandMonitorInterval = min(max(value.rounded(), Self.monitorIntervalRange.lowerBound),
                                    Self.monitorIntervalRange.upperBound)
    }

    /// 重置网格布局为默认排列。
    func resetIslandLayout() {
        islandLayout = .makeDefault()
    }

    // MARK: - 修正入口（UI 不走 setter 直接赋值，避免越界）

    func setMaxClips(_ value: Int) {
        let clamped = min(max(value, Self.defaultsRange.maxClips.lowerBound), Self.defaultsRange.maxClips.upperBound)
        maxClips = clamped
    }

    func setDisplayCount(_ value: Int) {
        let upper = min(Self.defaultsRange.displayCount.upperBound, maxClips)
        displayCount = min(max(value, Self.defaultsRange.displayCount.lowerBound), upper)
    }

    func setMaxClipBytes(_ value: Int) {
        let step = Self.maxClipBytesStep
        let lower = Self.defaultsRange.maxClipBytes.lowerBound
        let upper = Self.defaultsRange.maxClipBytes.upperBound
        // 先夹再取整：取整会往下抹一档，不夹的话 3 MB 会抹成 3 MB（没变），
        // 夹过之后最多只差半个步长，末位永远能落到 256 KB。
        let clamped = min(max(value, lower), upper)
        let snapped = clamped == upper ? upper : (clamped / step) * step
        maxClipBytes = min(max(snapped, lower), upper)
    }

    // MARK: - 持久化

    /// 待落库的写入，按 key 合并。
    @ObservationIgnored private var pendingWrites: [String: @MainActor () -> Void] = [:]
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    /// 静默多久后统一提交。
    @ObservationIgnored private static let persistDelay = 200

    /// 合并短时间内的重复写入。
    ///
    /// 设置页三个滑杆都是**连续**回调（拖一次能产生几十上百次 didSet），
    /// 而 `AppDatabase` 的 `setInt` / `setString` 是**同步**提交：一次调用就是一整个
    /// WAL 事务，直接跑在主线程上。拖动时的观感是每帧卡一下、磁盘被反复刷。
    /// 这里按 key 合并，最后一次改动之后静默 200ms 再落库。
    ///
    /// 内存中的值是立即生效的（观察者立刻看到新值），只有落盘被推迟；
    /// 退出前由 `flush()` 兜住，最多丢「退出前 200ms 内的设置改动」。
    private func persist(_ key: String, _ write: @escaping @MainActor () -> Void) {
        pendingWrites[key] = write
        flushTask?.cancel()
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.persistDelay))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// 立即把所有待写项落库（退出前 / 需要磁盘快照时调用）。
    func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard !pendingWrites.isEmpty else { return }
        let writes = pendingWrites
        pendingWrites.removeAll()
        for write in writes.values { write() }
    }

    private func saveIslandLayout() {
        guard let data = try? JSONEncoder().encode(islandLayout) else { return }
        persist(Key.islandLayout) { [database] in database.setData(data, forKey: Key.islandLayout) }
    }

    private func saveQuickApps() {
        guard let data = try? JSONEncoder().encode(quickApps) else { return }
        persist(Key.quickApps) { [database] in database.setData(data, forKey: Key.quickApps) }
    }

    /// 读布局。旧用户没有 `island.layout`，用他们在旧工具条里排过的顺序生成默认网格，
    /// 这样升级后的第一眼仍然是自己熟悉的排列。
    ///
    /// 布局改版的版本号：
    /// - 2 = 日历 3×2 → 3×3
    /// - 3 = 日历 3×3 → 2×2
    /// - 4 = 网格 8 列 → 7 列
    ///
    /// 前两次只是"格子变大变小"，落位按新尺寸重排后再 `compact()` 上提就能把洞填掉。
    /// 第 4 次是**列数**变了：8 列下的落位在 7 列里可能越界、也可能在第 6 列留一条孤零零的洞，
    /// 而 `compact()` 只上提不左移，修不了 —— 所以这次直接按用户现有的工具顺序重排一遍。
    private static let islandLayoutVersion = 4

    private static func loadIslandLayout(from database: AppDatabase, legacyOrder: [ModuleID]) -> IslandLayout {
        var layout: IslandLayout
        if let data = database.data(forKey: Key.islandLayout),
           let stored = try? JSONDecoder().decode(IslandLayout.self, from: data) {
            layout = stored
        } else {
            layout = .makeDefault(order: legacyOrder)
        }
        // 新版本新增的工具必须补进来，否则入口直接消失。
        layout.ensureAllModules()

        let savedVersion = database.int(forKey: Key.islandLayoutVersion) ?? 1
        if savedVersion < Self.islandLayoutVersion {
            // 顺序（数组顺序）是用户排的，保留；落位按新列数重算。
            layout = .makeDefault(order: layout.modules.isEmpty ? legacyOrder : layout.modules)
            // 重排后的落位要立刻写回去：否则下次启动读到还是旧落位，
            // 而版本号已经是新的，那个洞就再也填不掉了。
            if let data = try? JSONEncoder().encode(layout) {
                database.setData(data, forKey: Key.islandLayout)
            }
            database.setInt(Self.islandLayoutVersion, forKey: Key.islandLayoutVersion)
        }

        if database.bool(forKey: Key.islandMigrated) != true {
            database.setBool(true, forKey: Key.islandMigrated)
        }
        return layout
    }

    private static func loadQuickApps(from database: AppDatabase) -> [String] {
        guard let data = database.data(forKey: Key.quickApps),
              let paths = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return paths
    }

    private func saveHotkeys() {
        // 值为 null 表示「用户主动清空了这个入口」，必须与「从未设置过」区分开：
        // 否则重启后 loadHotkeys 会把默认值又补回来，用户怎么删都删不掉。
        var raw: [String: HotkeyManager.Shortcut?] = [:]
        for action in HotkeyManager.Action.allCases {
            raw.updateValue(hotkeys[action], forKey: action.rawValue)
        }
        guard let data = try? JSONEncoder().encode(raw) else { return }
        persist(Key.hotkeys) { [database] in database.setData(data, forKey: Key.hotkeys) }
    }

    private static func loadModuleOrder(from database: AppDatabase) -> [ModuleID] {
        guard let data = database.data(forKey: Key.moduleOrder),
              let raw = try? JSONDecoder().decode([String].self, from: data) else {
            return defaultOrder
        }
        var result: [ModuleID] = []
        for item in raw {
            guard let module = ModuleID(rawValue: item), !result.contains(module) else { continue }
            result.append(module)
        }
        // 新增的功能（旧版本存过的顺序里没有）按声明顺序补到末尾，避免入口消失。
        for module in ModuleID.allCases where !result.contains(module) {
            result.append(module)
        }
        return result.isEmpty ? defaultOrder : result
    }

    private static func loadHotkeys(from database: AppDatabase) -> [HotkeyManager.Action: HotkeyManager.Shortcut] {
        guard let data = database.data(forKey: Key.hotkeys),
              let raw = try? JSONDecoder().decode([String: HotkeyManager.Shortcut?].self, from: data) else {
            return defaultShortcuts
        }
        var result: [HotkeyManager.Action: HotkeyManager.Shortcut] = [:]
        for action in HotkeyManager.Action.allCases {
            guard let stored = raw[action.rawValue] else {
                // 旧数据里没有这个入口（新增的剪贴板 / 计算器），按默认值补。
                if let fallback = defaultShortcuts[action] { result[action] = fallback }
                continue
            }
            // 显式 null = 用户清空过，保持未绑定。
            if let shortcut = stored { result[action] = shortcut }
        }
        return result
    }
}
