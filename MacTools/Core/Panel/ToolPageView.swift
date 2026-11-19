import SwiftUI

/// 工具浮层根视图：肩部 + 输入框 + 内容卡片。
///
/// 与旧 `HUDRootView` 的区别：这里**只有一个工具**，没有"当前功能"这种可变层级，
/// 所以整棵视图树在窗口生命周期内是静态的 —— 不需要任何 morph 动画。
/// 换工具 = 换窗口。
struct ToolPageView<Content: View>: View {
    let tool: ModuleID
    let router: HUDRouter
    let settings: SettingsStore
    let shoulder: CGFloat
    @ViewBuilder var content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        tool: ModuleID,
        router: HUDRouter,
        settings: SettingsStore,
        shoulder: CGFloat = PanelPositioner.notchShoulder,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.tool = tool
        self.router = router
        self.settings = settings
        self.shoulder = shoulder
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            shoulderBar

            if tool.usesTextInput {
                SpotlightBarView(router: router, settings: settings, module: tool)
                    .padding(.horizontal, 16)
                    .padding(.bottom, PanelPositioner.contentGap)
            }

            content()
                .padding(.horizontal, 16)

            // 底部留白必须显式给：高度是按 `fittingSize` 量的，最后一个子视图的下边界
            // 就是面板的下边界 —— 不补这一条，卡片会直接贴到圆角切边上。
            Color.clear.frame(height: PanelPositioner.bottomPad)

            // 窗口被最小高度兜住时会比内容高，这条 Spacer 让外壳铺满窗口
            // （否则底部会露出一截透明，圆角背景只画到内容处）。
            Spacer(minLength: 0)
        }
        // 高度不写死：`NSHostingView.fittingSize` 量出来多少就是多少（见 AppEnvironment）。
        // 计算器 / 翻译这类内容少的工具，旧版固定 540 会在底部留一大片空白。
        .frame(width: PanelPositioner.panelWidth, alignment: .top)
        // 四角全圆：功能页是浮在菜单栏下方的一张卡片，不是从刘海里长出来的那一层。
        .notchShell(topCorners: .rounded)
        .animation(Motion.resolve(Motion.settingSwitch, reduceMotion: reduceMotion), value: router.statusMessage)
    }

    /// 顶部肩部：左侧工具标识，中间留给刘海，右侧关闭提示。
    private var shoulderBar: some View {
        HStack(spacing: 10) {
            Image(systemName: tool.symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(tool.tint.gradient)
                )
                .shadow(color: tool.tint.opacity(0.35), radius: 6, y: 2)

            Text(tool.title)
                .font(.system(size: 13, weight: .semibold))

            Text(tool.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                KeyCap(text: "⎋")
                Text("关闭")
                    .font(Typography.keyCap)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 24)
        .frame(height: shoulder)
    }

}
