import SwiftUI

/// 会话状态点。标签栏和侧栏列表共用这一副颜色。
///
/// 为什么要抽出来：同一个"已连接"如果在标签上是绿色、在左栏是灰色，
/// 用户不会读成"两种显示"，而会读成"两件事" —— 点了连接之后左边那行没反应，
/// 看起来就像没连上。颜色映射只留一份，才不会又长回去。
///
/// `phase == nil` 是"这台主机这个窗口里没开过会话"，落回原来那颗灰点：
/// 列表每一行都有点，是行距的一部分，不能因为没连过就少一颗。
struct SSHPhaseDot: View {

    let phase: SSHTabPhase?
    var size: CGFloat = 5.5

    var body: some View {
        Circle()
            .fill(fill)
            .frame(width: size, height: size)
    }

    private var fill: Color {
        switch phase {
        case .ready:
            Color.green
        case .connecting, .idle:
            Color.orange
        case .failed:
            Color.red
        case .detached:
            Color.secondary.opacity(0.4)
        case nil:
            Color.secondary.opacity(0.35)
        }
    }
}
