import SwiftUI

/// 「网格卡片显示」小窗口（以 sheet 呈现）。
///
/// 卡片只能展示 3 台主机，而这 3 台是**一个集合**，不是某台主机的属性 ——
/// 所以编辑入口只能有一个：把所有主机列出来、前面加勾选框，勾选即上卡片。
/// 之前把这个开关塞在右键菜单 / 详情页 / 编辑表单里，三处各改一台，
/// 用户既看不到"另外两台是谁"，也没法理解"为什么满了"。
///
/// 列表**按分组分节**：主机多了以后，一条平铺的长名单里找"生产环境那台 db-01"
/// 只能靠肉眼扫；分组标题还能吸顶，滚到哪儿都知道自己在哪个组里。
///
/// 这里只做一件事：改 `ssh_hosts.quickIndex`（via `SSHStore.setQuick`）。
struct SSHQuickPicker: View {

    let store: SSHStore
    var onClose: () -> Void

    private static let limit = 3
    private static let rowHeight: CGFloat = 32
    private static let headerHeight: CGFloat = 22

    /// 分组顺序与侧栏完全一致（`store.sections` 已经排好），空分组不画。
    private struct PickerSection: Identifiable {
        var id: String { group?.id ?? "ungrouped" }
        let group: SSHGroup?
        let hosts: [SSHHost]
    }

    private var sections: [PickerSection] {
        store.sections
            .filter { !$0.hosts.isEmpty }
            .map { PickerSection(group: $0.group, hosts: $0.hosts) }
    }

    private var selectedCount: Int { store.quickHosts.count }
    private var isFull: Bool { selectedCount >= Self.limit }

    /// 列表高度跟内容走（最多 8 行主机，再多就滚）。固定 440 的话，
    /// 只有四台主机时下面会空出半屏，像没画完。
    private var listHeight: CGFloat {
        let hostRows = CGFloat(min(max(store.hosts.count, 1), 8))
        let headers = CGFloat(min(sections.count, 6))
        let raw = hostRows * (Self.rowHeight + 1) + headers * Self.headerHeight + 16
        return min(raw, 340)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 400)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("网格卡片")
                .font(.system(size: 13, weight: .semibold))
            Text("勾选最多 \(Self.limit) 台主机，按勾选顺序显示在岛内的 SSH 卡片上。")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var content: some View {
        if store.hosts.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "terminal")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(.quaternary)
                Text("还没有主机")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("先在左侧新建一台主机")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 132)
        } else {
            ScrollView {
                // `pinnedViews` 让分组标题吸顶：主机一多，滚下去也知道在看哪个组。
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.hosts) { host in
                                row(host)
                            }
                        } header: {
                            sectionHeader(section)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .frame(height: listHeight)
        }
    }

    private func sectionHeader(_ section: PickerSection) -> some View {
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
        .frame(height: Self.headerHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 吸顶时必须挡住下面的行，否则文字会叠在一起。
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func row(_ host: SSHHost) -> some View {
        let selected = host.quickIndex != nil
        // 满了以后未选中的行直接禁用：比点了没反应、或者点了弹出错误更清楚。
        let blocked = isFull && !selected

        return Button {
            toggle(host)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 12))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.6))

                Text(host.name)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Text(host.endpoint)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 8)
            .frame(height: Self.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuickPickerRowStyle())
        .disabled(blocked)
        .opacity(blocked ? 0.4 : 1)
        .help(blocked ? "卡片最多显示 \(Self.limit) 台，先取消一台" : host.endpoint)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(verbatim: "已选 \(selectedCount)/\(Self.limit)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)

            if isFull {
                Text("最多 \(Self.limit) 台，先取消一台")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 0)

            Button("完成", action: onClose)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func toggle(_ host: SSHHost) {
        let enabled = host.quickIndex == nil
        store.setQuick(hostID: host.id, enabled: enabled)
    }
}

/// 行悬停反馈。macOS 的 `Button` 默认没有 hover 底色，勾选列表没有它就像一张死表。
private struct QuickPickerRowStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(hovered ? 0.06 : 0))
            )
            .animation(.easeOut(duration: 0.1), value: hovered)
            .onHover { hovered = $0 }
    }
}
