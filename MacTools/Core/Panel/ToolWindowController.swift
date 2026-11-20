import AppKit

/// 工作台类窗口（JSON / 编解码 / 加解密）共用的生命周期。
///
/// 与 `SSHWindowController` / `ImageToolsWindowController` 同一套规矩：
/// 不常驻、第一次 `show()` 才建窗、关窗即断视图树并把激活策略还回去。
/// 单独抽出来是因为这三个窗口只差「装什么视图」和「接管哪几个组合键」，
/// 窗口那一套（autosave、激活策略、事件监视器、关闭清场）再抄两遍必然走样。
///
/// 子类只实现三件事：`makeContentView()`、`handleKey(_:)`、`windowDidClose()`。
@MainActor
class ToolWindowController: NSObject, NSWindowDelegate {

    struct Setup {
        var title: String
        /// 每个窗口一个名字：位置尺寸各自记忆，互不串味。
        var autosaveName: String
        var defaultSize: NSSize
        var minSize: NSSize
    }

    private let setup: Setup
    private(set) var window: NSWindow?
    /// 通知 / 监视器的令牌不是 Sendable，而 deinit 是 nonisolated。
    nonisolated(unsafe) private var keyMonitor: Any?

    init(setup: Setup) {
        self.setup = setup
        super.init()
    }

    // MARK: - 子类钩子

    /// 窗口内容视图。只在建窗时调一次。
    func makeContentView() -> NSView {
        NSView()
    }

    /// 窗口内组合键。返回 true 表示已消费，事件不再往下传。
    func handleKey(_ event: NSEvent) -> Bool { false }

    /// 窗口已关闭、视图树已断开之后调用：清敏感内容之类的收尾放这里。
    func windowDidClose() {}

    // MARK: - 开关

    /// 已开则前置，未开则建窗。网格图标、菜单栏、快捷键都走这里。
    func show() {
        if window == nil {
            build()
        }
        guard let window else { return }
        ActivationPolicy.shared.acquire(self)
        ActivationPolicy.shared.present(window)
    }

    #if DEBUG
    /// 自检要拿真实窗口做命中测试，但不该为此把窗口露给用户看。
    var windowForTesting: NSWindow? { window }
    #endif

    private func build() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: setup.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = setup.title
        window.minSize = setup.minSize
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.tabbingMode = .disallowed
        window.setFrameAutosaveName(setup.autosaveName)
        window.delegate = self

        let content = makeContentView()
        content.frame = NSRect(origin: .zero, size: setup.defaultSize)
        content.autoresizingMask = [.width, .height]
        window.contentView = content
        window.center()

        self.window = window
        installMonitor()
    }

    // MARK: - 窗口内快捷键

    /// 窗口型没有 `HUDRouter` 那条「按键先给控制器」的通道，本应用也没有手写主菜单，
    /// 所以 `⌘1`–`⌘4` / `⌘R` / `⌘⇧C` 这些只能自己接。
    /// 用局部监视器最省事：只在事件落在本窗口时接管，其余原样放行给输入法和文本框。
    private func installMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, let window = self.window, event.window === window else { return false }
                return self.handleKey(event)
            }
            return consumed ? nil : event
        }
    }

    private func removeMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    /// 把 `⌘x` / `⌘⇧x` 翻成控制器认识的 `HUDKey`；其余组合返回 nil。
    ///
    /// 只认这两档：窗口里输入框要正常收字符，多认一档就可能把 `⌘A` / `⌘Z`
    /// 这类系统语义截走。`⌘C` 也刻意不认 —— 它得留给系统复制选中片段。
    static func commandKey(for event: NSEvent) -> HUDKey? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command),
              !flags.contains(.option),
              !flags.contains(.control),
              let characters = event.charactersIgnoringModifiers,
              characters.count == 1 else { return nil }
        let character = characters.lowercased()
        return flags.contains(.shift) ? .commandShift(character) : .command(character)
    }

    // MARK: - 关闭

    func windowWillClose(_ notification: Notification) {
        removeMonitor()
        let closing = window
        window = nil
        closing?.delegate = nil

        // 与 SSH / 图片工具一致：只置 nil 不够，窗口注册表会多留它一阵，
        // 而它挂着整棵 SwiftUI 树（含编辑器与结果视图）。
        Task { @MainActor in
            closing?.contentView = nil
        }

        ActivationPolicy.shared.release(self, closing: closing)
        windowDidClose()
    }
}
