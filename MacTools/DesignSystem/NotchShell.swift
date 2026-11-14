import SwiftUI

/// 从刘海垂下来的外壳。
///
/// 上沿贴屏幕顶（两个顶角是直的，和屏幕顶边连成一片），下沿连续圆角。
/// 顶角曾经做过"向外张开的凹角"，想让外壳看起来更像从屏幕里长出来的，
/// 但那个外扩必须在岛体之外留出窗口宽度，实际观感是"顶部两侧各挂了一小块"，
/// 反而更脏 —— 所以回到直角贴顶：屏幕顶边本身就是它的上边界，不需要额外造型。
///
/// 网格与工具浮层共用同一外壳形状 —— 视觉上是"网格换成了功能页"，
/// 顶边一致、圆角一致，切换时没有位移跳跃。
struct NotchShellShape: InsettableShape {
    /// 底部圆角。
    var radius: CGFloat = IslandMetrics.cornerRadius
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> NotchShellShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    /// 四分之一圆的贝塞尔控制点系数：`4/3 · tan(π/8)`。
    private static let kappa: CGFloat = 0.55228

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard r.width > 1, r.height > 1 else { return Path() }

        // 圆角不能超过自身尺寸的一半：收起动画里窗口只有 6pt 高，
        // 不夹一下就会画出反向曲线（形状自己咬住自己）。
        let corner = min(max(radius - insetAmount, 0), min(r.width / 2, r.height))
        let k = corner * Self.kappa

        var path = Path()
        // 左上角：直角，贴屏幕顶。
        path.move(to: CGPoint(x: r.minX, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        // 右下圆角
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - corner))
        path.addCurve(
            to: CGPoint(x: r.maxX - corner, y: r.maxY),
            control1: CGPoint(x: r.maxX, y: r.maxY - corner + k),
            control2: CGPoint(x: r.maxX - corner + k, y: r.maxY)
        )
        // 左下圆角
        path.addLine(to: CGPoint(x: r.minX + corner, y: r.maxY))
        path.addCurve(
            to: CGPoint(x: r.minX, y: r.maxY - corner),
            control1: CGPoint(x: r.minX + corner - k, y: r.maxY),
            control2: CGPoint(x: r.minX, y: r.maxY - corner + k)
        )
        path.closeSubpath()
        return path
    }
}

private struct NotchShellBackground: ViewModifier {

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.forceSolidSurfaces) private var forceSolid
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = NotchShellShape()
        content
            .background {
                Group {
                    if reduceTransparency || forceSolid {
                        shape.fill(Color(nsColor: .windowBackgroundColor))
                    } else {
                        // Liquid Glass 只在外壳这一层：内容卡片一律实体材质，
                        // 叠两层玻璃会互相采样发灰，且每层都是一次 backdrop 采样。
                        shape
                            .fill(Color.white.opacity(colorScheme == .dark ? 0.02 : 0))
                            .glassEffect(.regular, in: shape)
                    }
                }
            }
            .overlay {
                shape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                    lineWidth: 0.5
                )
            }
    }
}

// 投影交给窗口自己投（`NSWindow.hasShadow`），这里不再画。
//
// 原因：SwiftUI 的 `.shadow` 会画到视图边界之外，而窗口 frame 严格等于外壳尺寸
// （透明区域会吃掉菜单栏的点击，不能留白边）。投影被窗口裁掉之后，圆角处只剩
// 角上一小块深色、边缘还是直的 —— 就是"圆角旁边有个直角"。
// 窗口级投影由 WindowServer 按窗口的 alpha 形状合成，既不裁也不占 frame。

extension View {
    /// 刘海外壳背景。
    func notchShell() -> some View {
        modifier(NotchShellBackground())
    }
}
