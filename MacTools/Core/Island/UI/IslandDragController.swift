import SwiftUI
import Observation

/// 拖动会话。
///
/// 只持有"拖的是谁、拖到哪、当前位移"，不持有布局本身 ——
/// 布局是值类型，由视图快照进来，落地时再交回上层持久化。
/// 这样拖动期间只有订阅了这个对象的视图会重算，网格其余部分不动。
@Observable
@MainActor
final class IslandDragController {

    private(set) var dragging: ModuleID?
    private(set) var translation: CGSize = .zero
    /// 松手会落到哪一格（无效落位时为 nil）。
    private(set) var target: IslandPlacement?

    private var snapshot: IslandLayout?

    var isDragging: Bool { dragging != nil }

    func begin(_ module: ModuleID, layout: IslandLayout) {
        guard dragging == nil else { return }
        dragging = module
        translation = .zero
        snapshot = layout
        target = layout.placement(of: module)
    }

    func update(_ translation: CGSize) {
        guard let module = dragging, let snapshot,
              let placement = snapshot.placement(of: module) else { return }
        self.translation = translation

        let origin = IslandMetrics.offset(for: placement)
        let point = CGPoint(x: origin.x + translation.width, y: origin.y + translation.height)
        let col = Int(((point.x - IslandMetrics.sidePad) / IslandMetrics.pitch).rounded())
        let row = Int(((point.y - IslandMetrics.shoulder - IslandMetrics.topPad) / IslandMetrics.pitch).rounded())

        if snapshot.canPlace(module, col: col, row: row) {
            target = IslandPlacement(module: module, col: col, row: row, span: module.gridSpan)
        } else {
            target = nil
        }
    }

    /// 结束拖动，返回需要落地的目标；原地放下或落位无效返回 nil（调用方应回弹）。
    func end() -> IslandPlacement? {
        guard let module = dragging, let target else {
            reset()
            return nil
        }
        let original = snapshot?.placement(of: module)
        reset()
        guard original?.col != target.col || original?.row != target.row else { return nil }
        return target
    }

    func cancel() {
        reset()
    }

    private func reset() {
        dragging = nil
        translation = .zero
        target = nil
        snapshot = nil
    }
}
