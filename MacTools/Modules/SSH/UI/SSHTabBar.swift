import SwiftUI

/// 自绘标签栏。
///
/// 不用 `NSTabView` 也不用系统的 window tabbing：这两者都没办法把
/// "SSH 终端"和"SFTP 文件管理"混在一条栏里，也没办法做出我们要的状态点。
/// 自绘的代价只是这一百来行。
struct SSHTabBar: View {

    @Bindable var manager: SSHSessionManager
    let store: SSHStore
    var onOpenHost: (SSHHost) -> Void
    /// 关闭一律走外层（`SSHRootView.requestClose`）：它要先问一句"这个会话还连着，真要关？"。
    /// 批量关（其他 / 全部）同理 —— 合成一条确认，而不是连弹三个窗。
    var onClose: (UUID) -> Void
    var onCloseOthers: (UUID) -> Void
    var onCloseAll: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(manager.tabs, id: \.id) { session in
                        SSHTabItem(
                            session: session,
                            isActive: manager.activeID == session.id,
                            onSelect: { manager.select(session.id) },
                            onClose: { onClose(session.id) },
                            onCloseOthers: { onCloseOthers(session.id) },
                            onCloseAll: { onCloseAll() },
                            onReconnect: { session.reconnect() }
                        )
                    }
                    // `+` 紧跟最后一个标签（Chrome / 终端.app 的习惯），
                    // 放到最右边会让人以为它是"窗口工具栏按钮"，而不是"新建标签"。
                    newTabMenu
                        .padding(.leading, 2)
                }
                .padding(.horizontal, 6)
                .frame(height: 34)
            }

            Spacer(minLength: 0)
        }
        .frame(height: 34)
        .background(Color.primary.opacity(0.025))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
        }
    }

    /// 标签栏上的新建入口。列出全部主机（按分组分节），比"先去左边找"快一步。
    private var newTabMenu: some View {
        Menu {
            ForEach(store.sections, id: \.group?.id) { section in
                Section(section.group?.name ?? "未分组") {
                    ForEach(section.hosts) { host in
                        Button("\(host.name)  (\(host.endpoint))") {
                            onOpenHost(host)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(store.hosts.isEmpty)
        .help(store.hosts.isEmpty ? "还没有主机" : "新建连接")
    }
}

/// 标签的类型。
///
/// 终端和 SFTP 混在同一条栏上，靠一个 9pt 的灰色小图标区分根本不够：
/// 同名主机（web-01 的终端 + web-01 的 SFTP）会变成两个长得一样的标签。
/// 这里给每种类型一套"颜色 + 图形 + 文字"的固定搭配。
enum SSHTabKind {
    case terminal
    case sftp

    var symbol: String {
        switch self {
        case .terminal: "terminal"
        case .sftp: "arrow.up.arrow.down"
        }
    }

    /// 两个颜色都刻意压过饱和度：一眼能分开，又不至于成为标签栏上最响的东西。
    var tint: Color {
        switch self {
        case .terminal: Color(red: 0.16, green: 0.58, blue: 0.40)
        case .sftp: Color(red: 0.20, green: 0.47, blue: 0.90)
        }
    }
}

private struct SSHTabItem: View {

    let session: any SSHTab
    let isActive: Bool
    var onSelect: () -> Void
    var onClose: () -> Void
    var onCloseOthers: () -> Void
    var onCloseAll: () -> Void
    var onReconnect: () -> Void

    @State private var hovering = false

    private var kind: SSHTabKind {
        session is SFTPSession ? .sftp : .terminal
    }

    var body: some View {
        HStack(spacing: 6) {
            typeBadge

            Text(session.title)
                .font(.system(size: 11.5, weight: isActive ? .medium : .regular))
                .foregroundStyle(isActive ? Color.primary : Color.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 0)

            statusDot

            // 关闭按钮始终占位（只是透明），否则 hover 时标题会横向跳一下。
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 13, height: 13)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(hovering || isActive ? 1 : 0)
            .help("关闭标签（⇧⌘W 关窗口）")
        }
        .padding(.leading, 8)
        .padding(.trailing, 7)
        .frame(width: 120, height: 26)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isActive
                      ? (hovering ? Color.primary.opacity(0.13) : Color.primary.opacity(0.10))
                      : Color.primary.opacity(hovering ? 0.05 : 0))
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("重连") { onReconnect() }
                .disabled(session.tabPhase.isAlive)
            Divider()
            Button("关闭") { onClose() }
            Button("关闭其他") { onCloseOthers() }
            Button("关闭全部") { onCloseAll() }
        }
        .help(tooltip)
    }

    /// 类型图标做成小色块：16pt 实心方块 + 同色图形，比裸 SF Symbol 显眼得多。
    private var typeBadge: some View {
        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            .fill(kind.tint.opacity(isActive ? 0.22 : 0.14))
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(kind.tint.opacity(isActive ? 0.45 : 0.25), lineWidth: 0.5)
            )
            .overlay(
                Image(systemName: kind.symbol)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(kind.tint)
            )
            .frame(width: 16, height: 16)
    }

    private var tooltip: String {
        let head: String
        switch kind {
        case .terminal: head = "SSH 终端 · \(session.title)"
        case .sftp: head = "SFTP · \(session.title)"
        }
        let tail = session.remoteTitle ?? session.subtitle
        return tail.isEmpty || tail == session.title ? head : "\(head) · \(tail)"
    }

    private var statusDot: some View {
        SSHPhaseDot(phase: session.tabPhase)
            // 连接中的橙点在一条栏里连着好几个会盖过标题，未悬停时压一点。
            .opacity(dimsWhenIdle && !hovering ? 0.75 : 1)
    }

    /// 只有"还在连"这一档需要随悬停变亮；绿色 / 红色是结论，不该被压淡。
    private var dimsWhenIdle: Bool {
        session.tabPhase == .connecting || session.tabPhase == .idle
    }
}
