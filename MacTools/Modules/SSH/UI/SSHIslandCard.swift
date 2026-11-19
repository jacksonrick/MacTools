import SwiftUI
import AppKit

/// 网格里的 SSH 卡片（3×1，244×76）。
///
/// 只做两件事：**展示**被固定到卡片的主机，**入口**（点主机位进窗口、点空白开窗口）。
/// 卡片内没有任何增删改：固定/取消固定发生在主机管理里（见 AGENTS.md §3.3）。
struct SSHIslandCard: View {

    let store: SSHStore
    /// 点卡片空白（非主机位）。
    var onOpen: () -> Void
    /// 点某台固定主机。
    var onOpenHost: (SSHHost) -> Void

    private let slotGap: CGFloat = 6
    /// 卡片格子圆角是 22（多格统一值），8pt 内边距会让左上角的内容正好压在弧线上 ——
    /// 视觉上就是"快顶到圆角了"。22 的弧在 45° 处内收约 6.4pt，再加上 6pt 呼吸，
    /// 内容起点至少要 12pt。所以水平 12、垂直 10。
    private let horizontalPad: CGFloat = 12
    private let verticalPad: CGFloat = 10
    /// 76 = 10(上) + 13(头部) + 3(间距) + 40(位) + 10(下)。
    private let headerHeight: CGFloat = 13
    private let headerGap: CGFloat = 3
    private let slotHeight: CGFloat = 40

    private var quickHosts: [SSHHost] { store.quickHosts }
    private var slotWidth: CGFloat {
        let usable = IslandMetrics.size(for: GridSpan(3, 1)).width
            - horizontalPad * 2 - slotGap * 2
        return usable / 3
    }

    var body: some View {
        VStack(alignment: .leading, spacing: headerGap) {
            header

            if quickHosts.isEmpty {
                emptyState
            } else {
                HStack(spacing: slotGap) {
                    ForEach(0..<3, id: \.self) { index in
                        if index < quickHosts.count {
                            let host = quickHosts[index]
                            quickSlot(host)
                        } else {
                            // 空位只是占位：没有文字、没有＋，点它等同卡片空白。
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                                .frame(width: slotWidth, height: slotHeight)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, horizontalPad)
        .padding(.vertical, verticalPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture { onOpen() }
        // 卡片上没有"管理"这类提示文字：整张卡片就是入口，点空白处直接开窗口。
        // 只保留手型光标 —— 那是"这里可以点"最短的一句话。
        .onHover { inside in
            if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            Image(systemName: ModuleID.ssh.symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(ModuleID.ssh.tint)
                .frame(width: 13, height: 13)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(ModuleID.ssh.tint.opacity(0.18))
                )

            Text(ModuleID.ssh.title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer(minLength: 0)
        }
        .frame(height: headerHeight)
    }

    private func quickSlot(_ host: SSHHost) -> some View {
        Button {
            onOpenHost(host)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text(host.name)
                        .font(.system(size: 9.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .minimumScaleFactor(0.85)
                }
                Text(host.host)
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 5)
            .frame(width: slotWidth, height: slotHeight, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(QuickSlotButtonStyle())
        .help("\(host.name) · \(host.endpoint)")
    }

    private var emptyState: some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(.system(size: 11, weight: .light))
                .foregroundStyle(.tertiary)
            Text("还没有固定的主机")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 2)
    }
}

/// 主机位的悬停/按下反馈。SwiftUI 的 `Button` 在 macOS 上没有 hover，
/// 只能自己画；按下缩放用 `configuration.isPressed`。
private struct QuickSlotButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(hovered ? 0.04 : 0))
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovered)
            .onHover { inside in
                hovered = inside
                if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
            }
    }
}
