import AppKit
import Observation
import UniformTypeIdentifiers

/// 一个快捷应用。只认 `.app` 路径 —— 用路径而不是 bundle id，
/// 这样绿色版 / 自定义目录里的应用也能加进来。
struct QuickApp: Identifiable, Equatable, Sendable {
    let path: String
    /// 显示名。先用文件名兜底，随后由 `QuickAppsController` 换成系统本地化名。
    var name: String

    init(path: String) {
        self.path = path
        let file = (path as NSString).lastPathComponent
        self.name = file.hasSuffix(".app") ? String(file.dropLast(4)) : file
    }

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }

    var exists: Bool {
        FileManager.default.fileExists(atPath: path)
    }
}

/// 快捷应用：九宫格启动器 + 可搜索的管理页。
@Observable
@MainActor
final class QuickAppsController: ModuleControlling {

    let moduleID: ModuleID = .quickApps

    private let settings: SettingsStore
    private(set) var apps: [QuickApp] = []
    private(set) var query: String = ""
    /// 上一次启动失败的原因（用来在卡片底部提示，而不是静默无反应）。
    private(set) var lastError: String?

    @ObservationIgnored nonisolated(unsafe) private var launchObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var terminateObserver: NSObjectProtocol?
    /// 本地化名的后台解析任务（换应用时会被取消重排）。
    @ObservationIgnored private var nameTask: Task<Void, Never>?
    /// 路径 → 本地化名。名字基本不变，进程内缓存住，避免每次 reload 都查一遍 Spotlight。
    nonisolated(unsafe) private static var nameCache: [String: String] = [:]

    init(settings: SettingsStore) {
        self.settings = settings
        reload()

        // 应用被删/被移动后图标会变空白：跟着系统通知刷一次，不装定时器。
        let center = NSWorkspace.shared.notificationCenter
        launchObserver = center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        terminateObserver = center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        if let launchObserver { center.removeObserver(launchObserver) }
        if let terminateObserver { center.removeObserver(terminateObserver) }
    }

    // MARK: - 列表

    var filtered: [QuickApp] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return apps }
        return apps.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    func reload() {
        // 首次使用（或老用户升级上来）先铺一批系统应用，避免打开是空板。
        if settings.quickApps.isEmpty {
            settings.quickApps = Self.defaultAppPaths()
        }
        apps = settings.quickApps.map { path in
            var app = QuickApp(path: path)
            if let cached = Self.nameCache[path] { app.name = cached }
            return app
        }
        // 定尺寸图标一次性预热，渲染路径上不再碰磁盘。
        IconCache.shared.prewarm(paths: apps.map(\.path), size: 56)

        resolveLocalizedNames()
    }

    /// 用 Spotlight 的 `kMDItemDisplayName` 换成本地化名（音乐 / 邮件 / 备忘录…）。
    ///
    /// 为什么不用 `Bundle.localizedInfoDictionary`：macOS 的系统应用**不再**自带
    /// `InfoPlist.strings`，本地化名只存在 LaunchServices / Spotlight 里，读 bundle 拿到的
    /// 永远是英文名（这就是之前显示 Music 的原因）。
    /// 单次查询约 8ms，所以放在后台跑、结果进静态缓存，主线程只做一次字典替换。
    private func resolveLocalizedNames() {
        let pending = apps.map(\.path).filter { Self.nameCache[$0] == nil }
        guard !pending.isEmpty else { return }

        nameTask?.cancel()
        nameTask = Task { [weak self] in
            let resolved = await Task.detached(priority: .utility) {
                var result: [String: String] = [:]
                for path in pending {
                    if let name = Self.metadataName(for: path) { result[path] = name }
                }
                return result
            }.value

            guard let self, !Task.isCancelled, !resolved.isEmpty else { return }
            for (path, name) in resolved { Self.nameCache[path] = name }
            self.apps = self.apps.map { app in
                guard let name = resolved[app.path] else { return app }
                var copy = app
                copy.name = name
                return copy
            }
        }
    }

    private nonisolated static func metadataName(for path: String) -> String? {
        guard let item = NSMetadataItem(url: URL(fileURLWithPath: path)),
              let raw = item.value(forAttribute: "kMDItemDisplayName") as? String,
              !raw.isEmpty else { return nil }
        let name = (raw as NSString).deletingPathExtension
        return name.isEmpty ? nil : name
    }

    // MARK: - ModuleControlling

    func didEnter(router: HUDRouter) {
        query = ""
        lastError = nil
        reload()
    }

    func didChangeText(_ text: String, router: HUDRouter) {
        query = text
    }

    func handle(_ key: HUDKey, router: HUDRouter) -> Bool {
        guard key == .enter else { return false }
        guard let first = filtered.first else {
            lastError = "没有匹配的应用"
            return true
        }
        launch(first, router: router)
        return true
    }

    // MARK: - 操作

    func launch(_ app: QuickApp, router: HUDRouter?) {
        guard app.exists else {
            lastError = "「\(app.name)」已不在原位置"
            remove(app)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: app.url, configuration: configuration) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in
                self?.lastError = "启动失败：\(error.localizedDescription)"
            }
        }
        // 启动成功就把浮层收掉，让用户直接看到目标应用。
        router?.closeForAction(duration: 0.12) {}
    }

    func add(urls: [URL]) {
        var paths = settings.quickApps
        for url in urls where url.pathExtension.lowercased() == "app" {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard !paths.contains(url.path) else { continue }
            paths.append(url.path)
        }
        guard paths != settings.quickApps else { return }
        settings.quickApps = paths
        lastError = nil
        reload()
    }

    func remove(_ app: QuickApp) {
        var paths = settings.quickApps
        paths.removeAll { $0 == app.path }
        settings.quickApps = paths
        reload()
    }

    /// 调整顺序：设置页里拖动排序（或右键上移 / 下移）时调用。
    ///
    /// `destination` 是目标行当前的下标，语义是"把这一项挪到那一项的位置"，
    /// 所以往下拖时不需要减一 —— 调用方已经把"目标行下标"算好了。
    func move(from source: Int, to destination: Int) {
        var paths = settings.quickApps
        guard paths.indices.contains(source),
              paths.indices.contains(destination),
              source != destination else { return }
        let item = paths.remove(at: source)
        paths.insert(item, at: destination)
        settings.quickApps = paths
        reload()
    }

    func resetToDefaults() {
        settings.quickApps = Self.defaultAppPaths()
        reload()
    }

    /// 从 `/Applications` 里挑应用加入。
    func presentPicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "添加"
        panel.message = "选择要放进九宫格的应用"
        guard panel.runModal() == .OK else { return }
        add(urls: panel.urls)
    }

    // MARK: - 默认集合

    private static let defaultBundleIDs = [
        "com.apple.Safari",
        "com.apple.mail",
        "com.apple.Notes",
        "com.apple.iCal",
        "com.apple.Music",
        "com.apple.systempreferences",
    ]

    private static func defaultAppPaths() -> [String] {
        var paths: [String] = []
        for identifier in defaultBundleIDs {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { continue }
            guard !paths.contains(url.path) else { continue }
            paths.append(url.path)
        }
        // 一个都没解析出来时退回 Finder，保证九宫格不是空的。
        if paths.isEmpty,
           let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") {
            paths.append(finder.path)
        }
        return paths
    }
}
