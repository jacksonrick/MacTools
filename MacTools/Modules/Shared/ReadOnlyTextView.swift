import AppKit
import SwiftUI

/// 只读等宽文本块：可选中、可滚动，不可编辑。
///
/// 用在「输出侧」：编解码的结果、AES 密文、RSA 密文、JWT 的 header / payload。
/// 与 `PlainTextEditor` 的区别只有一条：`isEditable = false`，
/// 但**保留选中能力** —— 用户经常只想复制其中一段，而不是整块。
struct ReadOnlyTextView: NSViewRepresentable {

    let text: String
    var fontSize: CGFloat = 12
    var isError: Bool = false

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView(frame: .zero)
        textView.isRichText = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 10, height: 9)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 2
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )
        // 只读块不抢第一响应者：焦点留在卡片内的输入编辑器上，
        // Esc 也就自然由窗口层处理（关浮层），不会被 NSTextView 吞掉。
        textView.isSelectable = true

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay

        apply(to: textView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        apply(to: textView)
    }

    private func apply(to textView: NSTextView) {
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.font = font
        textView.textColor = isError ? .systemRed : .labelColor

        // 先比较再写：只读块的内容变化频率不低（实时转换），
        // 每次都重设会把用户的选中范围打掉。
        guard textView.string != text else { return }
        textView.string = text
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: isError ? NSColor.systemRed : NSColor.labelColor,
        ]
    }
}
