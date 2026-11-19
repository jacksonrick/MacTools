import AppKit
import SwiftUI

/// 多行等宽输入（`NSTextView` 包装）。
///
/// 为什么不用 SwiftUI 的 `TextEditor`：
/// 它绑定一个大 `String` 时，每次状态更新都要把整段文本重新 diff 一遍再排版。
/// Base64 还原那条路上限是 1MB 文本，拖动滚动条都会卡。这里直接给 `NSTextView`
/// 设 `string`，并且**先比较再写**，没变化就一个字节都不碰。
///
/// 三处共用：编解码的输入栏、加解密的明文 / 密钥栏、图片工具的 Base64 粘贴区。
struct PlainTextEditor: NSViewRepresentable {

    @Binding var text: String
    var fontSize: CGFloat = 12
    var isEditable: Bool = true
    /// 空内容时的占位提示（由 `NSTextView` 自己画，光标自然落在它前面）。
    var placeholder: String = ""
    /// 按 Esc 时回调（交给控制器处理，不要在这里关窗）。
    var onEscape: (() -> Void)?
    /// 上屏后自动抢焦点。
    ///
    /// 这类工具**没有顶部隐形输入框**（`usesTextInput = false`），
    /// 所以没人替编辑器要焦点；而浮层是每次打开新建窗口，`makeKey()` 不是同步生效的，
    /// 只在 `makeNSView` 里要一次会落空 —— 表现是「打开就没有光标，第一次按键石沉大海」。
    var autoFocus: Bool = true

    func makeNSView(context: Context) -> NSScrollView {
        let textView = PlainTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.onEscape = onEscape

        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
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

        // 编码 / 密钥 / Base64 都是机器可读的字面量，任何「智能」替换都是破坏：
        // 引号会变弯引号、-- 会变破折号，粘出去就不认了。
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.borderType = .noBorder
        scrollView.scrollerStyle = .overlay

        context.coordinator.textView = textView
        context.coordinator.apply(
            text: text,
            isEditable: isEditable,
            fontSize: fontSize,
            placeholder: placeholder
        )
        if autoFocus {
            PlainTextEditor.takeFocus(textView)
        }
        return scrollView
    }

    /// 小步重试抢焦点：与 `KeyboardHUDPanel.installFieldEditor` 同一套理由与节奏（40ms × 8）。
    @MainActor
    private static func takeFocus(_ textView: NSTextView) {
        Task { @MainActor in
            for _ in 0..<8 {
                guard let window = textView.window else {
                    try? await Task.sleep(for: .milliseconds(40))
                    continue
                }
                if window.isKeyWindow {
                    window.makeFirstResponder(textView)
                    if window.firstResponder === textView { return }
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onEscape = onEscape
        context.coordinator.textView?.onEscape = onEscape
        context.coordinator.apply(
            text: text,
            isEditable: isEditable,
            fontSize: fontSize,
            placeholder: placeholder
        )
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        private let text: Binding<String>
        weak var textView: PlainTextView?
        var onEscape: (() -> Void)?

        /// 上一次由外部写入的文本。与它相同就不动 `textStorage`，
        /// 否则每次 SwiftUI 重算都会重置光标，表现为「打字时光标乱跳」。
        private var appliedText: String = ""
        private var isProgrammatic = false

        init(text: Binding<String>) {
            self.text = text
        }

        func apply(text: String, isEditable: Bool, fontSize: CGFloat, placeholder: String) {
            guard let textView else { return }
            textView.placeholder = placeholder
            textView.isEditable = isEditable
            textView.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
            textView.textColor = .labelColor
            textView.typingAttributes = [
                .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: NSColor.labelColor,
            ]

            guard textView.string != text else {
                appliedText = text
                return
            }

            isProgrammatic = true
            let previous = textView.selectedRange()
            textView.string = text
            // 尽量保住光标：内容变短时钳到末尾，避免越界
            let limit = (text as NSString).length
            textView.setSelectedRange(NSRange(location: min(previous.location, limit), length: 0))
            isProgrammatic = false
            appliedText = text
            textView.needsDisplay = true
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammatic,
                  let textView = notification.object as? NSTextView else { return }
            appliedText = textView.string
            text.wrappedValue = textView.string
        }
    }
}

/// `NSTextView` 子类：接管 Esc，并自绘占位文字。
final class PlainTextView: NSTextView {

    var onEscape: (() -> Void)?
    var placeholder: String = ""

    /// Esc 默认要冒到窗口层才生效（`cancelOperation`），这里直接接管 ——
    /// 卡片内的编辑器按 Esc 应该是「交回控制器」，不是「什么都没发生」。
    override func cancelOperation(_ sender: Any?) {
        guard let onEscape else {
            super.cancelOperation(sender)
            return
        }
        onEscape()
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.placeholderTextColor,
        ]
        let origin = NSPoint(
            x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0),
            y: textContainerInset.height
        )
        (placeholder as NSString).draw(at: origin, withAttributes: attributes)
    }
}
