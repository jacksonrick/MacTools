import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 图片工具窗口。
///
/// 与 `SSHWindowController` 同一套规矩：不常驻、第一次 `show()` 才建窗、
/// 关窗即断视图树并把激活策略还回去。
@MainActor
final class ImageToolsWindowController: NSObject, NSWindowDelegate {

    private static let defaultSize = NSSize(width: 760, height: 580)
    private static let minSize = NSSize(width: 660, height: 480)

    let model: ImageToolsController
    private var window: NSWindow?

    init(model: ImageToolsController = ImageToolsController()) {
        self.model = model
        super.init()
    }

    /// 已开则前置，未开则建窗。网格图标、快捷键都走这里。
    func show() {
        if window == nil {
            build()
        }
        guard let window else { return }
        ActivationPolicy.shared.acquire(self)
        ActivationPolicy.shared.present(window)
    }

    private func build() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "MacTools 图片工具"
        window.minSize = Self.minSize
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.tabbingMode = .disallowed
        window.setFrameAutosaveName("MacTools.ImageToolsWindow")
        window.delegate = self

        let hosting = NSHostingView(rootView: ImageToolsRootView(controller: model))
        hosting.frame = NSRect(origin: .zero, size: Self.defaultSize)
        hosting.autoresizingMask = [.width, .height]
        window.contentView = hosting
        window.center()

        self.window = window
    }

    func windowWillClose(_ notification: Notification) {
        let closing = window
        window = nil
        closing?.delegate = nil

        // 与 SSH 一致：只置 nil 不够，窗口注册表会多留它一阵，
        // 而它挂着整棵树（含 1MB 的 Base64 文本与解码后的位图）。
        Task { @MainActor in
            closing?.contentView = nil
        }

        ActivationPolicy.shared.release(self, closing: closing)
    }
}
