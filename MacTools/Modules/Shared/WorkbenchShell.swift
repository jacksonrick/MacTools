import SwiftUI

/// 状态行语气：常规灰、错误橙、临时回执用强调色。
///
/// 放在类型外面：`WorkbenchShell` 是泛型，写 `WorkbenchShell<A, B>.Tone`
/// 既难读又要求调用方先知道泛型实参。
enum WorkbenchTone {
    case normal
    case warning
    case notice
}

/// 工作台窗口的外壳：工具栏 / 分栏内容 / 底部状态行。
///
/// JSON / 编解码 / 加解密三扇窗口是同一类东西（顶部切页与选项、中间工作区、底部说状态），
/// 如果各写各的，三处的分隔线透明度、状态行高度、错误色都会慢慢分叉。
/// 这里只固定骨架，工具栏与工作区由各模块自己给。
struct WorkbenchShell<Toolbar: View, Content: View>: View {

    let status: String
    var tone: WorkbenchTone = .normal
    let hint: String
    private let toolbar: () -> Toolbar
    private let content: () -> Content

    init(
        status: String,
        tone: WorkbenchTone = .normal,
        hint: String,
        @ViewBuilder toolbar: @escaping () -> Toolbar,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.status = status
        self.tone = tone
        self.hint = hint
        self.toolbar = toolbar
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar()
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

            Divider().opacity(0.6)

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(0.6)

            footer
                .padding(.horizontal, 16)
                .frame(height: 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // 必须显式给底色：`NSHostingView` 默认透明，窗口那层才是 `windowBackgroundColor`。
        // 少了它，一旦视图树被单独渲染（快照、离屏合成）就只剩浅色文字浮在透明底上。
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if tone == .warning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(color)
            }
            Text(status)
                .font(Typography.statusHint)
                .foregroundStyle(tone == .normal ? AnyShapeStyle(.secondary) : AnyShapeStyle(color))
                .lineLimit(1)

            Spacer(minLength: 8)

            Text(hint)
                .font(Typography.statusHint)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
    }

    private var color: Color {
        switch tone {
        case .normal: .secondary
        case .warning: .orange
        case .notice: .accentColor
        }
    }
}
