import AppKit
import SwiftUI

/// SSH 窗口外壳：左侧主机管理 + 右侧标签区。
///
/// 与岛内那套 Liquid Glass 是两个世界：常规 mac 窗口、系统侧栏材质、原生标题栏与交通灯。
/// 不要把 `GlassBackground` / `NotchShell` 带进来。
struct SSHRootView: View {

    let store: SSHStore
    @Bindable var model: SSHWindowModel
    /// 终端字号、滚回行数这些在设置页里，窗口只读。
    let settings: SettingsStore

    @State private var query = ""
    @State private var sheet: SheetPresentation?
    @State private var status: String?
    @State private var showNewGroup = false
    @State private var newGroupName = ""
    @State private var renaming: SSHGroup?
    @State private var renameText = ""
    @State private var pendingDelete: SSHHost?
    /// 关标签的二次确认。会话连着 / 传着文件时才有值。
    @State private var pendingClose: TabCloseRequest?

    /// 侧栏宽度记在偏好里：拖过一次以后每次开窗都按拖的来。
    /// 存的可能是旧版本写的值 / 手改坏的值，所以读的时候再夹一次范围。
    @AppStorage("ssh.sidebarWidth") private var storedSidebarWidth: Double = SSHColumnWidth.default

    private var sidebarWidth: CGFloat {
        SSHColumnWidth.clamp(CGFloat(storedSidebarWidth))
    }

    private var sidebarWidthBinding: Binding<CGFloat> {
        Binding(get: { sidebarWidth }, set: { storedSidebarWidth = Double($0) })
    }

    /// 侧栏太窄时底部三颗按钮只留图标 —— 否则文字被压成"主…""分…"，
    /// 比图标更难认。图标版靠 tooltip 兜住含义。
    private var isSidebarNarrow: Bool { sidebarWidth < 192 }

    /// 这个窗口里的两个弹窗互斥：编辑主机 / 卡片显示设置。
    /// 用一个 `item` 而不是两个 `.sheet` —— 同一个视图上叠两个 sheet 修饰器只有最后一个生效。
    private struct SheetPresentation: Identifiable {
        let id = UUID()
        let kind: Kind

        enum Kind {
            case host(SSHHostEditor.Mode)
            case quickPicker
        }
    }

    /// 一次待确认的关标签动作（可能一次关多个：关闭其他 / 关闭全部）。
    ///
    /// 批量关只合成**一条**确认：三个标签连着就弹三次窗，等于教用户闭眼点"关闭"，
    /// 那这个确认就白做了。
    private struct TabCloseRequest: Identifiable {
        let id = UUID()
        let ids: [UUID]
        let title: String
        let message: String
    }

    /// 侧栏分组。`group == nil` 是"未分组"，id 固定为 `ungrouped` 以保持展开状态稳定。
    private struct HostSection: Identifiable {
        var id: String { group?.id ?? "ungrouped" }
        var group: SSHGroup?
        var hosts: [SSHHost]
    }

    /// 详情页的"上次连接"。固定成 `yyyy年MM月dd日 HH:mm:ss`，
    /// 不走 `formatted(date:time:)` —— 那个会跟着系统区域设置变成
    /// "2026/11/15 14:39" 或 "15 Nov 2026"，同一个界面里出现两种风格。
    /// 24 小时制是终端工具的习惯（日志里也都是这么写的）。
    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy年MM月dd日 HH:mm:ss"
        return formatter
    }()

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: sidebarWidth)
            SSHColumnSplitter(width: sidebarWidthBinding)
                // 拖拽热区比线宽，超出 1pt 的两侧；不让后面的 detail 盖住右侧那 5pt。
                .zIndex(1)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 860, minHeight: 520)
        .task {
            #if DEBUG
            // 仅用于抓弹窗版式快照（quick / editor），正常运行不会命中。
            guard let target = ProcessInfo.processInfo.environment["MACTOOLS_DEBUG_SSH_SHEET"]
            else { return }
            try? await Task.sleep(for: .milliseconds(400))
            switch target {
            case "quick":
                sheet = SheetPresentation(kind: .quickPicker)
            case "close":
                // 关标签确认的版式核对：造一条"传输中"的文案，不依赖真连接。
                pendingClose = TabCloseRequest(
                    ids: [],
                    title: "关闭「web-01 · SFTP」？",
                    message: "正在传输「mactools-1.4.2.tar.gz」（42%），关闭会中断传输，已传的部分可能不完整。"
                )
            case "editor":
                // 优先挑一台非 22 端口的主机，用来核对端口不显示千分位。
                if let host = store.hosts.first(where: { $0.port != 22 }) ?? store.hosts.first {
                    sheet = SheetPresentation(kind: .host(.edit(host)))
                } else {
                    sheet = SheetPresentation(kind: .host(.create(groupID: nil)))
                }
            default:
                break
            }
            #endif
        }
        .sheet(item: $sheet) { presentation in
            switch presentation.kind {
            case .host(let mode):
                SSHHostEditor(
                    mode: mode,
                    groups: store.groups,
                    autoAcceptHostKey: settings.sshAutoAcceptHostKey,
                    onSave: { host in save(host) },
                    onCancel: { sheet = nil }
                )
            case .quickPicker:
                SSHQuickPicker(store: store, onClose: { sheet = nil })
            }
        }
        .alert("新建分组", isPresented: $showNewGroup) {
            TextField("分组名称", text: $newGroupName)
            Button("创建") {
                if store.addGroup(named: newGroupName) == nil {
                    flash("分组名称为空或已存在")
                }
                newGroupName = ""
            }
            Button("取消", role: .cancel) { newGroupName = "" }
        }
        .alert("重命名分组", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("分组名称", text: $renameText)
            Button("保存") {
                if let group = renaming { store.renameGroup(id: group.id, to: renameText) }
                renaming = nil
            }
            Button("取消", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(
            "删除主机「\(pendingDelete?.name ?? "")」？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            )
        ) {
            Button("删除", role: .destructive) {
                if let host = pendingDelete { store.delete(hostID: host.id) }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("只删除这台主机的记录，不影响服务器上的任何东西。")
        }
    }

    // MARK: - 左栏

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchField
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 6)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        sectionHeader(section)
                        if section.hosts.isEmpty {
                            emptyGroupRow(section)
                        } else {
                            ForEach(section.hosts) { host in
                                hostRow(host)
                            }
                        }
                        Color.clear.frame(height: 6)
                    }
                    if sections.isEmpty {
                        emptySidebar
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }

            Divider()

            HStack(spacing: isSidebarNarrow ? 12 : 10) {
                footerButton("主机", symbol: "plus", help: "新建主机（也可在分组标题上右键，直接建到该组）") {
                    sheet = SheetPresentation(kind: .host(.create(groupID: nil)))
                }

                footerButton("分组", symbol: "folder.badge.plus", help: "新建分组") {
                    showNewGroup = true
                }

                // 卡片显示的**唯一**入口：一个把全部主机列出来的小窗口。
                // 不做成每台主机一个开关，是因为"卡片上放哪三台"是集合级决策。
                footerButton("卡片", symbol: "rectangle.split.3x1", help: "选择显示在岛内卡片上的主机（最多 3 台）") {
                    sheet = SheetPresentation(kind: .quickPicker)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, isSidebarNarrow ? 10 : 12)
            .padding(.vertical, 8)
        }
        .background {
            VisualEffectBackground(material: .sidebar, blending: .behindWindow)
                .ignoresSafeArea()
        }
    }

    /// 侧栏底部那颗按钮。
    ///
    /// 窄栏只画图标：三个中文按钮挤在 184pt 里会被压成"主…""分…"，
    /// 还不如一个图标 + tooltip 清楚。宽栏正常显示文字。
    private func footerButton(
        _ title: String,
        symbol: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            if isSidebarNarrow {
                Image(systemName: symbol)
                    .font(.system(size: 12))
                    .frame(width: 18, height: 16)
            } else {
                Label(title, systemImage: symbol)
                    .font(.system(size: 11))
            }
        }
        .buttonStyle(.borderless)
        .help(help)
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            TextField("搜索主机", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }

    private func sectionHeader(_ section: HostSection) -> some View {
        HStack(spacing: 4) {
            Text(section.group?.name ?? "未分组")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(verbatim: "\(section.hosts.count)")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 3)
        .contentShape(Rectangle())
        .contextMenu {
            if let group = section.group {
                Button("重命名…") {
                    renameText = group.name
                    renaming = group
                }
                Button("删除分组", role: .destructive) {
                    store.deleteGroup(id: group.id)
                }
                Divider()
            }
            Button("在此分组新建主机") {
                sheet = SheetPresentation(kind: .host(.create(groupID: section.group?.id)))
            }
        }
    }

    /// 空分组下的一行占位。分组常驻侧栏之后，空组不能只是一片空白 ——
    /// 给一条"直接在这个组里建主机"的路，比"点底部新建、再回表单里选分组"快一步。
    private func emptyGroupRow(_ section: HostSection) -> some View {
        Button {
            sheet = SheetPresentation(kind: .host(.create(groupID: section.group?.id)))
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .semibold))
                Text("新建主机")
                    .font(.system(size: 11))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.tertiary)
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("在这个分组里新建主机")
    }

    private func hostRow(_ host: SSHHost) -> some View {
        SSHHostListRow(
            host: host,
            // 与标签栏同一套状态：连上就绿，正在连就橙。侧栏是做"这台连没连"判断的地方，
            // 比在标签栏里一个个找更省事。
            phase: model.sessions.phase(hostID: host.id),
            isSelected: model.selection == host.id,
            onSelect: { model.selection = host.id },
            onOpen: { forceNew in
                // ⌥ 双击 = 同一台主机再开一个会话（默认复用已开的标签）。
                connect(host, forceNew: forceNew)
            }
        ) {
            Button("连接") { connect(host) }
            Button("在新标签中连接") { connect(host, forceNew: true) }
            Button("打开 SFTP") { openSFTP(host) }
            Button("复制 SSH 命令") { copyCommand(host) }
            Divider()
            Button("编辑…") {
                model.selection = host.id
                sheet = SheetPresentation(kind: .host(.edit(host)))
            }
            Divider()
            Button("删除", role: .destructive) { pendingDelete = host }
        }
    }

    private var emptySidebar: some View {
        VStack(spacing: 5) {
            Image(systemName: query.isEmpty ? "terminal" : "magnifyingglass")
                .font(.system(size: 16, weight: .light))
                .foregroundStyle(.tertiary)
            Text(query.isEmpty ? "还没有主机" : "没有匹配的主机")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    // MARK: - 右侧

    private var detail: some View {
        VStack(spacing: 0) {
            // 没有标签时不画标签栏 —— 一条空带只会显得界面"缺东西"。
            if !model.sessions.isEmpty {
                SSHTabBar(
                    manager: model.sessions,
                    store: store,
                    onOpenHost: { connect($0) },
                    onClose: { requestClose([$0], title: closeTitle([$0])) },
                    onCloseOthers: { kept in
                        let ids = model.sessions.tabs.map(\.id).filter { $0 != kept }
                        requestClose(ids, title: closeTitle(ids, verb: "关闭其他"))
                    },
                    onCloseAll: {
                        let ids = model.sessions.tabs.map(\.id)
                        requestClose(ids, title: closeTitle(ids, verb: "关闭全部"))
                    }
                )
            }

            ZStack {
                // 终端视图全部留在层级里，切换只改 opacity。
                // 用 `if` 拆掉会丢滚回内容，更会让远端程序状态消失
                // （在 vim 里切个标签回来发现变成 shell 了）。
                ForEach(model.sessions.terminalTabs) { session in
                    TerminalPane(
                        session: session,
                        isActive: session.id == model.sessions.activeID,
                        fontSize: settings.sshFontSize
                    )
                    .opacity(session.id == model.sessions.activeID ? 1 : 0)
                    .allowsHitTesting(session.id == model.sessions.activeID)
                    .zIndex(session.id == model.sessions.activeID ? 1 : 0)
                }

                ForEach(model.sessions.sftpTabs) { session in
                    SFTPPane(session: session)
                        .opacity(session.id == model.sessions.activeID ? 1 : 0)
                        .allowsHitTesting(session.id == model.sessions.activeID)
                        .zIndex(session.id == model.sessions.activeID ? 1 : 0)
                }

                if model.sessions.isEmpty {
                    if let host = model.selection.flatMap({ store.host(id: $0) }) {
                        hostDetail(host)
                    } else {
                        emptyDetail
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            statusBar
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(shortcuts)
        // 关标签的确认挂在右侧这棵树上（不和侧栏那几个 alert 抢同一个 modifier 槽位）。
        .alert(
            pendingClose?.title ?? "关闭标签？",
            isPresented: Binding(
                get: { pendingClose != nil },
                set: { if !$0 { pendingClose = nil } }
            ),
            presenting: pendingClose
        ) { request in
            Button("关闭", role: .destructive) { performClose(request) }
            Button("取消", role: .cancel) { pendingClose = nil }
        } message: { request in
            Text(request.message)
        }
    }

    /// 窗口级快捷键。挂在 background 里的隐藏按钮上 —— macOS 上
    /// SwiftUI 的 `keyboardShortcut` 就是靠这个注册到窗口的 key equivalent 系统。
    private var shortcuts: some View {
        Group {
            // ⌘W 的语义取决于有没有标签：有就关标签，没有才关窗口。
            Button("关闭标签") {
                if let id = model.sessions.activeID {
                    requestClose([id], title: closeTitle([id]))
                } else {
                    NSApp.keyWindow?.performClose(nil)
                }
            }
            .keyboardShortcut("w", modifiers: .command)

            ForEach(1...9, id: \.self) { index in
                Button("标签 \(index)") { model.sessions.select(index: index - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
            }

            // ⌘T 的语义和终端一致：在当前这台机器上再开一个会话（不是"挑一台主机"）。
            // 挑主机走标签栏末位的 + 菜单。
            Button("新建标签") {
                let host = model.selection.flatMap { store.host(id: $0) } ?? store.hosts.first
                if let host { connect(host, forceNew: true) }
            }
            .keyboardShortcut("t", modifiers: .command)

            Button("上一个标签") { model.sessions.select(offset: -1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("下一个标签") { model.sessions.select(offset: 1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
        }
        .hidden()
    }

    private var emptyDetail: some View {
        VStack(spacing: 10) {
            Image(systemName: "terminal")
                .font(.system(size: 38, weight: .ultraLight))
                .foregroundStyle(.tertiary)
            Text(store.hosts.isEmpty ? "还没有主机" : "选择一台主机")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text(store.hosts.isEmpty ? "先添加一台，之后双击即可连接" : "左侧单击查看，双击连接（⌥ 双击再开一个会话）")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            if store.hosts.isEmpty {
                Button("新建主机…") {
                    sheet = SheetPresentation(kind: .host(.create(groupID: nil)))
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func hostDetail(_ host: SSHHost) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(host.name)
                    .font(.system(size: 22, weight: .semibold))
                Text(host.endpoint)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            VStack(alignment: .leading, spacing: 8) {
                infoRow("认证", authLabel(host))
                infoRow("分组", store.groups.first { $0.id == host.groupID }?.name ?? "未分组")
                if let remark = host.remark, !remark.isEmpty {
                    infoRow("备注", remark)
                }
                infoRow("上次连接", host.lastConnectedAt.map {
                    Self.timestampFormatter.string(from: $0)
                } ?? "从未")
                // 卡位（哪三台显示在岛内卡片上）是集合级设置，只在侧栏底部的
                // 「卡片」小窗口里改，详情页不再重复显示一遍状态。
            }

            HStack(spacing: 8) {
                Button("连接") { connect(host) }
                    .keyboardShortcut(.defaultAction)
                Button("打开 SFTP") { openSFTP(host) }
                Button("编辑…") {
                    sheet = SheetPresentation(kind: .host(.edit(host)))
                }
                Button("复制 SSH 命令") { copyCommand(host) }
                Spacer(minLength: 0)
            }

            Text("双击主机直接连接，⌥ 双击再开一个会话；⌘1–9 切标签，⌘W 关当前标签。")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)

            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    /// 详情页那一行"认证"。三种口径要和表单一致，别一边说"密码"一边说"自动"。
    private func authLabel(_ host: SSHHost) -> String {
        switch host.authKind {
        case .automatic:
            return "自动（agent / 默认私钥 / 终端里输入）"
        case .password:
            return "密码"
        case .key:
            if let path = host.identityPath, !path.isEmpty {
                return "密钥 · \(path)"
            }
            return "密钥 · 未选择（ssh 会用默认私钥）"
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
                .textSelection(.enabled)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 6) {
            if let session = model.sessions.active {
                Text(session.subtitle)
                    .foregroundStyle(.secondary)
                Text("·").foregroundStyle(.tertiary)
                phaseLabel(session)
            } else {
                Text(status ?? "\(store.hosts.count) 台主机 · \(store.groups.count) 个分组")
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 22)
        .background(Color.primary.opacity(0.03))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)
        }
    }

    @ViewBuilder
    private func phaseLabel(_ session: any SSHTab) -> some View {
        switch session.tabPhase {
        case .idle:
            Text("准备中").foregroundStyle(.tertiary)
        case .connecting:
            Text("连接中…").foregroundStyle(.orange)
        case .ready:
            Text("已连接").foregroundStyle(.green)
        case .detached:
            Text("已断开 · 按 ↵ 重连").foregroundStyle(.secondary)
        case .failed:
            Text(session.failureReason ?? "连接失败").foregroundStyle(.red).lineLimit(1)
        }
    }

    // MARK: - 关标签

    /// 关标签一律走这里：**先判断有没有活动会话**，有就先问一句。
    ///
    /// 标签上的 × 只有 13pt，误点一下就断了；SFTP 传到一半被关掉，
    /// 远端留半个文件比"多一次点击"糟得多。已经断开 / 连失败的标签不拦 ——
    /// 那种情况没什么可断的，再弹窗只是添乱。
    private func requestClose(_ ids: [UUID], title: String) {
        guard !ids.isEmpty else { return }
        let warnings = ids.compactMap { model.sessions.tab(id: $0)?.closingWarning }
        guard !warnings.isEmpty else {
            ids.forEach { model.sessions.close($0) }
            return
        }
        // 只关一个：贴它的原话（"正在传输 xxx（42%）"这种信息最有用）。
        // 批量关：数一下几个还在活动 —— 三个标签连着弹三次窗，等于教用户闭眼点"关闭"。
        let message = warnings.count == 1
            ? warnings[0]
            : "其中 \(warnings.count) 个标签还有活动会话（已连接或正在传输），关闭会一并中断。"
        pendingClose = TabCloseRequest(ids: ids, title: title, message: message)
    }

    private func performClose(_ request: TabCloseRequest) {
        request.ids.forEach { model.sessions.close($0) }
        pendingClose = nil
    }

    /// 一个标签报它的名字（带类型，同名主机的终端和 SFTP 不能只写「web-01」），
    /// 多个标签报个数。
    private func closeTitle(_ ids: [UUID], verb: String = "关闭") -> String {
        if ids.count == 1, let tab = model.sessions.tab(id: ids[0]) {
            let kind = tab is SFTPSession ? "SFTP" : "终端"
            return "\(verb)「\(tab.title) · \(kind)」？"
        }
        return "\(verb) \(ids.count) 个标签？"
    }

    // MARK: - 行为

    private var sections: [HostSection] {
        let keyword = query.trimmingCharacters(in: .whitespaces).lowercased()
        return store.sections.compactMap { section in
            // 不搜索时连空分组一起展示（"先建组、再放主机"是这个界面的正常顺序）；
            // 搜索时只留命中的分组，否则屏幕上全是空标题。
            if keyword.isEmpty {
                return HostSection(group: section.group, hosts: section.hosts)
            }
            let items = section.hosts.filter {
                $0.name.lowercased().contains(keyword)
                    || $0.host.lowercased().contains(keyword)
                    || $0.username.lowercased().contains(keyword)
            }
            return items.isEmpty ? nil : HostSection(group: section.group, hosts: items)
        }
    }

    private func save(_ host: SSHHost) {
        store.save(host)
        model.selection = host.id
        sheet = nil
    }

    private func connect(_ host: SSHHost, forceNew: Bool = false) {
        guard host.isConfigured else {
            flash("这台主机还没填地址或用户名")
            model.selection = host.id
            sheet = SheetPresentation(kind: .host(.edit(host)))
            return
        }
        model.selection = host.id
        model.sessions.openTerminal(for: host, forceNew: forceNew, scrollback: settings.sshScrollback)
        store.markConnected(hostID: host.id)
        flash("正在连接 \(host.endpoint)…")
    }

    private func openSFTP(_ host: SSHHost) {
        guard host.isConfigured else {
            model.selection = host.id
            sheet = SheetPresentation(kind: .host(.edit(host)))
            return
        }
        model.selection = host.id
        model.sessions.openSFTP(for: host)
        store.markConnected(hostID: host.id)
    }

    private func copyCommand(_ host: SSHHost) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(host.sshCommand, forType: .string)
        flash("已复制：\(host.sshCommand)")
    }

    private func flash(_ message: String) {
        status = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.6))
            if status == message { status = nil }
        }
    }
}

/// 侧栏的一行主机。
///
/// 单独抽出来是为了两个东西：
/// 1. 悬停底色 —— 列表里没有它，鼠标就没法确认"我将要操作的是哪一行"；
/// 2. 单击立刻高亮 —— 原来同时挂了 `.onTapGesture` 和 `.onTapGesture(count: 2)`，
///    SwiftUI 必须先等一个双击窗口（约 0.5s）才能判定第一次点击是不是双击的前半，
///    于是每次单击都要慢半拍才变色。这里只挂单选手势，自己比较两次点击的间隔。
private struct SSHHostListRow<Menu: View>: View {

    let host: SSHHost
    /// 这台主机在当前窗口里的会话状态；`nil` = 没开过（还是灰点）。
    let phase: SSHTabPhase?
    let isSelected: Bool
    let onSelect: () -> Void
    /// 参数是 forceNew（按住 ⌥ 双击时另开一个会话）。
    let onOpen: (Bool) -> Void
    @ViewBuilder var menu: () -> Menu

    @State private var hovering = false
    @State private var lastClick = Date.distantPast

    private static var doubleClickWindow: TimeInterval { 0.35 }

    var body: some View {
        HStack(spacing: 7) {
            // 5.5 而不是 5：和标签栏那颗一样大、一样绿，两处放一起才看得出是同一个意思。
            SSHPhaseDot(phase: phase)

            VStack(alignment: .leading, spacing: 1) {
                Text(host.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(host.endpoint)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            if host.quickIndex != nil {
                Image(systemName: "pin.fill")
                    .font(.system(size: 7))
                    .foregroundStyle(.tertiary)
                    .help("已固定到岛内卡片")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(fill)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: handleTap)
        .onHover { hovering = $0 }
        .contextMenu(menuItems: menu)
    }

    private var fill: Color {
        if isSelected { return Color.accentColor.opacity(hovering ? 0.22 : 0.16) }
        return Color.primary.opacity(hovering ? 0.06 : 0)
    }

    private func handleTap() {
        onSelect()
        let now = Date()
        if now.timeIntervalSince(lastClick) < Self.doubleClickWindow {
            lastClick = .distantPast
            onOpen(NSEvent.modifierFlags.contains(.option))
        } else {
            lastClick = now
        }
    }
}

/// `NSVisualEffectView` 的 SwiftUI 包装。
///
/// 窗口级毛玻璃必须走 AppKit：SwiftUI 的 `.background(.ultraThinMaterial)` 在
/// 常规窗口里会跟窗口背景叠加出一层不透明的灰。
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blending: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
    }
}

// MARK: - 分栏

/// 侧栏宽度：默认值、可拖范围，以及"从偏好里读出来时再夹一次"。
///
/// 抽成独立类型是为了能被自检覆盖 —— 拖动这条路径本身没法在自检里跑，
/// 但"越界要夹住、NaN 要落回默认"是可以断言的，也是唯一会写坏偏好的地方。
enum SSHColumnWidth {
    /// 208：主机名 + 地址两行，原来 240 里有约 30pt 是空气。
    static let `default`: CGFloat = 208
    /// 下限卡在底部三颗按钮还能放图标的位置（再窄就只剩"主…"）；
    /// 上限留够内容区 —— 窗口 minWidth 是 860，320 时右侧仍有 540。
    static let min: CGFloat = 184
    static let max: CGFloat = 320

    static func clamp(_ value: CGFloat) -> CGFloat {
        // NaN / 无穷：`defaults` 被手改、或者旧版本写过脏值时才可能出现。
        guard value.isFinite else { return `default` }
        return Swift.min(Swift.max(value, min), max)
    }
}

/// 侧栏与内容之间的分隔线，可拖拽调宽。
///
/// 三处细节：
/// - **热区用 overlay 外扩到 11pt**：1pt 的线抓不住，而 overlay 不参与布局 ——
///   换成 `frame(width: 11)` 会在两侧各留 5pt 透明带，看起来像侧栏和内容之间有条缝。
/// - **横向光标用 push/pop 成对**：用一个 state 记着推没推，漏掉一次就会让
///   调整光标赖在整个窗口上不走。
/// - **双击归位**：拖歪了有地方退回去。只有双击、没有单击，所以不存在
///   "单击要等双击窗口"那 0.5 秒（那个坑见 AGENTS.md）。
private struct SSHColumnSplitter: View {

    @Binding var width: CGFloat

    @State private var dragStart: CGFloat?
    @State private var hovering = false
    @State private var cursorPushed = false

    private var isActive: Bool { hovering || dragStart != nil }

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(isActive ? 0.20 : 0.09))
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .overlay {
                Color.clear
                    .frame(width: 11)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        hovering = inside
                        if inside, !cursorPushed {
                            NSCursor.resizeLeftRight.push()
                            cursorPushed = true
                        } else if !inside, cursorPushed {
                            NSCursor.pop()
                            cursorPushed = false
                        }
                    }
                    .gesture(
                        // minimumDistance 1 而不是 0：留一点余量给双击，否则按下就开拖。
                        DragGesture(minimumDistance: 1)
                            .onChanged { value in
                                if dragStart == nil { dragStart = width }
                                let start = dragStart ?? width
                                width = SSHColumnWidth.clamp(start + value.translation.width)
                            }
                            .onEnded { _ in dragStart = nil }
                    )
                    .onTapGesture(count: 2) { width = SSHColumnWidth.default }
            }
            .help("拖动调整宽度，双击恢复默认")
    }
}
