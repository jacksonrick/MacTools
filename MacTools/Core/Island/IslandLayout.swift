import Foundation

/// 网格占位。1×1 = 76×76；3×2 = 244×160；3×3 = 244×244。
struct GridSpan: Codable, Equatable, Hashable, Sendable {
    var cols: Int
    var rows: Int

    init(_ cols: Int, _ rows: Int) {
        self.cols = max(1, cols)
        self.rows = max(1, rows)
    }

    static let single = GridSpan(1, 1)

    var cellCount: Int { cols * rows }
}

/// 一个条目在网格里的落位。
struct IslandPlacement: Codable, Equatable, Sendable, Identifiable {
    var module: ModuleID
    var col: Int
    var row: Int
    var span: GridSpan

    var id: ModuleID { module }
    var maxCol: Int { col + span.cols - 1 }
    var maxRow: Int { row + span.rows - 1 }

    func intersects(_ other: IslandPlacement) -> Bool {
        !(maxCol < other.col || other.maxCol < col || maxRow < other.row || other.maxRow < row)
    }
}

/// 网格布局：7 列定宽，行数随内容增长。
///
/// 全部是纯值计算，不依赖 AppKit —— 可以脱离 UI 单独跑断言（见 `docs/island-refactor.md` §13）。
struct IslandLayout: Codable, Equatable, Sendable {

    /// 7 列。内容宽 7×76 + 6×8 = 580（见 `IslandMetrics.contentWidth`）。
    ///
    /// 从 8 列收下来的直接原因：现有内容正好 21 格（5 个 1×1 + 日历 4 + 快捷应用 6 + 监控 4 + 天气 2），
    /// 7×3 = 21 **严丝合缝**；8 列时右下角永远留 3–5 格白。列数是硬上限，
    /// 横向不再扩，新组件只能往第 4 行落（`maxRows` 才是那个会长大的维度）。
    static let columns = 7
    /// 行数上限：再多就把浮层顶到屏幕外了。
    static let maxRows = 6

    private(set) var placements: [IslandPlacement]

    init(placements: [IslandPlacement]) {
        self.placements = placements
        sanitize()
    }

    // MARK: - 查询

    func placement(of module: ModuleID) -> IslandPlacement? {
        placements.first { $0.module == module }
    }

    var modules: [ModuleID] { placements.map(\.module) }

    /// 实际占用的行数（至少 1，用于算窗口高度）。
    var rowCount: Int {
        placements.map { $0.maxRow + 1 }.max() ?? 1
    }

    func canPlace(_ module: ModuleID, col: Int, row: Int) -> Bool {
        guard col >= 0, row >= 0 else { return false }
        let span = module.gridSpan
        guard col + span.cols <= Self.columns, row + span.rows <= Self.maxRows else { return false }
        let candidate = IslandPlacement(module: module, col: col, row: row, span: span)
        return !placements.contains { $0.module != module && $0.intersects(candidate) }
    }

    // MARK: - 变更

    /// 移动到指定格。越界或被占则原样不动并返回 false。
    @discardableResult
    mutating func move(_ module: ModuleID, toCol col: Int, row: Int) -> Bool {
        guard canPlace(module, col: col, row: row),
              let index = placements.firstIndex(where: { $0.module == module }) else { return false }
        placements[index].col = col
        placements[index].row = row
        return true
    }

    /// 落到第一个空位（新工具、重置布局、恢复缺失条目都走这里）。
    @discardableResult
    mutating func placeFirstFree(_ module: ModuleID) -> Bool {
        guard !modules.contains(module) else { return true }
        guard let spot = Self.firstFree(in: placements, span: module.gridSpan) else { return false }
        placements.append(IslandPlacement(module: module, col: spot.col, row: spot.row, span: module.gridSpan))
        return true
    }

    /// 让每个条目尽量上浮，填掉空洞。
    ///
    /// 只上移、不左移：左移会把用户刻意保留的分栏关系打乱，而上移是可预期的
    /// （"空出来的位置由下面的补上"）。
    ///
    /// 处理顺序按 (row, col)（上面的先挪，下面才有空间可钻），但**数组顺序原样保留**：
    /// 数组顺序 = 用户排的工具顺序，排序写回会让设置里的列表跟着乱跳；
    /// 而且那样一来 `compact()` 就成了"位置没变、数组被重排"，第二次调用结果不相等，
    /// 幂等性也就没了。
    mutating func compact() {
        let order = placements.indices.sorted {
            (placements[$0].row, placements[$0].col) < (placements[$1].row, placements[$1].col)
        }
        var updated = placements
        for index in order {
            while updated[index].row > 0 {
                var candidate = updated[index]
                candidate.row -= 1
                let blocked = updated.contains { $0.module != candidate.module && $0.intersects(candidate) }
                if blocked { break }
                updated[index].row -= 1
            }
        }
        placements = updated
    }

    /// 补齐缺失的工具（版本升级新增工具时必须调，否则入口直接消失）。
    mutating func ensureAllModules(order: [ModuleID] = ModuleID.allCases) {
        for module in order where !modules.contains(module) {
            _ = placeFirstFree(module)
        }
    }

    // MARK: - 默认与清洗

    /// 默认布局：1×1 工具排在首行，大组件先让位后放，最后补齐不参与首行的 1×1。
    ///
    /// 顺序很关键 —— 先放大组件的话，组件会占掉首行左侧，把 1×1 的工具挤到第二行去。
    ///
    /// 三段式的来历：第 4 行右端有 4 个空格，新工具的 4 个 1×1 正好填进去。
    /// 但如果它们也参与「首行先铺」，9 个 1×1 会占满首行（7 格）剩 2 个落到第 1 行，
    /// 组件被整体推下去，默认布局变成 5 行 6 个洞。
    /// 所以按 `prefersLeadingRow` 拆成「首行组 → 组件 → 补空组」，
    /// 现有 9 个格子的落位一格都不动，`rowCount` 仍是 4。
    static func makeDefault(order: [ModuleID] = ModuleID.allCases) -> IslandLayout {
        var layout = IslandLayout(placements: [])
        let leading = order.filter { $0.gridSpan.cellCount == 1 && $0.prefersLeadingRow }
        let widgets = order.filter { $0.gridSpan.cellCount > 1 }
        let trailing = order.filter { $0.gridSpan.cellCount == 1 && !$0.prefersLeadingRow }
        for module in leading { _ = layout.placeFirstFree(module) }
        for module in widgets { _ = layout.placeFirstFree(module) }
        for module in trailing { _ = layout.placeFirstFree(module) }
        return layout
    }

    /// 存档可能来自旧版本或被手改过：丢未知项、去重、夹到界内、解冲突。
    /// 任何一条不合法都退回默认布局，不允许出现"打开就崩"的状态。
    private mutating func sanitize() {
        var result: [IslandPlacement] = []
        var seen = Set<ModuleID>()
        for stored in placements {
            guard ModuleID.allCases.contains(stored.module), !seen.contains(stored.module) else { continue }
            seen.insert(stored.module)

            var item = stored
            // 尺寸只认当前定义：大组件改版后旧存档的 span 必须跟着走。
            item.span = stored.module.gridSpan
            item.col = min(max(stored.col, 0), Self.columns - item.span.cols)
            item.row = min(max(stored.row, 0), Self.maxRows - item.span.rows)

            if result.contains(where: { $0.intersects(item) }) {
                guard let spot = Self.firstFree(in: result, span: item.span) else { continue }
                item.col = spot.col
                item.row = spot.row
            }
            result.append(item)
        }
        placements = result
    }

    private static func firstFree(in placements: [IslandPlacement], span: GridSpan) -> (col: Int, row: Int)? {
        for row in 0..<maxRows {
            for col in 0...(columns - span.cols) {
                let probe = IslandPlacement(module: .clipboard, col: col, row: row, span: span)
                if !placements.contains(where: { $0.intersects(probe) }) {
                    return (col, row)
                }
            }
        }
        return nil
    }

    // MARK: - Codable

    private enum CodingKeys: String, CodingKey {
        case placements
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 逐项容错：旧存档里可能留着已退役的模块（json / codec / crypto），
        // 整个数组一起 decode 会失败，用户排好的布局就整个退回默认了。
        let lossy = try container.decodeIfPresent([Lossy<IslandPlacement>].self, forKey: .placements) ?? []
        self.init(placements: lossy.compactMap(\.value))
    }

    /// 吞掉单个元素的解码失败；数组本身照常往前推进。
    private struct Lossy<T: Decodable>: Decodable {
        let value: T?

        init(from decoder: Decoder) throws {
            value = try? T(from: decoder)
        }
    }
}
