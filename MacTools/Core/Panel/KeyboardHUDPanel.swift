import AppKit

/// 纯键盘驱动的非激活浮窗。
///
/// 关键约束：`canBecomeKey` 动态切换是整套交互的地基。合成 ⌘V 前必须先 `releaseKeyboard()`
/// 并让面板真正离场（orderOut），否则按键仍会落在本面板上。
///
/// 重构后它不再常驻：每打开一个工具浮层就建一个实例，关闭即销毁（见 `ToolPanel`）。
class KeyboardHUDPanel: NSPanel {

    private(set) var keyboardModeEngaged = false
    weak var router: HUDRouter?
    /// 顶部锚定（工具浮层）/ 居中（兜底）。
    var anchor: PanelAnchor = .top
    /// 通知令牌本身不是 Sendable，而 deinit 是 nonisolated。
    nonisolated(unsafe) private var resignObserver: NSObjectProtocol?

    init(size: CGSize = PanelPositioner.panelSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isOpaque = false
        backgroundColor = .clear
        // 投影由窗口投（外壳不再画 `.shadow`）：窗口 frame 等于外壳尺寸，
        // SwiftUI 画在外面的投影会被裁掉，圆角处只剩一块直角阴影。
        hasShadow = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = false
        ignoresMouseEvents = false
        worksWhenModal = true
        // ARC 持有窗口；交给 close() 去 release 会双重释放。
        isReleasedWhenClosed = false

        // 失焦即收起：点击别的 App、桌面、菜单栏，本质都是「key 被别人抢走」。
        // 不能用 App 失活通知——非激活面板从不让 App 变成 active，那条永远不响。
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: self,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.keyboardModeEngaged else { return }
                self.router?.handleFocusLoss()
            }
        }
    }

    deinit {
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
    }

    override var canBecomeKey: Bool { keyboardModeEngaged }
    override var canBecomeMain: Bool { false }

    // MARK: - 键盘模式

    func engageKeyboard() {
        keyboardModeEngaged = true
        alphaValue = 1
        positionOnActiveScreen()
        orderFrontRegardless()
        makeKeyAndOrderFront(nil)
        makeKey()
        focusKeyField()
        Log.trace("[engage] appActive=\(NSApp.isActive) isKey=\(isKeyWindow) canBecomeKey=\(canBecomeKey)")
    }

    func releaseKeyboard() {
        keyboardModeEngaged = false
        // 注意：不 resignKey。让出 key 依靠随后发生的 orderOut。
    }

    func positionOnActiveScreen() {
        // 入场动画期间不能同步改 frame：那会把展开动画一步顶到终点。
        guard !isPerformingEntranceAnimation else { return }
        PanelPositioner.apply(to: self, anchor: anchor)
    }

    /// 子类在"窗口正在做展开动画"时返回 true。
    var isPerformingEntranceAnimation: Bool { false }

    func focusKeyField() {
        guard let field = router?.keyField else { return }
        makeFirstResponder(field)
        installFieldEditor(field, attempt: 0)
    }

    /// 让输入框真正进入编辑态（first responder 变成 field editor）。
    ///
    /// 为什么要重试：浮层现在是「每次打开新建一个窗口」，`makeKey()` 不是同步生效的，
    /// 窗口还没成为 key 时 `makeFirstResponder(输入框)` 只会把它设成 responder，
    /// 装不上 field editor —— 表现就是打开了浮层却没有光标，第一次按键也石沉大海。
    /// 早期是常驻窗口，开机就已 key，所以没暴露这个问题。
    private func installFieldEditor(_ field: NSTextField, attempt: Int) {
        guard field.currentEditor() == nil, attempt < 5 else { return }
        Task { @MainActor [weak self, weak field] in
            try? await Task.sleep(for: .milliseconds(40))
            guard let self, let field, field.currentEditor() == nil else { return }
            makeFirstResponder(field)
            installFieldEditor(field, attempt: attempt + 1)
        }
    }

    // MARK: - 生命周期

    /// 淡出并离场；离场后立即把 key 归还给上一个 App（粘贴时序的前置条件）。
    ///
    /// `final` 不是随手加的：这个方法带 `@MainActor @Sendable` 闭包参数，Swift 6 在
    /// 「定义侧」和「子类元数据里继承来的 vtable 槽位」两侧算出的闭包修饰符不一致
    /// （`() -> ()` 对 `@isolated(any) @Sendable () -> ()`），链接期就报
    /// `Undefined symbols ... full type metadata for ToolPanel`。设成 final 后不进 vtable，
    /// 子类元数据不再引用它，绕开了这个 mangling 不一致。真子类本来也不该覆写它。
    final func fadeOutAndOrderOut(duration: Double, completion: (@MainActor @Sendable () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.orderOut(nil)
                self.alphaValue = 1
                completion?()
            }
        }
    }

    func resetAfterDismiss() {
        alphaValue = 1
        if isVisible {
            orderOut(nil)
        }
    }

    // MARK: - 兜底按键（焦点不在隐形输入框时的路径）

    override func keyDown(with event: NSEvent) {
        if let key = Self.translate(event), router?.handle(key) == true {
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if router?.handle(.escape) == true { return }
        super.cancelOperation(sender)
    }

    static func translate(_ event: NSEvent) -> HUDKey? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command), let characters = event.charactersIgnoringModifiers, !characters.isEmpty {
            return .command(characters.lowercased())
        }
        switch event.keyCode {
        case 53: return .escape
        case 36, 76: return .enter
        case 48: return flags.contains(.shift) ? .shiftTab : .tab
        case 51: return .backspace
        case 123: return .arrowLeft
        case 124: return .arrowRight
        case 125: return .arrowDown
        case 126: return .arrowUp
        default: return nil
        }
    }
}
