import Foundation
import Observation

/// JSON 格式化：输入原文 → 回车格式化 → 看结果（可折叠 / 可编辑）。
///
/// 折叠按块进行：点行号栏上 `{` / `[` 那一行的三角，只收起这一个对象或数组。
/// 刻意不做「全部折叠」——真要看全貌就该压缩（⌘M），而不是把所有块一起藏掉。
///
/// 也不做历史：这类内容多半是一次性的（粘贴一段接口返回、日志里抠出来的对象），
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
    /// 已折叠的块，按块首的原文行号记。
    private(set) var collapsedStarts: Set<Int> = []
    /// 结果区是否处于编辑态（编辑时强制展开，避免折叠与光标互相打架）。
    private(set) var isEditing = false
    /// 复制的临时回执，2 秒后自动消失。
    private(set) var toast: String?
    /// 可折叠块：内容一变就重算，版式与折叠判定共用。
    private(set) var foldBlocks: [JSONFormatter.FoldBlock] = []
    /// 当前折叠版式。缓存而不是每次渲染重算——SwiftUI 的 body 会反复求值。
    private(set) var layout: JSONFormatter.FoldLayout = .empty

    private var toastTask: Task<Void, Never>?

    // MARK: - 派生状态

    /// 卡片里实际渲染的文本：折叠后把块内行替换成一行 `…`。
    var displayText: String { layout.text }

    /// 显示行索引 → 是否已折叠，交给行号栏画三角。
    var foldStates: [Int: Bool] { layout.foldStates }

    /// 折叠隐藏掉的行数（由版式统计，嵌套块不会重复计数）。
    var hiddenLineCount: Int { layout.hiddenLineCount }

    var canFormat: Bool { !formatted.isEmpty || phase == .input }

    // MARK: - ModuleControlling

    func didEnter(router: HUDRouter) {
        // 每次进入都是干净起点
        phase = .input
        errorMessage = nil
        toast = nil
        clearResult()
    }

    func didLeave(router: HUDRouter) {
        // 关闭即清空（无历史）
        phase = .input
        errorMessage = nil
        toast = nil
        clearResult()
        toastTask?.cancel()
    }

    func didChangeText(_ text: String, router: HUDRouter) {
        // 顶部输入框又动了：回到「待格式化」，结果作废
        if phase == .result {
            phase = .input
            clearResult()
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
            applyResult(pretty)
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
            applyResult(compact)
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

    // MARK: - 折叠

    /// 行号栏点了一下：`line` 是显示行索引，映射回原文行再看它是不是块首。
    func toggleFold(atDisplayLine line: Int) {
        guard !isEditing, layout.rawLines.indices.contains(line) else { return }
        toggleFold(rawLine: layout.rawLines[line])
    }

    /// 切换块首所在块的折叠状态。非块首行（比如某个字段、某个 `}`）直接忽略。
    func toggleFold(rawLine: Int) {
        guard !isEditing, foldBlocks.contains(where: { $0.startLine == rawLine }) else { return }
        if collapsedStarts.contains(rawLine) {
            collapsedStarts.remove(rawLine)
        } else {
            collapsedStarts.insert(rawLine)
        }
        rebuildLayout()
    }

    // MARK: - 编辑

    func beginEditing() {
        guard phase == .result, !formatted.isEmpty else { return }
        // 编辑前先展开：折叠态下光标会在被隐藏的行里「消失」
        collapsedStarts = []
        isEditing = true
        rebuildLayout()
    }

    /// 结果区编辑后的文本回写。空内容视为放弃编辑。
    func updateEditedText(_ text: String) {
        guard isEditing else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        formatted = text
        // 编辑态下 displayText 必须与 textView 内容严格一致，否则会互相覆盖
        rebuildLayout()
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
        rebuildLayout()
    }

    // MARK: - 内部

    private func applyResult(_ text: String) {
        formatted = text
        phase = .result
        errorMessage = nil
        collapsedStarts = []
        isEditing = false
        rebuildLayout()
    }

    private func clearResult() {
        formatted = ""
        collapsedStarts = []
        foldBlocks = []
        layout = .empty
        isEditing = false
    }

    private func rebuildLayout() {
        foldBlocks = JSONFormatter.foldBlocks(formatted)
        layout = JSONFormatter.layout(formatted, blocks: foldBlocks, collapsedStarts: collapsedStarts)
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
