import AppKit
import Foundation
import Observation

/// JSON 工作台的状态机：**左边原文、右边结果**，窗口型，用完不销毁。
///
/// 与旧的浮层版相比，三处刻意的改变：
/// 1. 输入从「顶部单行输入框」变成自己的 `source`，不再借 `HUDRouter` 的文本通道；
/// 2. 右侧输出多了两种：Java / Python 代码，所以「结果」不再只有格式化一种形态；
/// 3. 输出只读。既然左边就是可编辑的原文，再去右边改一遍只会让两边不一致
///    ——旧版的 `beginEditing` / `commitEdit` 那套因此整体删掉。
///
/// 自动刷新只在**解析成功**时替换右栏；解析失败时保留上一次的结果并在状态行说明
/// （打字过程中半截 JSON 会一直不合法，边打边把右栏清空只会闪）。
@Observable
@MainActor
final class JSONController {

    enum OutputKind: String, CaseIterable, Identifiable, Sendable {
        case pretty
        case minified
        case java
        case python

        var id: String { rawValue }

        var title: String {
            switch self {
            case .pretty: "格式化"
            case .minified: "压缩"
            case .java: "Java"
            case .python: "Python"
            }
        }

        /// 只有格式化结果能按块折叠；压缩是一行、生成的是代码。
        var isFoldable: Bool { self == .pretty }

        /// 生成代码时才有「根类型名」。
        var needsTypeName: Bool { self == .java || self == .python }
    }

    // MARK: - 输入

    private(set) var source: String = ""
    private(set) var outputKind: OutputKind = .pretty
    /// 生成代码用的根类型名。
    var rootName: String = "Root" {
        didSet {
            guard rootName != oldValue, outputKind.needsTypeName else { return }
            refresh()
        }
    }
    /// Java 是否生成 getter / setter。
    var javaGetters: Bool = true {
        didSet {
            guard javaGetters != oldValue, outputKind == .java else { return }
            refresh()
        }
    }
    /// 边输边出。关掉后只在按格式化 / 切类型时算。
    var autoRefresh: Bool = true {
        didSet {
            guard autoRefresh, autoRefresh != oldValue, !source.isEmpty else { return }
            refresh()
        }
    }

    // MARK: - 输出

    private(set) var output: String = ""
    /// 上一次解析的错误。非 nil 时右栏仍是「上一份合法结果」。
    private(set) var errorMessage: String?
    private(set) var stats: JSONNodeStats?
    /// 当前结果是不是上一份（原文已经改坏 / 还没算）。
    private(set) var isStale = false
    private(set) var toast: String?

    /// 已折叠的块，按块首的原文行号记。
    private(set) var collapsedStarts: Set<Int> = []
    private(set) var foldBlocks: [JSONFormatter.FoldBlock] = []
    private(set) var layout: JSONFormatter.FoldLayout = .empty

    private var refreshTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?

    // MARK: - 派生

    var displayText: String { layout.text }
    var foldStates: [Int: Bool] { layout.foldStates }
    var hiddenLineCount: Int { layout.hiddenLineCount }
    var canCopy: Bool { !output.isEmpty }

    var sourceSummary: String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "尚未输入" }
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false).count
        return "\(source.count) 字符 · \(lines) 行"
    }

    var outputSummary: String {
        if let stats, let summary = stats.summary {
            return summary
        }
        guard !output.isEmpty else { return "" }
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).count
        return "\(lines) 行"
    }

    /// 状态行文案：错误优先，其次临时回执，最后是当前状态。
    var statusText: String {
        if let errorMessage { return errorMessage }
        if let toast { return toast }
        if isStale { return "原文已改动，右栏是上一次的结果" }
        guard !output.isEmpty else { return "等待输入" }
        return "\(outputKind.title)完成 · \(output.count) 字符"
    }

    var statusIsError: Bool { errorMessage != nil }

    /// 页脚常驻提示。页签切换不绑快捷键，只留窗口里看不出来的动作键。
    var hintText: String {
        switch outputKind {
        case .pretty:
            "⌘↩ 重算 · 点行号折叠 · ⌘⇧U 去转义 · ⌘⇧C 复制"
        case .minified, .java, .python:
            "⌘↩ 重算 · ⌘⇧U 去转义 · ⌘⇧C 复制"
        }
    }

    // MARK: - 输入

    /// 编辑器回写。所有改动都从这里进，保证「改了就重算」只有一条路径。
    func updateSource(_ text: String) {
        guard text != source else { return }
        source = text
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            refreshTask?.cancel()
            clearOutput()
            return
        }
        scheduleRefresh()
    }

    func setOutputKind(_ kind: OutputKind) {
        guard kind != outputKind else { return }
        outputKind = kind
        collapsedStarts = []
        // 切形态是明确动作，不等防抖。
        if !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            refresh()
        }
    }

    // MARK: - 动作

    /// 立即重算。`silent` 用于自动刷新：失败时不弹「先输入」这类空输入的提示。
    func refresh() {
        refreshTask?.cancel()
        let raw = source
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearOutput()
            errorMessage = "先输入或粘贴一段 JSON"
            return
        }

        do {
            let normalized = JSONFormatter.unescapeIfNeeded(raw)
            let node = try JSONCodeGenerator.parse(normalized)
            stats = JSONCodeGenerator.stats(node)

            switch outputKind {
            case .pretty:
                output = try JSONFormatter.pretty(normalized)
            case .minified:
                output = try JSONFormatter.minify(normalized)
            case .java:
                output = JSONCodeGenerator.java(node, rootName: rootName, getters: javaGetters)
            case .python:
                output = JSONCodeGenerator.python(node, rootName: rootName)
            }
            errorMessage = nil
            isStale = false
            collapsedStarts = []
            rebuildLayout()
        } catch {
            // 解析失败：右栏保留上一份结果（`isStale` 让状态行说清楚），不要把它清空。
            errorMessage = (error as? LocalizedError)?.errorDescription ?? "解析失败"
            isStale = !output.isEmpty
        }
    }

    /// 手动「格式化」按钮：即便自动刷新关着也立刻算一次。
    func formatNow() {
        refresh()
    }

    /// 去除转义。原地改左侧原文，再重算。
    func unescapeInPlace() {
        let next = JSONFormatter.unescapeForced(source)
        guard next != source else {
            showToast("没有可去除的转义")
            return
        }
        source = next
        refresh()
        showToast("已去除转义")
    }

    func pasteSource() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            showToast("剪贴板里没有文本")
            return
        }
        source = text
        refresh()
    }

    func clearSource() {
        refreshTask?.cancel()
        source = ""
        errorMessage = nil
        clearOutput()
    }

    func copyOutput() {
        guard !output.isEmpty else {
            errorMessage = "还没有可复制的结果"
            return
        }
        PasteService.copy(output)
        showToast("已复制 \(output.count) 字符")
    }

    func loadSample() {
        source = Self.sample
        refresh()
    }

    // MARK: - 窗口内按键

    /// 由开发工具窗口转发进来（标签切换不绑快捷键）。
    /// `⌘↩` 由窗口层单独接（要判断当前是不是 JSON 页）。
    func handleAction(_ key: HUDKey) -> Bool {
        switch key {
        case .commandShift(let character):
            switch character {
            case "u":
                unescapeInPlace()
                return true
            case "c":
                copyOutput()
                return true
            default:
                return false
            }
        default:
            return false
        }
    }

    /// 关窗清空内部数据（一级标签停在哪由 `DevToolsController` 记着）。
    /// 输出形态 / 根类型名这类选项也回到默认，下次打开是一张白纸。
    func reset() {
        refreshTask?.cancel()
        toastTask?.cancel()
        source = ""
        outputKind = .pretty
        rootName = "Root"
        javaGetters = true
        autoRefresh = true
        toast = nil
        errorMessage = nil
        clearOutput()
    }

    // MARK: - 折叠

    /// 行号栏点了一下：`line` 是显示行索引，映射回原文行再看它是不是块首。
    func toggleFold(atDisplayLine line: Int) {
        guard layout.rawLines.indices.contains(line) else { return }
        toggleFold(rawLine: layout.rawLines[line])
    }

    func toggleFold(rawLine: Int) {
        guard outputKind.isFoldable,
              foldBlocks.contains(where: { $0.startLine == rawLine }) else { return }
        if collapsedStarts.contains(rawLine) {
            collapsedStarts.remove(rawLine)
        } else {
            collapsedStarts.insert(rawLine)
        }
        rebuildLayout()
    }

    // MARK: - 内部

    private func scheduleRefresh() {
        guard autoRefresh else {
            // 自动刷新关着：只标记「已经不是这一份了」，等用户按格式化。
            isStale = !output.isEmpty
            return
        }
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    private func rebuildLayout() {
        foldBlocks = outputKind.isFoldable ? JSONFormatter.foldBlocks(output) : []
        layout = JSONFormatter.layout(output, blocks: foldBlocks, collapsedStarts: collapsedStarts)
    }

    private func clearOutput() {
        output = ""
        stats = nil
        isStale = false
        collapsedStarts = []
        foldBlocks = []
        layout = .empty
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

    /// 空态那颗「载入示例」用的：覆盖对象 / 数组 / 数字 / 布尔 / null 五种类型，
    /// 生成的 Java / Python 里能看到嵌套类、List 与可选字段。
    static let sample = """
    {
      "id": 1024,
      "name": "MacTools",
      "rating": 4.8,
      "active": true,
      "note": null,
      "tags": ["macos", "swift"],
      "owner": { "id": 7, "login": "admin", "verified": true },
      "items": [
        { "sku": "A-1", "price": 19.9, "qty": 2 },
        { "sku": "B-2", "price": 5.0, "qty": 10 }
      ]
    }
    """
}
