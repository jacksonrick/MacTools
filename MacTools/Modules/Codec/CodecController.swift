import AppKit
import Foundation
import Observation

/// 编解码：四页（URL / Base64 / Unicode / JWT），输入即转换。
///
/// 三个刻意的决定：
/// 1. **不做执行按钮**。本地运算微秒级，边打边看比按回车快。
/// 2. **不自动猜方向**。`abc` 既是合法 Base64 也是合法文本，猜错比不猜更烦。
///    方向是显式两态，`⌘R` 反转，`↩` 也反转（回车在这里没有"提交"语义）。
/// 3. **页签之间各存各的输入**：来回切不丢，这是四页共用一张卡片的代价里最该付的那笔。
///
/// 内容不落盘：关闭即清空，与 JSON 同一策略。
@Observable
@MainActor
final class CodecController: ModuleControlling {

    let moduleID: ModuleID = .codec

    enum Tab: String, CaseIterable, Identifiable {
        case url
        case base64
        case unicode
        case jwt

        var id: String { rawValue }

        var title: String {
            switch self {
            case .url: "URL"
            case .base64: "Base64"
            case .unicode: "Unicode"
            case .jwt: "JWT"
            }
        }

        var badge: String {
            switch self {
            case .url: "⌘1"
            case .base64: "⌘2"
            case .unicode: "⌘3"
            case .jwt: "⌘4"
            }
        }

        /// JWT 只有解码方向。
        var isReversible: Bool { self != .jwt }
    }

    enum Direction {
        case encode
        case decode

        var toggled: Direction { self == .encode ? .decode : .encode }
        var title: String { self == .encode ? "编码" : "解码" }
    }

    // MARK: - 状态

    var tab: Tab = .url {
        didSet { guard tab != oldValue else { return }; recompute() }
    }

    var direction: Direction = .encode {
        didSet { guard direction != oldValue else { return }; recompute() }
    }

    // URL
    var urlComponent = true {
        didSet { recompute() }
    }
    var plusForSpace = false {
        didSet { recompute() }
    }

    // Base64
    var base64URLSafe = false {
        didSet { recompute() }
    }
    var base64Wrap = false {
        didSet { recompute() }
    }

    // Unicode
    var unicodeStyle: CodecEngine.UnicodeStyle = .js {
        didSet { recompute() }
    }
    var unicodeUppercase = false {
        didSet { recompute() }
    }
    var unicodeOnlyNonASCII = true {
        didSet { recompute() }
    }
    var unicodeSurrogatePairs = true {
        didSet { recompute() }
    }

    /// 每个页签各存一份输入：切回来还在。
    private var inputs: [Tab: String] = [:]

    private(set) var output: String = ""
    private(set) var errorMessage: String?
    private(set) var toast: String?
    private(set) var jwt: CodecEngine.JWTDecoded?

    private var toastTask: Task<Void, Never>?

    // MARK: - 输入

    /// 当前页签的输入。读写都落在 `inputs` 上，所以 `@Observable` 能正常追踪。
    var input: String {
        get { inputs[tab] ?? "" }
        set {
            inputs[tab] = newValue
            recompute()
        }
    }

    var hasInput: Bool { !input.isEmpty }
    var canCopy: Bool { !output.isEmpty }

    // MARK: - 派生状态

    var statusText: String {
        if let errorMessage { return errorMessage }
        if let toast { return toast }

        if tab == .jwt {
            guard let jwt else { return "粘贴 token 后自动解码" }
            // 「未验签」不写在这里：页签行右端那颗橙色标记已经写着了，
            // 重复一遍只会把这一行挤长。这里只报 token 自己的属性。
            var parts: [String] = []
            if let algorithm = jwt.algorithm { parts.append(algorithm) }
            if let expires = jwt.expiresAt { parts.append(expiryText(expires)) }
            return parts.isEmpty ? "没有 alg / exp 声明" : parts.joined(separator: " · ")
        }

        guard !output.isEmpty else { return "等待输入" }
        let action = tab == .url || tab == .base64 || tab == .unicode
            ? direction.title
            : "转换"
        return "已\(action) · \(output.count) 字符"
    }

    var isError: Bool { errorMessage != nil }

    /// 页脚常驻提示。
    ///
    /// 只放**从界面上看不出来**的按键：页签角标已经把 ⌘1–4 摆在明面上了，
    /// 这里再写一遍会把状态那半行挤掉。`↩` 与 `⌘R` 是同一个动作，也只留一个。
    var hintText: String {
        if tab == .jwt {
            return "⌘⇧C 复制 payload · ⌘1–4 切换"
        }
        return "⌘R 反转 · ⌘⇧C 复制 · ⌘1–4 切换"
    }

    // MARK: - ModuleControlling

    func didEnter(router: HUDRouter) {
        tab = .url
        direction = .encode
        reset()
    }

    func didLeave(router: HUDRouter) {
        reset()
        toastTask?.cancel()
        toast = nil
    }

    func handle(_ key: HUDKey, router: HUDRouter) -> Bool {
        switch key {
        case .enter:
            // 回车在这里没有"执行"语义（本来就是实时的），拿来做方向反转最省一次移动。
            guard tab.isReversible else { return false }
            direction = direction.toggled
            return true

        case .command(let character):
            if let target = Self.tab(for: character) {
                tab = target
                return true
            }
            if character == "r" {
                guard tab.isReversible else { return false }
                direction = direction.toggled
                return true
            }
            return false

        case .commandShift(let character):
            // ⌘C 留给系统（复制选中片段），只有 ⌘⇧C 才拿整个结果。
            guard character == "c" else { return false }
            copyPrimaryResult()
            return true

        default:
            return false
        }
    }

    // MARK: - 动作

    func copyPrimaryResult() {
        let text: String
        if tab == .jwt {
            text = jwt?.payload ?? ""
        } else {
            text = output
        }
        guard !text.isEmpty else {
            flashToast("没有可复制的结果")
            return
        }
        PasteService.copy(text)
        flashToast(tab == .jwt ? "已复制 payload" : "已复制 \(text.count) 字符")
    }

    func copy(_ text: String, label: String = "已复制") {
        guard !text.isEmpty else { return }
        PasteService.copy(text)
        flashToast(label)
    }

    func clearInput() {
        inputs[tab] = ""
        recompute()
    }

    /// 从剪贴板取一段贴进来。只读剪贴板，不申请辅助功能权限。
    func pasteFromClipboard() {
        guard let string = NSPasteboard.general.string(forType: .string), !string.isEmpty else {
            flashToast("剪贴板里没有文本")
            return
        }
        input = string
    }

    // MARK: - 转换

    private static func tab(for character: String) -> Tab? {
        switch character {
        case "1": .url
        case "2": .base64
        case "3": .unicode
        case "4": .jwt
        default: nil
        }
    }

    private func reset() {
        inputs = [:]
        output = ""
        errorMessage = nil
        jwt = nil
    }

    private func recompute() {
        errorMessage = nil
        jwt = nil
        let source = inputs[tab] ?? ""

        guard !source.isEmpty else {
            output = ""
            return
        }

        do {
            switch tab {
            case .url:
                output = direction == .encode
                    ? CodecEngine.urlEncode(source, component: urlComponent, plusForSpace: plusForSpace)
                    : try CodecEngine.urlDecode(source, plusAsSpace: plusForSpace)

            case .base64:
                output = direction == .encode
                    ? CodecEngine.base64Encode(source, urlSafe: base64URLSafe, wrapAt76: base64Wrap)
                    : try CodecEngine.base64Decode(source)

            case .unicode:
                output = direction == .encode
                    ? CodecEngine.unicodeEncode(
                        source,
                        style: unicodeStyle,
                        uppercase: unicodeUppercase,
                        onlyNonASCII: unicodeOnlyNonASCII,
                        surrogatePairs: unicodeSurrogatePairs
                    )
                    : try CodecEngine.unicodeDecode(source)

            case .jwt:
                let decoded = try CodecEngine.decodeJWT(source)
                jwt = decoded
                output = decoded.payload
            }
        } catch {
            output = ""
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "转换失败"
        }
    }

    private func expiryText(_ expires: Date) -> String {
        let interval = expires.timeIntervalSinceNow
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"

        if interval <= 0 {
            return "已过期 \(formatter.string(from: expires))"
        }
        if interval < 3600 {
            return "\(Int(interval / 60)) 分钟后过期"
        }
        if interval < 86_400 * 2 {
            return "\(Int(interval / 3600)) 小时后过期"
        }
        return "\(formatter.string(from: expires)) 过期"
    }

    private func flashToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}
