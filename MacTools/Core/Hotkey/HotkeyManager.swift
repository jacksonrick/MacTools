import AppKit
import Carbon.HIToolbox

/// Carbon `RegisterEventHotKey` 封装。无需辅助功能权限。
@MainActor
final class HotkeyManager {

    /// 全局快捷键入口。
    ///
    /// 重构后「唤起浮窗」这个入口不存在了（网格只由鼠标触发），
    /// 所以每个 case 要么直达某个工具的浮层，要么是独立动作。
    /// rawValue 与旧版本保持兼容：`clipboard` / `calculator` / `screenshot` /
    /// `selectionTranslate` 的键名不变，旧存档能直接读出来；`toggleHUD` 读不到就被丢弃。
    enum Action: String, CaseIterable, Codable, Sendable {
        case clipboard
        case translation
        case calculator
        case json
        case screenshot
        case selectionTranslate
        case ssh
        case codec
        case crypto
        case imageTools
        case colorPicker

        var displayName: String {
            switch self {
            case .clipboard: "剪贴板"
            case .translation: "翻译"
            case .calculator: "计算器"
            case .json: "JSON"
            case .screenshot: "截图"
            case .selectionTranslate: "划词翻译"
            case .ssh: "SSH"
            case .codec: "编解码"
            case .crypto: "加解密"
            case .imageTools: "图片工具"
            case .colorPicker: "取色"
            }
        }

        /// 有第二层的工具入口（浮层或常规窗口）。
        ///
        /// 快捷应用曾经也在这里，但它的浮层现在已经没有入口了（宫格本身就是启动器），
        /// 留一条"打开快速启动浮层"的快捷键只是给用户一个没有意义的设置项。
        var targetModule: ModuleID? {
            switch self {
            case .clipboard: .clipboard
            case .translation: .translation
            case .calculator: .calculator
            case .json: .json
            case .ssh: .ssh
            case .codec: .codec
            case .crypto: .crypto
            // 图片工具是窗口型，但 `router.open` 会把它转给 `openToolWindow`，
            // 所以照样走 targetModule 这条路（与 SSH 一致）。
            case .imageTools: .imageTools
            case .screenshot, .selectionTranslate, .colorPicker: nil
            }
        }

        /// 动作型入口（不建浮层，按下即执行）。
        var isAction: Bool { targetModule == nil }

        init?(module: ModuleID) {
            // 有第二层的工具才能绑全局入口：浮层（page）与常规窗口（window）都算。
            // `.action` / `.widget` 点一下就到头，没有「打开」这个动作可绑。
            guard module.presentation == .page || module.presentation == .window else { return nil }
            switch module {
            case .clipboard: self = .clipboard
            case .translation: self = .translation
            case .calculator: self = .calculator
            case .json: self = .json
            case .codec: self = .codec
            case .crypto: self = .crypto
            // 快捷应用没有快捷键入口（浮层已无入口，宫格本身就能启动）。
            // 图片工具虽然是窗口型，但它的入口在设置页「独立窗口」里单独列出，
            // 不从这条通用规则走（这里返回 nil 不影响那一条）。
            case .quickApps, .systemMonitor, .screenshot, .calendar,
                 .weather, .ssh, .imageTools, .colorPicker: return nil
            }
        }
    }

    struct Shortcut: Codable, Equatable, Hashable, Sendable {
        var keyCode: UInt32
        var modifiers: UInt32

        /// 展示用：⌥⇧4
        var displayString: String {
            var text = ""
            if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
            if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
            if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
            if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
            text += Self.keyName(for: keyCode)
            return text
        }

        var hasModifier: Bool {
            modifiers & UInt32(cmdKey | optionKey | controlKey | shiftKey) != 0
        }

        static func keyName(for keyCode: UInt32) -> String {
            if let special = specialKeys[keyCode] { return special }
            // 使用当前键盘布局反查字符
            if let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
               let layoutData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
                let data = Unmanaged<CFData>.fromOpaque(layoutData).takeUnretainedValue() as Data
                var deadKeyState: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = data.withUnsafeBytes { buffer -> OSStatus in
                    guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
                    return UCKeyTranslate(
                        layout,
                        UInt16(keyCode),
                        UInt16(kUCKeyActionDisplay),
                        0,
                        UInt32(LMGetKbdType()),
                        OptionBits(kUCKeyTranslateNoDeadKeysBit),
                        &deadKeyState,
                        chars.count,
                        &length,
                        &chars
                    )
                }
                if status == noErr, length > 0 {
                    return String(utf16CodeUnits: chars, count: length).uppercased()
                }
            }
            return "Key\(keyCode)"
        }

        private static let specialKeys: [UInt32: String] = [
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 117: "⌦",
            123: "←", 124: "→", 125: "↓", 126: "↑",
            115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
    }

    enum HotkeyError: LocalizedError {
        case conflict
        case system(OSStatus)

        var errorDescription: String? {
            switch self {
            case .conflict: "已被占用"
            case .system(let code): "注册失败（\(code)）"
            }
        }
    }

    /// Carbon 修饰符位掩码（与 NSEvent.ModifierFlags 不同）。
    nonisolated static let carbonCommand = UInt32(cmdKey)
    nonisolated static let carbonOption = UInt32(optionKey)
    nonisolated static let carbonControl = UInt32(controlKey)
    nonisolated static let carbonShift = UInt32(shiftKey)

    /// 常见应用冲突软提示表（内置，灰色文字提示，不阻断）。
    static let softConflictHints: [String: String] = [
        "⌥Space": "Spotlight / 输入法切换",
        "⌘Space": "Spotlight",
        "⌃Space": "输入法切换",
        "⌥⇧4": "系统截图",
        "⌘⇧4": "系统截图",
        "⌥T": "部分浏览器新标签页",
        "⌘⇧5": "系统录屏",
    ]

    var onTrigger: ((Action) -> Void)?

    private var registered: [Action: EventHotKeyRef] = [:]
    private var idToAction: [UInt32: Action] = [:]
    private var nextID: UInt32 = 1
    private var eventHandler: EventHandlerRef?

    init() {
        installEventHandlerIfNeeded()
    }

    /// 应用退出前可显式调用；正常情况下随进程结束由系统回收 Carbon 热键。
    func unregisterAll() {
        for (_, ref) in registered {
            UnregisterEventHotKey(ref)
        }
        registered.removeAll()
        idToAction.removeAll()
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
    }

    func register(_ action: Action, shortcut: Shortcut) throws {
        unregister(action)
        guard shortcut.hasModifier else { throw HotkeyError.conflict }

        var ref: EventHotKeyRef?
        let id = nextID
        nextID += 1
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D_54_4F_53), id: id)

        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )

        guard status == noErr, let ref else {
            throw HotkeyError.system(status)
        }

        registered[action] = ref
        idToAction[id] = action
    }

    func unregister(_ action: Action) {
        guard let ref = registered.removeValue(forKey: action) else { return }
        UnregisterEventHotKey(ref)
        idToAction = idToAction.filter { $0.value != action }
    }

    func update(_ action: Action, to shortcut: Shortcut) throws {
        try register(action, shortcut: shortcut)
    }

    fileprivate func fire(id: UInt32) {
        guard let action = idToAction[id] else { return }
        onTrigger?(action)
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandler == nil else { return }

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let userData = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr else { return status }

            let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
            // Carbon 热键事件在主线程 run loop 派发，可直接断言 MainActor。
            MainActor.assumeIsolated {
                manager.fire(id: hotKeyID.id)
            }
            return noErr
        }

        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec, userData, &eventHandler)
    }
}

// MARK: - NSEvent → Carbon 转换

extension HotkeyManager.Shortcut {
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= HotkeyManager.carbonCommand }
        if flags.contains(.option) { carbon |= HotkeyManager.carbonOption }
        if flags.contains(.control) { carbon |= HotkeyManager.carbonControl }
        if flags.contains(.shift) { carbon |= HotkeyManager.carbonShift }
        guard carbon != 0 else { return nil }
        self.init(keyCode: UInt32(event.keyCode), modifiers: carbon)
    }
}
