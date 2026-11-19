import AppKit
import SwiftUI

/// 工具浮层顶部输入框。
///
/// 重构后它只剩输入框：右侧的四个圆形按钮随"Tab 切工具"一起删除
/// —— 换工具回网格点，或用快捷键直达，输入框宽度因此拉到 788 全长。
struct SpotlightBarView: View {
    let router: HUDRouter
    let settings: SettingsStore
    let module: ModuleID

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static var width: CGFloat { PanelPositioner.contentWidth }
    static let height: CGFloat = PanelPositioner.toolbarHeight

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: module.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(module.tint)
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

    private var fieldFont: NSFont {
        module == .calculator
            ? .monospacedSystemFont(ofSize: 17, weight: .regular)
            : .systemFont(ofSize: 17)
    }

    /// 输入框为空时的提示文字（由 NSTextField 自己绘制，光标自然落在它前面）。
    private var placeholderText: String {
        switch module {
        case .clipboard: "搜索剪贴板"
        case .translation: "输入翻译文本"
        case .calculator: "输入计算表达式"
        case .json: "粘贴 JSON 后回车格式化"
        case .quickApps: "搜索应用"
        // 这些工具不显示顶部输入条（输入区在卡片内，或者根本没有浮层）。
        case .screenshot, .calendar, .systemMonitor, .weather, .ssh,
             .codec, .crypto, .imageTools, .colorPicker: ""
        }
    }

    /// 只在**绑定了快捷键**时显示键位提示。
    ///
    /// "⎋ 关闭" 不放在这里：肩部右上角已经有一份，两处并排出现会读成两个不同的操作。
    /// 输入框这一侧的提示只用来回答"我下次怎么直达这个工具"。
    @ViewBuilder
    private var trailingHint: some View {
        if let shortcut = settings.shortcut(for: module) {
            KeyCap(text: shortcut.displayString)
        }
    }
}
