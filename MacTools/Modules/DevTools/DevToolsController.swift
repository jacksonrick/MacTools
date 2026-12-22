import AppKit
import Foundation
import Observation

/// 「开发工具」聚合层：JSON / 编解码 / 加解密 三个子工具共用一扇窗口。
///
/// 它只做三件事：
/// 1. 记住一级标签（section）—— 关窗不清，重开窗口还停在上次用的工具上；
/// 2. 把状态行文案 / 提示 / 动作快捷键分派给当前子工具；
/// 3. 关窗时让三个子 controller 清空内部数据（输入、输出、密钥、明文都不留在内存）。
///
/// 三个子工具的状态机与视图原样复用，这里不做任何业务计算。
/// 一级 / 二级标签切换不绑快捷键（用户已明确不需要）。
@Observable
@MainActor
final class DevToolsController {

    /// 一级标签：一个工具一页。
    enum Section: String, CaseIterable, Identifiable, Sendable {
        case json
        case codec
        case crypto

        var id: String { rawValue }

        var title: String {
            switch self {
            case .json: "JSON"
            case .codec: "编解码"
            case .crypto: "加解密"
            }
        }

        var symbol: String {
            switch self {
            case .json: "curlybraces"
            case .codec: "arrow.left.arrow.right"
            case .crypto: "lock.shield"
            }
        }
    }

    let json: JSONController
    let codec: CodecController
    let crypto: CryptoController

    /// 一级标签。关窗不清。
    var section: Section = .json

    init(json: JSONController, codec: CodecController, crypto: CryptoController) {
        self.json = json
        self.codec = codec
        self.crypto = crypto
    }

    // MARK: - 状态行

    var statusText: String {
        switch section {
        case .json: json.statusText
        case .codec: codec.statusText
        case .crypto: crypto.statusText
        }
    }

    var statusTone: WorkbenchTone {
        switch section {
        case .json:
            return json.statusIsError ? .warning : .normal
        case .codec:
            if codec.isError { return .warning }
            return codec.toast == nil ? .normal : .notice
        case .crypto:
            if crypto.isError { return .warning }
            return crypto.toast == nil ? .normal : .notice
        }
    }

    var hintText: String {
        switch section {
        case .json: json.hintText
        case .codec: codec.hintText
        case .crypto: crypto.hintText
        }
    }

    // MARK: - 按键与关闭

    /// 窗口内组合键（`⌘x` / `⌘⇧x`）按当前一级标签分派给对应子工具。
    /// 一级 / 二级标签切换不绑快捷键，只留各工具自己的动作键。
    func handleAction(_ key: HUDKey) -> Bool {
        switch section {
        case .json: json.handleAction(key)
        case .codec: codec.handleAction(key)
        case .crypto: crypto.handleAction(key)
        }
    }

    /// `⌘↩`：只有 JSON 页用它立刻重算（自动刷新关着时的手动触发）。
    func handleCommandReturn() -> Bool {
        guard section == .json else { return false }
        json.formatNow()
        return true
    }

    /// 关窗：保留一级标签，清空三个子工具的内部数据。
    func resetContentOnClose() {
        json.reset()
        codec.reset()
        crypto.reset()
    }
}
