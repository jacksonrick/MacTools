import AppKit
import SwiftUI

/// 开发工具窗口：JSON / 编解码 / 加解密 共用一扇常规窗口。
///
/// 窗口生命周期在 `ToolWindowController` 里，这里只剩内容与组合键。
/// 关窗收尾交给 `DevToolsController.resetContentOnClose()`：一级标签保留，
/// 三个子工具的内部数据（含加解密的密钥与明文）清空。
@MainActor
final class DevToolsWindowController: ToolWindowController {

    let model: DevToolsController

    init(model: DevToolsController) {
        self.model = model
        super.init(setup: Setup(
            title: "MacTools 开发工具",
            // 新窗口名：不继承原来三扇窗各自的尺寸存档。
            autosaveName: "MacTools.DevToolsWindow.v1",
            // 覆盖原来最宽的 RSA 页（960×610 / min 860×500）并留一点余量。
            defaultSize: NSSize(width: 980, height: 640),
            minSize: NSSize(width: 880, height: 520)
        ))
    }

    /// 打开并前置。`section` 传 nil 时保持上次停留的一级标签（网格图标 / 快捷键走这条）；
    /// 调试快照可传值直接定位到某个子工具。
    func show(section: DevToolsController.Section? = nil) {
        if let section { model.section = section }
        super.show()
    }

    override func makeContentView() -> NSView {
        NSHostingView(rootView: DevToolsWorkbenchView(controller: model))
    }

    override func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // ⌘↩：立刻重算（JSON 页专用，自动刷新关着时是唯一的触发方式）。
        if flags.contains(.command), event.keyCode == 36 || event.keyCode == 76 {
            return model.handleCommandReturn()
        }
        guard let key = Self.commandKey(for: event) else { return false }
        return model.handleAction(key)
    }

    override func windowDidClose() {
        model.resetContentOnClose()
    }
}
