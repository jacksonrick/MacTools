// IslandLayout 运行时断言（脱离 UI，直接跑逻辑）
import Foundation

var failures = 0
var checks = 0

@MainActor
func expect(_ name: String, _ condition: Bool) {
    checks += 1
    if !condition {
        failures += 1
        print("  ✗ \(name)")
    }
}

@MainActor
func overlapping(_ layout: IslandLayout) -> Bool {
    let items = layout.placements
    for i in items.indices {
        for j in items.indices where j > i && items[i].intersects(items[j]) {
            return true
        }
    }
    return false
}

// 1. 默认布局
let def = IslandLayout.makeDefault()
expect("默认含全部工具", Set(def.modules) == Set(ModuleID.allCases))
expect("默认无重叠", !overlapping(def))
expect("默认 4 行（5 个单格 + 日历 2×2 + 快捷应用 3×2 + 系统监控 2×2 + 天气 2×1 + SSH 3×1 + 图片工具 + 取色）", def.rowCount == 4)
expect("7 列是硬上限", IslandLayout.columns == 7)
expect("默认 26 格（三工具合并为开发工具后少两格，第 4 行末尾两格留空）",
       ModuleID.allCases.reduce(0) { $0 + $1.gridSpan.cellCount } == 26)
expect("日历落在首行右侧", def.placement(of: .calendar) == IslandPlacement(module: .calendar, col: 5, row: 0, span: GridSpan(2, 2)))
expect("日历与系统监控同尺寸", ModuleID.calendar.gridSpan == ModuleID.systemMonitor.gridSpan)
expect("快捷应用落在第二行左侧", def.placement(of: .quickApps) == IslandPlacement(module: .quickApps, col: 0, row: 1, span: GridSpan(3, 2)))
expect("系统监控落在第二行中间", def.placement(of: .systemMonitor) == IslandPlacement(module: .systemMonitor, col: 3, row: 1, span: GridSpan(2, 2)))
expect("天气占 2×1", ModuleID.weather.gridSpan == GridSpan(2, 1))
expect("天气落在第三行右侧（填掉日历下方的洞）", def.placement(of: .weather) == IslandPlacement(module: .weather, col: 5, row: 2, span: GridSpan(2, 1)))
expect("天气点格子开窗口（不是浮层）", ModuleID.weather.presentation == .window && ModuleID.weather.opensPageFromGrid)
expect("SSH 占 3×1 且落在第四行左端", def.placement(of: .ssh) == IslandPlacement(module: .ssh, col: 0, row: 3, span: GridSpan(3, 1)))
expect("SSH 是窗口型（点格子开常规窗口，不走浮层）", ModuleID.ssh.presentation == .window && !ModuleID.ssh.opensPageFromGrid)
expect("剪贴板在首位", def.placement(of: .clipboard)?.col == 0 && def.placement(of: .clipboard)?.row == 0)
expect("窗口高度 392（四行）", IslandMetrics.islandHeight(rows: def.rowCount) == 392)

// 1.1 开发工具取代原 JSON 的首行位置；第 4 行是 SSH + 图片工具 + 取色，末尾两格留空
expect("开发工具落在原 JSON 的首行第 5 格",
       def.placement(of: .devTools) == IslandPlacement(module: .devTools, col: 4, row: 0, span: .single))
expect("开发工具是窗口型且从网格可点",
       ModuleID.devTools.presentation == .window && ModuleID.devTools.opensPageFromGrid
       && !ModuleID.devTools.usesTextInput)
expect("旧的 json / codec / crypto 模块已退役",
       ModuleID(rawValue: "json") == nil && ModuleID(rawValue: "codec") == nil && ModuleID(rawValue: "crypto") == nil)
expect("图片工具落在第 4 行第 4 格", def.placement(of: .imageTools) == IslandPlacement(module: .imageTools, col: 3, row: 3, span: .single))
expect("取色紧随其后", def.placement(of: .colorPicker) == IslandPlacement(module: .colorPicker, col: 4, row: 3, span: .single))
expect("图片工具是窗口型", ModuleID.imageTools.presentation == .window)
// 这一条特别重要：`.window` 不等于"从网格点不开"。
// 照抄 SSH 写成 false 的话，`AppEnvironment.activate` 第一句 guard 直接 return，
// 点图标什么都不发生、也不报错。SSH 是 3×1 组件卡所以 false；图片工具是 1×1 图标卡，必须 true。
expect("图片工具仍是从网格可点的图标卡", ModuleID.imageTools.opensPageFromGrid)
expect("取色是动作型", ModuleID.colorPicker.presentation == .action)
// 开发工具是唯一的工作台窗口：写错成 `.page` 会退化成浮层，
// 写错 `opensPageFromGrid` 会变成点了没反应。
expect("从网格可点的窗口型是天气、图片工具与开发工具",
       ModuleID.allCases.filter { $0.presentation == .window && $0.opensPageFromGrid }
       == [.weather, .imageTools, .devTools])
// 浮层型的收口：新工具不要再悄悄加回浮层。
expect("浮层只剩剪贴板 / 翻译 / 计算器 / 快捷应用",
       ModuleID.allCases.filter { $0.presentation == .page }
       == [.clipboard, .translation, .calculator, .quickApps])
expect("取色不参与首行铺排", !ModuleID.colorPicker.prefersLeadingRow && ModuleID.clipboard.prefersLeadingRow)

// 2. 落位约束
var layout = def
expect("落到被占格失败", !layout.move(.devTools, toCol: 0, row: 0))
expect("越界（列）失败", !layout.move(.devTools, toCol: 8, row: 0))
expect("越界（行）失败", !layout.move(.quickApps, toCol: 0, row: 5))
expect("负数失败", !layout.move(.devTools, toCol: -1, row: 0))
expect("落到空格成功", layout.move(.devTools, toCol: 6, row: 4))
expect("落位后无重叠", !overlapping(layout))
expect("同一位置重复落位视为合法", layout.move(.devTools, toCol: 6, row: 4))

// 3. 紧凑化
var compacted = layout
compacted.compact()
expect("紧凑化后无重叠", !overlapping(compacted))
expect("紧凑化幂等", {
    let before = compacted
    compacted.compact()
    return compacted == before
}())
expect("紧凑化把开发工具上提到第 3 行（第 6 列 0–2 行被日历 / 天气占着）",
       compacted.placement(of: .devTools)?.col == 6 && compacted.placement(of: .devTools)?.row == 3)
expect("紧凑化不改工具顺序", compacted.modules == layout.modules)

// 4. 序列化
let encoded = try! JSONEncoder().encode(def)
let decoded = try! JSONDecoder().decode(IslandLayout.self, from: encoded)
expect("序列化往返一致", decoded == def)

// 4.1 旧存档逐项容错：含退役模块（json / codec / crypto）也能解码，只丢弃坏项
let legacyJSON = """
{"placements":[
  {"module":"clipboard","col":0,"row":0,"span":{"cols":1,"rows":1}},
  {"module":"json","col":4,"row":0,"span":{"cols":1,"rows":1}},
  {"module":"codec","col":3,"row":3,"span":{"cols":1,"rows":1}},
  {"module":"crypto","col":4,"row":3,"span":{"cols":1,"rows":1}},
  {"module":"imageTools","col":5,"row":3,"span":{"cols":1,"rows":1}}
]}
"""
if let legacyData = legacyJSON.data(using: .utf8),
   let legacyDecoded = try? JSONDecoder().decode(IslandLayout.self, from: legacyData) {
    expect("旧布局可解码且丢弃退役项",
           legacyDecoded.modules == [.clipboard, .imageTools]
           && legacyDecoded.placement(of: .imageTools)?.col == 5)
} else {
    expect("旧布局可解码且丢弃退役项", false)
}

// 5. 清洗
let broken = IslandLayout(placements: [
    IslandPlacement(module: .clipboard, col: 0, row: 0, span: .single),
    IslandPlacement(module: .clipboard, col: 3, row: 0, span: .single),
    IslandPlacement(module: .devTools, col: 0, row: 0, span: .single),
    IslandPlacement(module: .calendar, col: 7, row: 5, span: GridSpan(2, 2)),
])
expect("清洗后去重", broken.modules.filter { $0 == .clipboard }.count == 1)
expect("清洗后无重叠", !overlapping(broken))
expect("清洗后不越界", broken.placements.allSatisfy {
    $0.col >= 0 && $0.row >= 0
        && $0.col + $0.span.cols <= IslandLayout.columns
        && $0.row + $0.span.rows <= IslandLayout.maxRows
})
expect("清洗时 span 以当前定义为准", broken.placement(of: .calendar)?.span == GridSpan(2, 2))

// 6. 补齐缺失工具（版本升级路径）
var partial = IslandLayout(placements: [IslandPlacement(module: .clipboard, col: 0, row: 0, span: .single)])
expect("缺项待补", partial.modules.count == 1)
partial.ensureAllModules()
expect("补齐后含全部工具", Set(partial.modules) == Set(ModuleID.allCases))
expect("补齐后无重叠", !overlapping(partial))

// 7. 空布局
let empty = IslandLayout(placements: [])
expect("空布局行数为 1", empty.rowCount == 1)
expect("空布局可落位", { var e = empty; return e.placeFirstFree(.quickApps) }())

// 8. 几何
expect("列间距 84", IslandMetrics.pitch == 84)
expect("内容宽度 580（7 列）", IslandMetrics.contentWidth == 580)
expect("岛宽 604", IslandMetrics.islandWidth == 604)
expect("1×1 尺寸 76", IslandMetrics.size(for: .single) == CGSize(width: 76, height: 76))
expect("2×2 尺寸 160", IslandMetrics.size(for: GridSpan(2, 2)) == CGSize(width: 160, height: 160))
expect("2×1 尺寸 160×76", IslandMetrics.size(for: GridSpan(2, 1)) == CGSize(width: 160, height: 76))
// 3×1 只有 SSH 卡片在用：它是"横向铺满整行前 3 列"的卡片，尺寸算错会顶到下一行。
expect("3×1 尺寸 244×76", IslandMetrics.size(for: GridSpan(3, 1)) == CGSize(width: 244, height: 76))
expect("3×2 尺寸 244×160", IslandMetrics.size(for: GridSpan(3, 2)) == CGSize(width: 244, height: 160))
expect("3×3 尺寸 244×244", IslandMetrics.size(for: GridSpan(3, 3)) == CGSize(width: 244, height: 244))
expect("末列贴住右边", {
    let p = IslandPlacement(module: .quickApps, col: 4, row: 0, span: GridSpan(3, 2))
    let o = IslandMetrics.offset(for: p)
    return o.x + 244 == IslandMetrics.islandWidth - IslandMetrics.sidePad
}())

print("=== LAYOUT TEST \(failures == 0 ? "PASSED" : "FAILED") (\(checks - failures)/\(checks)) ===")
exit(failures == 0 ? 0 : 1)
