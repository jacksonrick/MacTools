import Foundation
import Observation

/// 天气数据的持有者。
///
/// 三条规则，全部来自"和风免费额度是按月算的"这一条现实：
/// 1. **只在网格可见时请求**（和系统监控同一条 `onVisibilityChanged` 信号）；
/// 2. **两次请求至少隔 10 分钟**，不管中间展开/收起多少次；
/// 3. 上次的结果落库，下次启动先显示旧值，过期了再标一个"旧"。
///
/// 天气不像 CPU 那样一秒一变，10 分钟刷新一次完全够用，而且 24 小时满打满算
/// 也只有 144 次刷新（每次 2 个接口），离和风 5 万次/月的免费额度还差得远。
@Observable
@MainActor
final class WeatherStore {

    enum Phase: Equatable {
        case idle
        case loading
        case failed(String)
    }

    /// 两次请求之间的最小间隔。
    static let minimumInterval: TimeInterval = 600

    private(set) var snapshot: WeatherSnapshot?
    private(set) var phase: Phase = .idle
    /// 未来 7 天逐日预报：只在内存里，天气窗口每次打开都重新拉，不走缓存。
    private(set) var forecast: [WeatherForecastDay] = []
    private(set) var forecastUpdatedAt: Date?
    /// 天气窗口正在向接口要最新数据（不区分后台定时刷新）。
    private(set) var isRefreshing = false
    /// 天气窗口的本次刷新错误。和 `phase` 分开：网格的定时刷新失败不该污染窗口里的旧预报。
    private(set) var refreshError: String?
    /// 解析出来的城市（"北京市·北京"），设置页和测试连接要给用户看这个。
    private(set) var cityLabel: String = ""

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let database: AppDatabase
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastAttemptAt: Date?
    @ObservationIgnored private var isVisible = false
    /// 代次：`reload()` 会取消正在跑的请求，被取消的那次结束时不能把**新**任务的
    /// `task` 一起置空（否则同一个窗口里能并发起两次刷新）。
    @ObservationIgnored private var generation = 0

    init(settings: SettingsStore, database: AppDatabase) {
        self.settings = settings
        self.database = database
        if let data = database.data(forKey: SettingsStore.Key.weatherSnapshot),
           let cached = try? JSONDecoder().decode(WeatherSnapshot.self, from: data) {
            snapshot = cached
        }
        #if DEBUG
        // 没有 Key 也要能看版式：和系统监控那次一样，用一个假快照把格子渲染出来。
        if ProcessInfo.processInfo.environment["MACTOOLS_DEBUG_WEATHER"] == "1" {
            snapshot = WeatherSnapshot(
                tempC: 4, feelsLikeC: 2, text: "晴朗", iconCode: "100",
                highC: 8, lowC: 2, humidity: 42,
                updatedAt: Date().addingTimeInterval(-180), cityName: "合肥"
            )
            forecast = [
                WeatherForecastDay(date: "2026-12-22", highC: 8, lowC: 2, iconCode: "100", text: "晴"),
                WeatherForecastDay(date: "2026-12-23", highC: 9, lowC: 2, iconCode: "101", text: "多云"),
                WeatherForecastDay(date: "2026-12-24", highC: 5, lowC: 0, iconCode: "305", text: "小雨"),
                WeatherForecastDay(date: "2026-12-25", highC: 7, lowC: -4, iconCode: "100", text: "晴"),
                WeatherForecastDay(date: "2026-12-26", highC: 3, lowC: -5, iconCode: "100", text: "晴"),
                WeatherForecastDay(date: "2026-12-27", highC: 7, lowC: -4, iconCode: "100", text: "晴"),
                WeatherForecastDay(date: "2026-12-28", highC: 6, lowC: -3, iconCode: "102", text: "少云"),
            ]
            forecastUpdatedAt = Date().addingTimeInterval(-180)
        }
        #endif
        cityLabel = settings.weatherResolvedLabel
    }

    var isConfigured: Bool {
        !settings.weatherAPIKey.trimmingCharacters(in: .whitespaces).isEmpty
        && !settings.weatherAPIHost.trimmingCharacters(in: .whitespaces).isEmpty
        && !settings.weatherCity.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - 生命周期

    /// 网格展开 / 收起。展开时顺手检查要不要刷新，收起时什么都不做 ——
    /// 请求已经开始就让它跑完，中途取消只会让下次展开又重头来一遍。
    func setVisible(_ visible: Bool) {
        isVisible = visible
        guard visible else { return }
        refreshIfNeeded()
    }

    /// 冷却到了才请求（网格的定时刷新）。
    func refreshIfNeeded(force: Bool = false) {
        refresh(force: force, withForecast: false)
    }

    /// 点击天气组件打开窗口时调用：**无视 10 分钟冷却、取消在途请求**，
    /// 直接向接口要一份最新的实时 + 7 天预报，而不是把上次的结果再摆一遍。
    func refreshNow() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MACTOOLS_DEBUG_WEATHER"] == "1" {
            refreshError = nil
            isRefreshing = false
            return
        }
        #endif
        refresh(force: true, withForecast: true)
    }

    private func refresh(force: Bool, withForecast: Bool) {
        if force {
            // 先推进代次再取消：被取消的那次结束时不会覆盖新任务的状态。
            generation += 1
            task?.cancel()
            task = nil
            isRefreshing = false
        }
        guard task == nil else { return }
        guard isConfigured else {
            let message = WeatherError.notConfigured.errorDescription ?? "未配置"
            phase = .failed(message)
            if withForecast {
                forecast = []
                forecastUpdatedAt = nil
                refreshError = message
            }
            return
        }
        if !force, let lastAttemptAt,
           Date().timeIntervalSince(lastAttemptAt) < Self.minimumInterval {
            return
        }
        generation += 1
        let current = generation
        if withForecast {
            // 窗口刷新不展示旧预报：清掉上一次的数据，等接口返回最新的一份。
            forecast = []
            forecastUpdatedAt = nil
            refreshError = nil
            isRefreshing = true
        }
        task = Task { [weak self] in
            await self?.performRefresh(generation: current, withForecast: withForecast)
        }
    }

    /// 设置页改完配置：清掉冷却，网格开着就立刻重拉一次。
    func reload() {
        lastAttemptAt = nil
        generation += 1
        task?.cancel()
        task = nil
        isRefreshing = false
        refreshError = nil
        if isVisible { refreshIfNeeded(force: true) }
    }

    /// 设置页的「测试连接」：不走冷却、不写缓存，只回一句话。
    func verify() async -> String {
        guard isConfigured else { return WeatherError.notConfigured.errorDescription ?? "未配置" }
        do {
            let location = try await resolveLocation(force: true)
            let client = QWeatherClient(host: settings.weatherAPIHost, key: settings.weatherAPIKey)
            let fresh = try await client.snapshot(location: location)
            // 测试成功的数据没有理由丢掉：顺手当作一次正常刷新。
            commit(fresh)
            lastAttemptAt = Date()
            let where_ = cityLabel.isEmpty ? location : cityLabel
            return "连接成功 · \(where_) \(fresh.tempText) \(fresh.text)"
        } catch {
            return (error as? WeatherError)?.errorDescription ?? error.localizedDescription
        }
    }

    // MARK: - 请求

    private func performRefresh(generation current: Int, withForecast: Bool) async {
        phase = .loading
        lastAttemptAt = Date()
        defer {
            if current == generation {
                task = nil
                isRefreshing = false
            }
        }

        do {
            let location = try await resolveLocation(force: false)
            guard current == generation, !Task.isCancelled else { return }
            let client = QWeatherClient(host: settings.weatherAPIHost, key: settings.weatherAPIKey)
            if withForecast {
                let report = try await client.report(location: location)
                guard current == generation, !Task.isCancelled else { return }
                commit(report.snapshot)
                forecast = report.days
                forecastUpdatedAt = Date()
                refreshError = nil
            } else {
                let fresh = try await client.snapshot(location: location)
                guard current == generation, !Task.isCancelled else { return }
                commit(fresh)
            }
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            let message = (error as? WeatherError)?.errorDescription ?? error.localizedDescription
            if withForecast { refreshError = message }
            phase = .failed(message)
            // 失败也保留旧快照：显示的 26° 虽然旧，但比一个 "—°" 有用。
        }
    }

    /// 城市名 → LocationID，解析结果写回设置，下次直接用。
    ///
    /// 纯数字直接当 LocationID 用（老用户手上有 ID 时不用再查一次）；
    /// 换了城市名才走一次 GeoAPI —— 每次刷新都查一遍是白烧配额。
    private func resolveLocation(force: Bool) async throws -> String {
        let city = settings.weatherCity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !city.isEmpty else { throw WeatherError.noCity }

        if city.allSatisfy(\.isNumber) {
            // 直接填 ID 时接口不会返回中文名：只有 ID 没变（还是同一个地点）才保留上次的名字，
            // 换了 ID 就把名字清掉，免得网格里写着"上海"而数据其实是别处。
            let samePlace = settings.weatherResolvedID == city
            settings.weatherResolvedID = city
            settings.weatherResolvedLabel = city
            if !samePlace {
                settings.weatherResolvedName = ""
                settings.weatherResolvedDisplay = ""
            }
            cityLabel = city
            return city
        }

        let client = QWeatherClient(host: settings.weatherAPIHost, key: settings.weatherAPIKey)
        let cached = settings.weatherResolvedID
        if !force, !cached.isEmpty, settings.weatherResolvedCity == city {
            cityLabel = settings.weatherResolvedLabel
            // 老存档只有 ID 和带省份的展示名（纯城市名是后来才加的），所以缓存命中时
            // 城市名可能是空的 —— 补一次 GeoAPI 把名字填上。失败就照旧用缓存，
            // 别为了右下角一行小字把整次天气刷新挂掉。
            if settings.weatherResolvedName.isEmpty || settings.weatherResolvedDisplay.isEmpty,
               let resolved = try? await client.lookup(city: city) {
                if settings.weatherResolvedName.isEmpty {
                    settings.weatherResolvedName = resolved.name
                }
                if settings.weatherResolvedDisplay.isEmpty {
                    settings.weatherResolvedDisplay = resolved.displayName
                }
            }
            return cached
        }

        let resolved = try await client.lookup(city: city)
        settings.weatherResolvedID = resolved.id
        settings.weatherResolvedLabel = resolved.label
        settings.weatherResolvedName = resolved.name
        settings.weatherResolvedDisplay = resolved.displayName
        settings.weatherResolvedCity = city
        cityLabel = resolved.label
        return resolved.id
    }

    private func commit(_ fresh: WeatherSnapshot) {
        // 城市名是快照的一部分（"上海 · 22:13" 描述的是同一份数据），
        // 在这里补上就不用让网络层知道用户填的城市叫什么。
        var value = fresh
        value.cityName = settings.weatherResolvedName
        snapshot = value
        phase = .idle
        if let data = try? JSONEncoder().encode(value) {
            database.setData(data, forKey: SettingsStore.Key.weatherSnapshot)
        }
    }

    // MARK: - 视图用的派生值

    /// 大号温度。没有数据时给一个长破折号，不给空字符串 —— 格子会缩成一团。
    ///
    /// 不带 `°`：破折号和度数符号并排时，度数会飘到上方，读起来像两个不相干的字符。
    var tempText: String { snapshot?.tempText ?? "—" }

    /// 副标题：优先显示错误（未配置/失败），否则显示天气文字。
    ///
    /// 未配置单独给一句短的：完整的"未填 API 地址或密钥"在 160 宽的格子里
    /// 会被压到 8pt，具体怎么填交给设置页去解释。
    var subtitle: String {
        if case .failed(let message) = phase, snapshot == nil {
            return isConfigured ? message : "未配置和风天气"
        }
        if case .loading = phase, snapshot == nil {
            return "获取中…"
        }
        return snapshot?.text ?? "暂无数据"
    }

    var iconName: String {
        guard let snapshot else { return "cloud.fill" }
        return WeatherGlyph.symbol(for: snapshot.iconCode)
    }

    /// 天气窗口标题用的城市全称（"安徽省合肥市"）。
    ///
    /// 老存档只有 `resolvedLabel`（"安徽省·合肥"）没有全称，拼不出"合肥市"，
    /// 至少去掉分隔符；纯 LocationID 时退化为用户填的那个值。
    var cityDisplayName: String {
        let display = settings.weatherResolvedDisplay.trimmingCharacters(in: .whitespacesAndNewlines)
        if !display.isEmpty { return display }
        let label = settings.weatherResolvedLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty {
            return label.replacingOccurrences(of: "·", with: "")
        }
        if let name = snapshot?.cityName, !name.isEmpty { return name }
        return settings.weatherCity.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 右下角的 "上海 · 22:13"。
    ///
    /// 城市名是 GeoAPI 返回的纯城市名（不是带省份的展示名）；用户直接填 LocationID 时
    /// 拿不到中文名，就只显示时间。没有快照时整行不出现 —— 没有数据就没有"更新时间"。
    var footerText: String? {
        guard let snapshot else { return nil }
        return Self.footer(city: snapshot.cityName, at: snapshot.updatedAt)
    }

    /// "上海 · 22:13"。拆成静态函数是为了能脱离 store 断言（自检里构造不出私有快照）。
    static func footer(city: String?, at date: Date) -> String {
        let time = updatedFormatter.string(from: date)
        guard let city, !city.isEmpty else { return time }
        return "\(city) · \(time)"
    }

    /// 只到分钟的 24 小时制。
    ///
    /// 不用 `Text(date, format:)`：它跟随系统地区设置，12 小时制下会变成 "10:13 PM"，
    /// 160 宽的一格里放不下，而且和左边的高低温挤在一起很难读。
    private static let updatedFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}
