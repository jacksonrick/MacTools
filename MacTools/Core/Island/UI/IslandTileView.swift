import SwiftUI
import AppKit

/// 网格里的一个格子。
///
/// 悬停态封在自己的 `@State` 里：鼠标划过时只有这一个格子的 body 重算，
/// 不会牵动整片网格（这是"零重渲染"里唯一的动态部分）。
struct IslandTileView<Content: View>: View {
    let module: ModuleID
    let span: GridSpan
    let isDragging: Bool
    @ViewBuilder var content: () -> Content

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var size: CGSize { IslandMetrics.size(for: span) }
    private var cornerRadius: CGFloat { span.cellCount > 1 ? 22 : 20 }

    private var scale: CGFloat {
        if isDragging { return 1.06 }
        return hovered ? (span.cellCount > 1 ? 1.01 : 1.04) : 1
    }

    var body: some View {
        content()
            .frame(width: size.width, height: size.height)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(stroke, lineWidth: 0.5)
                    }
            }
            .scaleEffect(scale)
            .shadow(color: .black.opacity(isDragging ? 0.30 : (hovered ? 0.16 : 0)), radius: isDragging ? 22 : 12, y: 6)
            .animation(Motion.resolve(Motion.settingSwitch, reduceMotion: reduceMotion), value: hovered)
            .animation(Motion.resolve(Motion.settingSwitch, reduceMotion: reduceMotion), value: isDragging)
            .onHover { inside in
                hovered = inside
                if inside { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
            }
            .help("\(module.title) · \(module.subtitle)")
    }

    private var fill: Color {
        if colorScheme == .dark {
            return Color.white.opacity(hovered ? 0.11 : 0.06)
        }
        return Color.black.opacity(hovered ? 0.07 : 0.04)
    }

    private var stroke: Color {
        colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.07)
    }
}
