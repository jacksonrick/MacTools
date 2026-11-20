import AppKit
import SwiftUI

/// 编解码窗口。窗口生命周期在 `ToolWindowController` 里。
///
/// 与 JSON 一样**关窗不清内容**：编好的一段 URL 常常要回贴到浏览器，
/// 关掉再开就得重编一次。内容只在内存里，不落盘。
@MainActor
final class CodecWindowController: ToolWindowController {

    let model: CodecController

    init(model: CodecController) {
        self.model = model
        super.init(setup: Setup(
            title: "MacTools 编解码",
            // 四页里 JWT 最占地方：token 一行 + header / payload 左右摊开。
            autosaveName: "MacTools.CodecWindow.v2",
            defaultSize: NSSize(width: 880, height: 560),
            minSize: NSSize(width: 760, height: 470)
        ))
    }

    override func makeContentView() -> NSView {
        NSHostingView(rootView: CodecWorkbenchView(controller: model))
    }

    /// `⌘1`–`⌘4` 切页、`⌘R` 反转、`⌘⇧C` 复制，都交给控制器判断。
    override func handleKey(_ event: NSEvent) -> Bool {
        guard let key = Self.commandKey(for: event) else { return false }
        return model.handle(key)
    }
}
