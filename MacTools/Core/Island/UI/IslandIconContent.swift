import SwiftUI

/// 1×1 格子的内容：圆角图标 + 名称。
///
/// 只用 SF Symbol，不读磁盘 —— 网格里没有需要 IO 的图标，渲染路径保持干净。
struct IslandIconContent: View {
    let module: ModuleID

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: module.symbol)
                .font(.system(size: 21, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(module.tint)
                .shadow(color: module.tint.opacity(0.35), radius: 6, y: 2)

            Text(module.title)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(4)
    }
}
