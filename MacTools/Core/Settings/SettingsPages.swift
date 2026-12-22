import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

enum SettingsPage: String, CaseIterable, Identifiable {
    case general
    case island
    case tools
    case quickApps
    case clipboard
    case weather
    case translation
    case ssh
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "通用"
        case .island: "灵动岛"
        case .tools: "快捷键"
        case .quickApps: "快捷应用"
        case .clipboard: "剪贴板"
        case .weather: "天气"
        case .translation: "翻译"
        case .ssh: "SSH"
        case .about: "关于"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .island: "menubar.rectangle"
        case .tools: "command"
        case .quickApps: "square.grid.2x2"
        case .clipboard: "doc.on.clipboard"
        case .weather: "cloud.sun"
        case .translation: "character.bubble"
        case .ssh: "terminal"
        case .about: "info.circle"
        }
    }
}

struct SettingsRootView: View {
    let environment: AppEnvironment
    @State private var selection: SettingsPage
    @State private var hovered: SettingsPage?
    @Namespace private var pill

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(environment: AppEnvironment, page: SettingsPage = .general) {
        self.environment = environment
        _selection = State(initialValue: page)
    }

    var body: some View {
        // 固定左右布局：左侧自绘导航，右侧内容区。不用 NavigationSplitView，
        // 避免它自动挂载工具栏（那条半透明长块会盖住第一项设置），也避免侧栏可折叠。
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(width: 1)
            detail
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .animation(animation, value: selection)
    }

    private var animation: Animation? {
        Motion.resolve(Motion.pageSwitch, reduceMotion: reduceMotion)
    }

    // MARK: 侧栏

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsPage.allCases) { page in
                sidebarRow(page)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 12)
        .frame(width: 156, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.ultraThinMaterial)
    }

    private func sidebarRow(_ page: SettingsPage) -> some View {
        let isSelected = page == selection
        let isHovered = hovered == page

        return Button {
            guard !isSelected else { return }
            selection = page
        } label: {
            HStack(spacing: 9) {
                Image(systemName: page.symbol)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 18, alignment: .center)
                Text(page.title)
                    .font(.system(size: 13))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(0.82))
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background {
                ZStack {
                    if isSelected {
                        // 选中态用共享几何做药丸滑块：切换时它自己飞过去，而不是两处各自淡入淡出。
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.accentColor.opacity(0.18))
                            .matchedGeometryEffect(id: "sidebar.pill", in: pill)
                    } else if isHovered {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    }
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hovered = page
            } else if hovered == page {
                hovered = nil
            }
        }
    }

    // MARK: 内容区

    private var detail: some View {
        ZStack {
            pageView(selection)
                .id(selection)
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 8)),
                        removal: .opacity
                    )
                )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func pageView(_ page: SettingsPage) -> some View {
        switch page {
        case .general:
            GeneralSettingsView(environment: environment)
        case .island:
            IslandSettingsView(environment: environment)
        case .tools:
            ToolShortcutSettingsView(environment: environment)
        case .quickApps:
            QuickAppsSettingsView(environment: environment)
        case .clipboard:
            ClipboardSettingsView(environment: environment)
        case .weather:
            WeatherSettingsView(environment: environment)
        case .translation:
            TranslationSettingsView(environment: environment)
        case .ssh:
            SSHSettingsView(environment: environment)
        case .about:
            AboutSettingsView()
        }
    }
}

// MARK: - 通用

struct GeneralSettingsView: View {
    let environment: AppEnvironment
    @State private var launchError: String?
    @State private var isConfirmingReset = false

    private var settings: SettingsStore { environment.settings }

    var body: some View {
        Form {
            Section("启动") {
                Toggle("登录时启动", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { newValue in
                        if let message = LaunchAtLogin.set(newValue) {
                            launchError = message
                            settings.launchAtLogin = LaunchAtLogin.isEnabled
                        } else {
                            launchError = nil
                            settings.launchAtLogin = newValue
                        }
                    }
                ))
                if let launchError {
                    Text(launchError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Picker("菜单栏图标", selection: Binding(
                    get: { settings.menuBarIconMode },
                    set: { settings.menuBarIconMode = $0 }
                )) {
                    ForEach(MenuBarIconMode.allCases, id: \.self) { mode in
                        Label(mode.title, systemImage: mode.symbolName)
                            .tag(mode)
                    }
                }
            }

            Section("数据") {
                ClearHistoryRow(
                    title: "清空剪贴板历史…",
                    confirmTitle: "确定清空全部剪贴板历史？",
                    message: "已记录的内容会全部删除，该操作不可撤销。"
                ) {
                    await environment.clipboard.clearHistory()
                }
                ClearHistoryRow(
                    title: "清空翻译历史…",
                    confirmTitle: "确定清空全部翻译历史？",
                    message: "最近 \(TranslationHistory.limit) 条翻译记录会被删除，该操作不可撤销。"
                ) {
                    environment.translationHistory.clear()
                }
                ClearHistoryRow(
                    title: "清空计算历史…",
                    confirmTitle: "确定清空全部计算历史？",
                    message: "最近 \(CalculationHistory.limit) 条计算记录会被删除，该操作不可撤销。"
                ) {
                    environment.calculationHistory.clear()
                }
            }

            Section("复位") {
                Button("重置灵动岛布局") { isConfirmingReset = true }
                Text("把图标与组件恢复到首次安装时的排列。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("重置为默认布局？", isPresented: $isConfirmingReset, titleVisibility: .visible) {
            Button("重置", role: .destructive) { settings.resetIslandLayout() }
            Button("取消", role: .cancel) {}
        }
    }
}

/// 通用页里的一行「清空某类历史」：按钮 + 二次确认 + 结果回执。
private struct ClearHistoryRow: View {
    let title: String
    let confirmTitle: String
    let message: String
    let action: () async -> Void

    @State private var isConfirming = false
    @State private var result: String?

    var body: some View {
        HStack {
            Button(title) { isConfirming = true }
            Spacer()
            if let result {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .confirmationDialog(confirmTitle, isPresented: $isConfirming, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                Task {
                    await action()
                    result = "已清空"
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(message)
        }
    }
}

// MARK: - 灵动岛

struct IslandSettingsView: View {
    let environment: AppEnvironment

    private var settings: SettingsStore { environment.settings }

    var body: some View {
        Form {
            Section("触发") {
                Toggle("鼠标移入灵动岛时展开", isOn: Binding(
                    get: { settings.islandHoverEnabled },
                    set: { newValue in
                        settings.islandHoverEnabled = newValue
                        environment.sensor.isEnabled = newValue
                    }
                ))

                Picker("展开延迟", selection: Binding(
                    get: { settings.islandHoverDelay },
                    set: { newValue in
                        settings.islandHoverDelay = newValue
                        environment.sensor.hoverDelay = newValue
                    }
                )) {
                    ForEach(SettingsStore.hoverDelayOptions, id: \.self) { option in
                        Text(option == 0 ? "立即" : String(format: "%.2f 秒", option)).tag(option)
                    }
                }
                .disabled(!settings.islandHoverEnabled)

                Toggle("全屏应用时禁用", isOn: Binding(
                    get: { settings.islandDisableInFullScreen },
                    set: { settings.islandDisableInFullScreen = $0 }
                ))

                Text("触发区就是岛体本身：指针进到刘海里就展开，选「立即」时不等。按住鼠标键经过不会触发。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("系统监控") {
                HStack(spacing: 10) {
                    Text("刷新间隔")
                    Slider(
                        value: Binding(
                            get: { settings.islandMonitorInterval },
                            set: { settings.setIslandMonitorInterval($0) }
                        ),
                        in: SettingsStore.monitorIntervalRange,
                        step: 1
                    ) {
                        EmptyView()
                    } minimumValueLabel: {
                        Text("1s").font(.caption2).foregroundStyle(.tertiary)
                    } maximumValueLabel: {
                        Text("5s").font(.caption2).foregroundStyle(.tertiary)
                    }
                    Text("\(Int(settings.islandMonitorInterval)) 秒")
                        .font(.system(size: 11, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 34, alignment: .trailing)
                        .padding(.leading, 4)
                }

                Text("只在网格展开时采样，网格收起即停止。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 快捷应用

/// 快捷应用管理：加 / 删 / 排序 / 从访达拖入。
///
/// 宫格本身不再承担管理职责（没有添加按钮、点空白也不跳页），所有编辑都收敛到这里，
/// 这样岛上那块 3×2 就是纯粹的启动器。
///
/// 排序是"按住一行直接拖"：拖到哪一行，被拖的那行就立刻挪到那一行的位置，
/// 松手即落位（每次移动都直接写进设置，岛上的宫格同步变）。右键另有上移 / 下移，
/// 给不方便拖的场景留一条精确通道。
struct QuickAppsSettingsView: View {
    let environment: AppEnvironment

    @State private var isDropTargeted = false

    private var controller: QuickAppsController { environment.quickApps }
    private var apps: [QuickApp] { controller.apps }

    var body: some View {
        Form {
            Section {
                if apps.isEmpty {
                    Text("还没有应用。点下面的「添加应用…」")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                        row(app, at: index)
                    }
                }
            } header: {
                Text("宫格内容")
            } footer: {
                Text("按住任意一行拖动即可排序（右键也能上移 / 下移 / 移除）。可直接从访达把 .app 拖进这个窗口添加。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack(spacing: 12) {
                    Button("添加应用…") { controller.presentPicker() }
                    Button("恢复默认") { controller.resetToDefaults() }
                    Spacer()
                    Text("共 \(apps.count) 个")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        Color.accentColor.opacity(0.8),
                        style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                    )
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    private func row(_ app: QuickApp, at index: Int) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: IconCache.shared.icon(forPath: app.path, size: 18) ?? NSImage())
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
                .opacity(app.exists ? 1 : 0.35)

            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                    .font(.system(size: 13))
                Text(app.exists ? displayPath(app.path) : "已不在原位置")
                    .font(.system(size: 10))
                    .foregroundStyle(app.exists ? Color.secondary : Color.orange)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            // 拖动手柄只作视觉提示：整行都是拖动源，所以它不接鼠标事件。
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 14)
                .allowsHitTesting(false)

            Button {
                controller.remove(app)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .help("移除")
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .help("按住拖动可排序")
        .onDrag {
            NSItemProvider(object: app.path as NSString)
        } preview: {
            HStack(spacing: 8) {
                Image(nsImage: IconCache.shared.icon(forPath: app.path, size: 18) ?? NSImage())
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 18, height: 18)
                Text(app.name)
                    .font(.system(size: 13))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .onDrop(
            of: [UTType.text],
            delegate: QuickAppsReorderDrop(
                targetID: app.id,
                reorder: { dragged, target in reorder(dragged, over: target) }
            )
        )
        .contextMenu {
            Button("上移") { controller.move(from: index, to: index - 1) }
                .disabled(index == 0)
            Button("下移") { controller.move(from: index, to: index + 1) }
                .disabled(index == apps.count - 1)
            Divider()
            Button("移除", role: .destructive) { controller.remove(app) }
        }
    }

    /// 把被拖的行挪到目标行的位置（一次交换落位，而不是"跨一格"）。
    private func reorder(_ draggedID: String, over targetID: String) {
        guard let from = apps.firstIndex(where: { $0.id == draggedID }),
              let to = apps.firstIndex(where: { $0.id == targetID }) else { return }
        controller.move(from: from, to: to)
    }

    /// 绝对路径太长会挤掉名字，这里把"系统应用的真实落点"折回去。
    /// 例如 `/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app`
    /// 实际就是 `/System/Applications/Safari.app`。
    private func displayPath(_ path: String) -> String {
        let cryptex = "/System/Volumes/Preboot/Cryptexes/App"
        if path.hasPrefix(cryptex) {
            return String(path.dropFirst(cryptex.count))
        }
        let home = NSHomeDirectory()
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        let controller = self.controller
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                guard let data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in
                    controller.add(urls: [url])
                }
            }
        }
        return accepted
    }
}

// MARK: - 拖动排序

/// 行级"拖到哪就挪到哪"。
///
/// 为什么不用 `List` + `.onMove`：这一页是 `Form(.grouped)`，为了排序把整页换成 List
/// 会打散现有的分组样式（页脚说明、按钮区都要跟着重排）。行级 `onDrop` 做实时重排，
/// 观感和系统列表一致：进入哪一行，被拖的行就立刻挪到那一行的位置。
///
/// 被拖的是哪一行**不靠额外状态记**，而是从拖拽数据里读回来（`onDrag` 里放的就是
/// 应用路径）。用状态记会留下一个尾巴：把行拖到窗口外松手（取消）时，SwiftUI 不会回调
/// `performDrop`，那个"正在拖"的状态就永远挂着，之后随便拖点什么进来都会误重排一行。
/// 从数据里读则天然自愈 —— 读出来不是已知应用就什么都不做。
///
/// 代价是 `dropEntered` 里要异步取一次字符串（本进程内，微秒级），重排在下一帧生效，
/// 手感上仍是"拖到哪、哪就让位"。外部拖进来的纯文本会走到这里，但查不到对应应用，直接忽略。
private struct QuickAppsReorderDrop: DropDelegate {
    /// 这一行的 id（= 应用路径）。
    let targetID: String
    let reorder: @MainActor (String, String) -> Void

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func dropEntered(info: DropInfo) {
        guard let provider = info.itemProviders(for: [.text]).first else { return }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let path = object as? String else { return }
            Task { @MainActor in
                guard path != targetID else { return }
                reorder(path, targetID)
            }
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        true
    }
}

// MARK: - 快捷键

/// 全局快捷键页。三组按"按下之后发生什么"分：
/// 浮层（岛里打开）、独立窗口（另开一个常规窗口）、动作（直接执行）。
struct ToolShortcutSettingsView: View {
    let environment: AppEnvironment

    private var settings: SettingsStore { environment.settings }

    /// 只列出真的有浮层入口的工具。
    ///
    /// 单看 `presentation == .page` 不够：快捷应用虽然还有浮层代码，但已经没有任何入口进得去
    /// （宫格内点击不再跳页），再给它一排快捷键只会让用户多一个按了没反应的设置。
    /// 所以这里以 `HotkeyManager.Action(module:)` 为准 —— 能不能绑，由热键层说了算。
    /// 窗口型（开发工具 / SSH / 图片工具）不在这组：它们列在下面的「独立窗口」。
    private var pageTools: [ModuleID] {
        ModuleID.allCases.filter {
            $0.presentation == .page && HotkeyManager.Action(module: $0) != nil
        }
    }

    var body: some View {
        Form {
            Section("工具浮层") {
                ForEach(pageTools) { module in
                    if let action = HotkeyManager.Action(module: module) {
                        row(module: module, action: action, note: "打开浮层")
                    }
                }
                Text("录制时Esc 取消，Delete 清空（该工具只能从网格打开）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // 窗口型工具不是浮层，但同样需要全局入口 ——
            // 以前 SSH 这一行只在 SSH 设置页里"只读展示"，用户改不了，还得猜该去哪页。
            Section("独立窗口") {
                row(
                    module: .devTools,
                    action: .devTools,
                    note: "打开开发工具窗口（JSON / 编解码 / 加解密）"
                )
                row(
                    module: .ssh,
                    action: .ssh,
                    note: "打开 SSH 窗口（主机 / 终端 / SFTP）"
                )
                row(
                    module: .imageTools,
                    action: .imageTools,
                    note: "打开图片工具窗口（格式转换 / Base64 图片 / 二维码）"
                )
            }

            Section("动作") {
                row(
                    module: .screenshot,
                    action: .screenshot,
                    note: "直接进入选区"
                )
                row(
                    module: .colorPicker,
                    action: .colorPicker,
                    note: "全屏取色，单击复制 rgb 值"
                )
                row(
                    module: .translation,
                    action: .selectionTranslate,
                    note: "读取选中文本并翻译"
                )
            }
        }
        .formStyle(.grouped)
    }

    /// 一行 = 图标 + 名称（+ 说明）+ 录制控件；冲突提示另起一行。
    ///
    /// 冲突提示原来和录制控件同排（各占 132pt），设置窗口只有 680 宽，
    /// 减掉侧栏后这一排放不下，录制控件会顶出卡片外。
    private func row(module: ModuleID, action: HotkeyManager.Action, note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: module.symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(module.tint)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(action.displayName)
                        .font(.system(size: 13))
                    Text(note)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                Spacer(minLength: 8)

                ShortcutRecorder(
                    shortcut: binding(for: action),
                    onCommit: { newValue in
                        try environment.applyShortcut(action, shortcut: newValue)
                    },
                    onClear: {
                        try? environment.applyShortcut(action, shortcut: nil)
                    }
                )
                .frame(width: ShortcutRecorder.RecorderView.preferredWidth,
                       height: ShortcutRecorder.RecorderView.preferredHeight)
            }

            if let hint = softHint(for: action) {
                Text(hint)
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.leading, 28)
            }
        }
        .padding(.vertical, 2)
    }

    private func binding(for action: HotkeyManager.Action) -> Binding<HotkeyManager.Shortcut?> {
        Binding(
            get: { settings.hotkeys[action] },
            set: { settings.hotkeys[action] = $0 }
        )
    }

    /// 冲突提示：优先报告应用内互斥，其次报告常见系统冲突。
    private func softHint(for action: HotkeyManager.Action) -> String? {
        guard let shortcut = settings.hotkeys[action] else { return nil }
        if let other = settings.hotkeys.first(where: { $0.key != action && $0.value == shortcut }) {
            return "与「\(other.key.displayName)」冲突"
        }
        return HotkeyManager.softConflictHints[shortcut.displayString].map { "可能冲突：\($0)" }
    }
}

// MARK: - 剪贴板

struct ClipboardSettingsView: View {
    let environment: AppEnvironment

    private var settings: SettingsStore { environment.settings }

    /// 滑杆区间直接取 `SettingsStore` 的边界：上下限只写一处，滑杆就永远滑不出界。
    private var maxClipsRange: ClosedRange<Double> {
        let range = SettingsStore.defaultsRange.maxClips
        return Double(range.lowerBound)...Double(range.upperBound)
    }

    /// 单条字符数滑杆（10–5000，10 一档）。
    ///
    /// **不要给 Slider 传 `step:`**：macOS 会把它翻译成 NSSlider 的 tick marks 画在
    /// 滑杆下方。10–5000 每 10 一格是 500 个刻度，挤成一条白色实线（看着像分隔线）。
    /// 档位吸附统一在 `setMaxClipChars` 里做，滑杆本身给连续值。同页四行滑杆都按这条走。
    private var maxClipCharsRange: ClosedRange<Double> {
        let range = SettingsStore.defaultsRange.maxClipChars
        return Double(range.lowerBound)...Double(range.upperBound)
    }

    /// 最少字符数滑杆（0–9，0 = 不限制）。
    private var minClipCharsRange: ClosedRange<Double> {
        let range = SettingsStore.defaultsRange.minClipChars
        return Double(range.lowerBound)...Double(range.upperBound)
    }

    var body: some View {
        Form {
            Section("存储") {
                LabeledContent("存储上限") {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { Double(settings.maxClips) },
                                set: {
                                    let step = SettingsStore.maxClipsStep
                                    settings.setMaxClips(Int(($0 / Double(step)).rounded()) * step)
                                }
                            ),
                            in: maxClipsRange
                        )
                        .frame(width: 220)
                        Text("\(settings.maxClips) 条")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 64, alignment: .trailing)
                    }
                }

                LabeledContent("展示条数") {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { Double(settings.displayCount) },
                                set: { settings.setDisplayCount(Int(($0 / 5).rounded()) * 5) }
                            ),
                            in: 10...Double(min(100, settings.maxClips))
                        )
                        .frame(width: 220)
                        Text("\(settings.displayCount) 条")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 64, alignment: .trailing)
                    }
                }

                LabeledContent("最多字符数") {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { Double(settings.maxClipChars) },
                                set: { settings.setMaxClipChars(Int($0.rounded())) }
                            ),
                            in: maxClipCharsRange
                        )
                        .frame(width: 220)
                        Text("\(settings.maxClipChars) 字")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 64, alignment: .trailing)
                    }
                }

                // 0 在最左边：默认值必须是"什么都不限制"，否则用户会莫名丢内容。
                LabeledContent("最少字符数") {
                    HStack(spacing: 10) {
                        Slider(
                            value: Binding(
                                get: { Double(settings.minClipChars) },
                                set: { settings.setMinClipChars(Int($0.rounded())) }
                            ),
                            in: minClipCharsRange
                        )
                        .frame(width: 220)
                        Text(settings.minClipChars == 0 ? "不限制" : "\(settings.minClipChars) 字")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 64, alignment: .trailing)
                    }
                }

                Text("超过「最多字符数」的内容直接跳过（不截断）；「最少字符数」大于 0 时，短于它的也不记（比如设为 2 就不会收单个字符的误复制）。两者都按字符算，中英一致。历史最多 500 条。调整只影响后续写入，不回溯删除已有数据。清空历史在「通用 → 数据」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 翻译

// MARK: - 天气

/// 天气只有两项必填：API 地址 + 密钥（外加一个城市）。
///
/// 为什么不「开箱即用」：国内能稳定拿到区县级数据、带预警和 AQI 的免费服务，
/// 只有和风一家，而它必须带 Key。设置页把「API 地址」单列出来，是因为
/// 2025 年之后注册的账号都要填自己的专属 Host（`xxx.re.qweatherapi.com`），
/// 公共域名只对老账号有效 —— 填错时接口会返回 403，这里会把原因写清楚。
struct WeatherSettingsView: View {
    let environment: AppEnvironment

    private var settings: SettingsStore { environment.settings }
    private var store: WeatherStore { environment.weather }

    @State private var host = ""
    @State private var key = ""
    @State private var city = ""
    @State private var isVerifying = false
    @State private var statusText: String?

    var body: some View {
        Form {
            Section("和风天气") {
                field("API 地址") {
                    TextField("devapi.qweather.com", text: $host)
                }
                field("密钥") {
                    SecureField("", text: $key)
                }
                field("城市") {
                    TextField("北京，或 101010100", text: $city)
                }

                HStack(spacing: 10) {
                    Button("保存并测试") {
                        commit()
                        Task {
                            isVerifying = true
                            statusText = await store.verify()
                            isVerifying = false
                        }
                    }
                    .controlSize(.small)
                    .disabled(isVerifying)

                    if isVerifying {
                        ProgressView().controlSize(.mini)
                    }
                    Text(statusLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Section("说明") {
                Text("天气组件每间隔 10 分钟自动更新一次（和风免费额度约 5 万次/月）；点组件打开 7 天预报窗口时，每次都会立即拉取最新数据。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("API 地址填和风控制台「项目管理」里给你的 Host，地址和密钥不属于同一账号时接口会返回 403。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("城市可以填中文名、拼音或LocationID（如101010100）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            host = settings.weatherAPIHost
            key = settings.weatherAPIKey
            city = settings.weatherCity
        }
        .onSubmit { commit() }
        .onDisappear { commit() }
    }

    /// 标签紧跟输入框、宽度固定，不跟着窗口两端拉伸（与翻译页的凭据卡片一致）。
    private func field<Field: View>(_ label: String, @ViewBuilder field: () -> Field) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .leading)
            field()
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
            Spacer(minLength: 0)
        }
    }

    private var statusLine: String {
        if let statusText { return statusText }
        guard store.isConfigured else { return "未配置：填好地址、密钥和城市才能取到天气" }
        if let label = Optional(store.cityLabel), !label.isEmpty {
            if let snapshot = store.snapshot {
                let time = snapshot.updatedAt.formatted(date: .omitted, time: .shortened)
                return "\(label) · \(snapshot.tempText) \(snapshot.text) · \(time) 更新"
            }
            return label
        }
        return "已配置"
    }

    /// 只在真的变了才写库：`onDisappear` 也会调这里，无脑赋值会白触发一次重拉。
    private func commit() {
        let normalizedHost = QWeatherClient.normalize(host: host)
        if normalizedHost != settings.weatherAPIHost { settings.weatherAPIHost = normalizedHost }
        if key != settings.weatherAPIKey { settings.weatherAPIKey = key }
        let trimmedCity = city.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedCity != settings.weatherCity { settings.weatherCity = trimmedCity }
        host = normalizedHost
    }
}

struct TranslationSettingsView: View {
    let environment: AppEnvironment

    private var settings: SettingsStore { environment.settings }
    private var service: TranslationService { environment.translationService }

    var body: some View {
        Form {
            Section("引擎") {
                ForEach(TranslationEngineID.allCases, id: \.self) { engine in
                    CredentialCard(
                        engine: engine,
                        service: service,
                        isActive: settings.translationEngine == engine,
                        onSelect: {
                            settings.translationEngine = engine
                            service.activeEngine = engine
                        }
                    )
                }
            }

            Section("默认") {
                Picker("默认目标语言", selection: Binding(
                    get: { settings.targetLanguage },
                    set: { settings.targetLanguage = $0 }
                )) {
                    ForEach(LanguageCatalog.options) { option in
                        Text(option.name).tag(option.code)
                    }
                }

                Toggle("优先使用引擎 TTS（失败时使用系统合成）", isOn: Binding(
                    get: { settings.prefersProviderTTS },
                    set: { settings.prefersProviderTTS = $0 }
                ))
            }
        }
        .formStyle(.grouped)
    }
}

private struct CredentialCard: View {
    let engine: TranslationEngineID
    let service: TranslationService
    let isActive: Bool
    let onSelect: () -> Void

    @State private var appID: String = ""
    @State private var secret: String = ""
    @State private var isVerifying = false
    @State private var statusText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(engine.displayName)
                    .font(.system(size: 13, weight: .semibold))
                if isActive {
                    Text("默认")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                }
                Spacer()
                Button("使用此引擎") { onSelect() }
                    .controlSize(.small)
                    .disabled(isActive)
                Button("测试连接") {
                    commit()
                    Task {
                        isVerifying = true
                        let result = await service.verify(engine)
                        isVerifying = false
                        statusText = result.label
                    }
                }
                .controlSize(.small)
                .disabled(isVerifying)
            }

            VStack(alignment: .leading, spacing: 8) {
                credentialField("APP ID") {
                    TextField("", text: $appID)
                }
                credentialField("密钥") {
                    SecureField("", text: $secret)
                }
            }

            HStack(spacing: 6) {
                if isVerifying {
                    ProgressView().controlSize(.mini)
                }
                Text(statusText ?? service.verificationStatus(for: engine).label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .onAppear {
            let credentials = service.credentials(for: engine)
            appID = credentials.appID
            secret = credentials.secret
        }
        .onSubmit { commit() }
        .onDisappear { commit() }
    }

    private var statusColor: Color {
        switch service.verificationStatus(for: engine) {
        case .unconfigured: .secondary
        case .verified: .green
        case .failed: .red
        }
    }

    /// 标签紧跟输入框、宽度固定，不跟着窗口两端对齐拉伸。
    private func credentialField<Field: View>(
        _ label: String,
        @ViewBuilder field: () -> Field
    ) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)
            field()
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 280)
            Spacer(minLength: 0)
        }
    }

    private func commit() {
        service.save(
            credentials: TranslateCredentials(appID: appID, secret: secret),
            for: engine
        )
        statusText = service.verificationStatus(for: engine).label
    }
}

// MARK: - SSH

/// SSH 的设置项刻意只有三组：连接、终端外观、常用目录。
///
/// 主机本身（地址 / 端口 / 认证 / 密码）**不在这里** —— 它们是数据不是配置，
/// 归 SSH 窗口的主机管理页；设置页只放"整个模块共用"的偏好。
/// 卡片显示哪三台同理，是集合级设置，走 SSH 窗口底部的「卡片」小窗口。
/// 唤出快捷键也不在这里：它是全局快捷键，统一在「快捷键」页录制。
/// 关窗即断开会话这类行为没有开关，不占设置项。
struct SSHSettingsView: View {
    let environment: AppEnvironment

    private var settings: SettingsStore { environment.settings }
    private var store: SSHStore { environment.sshStore }

    var body: some View {
        Form {
            Section("连接") {
                Toggle("首次连接自动接受主机指纹", isOn: Binding(
                    get: { settings.sshAutoAcceptHostKey },
                    set: { settings.sshAutoAcceptHostKey = $0 }
                ))

                Text("新主机直接信任并记进 known_hosts，终端里不再问 yes/no，保存的密码也能一次填上。已记录过的指纹照旧严格比对，指纹变了会拒绝连接。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if !settings.sshAutoAcceptHostKey {
                    Text("关闭后：首次连接要在终端里输入 yes 确认一次，那一次密码也需要手输。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("终端") {
                LabeledContent("字号") {
                    Picker("", selection: Binding(
                        get: { settings.sshFontSize },
                        set: { settings.sshFontSize = $0 }
                    )) {
                        ForEach(SettingsStore.sshFontSizeOptions, id: \.self) { size in
                            Text(Self.fontLabel(size)).tag(size)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                }

                LabeledContent("滚回行数") {
                    Picker("", selection: Binding(
                        get: { settings.sshScrollback },
                        set: { settings.sshScrollback = $0 }
                    )) {
                        ForEach(SettingsStore.sshScrollbackOptions, id: \.self) { lines in
                            Text(verbatim: "\(lines) 行").tag(lines)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                }

                Text("滚回行数在开新标签时生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("常用目录") {
                ForEach(store.bookmarks, id: \.self) { path in
                    LabeledContent {
                        HStack(spacing: 6) {
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                            } label: {
                                Image(systemName: "folder").font(.system(size: 11))
                            }
                            .buttonStyle(.borderless)
                            .help("在访达中打开")

                            Button {
                                store.removeBookmark(path: path)
                            } label: {
                                Image(systemName: "minus.circle").font(.system(size: 11))
                            }
                            .buttonStyle(.borderless)
                            .help("移出常用")
                        }
                    } label: {
                        Text((path as NSString).abbreviatingWithTildeInPath)
                            .font(.system(size: 12, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(path)
                    }
                }

                if store.bookmarks.isEmpty {
                    Text("还没有常用目录。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button("添加目录…") { addDirectory() }
            }
        }
        .formStyle(.grouped)
    }

    private static func fontLabel(_ size: Double) -> String {
        size == size.rounded() ? "\(Int(size)) pt" : String(format: "%.1f pt", size)
    }

    private func addDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            store.addBookmark(path: url.path)
        }
    }
}

// MARK: - 关于

struct AboutSettingsView: View {
    @State private var showLicenses = false

    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "wand.and.stars")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(Color.accentColor)
            Text("MacTools")
                .font(.system(size: 24, weight: .semibold, design: .rounded))
            Text("MacOS工具集 · 版本 \(version)")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("剪贴板 · 截图 · 翻译 · 计算器 · JSON · 日历 · 快捷应用")
                .font(.caption)
                .foregroundStyle(.tertiary)

            Button("开源许可") { showLicenses = true }
                .buttonStyle(.link)
                .font(.caption)

            Spacer()
            Text("© 2026 MacTools. Developed by liu-nian.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showLicenses) {
            LicensesView()
        }
    }
}

private struct LicensesView: View {
    @Environment(\.dismiss) private var dismiss

    private let items: [(String, String)] = [
        ("GRDB.swift", "MIT License · Copyright © Gwendal Roué"),
        ("SoulverCore", "SoulverCore 商业授权（分发需自行购买授权）· Copyright © Zac Cohan"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("开源许可")
                .font(.title3.weight(.semibold))
            ForEach(items, id: \.0) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.0).font(.system(size: 12, weight: .semibold))
                    Text(item.1).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460, height: 260)
    }
}
