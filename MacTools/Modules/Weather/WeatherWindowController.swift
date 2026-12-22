import AppKit
import SwiftUI

/// 天气窗口：点网格里的天气组件时打开，每次打开都向和风要一份最新的实时 + 7 天预报。
///
/// 沿用 `ToolWindowController` 的生命周期：第一次 `show()` 才建窗、关窗摘视图树并还回激活策略。
@MainActor
final class WeatherWindowController: ToolWindowController {

    private let store: WeatherStore

    init(store: WeatherStore) {
        self.store = store
        super.init(setup: Setup(
            title: "MacTools 天气",
            autosaveName: "MacTools.WeatherWindow",
            defaultSize: NSSize(width: 780, height: 356),
            minSize: NSSize(width: 700, height: 330)
        ))
    }

    override func show() {
        // 先强制刷新再上屏：点击就是「要最新数据」，不吃 10 分钟冷却、也不拿旧预报充数。
        store.refreshNow()
        super.show()
    }

    override func makeContentView() -> NSView {
        NSHostingView(rootView: WeatherWindowView(store: store))
    }
}
