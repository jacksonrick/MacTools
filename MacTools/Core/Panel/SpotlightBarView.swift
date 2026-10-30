import AppKit
import SwiftUI

/// 顶部工具条：左侧输入框 + 右侧四个圆形功能按钮（Spotlight 式）。
/// 输入框始终可见、始终持有焦点；Tab 循环切换激活的功能。
struct SpotlightBarView: View {
    let router: HUDRouter
    let settings: SettingsStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.forceSolidSurfaces) private var forceSolid

    static var width: CGFloat { PanelPositioner.contentWidth }
    static let height: CGFloat = 58
    private let circleSize: CGFloat = 52
    private let gap: CGFloat = 10
    private let inputGap: CGFloat = 12

    private var inputWidth: CGFloat {
        // 按钮数量跟随设置里的功能排序（新增功能后不用再改这里）。
        let count = CGFloat(max(router.orderedModules.count, 1))
        return Self.width - (circleSize * count + gap * (count - 1)) - inputGap
    }

    var body: some View {
        HStack(spacing: inputGap) {
            inputCapsule
                .frame(width: inputWidth)
            HStack(spacing: gap) {
                ForEach(router.orderedModules) { module in
                    circleButton(for: module)
                }
            }
        }
        .frame(width: Self.width, height: Self.height)
    }

    // MARK: 输入框

    private var inputCapsule: some View {
        HStack(spacing: 10) {
            Image(systemName: leadingSymbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(router.currentModule == nil ? Color.secondary : Color.accentColor)
                .frame(width: 18)

            // 文字与光标都由输入框自己绘制：这样左右键移动光标、点击定位、拖选、
            // 长文本横向滚动才是真的能用（自绘文字只能把光标钉在末尾）。
            KeyCaptureField(
                router: router,
                text: router.text,
                focusToken: router.focusToken,
                textToken: router.textToken,
                font: fieldFont,
                placeholder: placeholderText
            )
            .frame(height: 22)
            .frame(maxWidth: .infinity, alignment: .leading)

            trailingHint
        }
        .padding(.horizontal, 18)
        .frame(height: Self.height)
        .controlGlass(cornerRadius: Self.height / 2)
        .contentShape(Capsule())
        .onTapGesture { router.requestFocus() }
    }

    private var leadingSymbol: String {
        router.currentModule?.symbol ?? "magnifyingglass"
    }

    private var fieldFont: NSFont {
        if case .module(.calculator) = router.level {
            return .monospacedSystemFont(ofSize: 17, weight: .regular)
        }
        return .systemFont(ofSize: 17)
    }

    /// 输入框为空时的提示文字（由 NSTextField 自己绘制，光标自然落在它前面）。
    private var placeholderText: String {
        switch router.level {
        case .hidden, .bar:
            return "Tab 切换功能"
        case .module(.clipboard):
            return "搜索剪贴板"
        case .module(.translation):
            return "输入翻译文本"
        case .module(.calculator):
            return "输入计算表达式"
        case .module(.json):
            return "粘贴 JSON 后回车格式化"
        case .module(.screenshot):
            return "回车开始截图"
        }
    }

    @ViewBuilder
    private var trailingHint: some View {
        HStack(spacing: 4) {
            KeyCap(text: "Tab")
            Text("切换")
                .font(Typography.keyCap)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: 圆形按钮

    @ViewBuilder
    private func circleButton(for module: ModuleID) -> some View {
        let active = router.currentModule == module

        Button {
            router.switchTo(module)
        } label: {
            Image(systemName: module.symbol)
                .font(.system(size: 19, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(active ? Color.white : Color.primary.opacity(0.82))
                .frame(width: circleSize, height: circleSize)
                .background { circleBackground(active: active) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("\(module.title)（\(module.subtitle)）")
        .animation(Motion.resolve(Motion.settingSwitch, reduceMotion: reduceMotion), value: active)
    }

    @ViewBuilder
    private func circleBackground(active: Bool) -> some View {
        if active {
            Circle()
                .fill(Color.accentColor)
                .shadow(color: Color.accentColor.opacity(0.45), radius: 12, y: 3)
        } else if reduceTransparency || forceSolid {
            Circle()
                .fill(Color(nsColor: .windowBackgroundColor))
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1) }
        } else {
            Circle()
                .fill(Color.white.opacity(0.04))
                .glassEffect(.regular, in: .circle)
        }
    }
}
