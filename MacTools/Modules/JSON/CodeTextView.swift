import AppKit
import SwiftUI

/// 只读/可编辑的 JSON 代码视图：语法高亮 + 左侧行号 + 行号栏折叠。
///
/// 折叠不是「真的删掉字符」，而是由 `JSONController.displayText` 先把块内行
/// 换成一行 `…` 再交给这里渲染——所以折叠态一律只读。要编辑必须先展开，
/// 否则光标会落进看不见的行里，那是所有自研代码编辑器的老坑。
///
/// 折叠入口在行号栏：只有 `{` / `[` 所在的行会画出三角，点它只收起这一个块。
struct CodeTextView: NSViewRepresentable {

    let text: String
    let isEditable: Bool
    /// 显示行索引 → 是否已折叠（只有可折叠的行才有键）。
    let foldStates: [Int: Bool]
    /// 编辑过程中回传全文（不含折叠）。
    let onChange: (String) -> Void
    /// 只读态双击：请求进入编辑。
    let onRequestEdit: () -> Void
    /// 编辑态按 Esc：提交并退出编辑（把焦点还给浮窗输入框）。
    let onEscape: () -> Void
    /// 点了行号栏上的折叠三角，参数是显示行索引。
    let onToggleFold: (Int) -> Void

    private let fontSize: CGFloat = 12.5

    func makeNSView(context: Context) -> NSScrollView {
        let textView = JSONTextView(frame: .zero)
        textView.onDoubleClick = onRequestEdit
        textView.onEscape = onEscape
        textView.delegate = context.coordinator

        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 2
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )

        // 输入 JSON 时这些「智能」替换全是负作用：会把 " 变成 “、把 -- 变成 —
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

        let ruler = LineNumberRulerView(textView: textView, fontSize: fontSize)
        ruler.foldStates = foldStates
        ruler.onToggleFold = onToggleFold
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        context.coordinator.textView = textView
        context.coordinator.apply(text: text, isEditable: isEditable, fontSize: fontSize)

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.onRequestEdit = onRequestEdit
        context.coordinator.onEscape = onEscape
        context.coordinator.onToggleFold = onToggleFold
        if let textView = context.coordinator.textView {
            textView.onDoubleClick = onRequestEdit
            textView.onEscape = onEscape
        }
        if let ruler = scrollView.verticalRulerView as? LineNumberRulerView {
            ruler.foldStates = foldStates
            ruler.onToggleFold = onToggleFold
            ruler.needsDisplay = true
        }
        context.coordinator.apply(text: text, isEditable: isEditable, fontSize: fontSize)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onChange: onChange,
            onRequestEdit: onRequestEdit,
            onEscape: onEscape,
            onToggleFold: onToggleFold
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var onChange: (String) -> Void
        var onRequestEdit: () -> Void
        var onEscape: () -> Void
        var onToggleFold: (Int) -> Void
        weak var textView: JSONTextView?
        /// 上一次的编辑态，用来只在「进入编辑」那一下抢焦点。
        private var wasEditable = false

        /// 上一次由外部（SwiftUI 状态）写入的文本，用来判断是不是自己在改。
        private var appliedText: String = ""
        private var isProgrammatic = false

        init(
            onChange: @escaping (String) -> Void,
            onRequestEdit: @escaping () -> Void,
            onEscape: @escaping () -> Void,
            onToggleFold: @escaping (Int) -> Void
        ) {
            self.onChange = onChange
            self.onRequestEdit = onRequestEdit
            self.onEscape = onEscape
            self.onToggleFold = onToggleFold
        }

        func apply(text: String, isEditable: Bool, fontSize: CGFloat) {
            guard let textView else { return }
            textView.isEditable = isEditable

            // 浮窗的隐形输入框常驻 first responder。进入编辑时必须把焦点抢过来，
            // 否则用户在代码区打字，字符会落进顶部那条单行输入框。
            if isEditable, !wasEditable {
                DispatchQueue.main.async { [weak textView] in
                    guard let textView, textView.window != nil else { return }
                    textView.window?.makeFirstResponder(textView)
                }
            }
            wasEditable = isEditable

            // 与上次写入的内容一致就不动 textStorage：否则每次 SwiftUI 重算都会
            // 重置光标，编辑时表现为「打字时光标乱跳」。
            guard text != appliedText else { return }

            isProgrammatic = true
            let previousSelection = textView.selectedRange()
            textView.textStorage?.setAttributedString(
                JSONHighlighter.attributed(text, fontSize: fontSize)
            )
            // 尽量保住光标：内容变短时钳到末尾，避免越界
            let limit = (text as NSString).length
            let location = min(previousSelection.location, limit)
            textView.setSelectedRange(NSRange(location: location, length: 0))
            isProgrammatic = false
            appliedText = text

            textView.typingAttributes = JSONHighlighter.baseAttributes(fontSize: fontSize)
            textView.needsDisplay = true
            // 行号栏的内容（行号、折叠三角）跟着文本变化，得显式让它重画
            textView.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammatic, let textView = notification.object as? NSTextView else { return }
            appliedText = textView.string

            // 编辑态也保持高亮：只改属性、不动字符与字形，IME 合成不会被打断。
            if let storage = textView.textStorage {
                let selected = textView.selectedRange()
                let highlighted = JSONHighlighter.attributed(textView.string, fontSize: 12.5)
                storage.beginEditing()
                storage.setAttributedString(highlighted)
                storage.endEditing()
                textView.setSelectedRange(selected)
            }

            onChange(textView.string)
        }
    }
}

/// 双击回调需要拿到 `clickCount`，标准 `NSTextView` 没有对应钩子。
final class JSONTextView: NSTextView {
    var onDoubleClick: (() -> Void)?
    var onEscape: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, !isEditable {
            onDoubleClick?()
            return
        }
        super.mouseDown(with: event)
    }

    /// 编辑态下 Esc 默认什么都不做（`cancelOperation` 冒到窗口才生效），
    /// 这里直接接管成「提交并退出编辑」。
    override func cancelOperation(_ sender: Any?) {
        guard isEditable else {
            super.cancelOperation(sender)
            return
        }
        onEscape?()
    }
}

// MARK: - 行号与折叠

/// 左侧行号列。行号从 `layoutManager` 的可见行片段推算，只画可见范围。
///
/// 折叠入口也在这里：可折叠行的左侧画一个三角（展开 ▾ / 折叠 ▸），
/// 点这行的行号区域即切换。三角画在行号左边，不额外占正文宽度。
final class LineNumberRulerView: NSRulerView {

    private let fontSize: CGFloat
    /// 行号数字本身的宽度上限，影响右侧留白。
    private let digitsPadding: CGFloat = 12
    /// 行号栏宽度：容纳 4 位行号 + 左侧三角。
    private let rulerWidth: CGFloat = 50
    /// 三角区宽度（从左侧起算），点击落在这里面才算点折叠。
    private let foldHotZone: CGFloat = 18

    /// 显示行索引（0-based）→ 是否已折叠。只有可折叠的行才有键。
    var foldStates: [Int: Bool] = [:]
    var onToggleFold: ((Int) -> Void)?

    init(textView: NSTextView, fontSize: CGFloat) {
        self.fontSize = fontSize
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        self.clientView = textView
        self.ruleThickness = rulerWidth
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    private var numberAttributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedSystemFont(ofSize: max(fontSize - 1.5, 9), weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor
        ]
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView = clientView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer,
              let scrollView else { return }

        NSColor.textBackgroundColor.withAlphaComponent(0.35).setFill()
        bounds.fill()

        let visibleRect = scrollView.contentView.bounds
        let inset = textView.textContainerInset
        let glyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: textContainer)
        let text = textView.string as NSString

        // 可见区第一行是第几行：统计它之前有多少个换行
        var lineNumber = 1
        let firstChar = layoutManager.characterIndexForGlyph(at: glyphRange.location)
        if firstChar > 0 {
            var cursor = 0
            while cursor < firstChar, cursor < text.length {
                let lineRange = text.lineRange(for: NSRange(location: cursor, length: 0))
                let next = NSMaxRange(lineRange)
                if next > cursor {
                    lineNumber += 1
                    cursor = next
                } else {
                    break
                }
            }
        }

        var glyphIndex = glyphRange.location
        let lastGlyph = NSMaxRange(glyphRange)

        while glyphIndex < lastGlyph {
            var lineGlyphRange = NSRange()
            let lineRect = layoutManager.lineFragmentRect(
                forGlyphAt: glyphIndex,
                effectiveRange: &lineGlyphRange
            )

            let y = lineRect.minY + inset.height - visibleRect.minY
            let label = "\(lineNumber)" as NSString
            let size = label.size(withAttributes: numberAttributes)
            let drawRect = NSRect(
                x: ruleThickness - size.width - digitsPadding,
                y: y + (lineRect.height - size.height) / 2,
                width: size.width,
                height: size.height
            )
            if drawRect.maxY > 0, drawRect.minY < bounds.height {
                label.draw(in: drawRect, withAttributes: numberAttributes)

                if let collapsed = foldStates[lineNumber - 1] {
                    drawFoldArrow(
                        collapsed: collapsed,
                        centerY: y + lineRect.height / 2
                    )
                }
            }

            if lineGlyphRange.length == 0 { break }
            glyphIndex = NSMaxRange(lineGlyphRange)
            lineNumber += 1
        }
    }

    /// 小三角：展开态朝下（▾），折叠态朝右（▸）。
    /// 行号栏是 flipped 视图，y 向下增长，所以「朝下」= 顶点在 maxY。
    private func drawFoldArrow(collapsed: Bool, centerY: CGFloat) {
        let side: CGFloat = 8
        let box = NSRect(
            x: foldHotZone - side - 3,
            y: centerY - side / 2,
            width: side,
            height: side
        )
        let path = NSBezierPath()
        if collapsed {
            path.move(to: NSPoint(x: box.minX + 1.5, y: box.minY))
            path.line(to: NSPoint(x: box.maxX, y: box.midY))
            path.line(to: NSPoint(x: box.minX + 1.5, y: box.maxY))
        } else {
            path.move(to: NSPoint(x: box.minX, y: box.minY + 2))
            path.line(to: NSPoint(x: box.maxX, y: box.minY + 2))
            path.line(to: NSPoint(x: box.midX, y: box.maxY - 1))
        }
        path.close()
        NSColor.secondaryLabelColor.withAlphaComponent(0.7).setFill()
        path.fill()
    }

    // MARK: 点击折叠

    override func mouseDown(with event: NSEvent) {
        guard let line = foldLine(at: event) else {
            super.mouseDown(with: event)
            return
        }
        onToggleFold?(line)
    }

    /// 点击位置落在哪一显示行；不是可折叠行就返回 nil，交回默认处理。
    /// 行号栏本身没有别的用途（不选行、不拖拽），所以整条都能点，不必瞄准三角。
    private func foldLine(at event: NSEvent) -> Int? {
        guard let textView = clientView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let container = textView.textContainer,
              let scrollView else { return nil }

        let point = convert(event.locationInWindow, from: nil)
        let visibleRect = scrollView.contentView.bounds
        let y = point.y + visibleRect.minY - textView.textContainerInset.height
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: NSPoint(x: 0, y: y),
            in: container,
            fractionOfDistanceThroughGlyph: &fraction
        )
        let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        let line = lineIndex(forCharacter: characterIndex, in: textView.string)

        guard foldStates[line] != nil else { return nil }
        return line
    }

    #if DEBUG
    /// 自检用：第 `displayLine` 行（0-based）在行号栏里的中心 y。
    func debugLineCenterY(_ displayLine: Int) -> CGFloat? {
        guard let textView = clientView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let scrollView else { return nil }
        let ns = textView.string as NSString
        guard ns.length > 0 else { return nil }

        var index = 0
        var line = 0
        while line < displayLine {
            let next = NSMaxRange(ns.lineRange(for: NSRange(location: index, length: 0)))
            guard next > index else { return nil }
            index = next
            line += 1
        }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(index, ns.length - 1))
        let rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return rect.midY + textView.textContainerInset.height - scrollView.contentView.bounds.minY
    }
    #endif

    /// 某个字符落在第几行（0-based）。
    private func lineIndex(forCharacter index: Int, in text: String) -> Int {
        let ns = text as NSString
        let limit = min(index, ns.length)
        guard limit > 0 else { return 0 }

        var line = 0
        var cursor = 0
        while cursor < limit {
            let next = NSMaxRange(ns.lineRange(for: NSRange(location: cursor, length: 0)))
            if next <= cursor { break }
            line += 1
            cursor = next
        }
        return line
    }
}

// MARK: - 语法高亮

enum JSONHighlighter {

    static func baseAttributes(fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
        [
            .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: NSColor.labelColor
        ]
    }

    private static let keyColor = dynamic(light: 0x0B5FA5, dark: 0x7CC4FF)
    private static let stringColor = dynamic(light: 0xA0312B, dark: 0xF0A3A0)
    private static let numberColor = dynamic(light: 0x8A4B00, dark: 0xFFC078)
    private static let literalColor = dynamic(light: 0x6B2E8A, dark: 0xD9A8FF)
    private static let punctuationColor = NSColor.secondaryLabelColor

    /// 按明暗外观取色，避免浅色模式下用系统亮色导致对比度不足。
    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        }
    }

    static func attributed(_ text: String, fontSize: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: baseAttributes(fontSize: fontSize))
        let ns = text as NSString
        let length = ns.length
        guard length > 0 else { return result }

        var index = 0
        while index < length {
            let code = ns.character(at: index)

            // 字符串：区分「键」与「值」
            if code == 34 {
                var cursor = index + 1
                var escaped = false
                while cursor < length {
                    let current = ns.character(at: cursor)
                    if escaped {
                        escaped = false
                    } else if current == 92 {
                        escaped = true
                    } else if current == 34 {
                        break
                    }
                    cursor += 1
                }
                let end = min(cursor + 1, length)
                let range = NSRange(location: index, length: end - index)
                result.addAttribute(.foregroundColor, value: isKey(ns: ns, after: end) ? keyColor : stringColor, range: range)
                index = end
                continue
            }

            // 数字（含负号、小数、指数）
            if (48...57).contains(code) || code == 45 {
                var cursor = index
                while cursor < length, isNumberCharacter(ns.character(at: cursor)) { cursor += 1 }
                let range = NSRange(location: index, length: cursor - index)
                result.addAttribute(.foregroundColor, value: numberColor, range: range)
                index = cursor
                continue
            }

            // true / false / null
            if let literalLength = literal(ns: ns, at: index) {
                let range = NSRange(location: index, length: literalLength)
                result.addAttribute(.foregroundColor, value: literalColor, range: range)
                index += literalLength
                continue
            }

            // 结构符号
            if "{}[],:".unicodeScalars.contains(Unicode.Scalar(code) ?? " ") {
                result.addAttribute(
                    .foregroundColor,
                    value: punctuationColor,
                    range: NSRange(location: index, length: 1)
                )
            }

            index += 1
        }
        return result
    }

    private static func isKey(ns: NSString, after index: Int) -> Bool {
        var cursor = index
        while cursor < ns.length, ns.character(at: cursor) == 32 { cursor += 1 }
        return cursor < ns.length && ns.character(at: cursor) == 58   // ':'
    }

    private static func isNumberCharacter(_ code: unichar) -> Bool {
        (48...57).contains(code)          // 0-9
            || code == 46 || code == 101 || code == 69   // . e E
            || code == 43 || code == 45                  // + -
    }

    private static func literal(ns: NSString, at index: Int) -> Int? {
        for word in ["true", "false", "null"] {
            let length = (word as NSString).length
            guard index + length <= ns.length else { continue }
            if ns.substring(with: NSRange(location: index, length: length)) == word {
                return length
            }
        }
        return nil
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
