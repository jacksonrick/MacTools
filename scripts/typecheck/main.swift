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
expect("默认 4 行（5 工具 + 日历 2×2 + 快捷应用 3×2 + 系统监控 2×2 + 天气 2×1 + SSH 3×1 + 4 个新单格）", def.rowCount == 4)
expect("7 列是硬上限", IslandLayout.columns == 7)
expect("默认 28 格：7×4 装满（第 4 行由 SSH + 4 个新单格填满）",
       ModuleID.allCases.reduce(0) { $0 + $1.gridSpan.cellCount } == IslandLayout.columns * 4)
expect("日历落在首行右侧", def.placement(of: .calendar) == IslandPlacement(module: .calendar, col: 5, row: 0, span: GridSpan(2, 2)))
expect("日历与系统监控同尺寸", ModuleID.calendar.gridSpan == ModuleID.systemMonitor.gridSpan)
expect("快捷应用落在第二行左侧", def.placement(of: .quickApps) == IslandPlacement(module: .quickApps, col: 0, row: 1, span: GridSpan(3, 2)))
expect("系统监控落在第二行中间", def.placement(of: .systemMonitor) == IslandPlacement(module: .systemMonitor, col: 3, row: 1, span: GridSpan(2, 2)))
expect("天气占 2×1", ModuleID.weather.gridSpan == GridSpan(2, 1))
expect("天气落在第三行右侧（填掉日历下方的洞）", def.placement(of: .weather) == IslandPlacement(module: .weather, col: 5, row: 2, span: GridSpan(2, 1)))
expect("天气是组件型（点格子不开浮层）", ModuleID.weather.presentation == .widget && !ModuleID.weather.opensPageFromGrid)
expect("SSH 占 3×1 且落在第四行左端", def.placement(of: .ssh) == IslandPlacement(module: .ssh, col: 0, row: 3, span: GridSpan(3, 1)))
expect("SSH 是窗口型（点格子开常规窗口，不走浮层）", ModuleID.ssh.presentation == .window && !ModuleID.ssh.opensPageFromGrid)
expect("剪贴板在首位", def.placement(of: .clipboard)?.col == 0 && def.placement(of: .clipboard)?.row == 0)
expect("窗口高度 392（四行）", IslandMetrics.islandHeight(rows: def.rowCount) == 392)

// 1.1 新增的 4 个工具：正好补进第 4 行 SSH 右侧的 4 个空格
expect("编解码落在 SSH 右侧第一格", def.placement(of: .codec) == IslandPlacement(module: .codec, col: 3, row: 3, span: .single))
expect("加解密紧随其后", def.placement(of: .crypto) == IslandPlacement(module: .crypto, col: 4, row: 3, span: .single))
expect("图片工具占第 4 行第 6 格", def.placement(of: .imageTools) == IslandPlacement(module: .imageTools, col: 5, row: 3, span: .single))
expect("取色占第 4 行末格（第 4 行排满）", def.placement(of: .colorPicker) == IslandPlacement(module: .colorPicker, col: 6, row: 3, span: .single))
expect("编解码是窗口型（不再有浮层）", ModuleID.codec.presentation == .window && !ModuleID.codec.usesTextInput)
expect("加解密同上", ModuleID.crypto.presentation == .window && !ModuleID.crypto.usesTextInput)
expect("图片工具是窗口型", ModuleID.imageTools.presentation == .window)
// 这一条特别重要：`.window` 不等于"从网格点不开"。
// 照抄 SSH 写成 false 的话，`AppEnvironment.activate` 第一句 guard 直接 return，
// 点图标什么都不发生、也不报错。SSH 是 3×1 组件卡所以 false；图片工具是 1×1 图标卡，必须 true。
expect("图片工具仍是从网格可点的图标卡", ModuleID.imageTools.opensPageFromGrid)
expect("取色是动作型", ModuleID.colorPicker.presentation == .action)
// 「工作台」三件套：JSON / 编解码 / 加解密都必须是常规窗口，且都能从网格点开。
// 写错成 `.page` 会退化成浮层，写错 `opensPageFromGrid` 会变成点了没反应。
expect("工作台三件套都是窗口型", ModuleID.allCases.filter { [.json, .codec, .crypto].contains($0) }
    .allSatisfy { $0.presentation == .window && $0.opensPageFromGrid })
// 浮层型的收口：新工具不要再悄悄加回浮层。
expect("浮层只剩剪贴板 / 翻译 / 计算器 / 快捷应用",
       ModuleID.allCases.filter { $0.presentation == .page }
       == [.clipboard, .translation, .calculator, .quickApps])
expect("取色不参与首行铺排", !ModuleID.colorPicker.prefersLeadingRow && ModuleID.clipboard.prefersLeadingRow)

// 2. 落位约束
var layout = def
expect("落到被占格失败", !layout.move(.json, toCol: 0, row: 0))
expect("越界（列）失败", !layout.move(.json, toCol: 8, row: 0))
expect("越界（行）失败", !layout.move(.quickApps, toCol: 0, row: 5))
expect("负数失败", !layout.move(.json, toCol: -1, row: 0))
expect("落到空格成功", layout.move(.json, toCol: 6, row: 4))
expect("落位后无重叠", !overlapping(layout))
expect("同一位置重复落位视为合法", layout.move(.json, toCol: 6, row: 4))

// 3. 紧凑化
var compacted = layout
compacted.compact()
expect("紧凑化后无重叠", !overlapping(compacted))
expect("紧凑化幂等", {
    let before = compacted
    compacted.compact()
    return compacted == before
}())
expect("紧凑化把 json 上提不了：第 6 列 0–3 行被日历 / 天气 / 取色占着", compacted.placement(of: .json)?.col == 6 && compacted.placement(of: .json)?.row == 4)
expect("紧凑化不改工具顺序", compacted.modules == layout.modules)

// 4. 序列化
let encoded = try! JSONEncoder().encode(def)
let decoded = try! JSONDecoder().decode(IslandLayout.self, from: encoded)
expect("序列化往返一致", decoded == def)

// 5. 清洗
let broken = IslandLayout(placements: [
    IslandPlacement(module: .clipboard, col: 0, row: 0, span: .single),
    IslandPlacement(module: .clipboard, col: 3, row: 0, span: .single),
    IslandPlacement(module: .json, col: 0, row: 0, span: .single),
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
