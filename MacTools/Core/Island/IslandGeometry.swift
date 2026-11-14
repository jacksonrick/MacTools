import AppKit
import SwiftUI

/// 网格的固定尺寸。
///
/// 7 列 × 76 + 6 × 8 = 580（岛宽 604）。之前是 8 列（=664 / 688），
/// 多出来那一列在默认布局里永远是空的 —— 收成 7 列后 21 格正好装满 3 行，
/// 横向封死，以后的组件只能往第 4 行落。
///
/// 格子尺寸也收紧过一档：88 / 12（=788，与浮层内容宽一致）→ 76 / 8，
/// 实测图标和九宫格都显得"胖"。网格不再与浮层内容宽相等（浮层是列表/代码，
/// 宽度另算，两者本来就不必对齐）。
enum IslandMetrics {
    static let columns = IslandLayout.columns
    static let cell: CGFloat = 76
    static let gap: CGFloat = 8
    static let sidePad: CGFloat = 12
    /// 刘海肩部：网格顶边留出刘海的高度。
    static let shoulder: CGFloat = 44
    static let topPad: CGFloat = 8
    static let bottomPad: CGFloat = 12
    static let cornerRadius: CGFloat = 22
    // 顶角是直角（贴屏幕顶），窗口宽度严格等于岛体宽度 —— 没有"外壳比岛体宽"这回事。

    static var pitch: CGFloat { cell + gap }
    static var contentWidth: CGFloat { CGFloat(columns) * cell + CGFloat(columns - 1) * gap }
    /// 岛体宽度，同时也是窗口宽度。
    static var islandWidth: CGFloat { contentWidth + sidePad * 2 }

    static func size(for span: GridSpan) -> CGSize {
        CGSize(
            width: CGFloat(span.cols) * cell + CGFloat(max(span.cols - 1, 0)) * gap,
            height: CGFloat(span.rows) * cell + CGFloat(max(span.rows - 1, 0)) * gap
        )
    }

    static func offset(for placement: IslandPlacement) -> CGPoint {
        CGPoint(
            x: sidePad + CGFloat(placement.col) * pitch,
            y: shoulder + topPad + CGFloat(placement.row) * pitch
        )
    }

    static func islandHeight(rows: Int) -> CGFloat {
        let rowCount = max(rows, 1)
        return shoulder + topPad
            + CGFloat(rowCount) * cell + CGFloat(rowCount - 1) * gap
            + bottomPad
    }
}

/// 屏幕几何：触发区、刘海位置、网格窗口 frame。
enum IslandGeometry {

    /// 触发区宽度。没有刘海时以屏幕中线为准向两侧展开。
    private static let fallbackTriggerWidth: CGFloat = 280

    /// 刘海矩形。无刘海屏返回 nil。
    ///
    /// macOS 不直接给刘海尺寸，用左右两侧的辅助区域反推：
    /// `frame.width - left.width - right.width` 就是刘海宽度。
    static func notchRect(for screen: NSScreen) -> CGRect? {
        guard screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else { return nil }
        let width = screen.frame.width - left.width - right.width
        guard width > 0 else { return nil }
        return CGRect(
            x: screen.frame.minX + left.width,
            y: screen.frame.maxY - screen.safeAreaInsets.top,
            width: width,
            height: screen.safeAreaInsets.top
        )
    }

    /// 触发区：**整个刘海本体**（左右各放宽一点），无刘海屏退化为菜单栏高度的顶部窄带。
    ///
    /// 这里踩过一个坑：最初只取了屏幕最顶部 6pt 的细带，而鼠标停在刘海上时
    /// 一般落在刘海中部（约 `maxY - 16`），根本命中不了 —— 表现就是"偶尔能弹出来"。
    /// 触发区必须覆盖用户真正会停留的那块区域，剩下的误触交给停留时长把关。
    static func triggerRect(for screen: NSScreen) -> CGRect {
        if let notch = notchRect(for: screen) {
            return notch.insetBy(dx: -56, dy: 0)
        }
        let menuBarHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, 24)
        return CGRect(
            x: screen.frame.midX - fallbackTriggerWidth / 2,
            y: screen.frame.maxY - menuBarHeight,
            width: fallbackTriggerWidth,
            height: menuBarHeight
        )
    }

    static func islandFrame(for screen: NSScreen, rows: Int) -> CGRect {
        let size = CGSize(width: IslandMetrics.islandWidth, height: IslandMetrics.islandHeight(rows: rows))
        return CGRect(origin: PanelPositioner.topOrigin(for: screen, size: size), size: size)
    }

    /// 菜单栏被隐藏（大概率是某个 App 全屏了）。
    ///
    /// 只用系统给的可见区域判断，不去猜"哪个 App 在前台" —— 全屏判定的坑比收益多。
    static func isMenuBarHidden(on screen: NSScreen) -> Bool {
        abs(screen.visibleFrame.maxY - screen.frame.maxY) < 1
    }
}
