// SwiftTerm 最小桩：只声明 MacTools 用到的 API，供离线类型检查。
//
// 为什么要有它：`scripts/typecheck.sh` 用桩模块顶掉全部外部依赖，做到断网也能
// 全量类型检查。桩不需要有实现，只需要让签名一致 —— 编译期能发现"我把 delegate
// 方法名写错了""我把 scrollback 写成了 let"这类问题，而这正是它要防的。

import AppKit

public struct TerminalOptions: Sendable {
    public var cols: Int
    public var rows: Int
    public var termName: String
    public var scrollback: Int
    public var tabStopWidth: Int

    public static let `default` = TerminalOptions()

    public init(
        cols: Int = 80,
        rows: Int = 25,
        termName: String = "xterm-256color",
        scrollback: Int = 500,
        tabStopWidth: Int = 8
    ) {
        self.cols = cols
        self.rows = rows
        self.termName = termName
        self.scrollback = scrollback
        self.tabStopWidth = tabStopWidth
    }
}

public final class Terminal {
    public var options: TerminalOptions
    public var cols: Int { options.cols }
    public var rows: Int { options.rows }

    public init(options: TerminalOptions = .default) {
        self.options = options
    }

    public func resetToInitialState() {}
    public func resetNormalBuffer() {}
    public func installPalette(colors: [NSColor]) {}
}

public struct Color: Sendable {
    public var red: UInt16
    public var green: UInt16
    public var blue: UInt16

    public init(red: UInt16, green: UInt16, blue: UInt16) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

public protocol TerminalViewDelegate: AnyObject {
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int)
    func setTerminalTitle(source: TerminalView, title: String)
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?)
    func send(source: TerminalView, data: ArraySlice<UInt8>)
    func scrolled(source: TerminalView, position: Double)
    func rangeChanged(source: TerminalView, startY: Int, endY: Int)
}

public extension TerminalViewDelegate {
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
}

open class TerminalView: NSView {
    public weak var terminalDelegate: TerminalViewDelegate?
    public var optionAsMetaKey: Bool = true
    public var font: NSFont
    public var nativeForegroundColor: NSColor = .textColor
    public var nativeBackgroundColor: NSColor = .textBackgroundColor
    public var caretColor: NSColor = .textColor
    public var selectedTextBackgroundColor: NSColor = .selectedTextBackgroundColor

    public init(frame: CGRect, font: NSFont?) {
        self.font = font ?? .monospacedSystemFont(ofSize: 12, weight: .regular)
        super.init(frame: frame)
    }

    public required init?(coder: NSCoder) {
        self.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        super.init(coder: coder)
    }

    public func getTerminal() -> Terminal { Terminal() }
    public func configureNativeColors() {}
    public func installColors(_ colors: [Color]) {}
    public func feed(byteArray: ArraySlice<UInt8>) {}
    public func feed(text: String) {}
    public func getOptimalFrameSize() -> CGRect { frame }

    // 滚动：右侧那条自己画的滑块读这三个值、拖动时调 `scroll(toPosition:)`。
    public var canScroll: Bool { false }
    public var scrollPosition: Double { 0 }
    public var scrollThumbsize: CGFloat { 0.1 }
    public func scroll(toPosition: Double) {}
    // 滚轮实际调的就是这两个（`scrollWheel` → `scrollUp/Down`），快照钩子也走它们。
    public func scrollUp(lines: Int) {}
    public func scrollDown(lines: Int) {}
    open func scrolled(source terminal: Terminal, yDisp: Int) {}
    open func bufferActivated(source: Terminal) {}
}
