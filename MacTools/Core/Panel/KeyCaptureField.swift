import SwiftUI
import AppKit

/// 输入框本体。
///
/// 这里直接显示文字与系统光标，而不是「透明输入框 + SwiftUI 自绘文字」：
/// 左右键（以及鼠标点击、拖选、⌘←/⌘→）要能改中间的字符，光标就必须落在真实位置。
/// 自绘光标只能待在末尾，一旦文字长到需要横向滚动，两套渲染必然错位。
final class HUDKeyField: NSTextField {
    override var acceptsFirstResponder: Bool { true }

    private(set) var placeholderText: String = ""

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result {
            // 键盘唤起时把光标放到末尾；鼠标点击定位由 AppKit 在其后处理，不受影响。
            if let editor = currentEditor() as? NSTextView {
                let end = NSRange(location: (editor.string as NSString).length, length: 0)
                editor.setSelectedRange(end)
                editor.scrollRangeToVisible(end)
            }
            applyAppearance()
        }
        return result
    }

    /// `textColor` 一旦被 cell 取用就固定成具体颜色，切到深色外观后文字会留在深色上
    /// （等于看不见）。所以每次外观变化都重新按当前外观落一次色。
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func setPlaceholder(_ text: String) {
        placeholderText = text
        applyAppearance()
    }

    func applyAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let text = isDark ? NSColor.white : NSColor.black
        textColor = text
        (currentEditor() as? NSTextView)?.insertionPointColor = text

        // 占位文字用自绘属性串，才能跟着外观调深浅（系统占位色同样会被缓存）
        let muted = isDark
            ? NSColor.white.withAlphaComponent(0.45)
            : NSColor.black.withAlphaComponent(0.35)
        (cell as? NSTextFieldCell)?.placeholderAttributedString = NSAttributedString(
            string: placeholderText,
            attributes: [
                .foregroundColor: muted,
                .font: font ?? NSFont.systemFont(ofSize: 17)
            ]
        )
        needsDisplay = true
    }
}

struct KeyCaptureField: NSViewRepresentable {
    let router: HUDRouter
    let text: String
    let focusToken: Int
    let textToken: Int
    /// 输入字号跟随当前功能（计算器用等宽字体）。
    let font: NSFont
    let placeholder: String

    func makeCoordinator() -> Coordinator {
        Coordinator(router: router)
    }

    func makeNSView(context: Context) -> HUDKeyField {
        let field = HUDKeyField()
        field.isBordered = false
        field.drawsBackground = false
        field.isBezeled = false
        field.focusRingType = .none
        field.font = font
        field.textColor = .labelColor
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.cell?.usesSingleLineMode = true
        field.setPlaceholder(placeholder)
        field.delegate = context.coordinator
        field.stringValue = text
        context.coordinator.field = field
        router.keyField = field
        return field
    }

    func updateNSView(_ field: HUDKeyField, context: Context) {
        context.coordinator.router = router
        router.keyField = field

        if field.font != font {
            field.font = font
            field.applyAppearance()
        }
        if field.placeholderText != placeholder {
            field.setPlaceholder(placeholder)
        }

        if context.coordinator.lastTextToken != textToken {
            context.coordinator.lastTextToken = textToken
            context.coordinator.write(text, to: field)
        } else if field.currentString != text {
            context.coordinator.write(text, to: field)
        }

        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            Task { @MainActor in
                field.window?.makeFirstResponder(field)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var router: HUDRouter
        weak var field: HUDKeyField?
        var isSyncing = false
        var lastFocusToken = -1
        var lastTextToken = -1

        init(router: HUDRouter) {
            self.router = router
        }

        /// 同步文本到输入框，并把光标放到末尾（外部写入才会走到这里）。
        func write(_ value: String, to field: HUDKeyField) {
            let current = field.currentString
            guard current != value else { return }
            isSyncing = true
            field.stringValue = value
            if let editor = field.currentEditor() as? NSTextView {
                editor.string = value
                let end = NSRange(location: (value as NSString).length, length: 0)
                editor.setSelectedRange(end)
                // 文字比输入框长时必须滚过去，否则用户只看到开头、以为没输入成功
                editor.scrollRangeToVisible(end)
            }
            isSyncing = false
        }

        func controlTextDidChange(_ obj: Notification) {
            guard !isSyncing, let field = obj.object as? HUDKeyField else { return }
            router.applyText(field.currentString, fromField: true)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                return router.handle(.arrowUp)
            case #selector(NSResponder.moveDown(_:)):
                return router.handle(.arrowDown)
            // 左右键交还系统：移动光标 / 配合 ⌘ 跳到行首行尾。
            // 之前这里被拿去循环切功能，代价是整个输入框没法改中间的字符。
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                return router.handle(.enter)
            case #selector(NSResponder.cancelOperation(_:)):
                return router.handle(.escape)
            case #selector(NSResponder.insertTab(_:)):
                return router.handle(.tab)
            case #selector(NSResponder.insertBacktab(_:)):
                return router.handle(.shiftTab)
            default:
                return false
            }
        }
    }
}

extension HUDKeyField {
    /// 编辑状态下 `stringValue` 可能滞后于 field editor，这里取真实值。
    var currentString: String {
        if let editor = currentEditor() as? NSTextView {
            return editor.string
        }
        return stringValue
    }
}
