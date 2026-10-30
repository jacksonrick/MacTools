import Foundation
import Observation

/// JSON 格式化：输入原文 → 回车格式化 → 看结果（可折叠 / 可编辑）。
///
/// 刻意不做历史：这类内容多半是一次性的（粘贴一段接口返回、日志里抠出来的对象），
/// 留着既占地方又可能把敏感字段长期落盘。离开功能即清空。
@Observable
@MainActor
final class JSONController: ModuleControlling {

    let moduleID: ModuleID = .json

    enum Phase: Equatable {
        /// 顶部输入框里是待处理的原始文本
        case input
        /// 卡片里是格式化结果
        case result
    }

    private(set) var phase: Phase = .input
    /// 完整（未折叠）的格式化结果，也是复制 / 压缩的输入。
    private(set) var formatted: String = ""
    private(set) var errorMessage: String?
    private(set) var collapsedBlocks: Set<JSONFormatter.FoldBlock> = []
    /// 结果区是否处于编辑态（编辑时强制展开，避免折叠与光标互相打架）。
    private(set) var isEditing = false
    /// 复制的临时回执，2 秒后自动消失。
    private(set) var toast: String?
    /// 折叠隐藏掉的行数（按折叠前后行数差算，嵌套块不会重复计数）。
    private(set) var hiddenLineCount = 0

    private var toastTask: Task<Void, Never>?

    // MARK: - 派生状态

    /// 卡片里实际渲染的文本：折叠后把中间行替换成 `…`。
    var displayText: String {
        JSONFormatter.collapse(formatted, blocks: collapsedBlocks)
    }

    var canFormat: Bool { !formatted.isEmpty || phase == .input }
    var canFold: Bool { !foldBlocks.isEmpty && !isEditing }
    var isAllCollapsed: Bool {
        !foldBlocks.isEmpty && collapsedBlocks.count == foldBlocks.count
    }
    var foldBlocks: [JSONFormatter.FoldBlock] {
        JSONFormatter.foldBlocks(formatted)
    }

    // MARK: - ModuleControlling

    func didEnter(router: HUDRouter) {
        // 每次进入都是干净起点
        phase = .input
        formatted = ""
        errorMessage = nil
        collapsedBlocks = []
        isEditing = false
        toast = nil
        hiddenLineCount = 0
    }

    func didLeave(router: HUDRouter) {
        // 关闭即清空（无历史）
        phase = .input
        formatted = ""
        errorMessage = nil
        collapsedBlocks = []
        isEditing = false
        toast = nil
        hiddenLineCount = 0
        toastTask?.cancel()
    }

    func didChangeText(_ text: String, router: HUDRouter) {
        // 顶部输入框又动了：回到「待格式化」，结果作废
        if phase == .result {
            phase = .input
            formatted = ""
            collapsedBlocks = []
            isEditing = false
            hiddenLineCount = 0
        }
        errorMessage = nil
    }

    func handle(_ key: HUDKey, router: HUDRouter) -> Bool {
        switch key {
        case .enter:
            if isEditing {
                // 编辑态回车 = 提交编辑，重新按当前内容解析
                commitEdit()
                return true
            }
            format(router: router)
            return true

        case .escape:
            if isEditing {
                isEditing = false
                return true
            }
            return false

        case .command(let character):
            switch character {
            case "f":
                format(router: router)
                return true
            case "m":
                minify(router: router)
                return true
            case "c":
                copyToPasteboard()
                return true
            case "k":
                toggleFoldAll()
                return true
            default:
                return false
            }

        default:
            return false
        }
    }

    // MARK: - 动作

    /// 回车 / ⌘F：格式化顶部输入框里的原文。
    func format(router: HUDRouter) {
        let raw = router.jsonSource
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "先输入或粘贴一段 JSON"
            return
        }
        do {
            let normalized = JSONFormatter.unescapeIfNeeded(raw)
            let pretty = try JSONFormatter.pretty(normalized)
            formatted = pretty
            phase = .result
            collapsedBlocks = []
            hiddenLineCount = 0
            isEditing = false
            errorMessage = nil
            // 刻意不把结果写回顶部输入框：那是单行控件，塞进去只会变成一长条；
            // 而且回写会触发 didChangeText，把自己刚设好的结果又清掉。
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "格式化失败"
        }
    }

    /// ⌘M：压成单行。作用于当前结果（没结果时先格式化）。
    func minify(router: HUDRouter) {
        let source: String
        if phase == .result, !formatted.isEmpty {
            source = formatted
        } else {
            source = router.jsonSource
        }
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "先输入或粘贴一段 JSON"
            return
        }
        do {
            let normalized = JSONFormatter.unescapeIfNeeded(source)
            let compact = try JSONFormatter.minify(normalized)
            formatted = compact
            phase = .result
            collapsedBlocks = []
            hiddenLineCount = 0
            isEditing = false
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "压缩失败"
        }
    }

    func copyToPasteboard() {
        guard !formatted.isEmpty else {
            errorMessage = "还没有可复制的结果"
            return
        }
        PasteService.copy(formatted)
        showToast("已复制")
    }

    func toggleFoldAll() {
        guard canFold else { return }
        isEditing = false
        if isAllCollapsed {
            collapsedBlocks = []
        } else {
            collapsedBlocks = Set(foldBlocks)
        }
        refreshHiddenLineCount()
    }

    /// 折叠隐藏的行数 = 原文行数 − 显示行数。直接用块自身的行数相加会重复统计
    /// 嵌套块（外层折叠后内层本就看不见），数字会比总行数还大。
    private func refreshHiddenLineCount() {
        guard !collapsedBlocks.isEmpty else {
            hiddenLineCount = 0
            return
        }
        let total = lineCount(formatted)
        let visible = lineCount(displayText)
        hiddenLineCount = max(total - visible, 0)
    }

    private func lineCount(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        return text.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
    }

    func beginEditing() {
        guard phase == .result, !formatted.isEmpty else { return }
        // 编辑前先展开：折叠态下光标会在被隐藏的行里「消失」
        collapsedBlocks = []
        hiddenLineCount = 0
        isEditing = true
    }

    /// 结果区编辑后的文本回写。空内容视为放弃编辑。
    func updateEditedText(_ text: String) {
        guard isEditing else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        formatted = text
    }

    func commitEdit() {
        guard isEditing else { return }
        isEditing = false
        // 编辑后内容未必还是合法 JSON：不拦截，只把「是否合法」体现在状态行
        if JSONFormatter.isValid(formatted) {
            errorMessage = nil
        } else {
            errorMessage = "当前内容不是合法 JSON（仍可复制）"
        }
    }

    private func showToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }
}
