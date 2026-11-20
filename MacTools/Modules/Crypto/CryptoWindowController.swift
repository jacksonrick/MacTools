import AppKit
import SwiftUI

/// 加解密窗口。窗口生命周期在 `ToolWindowController` 里。
///
/// 与 JSON / 编解码的**唯一区别**：关窗清场。密钥与明文没有"留着下次接着用"的价值，
/// 而留在内存里的成本是实打实的，所以这里刻意不做内容保留。
@MainActor
final class CryptoWindowController: ToolWindowController {

    let model: CryptoController

    init(model: CryptoController) {
        self.model = model
        super.init(setup: Setup(
            title: "MacTools 加解密",
            autosaveName: "MacTools.CryptoWindow.v2",
            // RSA 要同时摊开 PEM、明文与结果，比另外两扇再宽一点。
            defaultSize: NSSize(width: 960, height: 610),
            minSize: NSSize(width: 860, height: 500)
        ))
    }

    override func makeContentView() -> NSView {
        NSHostingView(rootView: CryptoWorkbenchView(controller: model))
    }

    /// `⌘1`–`⌘3` 切页、`⌘⇧C` 复制，交给控制器判断。
    override func handleKey(_ event: NSEvent) -> Bool {
        guard let key = Self.commandKey(for: event) else { return false }
        return model.handle(key)
    }

    override func windowDidClose() {
        model.clearSensitiveContent()
    }
}
