import SwiftUI

/// 从刘海垂下来的外壳。
///
/// 两种顶角形态，对应两个不同的东西：
/// - `.square`（网格）：上沿贴屏幕顶，两个顶角是直的 —— 屏幕顶边本身就是它的上边界，
///   不需要额外造型。曾经做过"向外张开的凹角"，必须在岛体之外留窗口宽度，
///   实际观感是"顶部两侧各挂了一小块"，反而更脏，所以回到直角贴顶。
/// - `.rounded`（功能页）：功能页浮在菜单栏**下方**，四角都圆才像一张卡片。
///   它以前也贴屏幕顶 + 直角顶角 —— 结果是圆形下摆配方形上沿，而且顶上那一条
///   还被菜单栏压着看不见，"圆角外面还有直角"说的就是这个。
///
/// 两种形态的下沿圆角完全一致（`IslandMetrics.cornerRadius`）。
struct NotchShellShape: InsettableShape {

    enum TopCorners {
        /// 顶角直角：贴屏幕顶的那一层（网格）。
        case square
        /// 顶角圆角：浮在菜单栏下方的那一层（工具功能页）。
        case rounded
    }

    /// 底部圆角。
    var radius: CGFloat = IslandMetrics.cornerRadius
    var topCorners: TopCorners = .square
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
        let limit = min(r.width / 2, r.height / 2)
        let corner = min(max(radius - insetAmount, 0), limit)
        let k = corner * Self.kappa

        var path = Path()
        switch topCorners {
        case .square:
            // 左上角：直角，贴屏幕顶。
            path.move(to: CGPoint(x: r.minX, y: r.minY))
            path.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        case .rounded:
            path.move(to: CGPoint(x: r.minX, y: r.minY + corner))
            path.addCurve(
                to: CGPoint(x: r.minX + corner, y: r.minY),
                control1: CGPoint(x: r.minX, y: r.minY + corner - k),
                control2: CGPoint(x: r.minX + corner - k, y: r.minY)
            )
            path.addLine(to: CGPoint(x: r.maxX - corner, y: r.minY))
            path.addCurve(
                to: CGPoint(x: r.maxX, y: r.minY + corner),
                control1: CGPoint(x: r.maxX - corner + k, y: r.minY),
                control2: CGPoint(x: r.maxX, y: r.minY + corner - k)
            )
        }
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

    var topCorners: NotchShellShape.TopCorners

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.forceSolidSurfaces) private var forceSolid
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = NotchShellShape(topCorners: topCorners)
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
            // 裁剪必须放在 `background` **之后**，把内容和外壳一起裁。
            //
            // 两件事都在这一步解决：
            // 1. 玻璃材质自己那一层 backdrop 是按整块矩形铺的（`in: shape` 只约束形状，
            //    不约束那张采样底图），圆角之外于是留着一块方方正正的底色 ——
            //    "圆角外面还有直角"就是它；
            // 2. 卡片自带的 `.shadow`（半径 30）会画到卡片之外，也就是画到窗口的透明
            //    区域里，同样在圆弧外面留一圈被窗口边界硬切的灰影。
            // 裁一次，壳外什么都不画（窗口投影由 WindowServer 按 alpha 形状另算）。
            .clipShape(shape)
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
    ///
    /// 默认顶角直角（网格贴屏幕顶）；功能页请显式传 `.rounded`。
    func notchShell(topCorners: NotchShellShape.TopCorners = .square) -> some View {
        modifier(NotchShellBackground(topCorners: topCorners))
    }
}
