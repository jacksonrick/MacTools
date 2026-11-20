import AppKit
import SwiftUI

/// JSON 工作台窗口。
///
/// 窗口那一套（autosave、激活策略、关闭清场）在 `ToolWindowController` 里，
/// 这里只剩内容与三个组合键。
///
/// 与 SSH / 图片工具的一处不同：**关窗不清内容**。JSON 是查问题时反复回来的地方
/// （贴一段响应、去浏览器对几个字段、再回来改），关掉再开还得重新找那段文本，
/// 反而成了负担。内容只在内存里，不落盘，退出即消失。
@MainActor
final class JSONWindowController: ToolWindowController {

    let model: JSONController

    init(model: JSONController) {
        self.model = model
        super.init(setup: Setup(
            title: "MacTools JSON",
            // 尺寸改小一档就把 autosave 名字带个版本：老用户上次存的 1120×720 会盖掉新默认值，
            // 不加版本号的话「调小」对他们等于没发生。
            autosaveName: "MacTools.JSONWindow.v2",
            defaultSize: NSSize(width: 940, height: 600),
            minSize: NSSize(width: 850, height: 500)
        ))
    }

    override func makeContentView() -> NSView {
        NSHostingView(rootView: JSONWorkbenchView(controller: model))
    }

    override func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command) else { return false }

        // ⌘↩：立刻重算（自动刷新关着时这是唯一的触发方式）
        if event.keyCode == 36 || event.keyCode == 76 {
            model.formatNow()
            return true
        }

        guard let key = Self.commandKey(for: event) else { return false }
        switch key {
        case .commandShift("u"):
            model.unescapeInPlace()
            return true
        case .commandShift("c"):
            model.copyOutput()
            return true
        default:
            return false
        }
    }
}
