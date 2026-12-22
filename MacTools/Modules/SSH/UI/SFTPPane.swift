import AppKit
import SwiftUI

/// SFTP 双栏：左边本机、右边服务器、中间只有两个动作（上传 / 下载）。
///
/// 为什么不做工具栏和右键大菜单：这类工具的最高频动作只有三个 ——
/// 进目录、传文件、删东西。其余（改权限、重命名、编辑）都放进右键，
/// 让主界面保持"一眼看完"。
struct SFTPPane: View {

    @Bindable var session: SFTPSession

    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var pendingDelete: SFTPEntry?
    /// 有文件正被拖到右栏上方。整块高亮 + 一句"松手传到哪"。
    @State private var isDropTargeted = false

    /// 两栏各自记排序：本地按大小排、远端按时间排是很常见的组合，共用一个会把另一栏也带着跳。
    @State private var localSort = SFTPFileSort()
    @State private var remoteSort = SFTPFileSort()

    /// 三列的宽度。表头和每一行共用这组数字，列才对得齐（改一处两处一起变）。
    private enum Column {
        static let icon: CGFloat = 14
        static let spacing: CGFloat = 7
        static let horizontal: CGFloat = 10
        static let modified: CGFloat = 72
        static let size: CGFloat = 48
    }

    private var localItems: [LocalItem] { localSort.sorted(session.localItems) }
    private var remoteItems: [SFTPEntry] { remoteSort.sorted(session.remoteItems) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                localColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                transferColumn
                Divider()
                remoteColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // 连不上时右栏已经是一整块说明，再留一条空状态栏会像"还在加载"。
            if session.phase != .failed {
                statusBar
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("新建文件夹", isPresented: $showNewFolder) {
            TextField("名称", text: $newFolderName)
            Button("创建") {
                session.createRemoteFolder(named: newFolderName)
                newFolderName = ""
            }
            Button("取消", role: .cancel) { newFolderName = "" }
        } message: {
            Text("创建在 \(session.remotePath)")
        }
        .confirmationDialog(
            "删除「\(pendingDelete?.name ?? "")」？",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            )
        ) {
            Button("删除", role: .destructive) {
                session.deleteRemoteSelection()
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("服务端文件删除后不可恢复。")
        }
    }

    // MARK: - 本地

    private var localColumn: some View {
        VStack(spacing: 0) {
            localHeader
            Divider()
            if !session.bookmarks.isEmpty {
                bookmarkBar
                Divider()
            }
            columnHeader(sort: $localSort)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(localItems) { item in
                        SFTPFileRow(
                            symbol: item.iconName,
                            name: item.name,
                            modified: item.modified,
                            size: item.isDirectory ? nil : item.size,
                            isDirectory: item.isDirectory,
                            isSelected: session.localSelection == item.url,
                            onSelect: { session.localSelection = item.url },
                            onOpen: { session.openLocal(item) }
                        ) {
                            Button(item.isDirectory ? "上传整个目录到服务器" : "上传到服务器") {
                                session.localSelection = item.url
                                session.uploadSelection()
                            }
                            Button("在访达中显示") {
                                NSWorkspace.shared.activateFileViewerSelecting([item.url])
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if let localNotice = session.localNotice {
                    localErrorState(localNotice)
                } else if localItems.isEmpty {
                    // 空目录的两种"空"要说清：被「隐藏点文件」挡掉和真的没东西，
                    // 在用户眼里都长成一张白纸。
                    columnEmpty(session.localOnlyHiddenFiles
                                ? "只有点文件 · 点栏头的「眼睛」显示"
                                : "这个目录是空的")
                }
            }
        }
    }

    /// 本地那栏读不出来时的状态卡（`~/Documents` 没拿到「文稿」权限就是这一屏）。
    ///
    /// 必须给"打开系统设置"和"重试"两个按钮：只说一句"没有权限"的话，
    /// 用户得自己摸清是系统设置里哪一页、哪一个开关。
    private func localErrorState(_ text: String) -> some View {
        VStack(spacing: 9) {
            Image(systemName: "lock.doc")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .frame(maxWidth: 300)
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Button("打开系统设置") { session.openFilesAndFoldersSettings() }
                Button("重试") { session.loadLocal() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 两栏共用的空态。空列表不给一句话，用户会以为是加载失败。
    private func columnEmpty(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }

    private var canLocalUp: Bool {
        session.localPath.path != "/" && session.localPath.pathComponents.count > 1
    }

    private var localHeader: some View {
        HStack(spacing: 4) {
            HeaderIconButton(symbol: "chevron.up", help: "上一级目录") {
                session.localUp()
            }
            .disabled(!canLocalUp)

            Text((session.localPath.path as NSString).abbreviatingWithTildeInPath)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
                .help(session.localPath.path)

            Spacer(minLength: 4)

            // 点文件（.env / .htaccess / .github）常常正是要传的东西，默认显示；
            // 嫌 `.DS_Store` 碍眼时再一键收起。开关状态跨标签记住。
            HeaderIconButton(
                symbol: session.showsHiddenLocal ? "eye" : "eye.slash",
                help: session.showsHiddenLocal ? "隐藏点文件（.env、.gitignore…）" : "显示点文件（.env、.gitignore…）"
            ) {
                session.showsHiddenLocal.toggle()
            }

            HeaderIconButton(symbol: "bookmark", help: "把当前目录加入常用") {
                session.addBookmark()
            }

            HeaderIconButton(symbol: "folder", help: "选择目录…") {
                chooseLocalDirectory()
            }

            HeaderIconButton(symbol: "arrow.clockwise", help: "刷新") {
                session.loadLocal()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(Color.primary.opacity(0.02))
    }

    /// 表头：三列都可点，点一下换一列、再点同一列翻方向。
    ///
    /// 它是列表的一部分而不是栏头（路径栏）的一部分：路径栏那排按钮是"对目录做什么"，
    /// 表头是"这堆东西怎么排"，两件事混在一行会让人以为排序按钮也在改目录。
    private func columnHeader(sort: Binding<SFTPFileSort>) -> some View {
        HStack(spacing: Column.spacing) {
            // 占位：和行里的文件图标同宽，"名称"的左边才能和文件名对齐。
            Color.clear
                .frame(width: Column.icon)

            columnCell(.name, sort: sort)
                .frame(maxWidth: .infinity, alignment: .leading)
            columnCell(.modified, sort: sort)
                .frame(width: Column.modified, alignment: .leading)
            columnCell(.size, sort: sort)
                .frame(width: Column.size, alignment: .trailing)
        }
        .padding(.horizontal, Column.horizontal)
        .frame(height: 20)
        .background(Color.primary.opacity(0.02))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1)
        }
    }

    private func columnCell(_ column: SFTPFileSort.Column, sort: Binding<SFTPFileSort>) -> some View {
        SFTPColumnHeader(
            column: column,
            isActive: sort.wrappedValue.column == column,
            ascending: sort.wrappedValue.ascending
        ) {
            sort.wrappedValue.toggle(column)
        }
    }

    private var bookmarkBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(session.bookmarks, id: \.self) { path in
                    Button {
                        session.localPath = URL(fileURLWithPath: path)
                        session.loadLocal()
                    } label: {
                        Text((path as NSString).abbreviatingWithTildeInPath)
                            .font(.system(size: 10))
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(path)
                    .contextMenu {
                        Button("移出常用", role: .destructive) { session.removeBookmark(path) }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
    }

    private func chooseLocalDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = session.localPath
        panel.prompt = "选择"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.localPath = url
        session.localSelection = nil
        session.loadLocal()
    }

    // MARK: - 中间

    private var transferColumn: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            // 左右布局就用左右箭头：两个栏是横向排的，上/下会让人以为
            // 是在"往上一级目录/往下一级目录"。
            transferButton(
                symbol: "arrow.right",
                title: canUpload ? "上传「\(uploadName)」到服务器（→）" : "先在左侧选中一项",
                enabled: canUpload
            ) {
                session.uploadSelection()
            }
            transferButton(
                symbol: "arrow.left",
                title: canDownload ? "下载「\(downloadName)」到本机（←）" : "先在右侧选中一项",
                enabled: canDownload
            ) {
                session.downloadSelection()
            }
            Spacer(minLength: 0)
        }
        .frame(width: 46)
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.015))
    }

    private var uploadName: String { session.localSelection?.lastPathComponent ?? "" }
    private var downloadName: String {
        guard let path = session.remoteSelection else { return "" }
        return session.remoteItems.first { $0.path == path }?.name ?? ""
    }

    /// 目录也能传了（递归整个子目录），所以这里只判断"有没有选中"。
    private var canUpload: Bool { session.localSelection != nil }

    private var canDownload: Bool {
        guard let path = session.remoteSelection else { return false }
        return session.remoteItems.contains { $0.path == path }
    }

    private func transferButton(
        symbol: String,
        title: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        TransferButton(symbol: symbol, help: title, enabled: enabled, action: action)
    }

    // MARK: - 远端

    private var canRemoteUp: Bool {
        session.phase == .ready && session.remotePath != "/" && !session.remotePath.isEmpty
    }

    private var remoteColumn: some View {
        VStack(spacing: 0) {
            remoteHeader
            Divider()
            if session.phase == .failed {
                failedState
            } else {
                columnHeader(sort: $remoteSort)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(remoteItems) { entry in
                            SFTPFileRow(
                                symbol: entry.iconName,
                                name: entry.name,
                                modified: entry.modified,
                                size: entry.isDirectory ? nil : entry.size,
                                isDirectory: entry.isDirectory,
                                isSelected: session.remoteSelection == entry.path,
                                onSelect: { session.remoteSelection = entry.path },
                                onOpen: { session.openRemote(entry) }
                            ) {
                                Button(entry.isDirectory ? "下载整个目录到本机" : "下载到本机") {
                                    session.remoteSelection = entry.path
                                    session.downloadSelection()
                                }
                                Button(entry.isDirectory ? "打开" : "下载并在访达中显示") {
                                    if entry.isDirectory {
                                        session.openRemote(entry)
                                    } else {
                                        session.remoteSelection = entry.path
                                        session.downloadSelection(reveal: true)
                                    }
                                }
                                Divider()
                                Button("删除", role: .destructive) {
                                    session.remoteSelection = entry.path
                                    pendingDelete = entry
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if session.remoteItems.isEmpty {
                        if session.phase == .ready {
                            columnEmpty("空目录 · 可以在这里新建文件夹，或把文件拖进来")
                        } else {
                            VStack(spacing: 7) {
                                ProgressView().controlSize(.small)
                                Text("正在列出目录…").font(.system(size: 10.5))
                            }
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
        }
        // 拖拽上传：从访达把文件 / 目录丢到右栏，直接传到当前服务器目录。
        //
        // 挂在整个右栏而不是只有列表面板：路径栏、表头、空白处都算"这一栏"，
        // 拖拽最容易失手偏几像素，只认列表会让人觉得"有时候能传有时候不能"。
        // 用 `.dropDestination(for: URL.self)` 而不是 `.onDrop(of:)`：后者的
        // completion 是 @Sendable 的，要把 MainActor 上的 session 带进去得另包一层。
        .dropDestination(for: URL.self) { urls, _ in
            let items = urls.filter(\.isFileURL)
            guard !items.isEmpty, session.phase == .ready else { return false }
            session.upload(dropped: items)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted, session.phase == .ready {
                dropHighlight
            }
        }
    }

    /// 拖动经过右栏时的整块高亮。
    ///
    /// 拖拽时鼠标下面全是行视图，不给一块明确的提示就分不清"松手会发生什么"、
    /// "是传到这个目录还是传到选中的那个目录"。这里写清楚目标目录。
    private var dropHighlight: some View {
        ZStack {
            Rectangle().fill(Color.accentColor.opacity(0.10))
            VStack(spacing: 7) {
                Image(systemName: "arrow.up.doc.on.clipboard")
                    .font(.system(size: 20, weight: .light))
                Text("松开上传到 \(session.remotePath)")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 20)
            }
            .foregroundStyle(Color.accentColor)
        }
        .overlay {
            Rectangle()
                .strokeBorder(
                    Color.accentColor.opacity(0.7),
                    style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                )
                .padding(3)
        }
        .allowsHitTesting(false)
    }

    private var remoteHeader: some View {
        HStack(spacing: 4) {
            HeaderIconButton(symbol: "chevron.up", help: "上一级目录") {
                session.remoteUp()
            }
            .disabled(!canRemoteUp)

            Text(session.remotePath)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
                .help(session.remotePath)

            Spacer(minLength: 4)

            HeaderIconButton(symbol: "folder.badge.plus", help: "新建文件夹…") {
                newFolderName = ""
                showNewFolder = true
            }
            .disabled(session.phase != .ready)

            HeaderIconButton(symbol: "trash", help: "删除选中项") {
                pendingDelete = session.remoteItems.first { $0.path == session.remoteSelection }
            }
            .disabled(session.remoteSelection == nil)

            HeaderIconButton(symbol: "arrow.clockwise", help: "刷新") {
                Task { await session.reloadRemote() }
            }
            .disabled(session.phase != .ready)
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(Color.primary.opacity(0.02))
    }

    private var failedState: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.tertiary)
            Text("连不上这台主机")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            if let notice = session.notice {
                Text(notice)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
                    .textSelection(.enabled)
            }
            Button("重试") { session.reconnect() }
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 底部

    private var statusBar: some View {
        HStack(spacing: 6) {
            switch session.transfer {
            case .idle:
                // 失败时整条状态栏都不画（见 body）：错误详情只留在右栏的失败态里，
                // 这里再贴一遍就是同一句话出现两次。
                if !noticeText.isEmpty {
                    Text(noticeText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            case .running(let name, let fraction):
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .frame(width: 90)
                Text(verbatim: "\(name) · \(Int(fraction * 100))%")
                    .lineLimit(1)
            case .finished(let name):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("\(name) 已完成")
            case .failed(let message):
                Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                Text(message).lineLimit(1)
            }
            Spacer(minLength: 0)
            if session.phase == .ready {
                Text(verbatim: "\(session.remoteItems.count) 项")
                    .foregroundStyle(.tertiary)
            }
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

    private var noticeText: String {
        if let notice = session.notice { return notice }
        switch session.phase {
        case .connecting: return "正在连接 \(session.host.endpoint)…"
        case .ready: return "单击选中，点击中间的箭头上传文件或目录，也可以右键上传，或直接把文件拖到右栏"
        default: return ""
        }
    }
}

// MARK: - 列表行

/// 一行文件。两栏共用同一个行视图，唯一区别是右键菜单。
///
/// 单击选中、双击打开**自己做**，不用 `.onTapGesture(count: 2)`：
/// 一旦视图里同时存在"单击"和"双击"两个手势，SwiftUI 必须等一小段时间
/// 才能确定这是单击还是双击的第一次点击，于是单击高亮会慢半拍（约 0.5s），
/// 看起来像卡住了。这里只挂一个单选手势，用它比较两次点击的间隔。
private struct SFTPFileRow<Menu: View>: View {

    let symbol: String
    let name: String
    let modified: Date?
    let size: UInt64?
    let isDirectory: Bool
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void
    @ViewBuilder var menu: () -> Menu

    @State private var hovering = false
    @State private var lastClick = Date.distantPast

    private static var doubleClickWindow: TimeInterval { 0.35 }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(isDirectory ? Color.accentColor : Color.secondary)
                .frame(width: 14)
            Text(name)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: SFTPTimestamp.text(modified))
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .frame(width: 72, alignment: .leading)
            Text(verbatim: size.map(formatByteSize) ?? "—")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .frame(width: 48, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(height: 22)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(fill)
                .padding(.horizontal, 4)
        )
        .onTapGesture(perform: handleTap)
        // 悬停底色：列表里没有它，鼠标就没法确认"我将要操作的是哪一行"。
        .onHover { hovering = $0 }
        .contextMenu(menuItems: menu)
    }

    private var fill: Color {
        if isSelected { return Color.accentColor.opacity(0.16) }
        return Color.primary.opacity(hovering ? 0.05 : 0)
    }

    private func handleTap() {
        onSelect()
        let now = Date()
        if now.timeIntervalSince(lastClick) < Self.doubleClickWindow {
            lastClick = .distantPast
            onOpen()
        } else {
            lastClick = now
        }
    }
}

// MARK: - 工具按钮

/// 一列表头。悬停有底色、指针变手型，当前排序列后面挂一个方向箭头。
///
/// 箭头只在当前列出现：三列都挂一个灰色的上下箭头，等于告诉用户"三列都在排"。
private struct SFTPColumnHeader: View {

    let column: SFTPFileSort.Column
    let isActive: Bool
    let ascending: Bool
    var action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 2) {
                Text(column.title)
                if isActive {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 7, weight: .bold))
                }
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(isActive ? Color.primary.opacity(0.85) : Color.secondary.opacity(0.85))
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.08 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        }
        .help("按\(column.title)排序（再点一次换方向）")
    }
}

/// 栏头的图标按钮：悬停有底色、指针变手型、带 tooltip。
///
/// 之前是裸 `Image`，看不出能不能点，也看不出是干什么的（只有 `.help`，
/// 而系统 tooltip 要停一秒多才出来）。
private struct HeaderIconButton: View {

    let symbol: String
    let help: String
    var action: () -> Void

    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .medium))
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.primary.opacity(hovering && isEnabled ? 0.10 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(foreground)
        .onHover { inside in
            hovering = inside
            if inside, isEnabled { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        }
        .help(help)
    }

    private var foreground: Color {
        guard isEnabled else { return Color.secondary.opacity(0.4) }
        return hovering ? .primary : .secondary
    }
}

/// 中间那一列的上传/下载按钮。悬停放大一圈，按下缩一点。
private struct TransferButton: View {

    let symbol: String
    let help: String
    let enabled: Bool
    var action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 26, height: 26)
                .background(
                    Circle().fill(enabled
                                  ? Color.accentColor.opacity(hovering ? 0.26 : 0.14)
                                  : Color.primary.opacity(0.05))
                )
                .overlay(
                    Circle().strokeBorder(
                        enabled ? Color.accentColor.opacity(hovering ? 0.55 : 0) : Color.clear,
                        lineWidth: 1
                    )
                )
                .foregroundStyle(enabled ? Color.accentColor : Color.secondary.opacity(0.6))
                .scaleEffect(hovering && enabled ? 1.06 : 1)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { inside in
            hovering = inside
            if inside, enabled { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
    }
}
