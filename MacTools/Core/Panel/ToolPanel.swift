import AppKit

/// 工具浮层：每个工具有自己的窗口，关闭即销毁。
///
/// 与常驻网格的分工：网格只负责发现与排布（永不成为 key window），
/// 工具浮层才是真正干活、接收键盘、执行粘贴的那一层。
final class ToolPanel: KeyboardHUDPanel {

    let tool: ModuleID

    init(tool: ModuleID) {
        self.tool = tool
        super.init(size: PanelPositioner.panelSize)
        anchor = .top
    }

    /// 销毁前必须摘掉 contentView：`NSHostingView` 持有整棵 SwiftUI 树，
    /// 不断开的话窗口关了、树还活着（连同里面的 controller 与定时器）。
    func teardown() {
        if isVisible {
            orderOut(nil)
        }
        contentView = nil
    }
}
