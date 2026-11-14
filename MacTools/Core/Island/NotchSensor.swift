import AppKit

/// 刘海悬停感知。
///
/// 不用"透明热区窗口"：`NSWindow` 的命中测试在 WindowServer 层完成，透明区域照样会
/// 吃掉菜单栏的点击。改用全局鼠标监听，事件驱动、空闲零开销。
/// 鼠标事件不需要辅助功能权限（只有键盘事件需要）。
///
/// 两道闸门防误触 —— 少了任何一道，鼠标横向扫过菜单栏都会弹岛：
/// 1. 在触发区里停留 `hoverDelay`（默认 200ms）
/// 2. 期间没有按住鼠标键
/// （"位移"不再作为闸门：它会把停留计时不断重置，见 `evaluate`。）
///
/// 靠近屏幕顶部时会短暂开启 `burst` 轮询（20Hz，最后一次移动后 1.2s 自动停）。
/// 原因见 `startBurstTimer`：快速甩向刘海时，停住那一刻未必还有 `mouseMoved` 事件。
@MainActor
final class NotchSensor {

    /// 停够了：请求展开。
    var onTrigger: (() -> Void)?
    /// 指针离开网格 / 在别处按下鼠标：请求收起。
    var onExit: (() -> Void)?
    /// 展开状态下，由 controller 提供"这个点是否还在岛内"。
    var isInsideIsland: ((CGPoint) -> Bool)?

    var hoverDelay: TimeInterval = 0.20
    var isEnabled: Bool = true {
        didSet { if !isEnabled { cancelDwell() } }
    }
    /// 网格当前是否展开（由 controller 同步）。
    var expanded: Bool = false {
        didSet {
            guard expanded != oldValue else { return }
            hasEnteredIsland = false
            if !expanded { cancelExit() }
        }
    }

    /// 展开后指针是否**真的进过**岛内。
    ///
    /// 从菜单栏图标点开时，指针还停在菜单栏上 —— 它不在岛内，但那是"还没进去"，
    /// 不是"已经离开"。`burst` 轮询 20Hz，展开后第一次采样就会判"离开"，
    /// 240ms 后收起 —— 表现就是"点菜单栏，网格掉下来又立刻缩回去"。
    /// 所以"判离开"必须以"曾经进过岛"为前提；点别处、Esc、打开工具仍然立刻收。
    private var hasEnteredIsland = false

    private var monitor: Any?
    private var pollTimer: Timer?
    private var burstTimer: Timer?
    private var dwellTask: Task<Void, Never>?
    private var exitTask: Task<Void, Never>?
    private var anchor: CGPoint?
    private var lastEventAt = Date.distantPast

    private static let exitDelay: Duration = .milliseconds(240)
    /// 靠近屏幕顶部多远开始补轮询。
    private static let burstZone: CGFloat = 320
    private static let burstInterval: TimeInterval = 0.05
    /// 最后一次鼠标事件之后还盯多久。
    private static let burstWindow: TimeInterval = 1.2

    // MARK: - 生命周期

    func start() {
        guard monitor == nil, pollTimer == nil else { return }

        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handle(event)
            }
        }

        // 系统拒绝全局监听时（极少数沙箱/权限形态）退化为 10Hz 轮询：
        // 每次只做一次 CGRect.contains，实测开销远低于 0.1%。
        if monitor == nil {
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.evaluate(at: NSEvent.mouseLocation, isButtonDown: false)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            pollTimer = timer
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        pollTimer?.invalidate()
        pollTimer = nil
        burstTimer?.invalidate()
        burstTimer = nil
        cancelDwell()
        cancelExit()
    }

    // MARK: - 事件

    private func handle(_ event: NSEvent) {
        let location = NSEvent.mouseLocation
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // 在别处按下鼠标 = 用户去干别的了，网格没有存在的理由。
            if expanded, let inside = isInsideIsland, !inside(location) {
                onExit?()
            }
        default:
            lastEventAt = Date()
            if isNearTop(location) {
                startBurstTimer()
            }
            evaluate(at: location, isButtonDown: NSEvent.pressedMouseButtons != 0)
        }
    }

    /// 靠近屏幕顶部的短暂轮询。
    ///
    /// 为什么需要它：`mouseMoved` 只在指针**移动时**派发。鼠标快速甩向刘海、停住的那一刻
    /// 往往就是最后一个采样点，而快速移动时采样间隔大 —— 最后那个点很可能落在触发带外面，
    /// 于是"停住"这个事实根本没被观察到。表现就是"慢慢移过去能弹，甩过去不弹"。
    ///
    /// 所以只要指针进入屏幕顶部 320pt，就按 20Hz 补盯 1.2s（距离最后一次真实事件算），
    /// 期间用 `NSEvent.mouseLocation` 主动取当前位置。中部区域完全不轮询，空闲依旧零开销。
    private func startBurstTimer() {
        guard burstTimer == nil, isEnabled else { return }
        // 回调里不用闭包参数 `timer`：Timer 不是 Sendable，跨 actor 拿它会被
        // strict concurrency 判为 data race（typecheck 查不出、链接前的编译才报）。
        // 统一走 `self.burstTimer` 持有同一实例，语义一样。
        let timer = Timer(timeInterval: Self.burstInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if Date().timeIntervalSince(self.lastEventAt) > Self.burstWindow {
                    self.burstTimer?.invalidate()
                    self.burstTimer = nil
                    return
                }
                self.evaluate(at: NSEvent.mouseLocation, isButtonDown: NSEvent.pressedMouseButtons != 0)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        burstTimer = timer
    }

    private func isNearTop(_ location: CGPoint) -> Bool {
        guard let screen = screen(containing: location) else { return false }
        return location.y >= screen.frame.maxY - Self.burstZone
    }

    /// 松手态下的判定：进入 / 停留 / 离开。
    ///
    /// 非 private：自检（`DebugSelfTest` 13d-3）需要在不装全局监听的前提下驱动它，
    /// 才能断言"没有进过岛就不算离开"这条规则。
    func evaluate(at location: CGPoint, isButtonDown: Bool) {
        guard isEnabled else { return }

        if expanded {
            guard let inside = isInsideIsland else {
                scheduleExit()
                return
            }
            if inside(location) {
                hasEnteredIsland = true
                cancelExit()
            } else if hasEnteredIsland {
                // 只有"进来过又出去"才算离开；从菜单栏/快捷键唤起的情形下
                // 指针本来就在岛外，此时不该判离开。
                scheduleExit()
            }
            return
        }

        // 进入触发区就开始计时；**离开才取消**。
        //
        // 之前的写法是"位移超过 4pt 就重排计时"，本意是识别"路过"，
        // 实际效果是鼠标在触发区里轻微抖动就不断把 160ms 重置回 0 —— 手感上就是"很难触发"。
        // 真正该判的是"停留时长"，而路过的人本来就会在 hoverDelay 内离开触发区。
        guard let screen = screen(containing: location),
              IslandGeometry.triggerRect(for: screen).contains(location),
              !isButtonDown else {
            cancelDwell()
            anchor = nil
            return
        }

        guard anchor == nil else { return }   // 已经在区内等，计时继续
        anchor = location
        scheduleDwell()
    }

    private func scheduleDwell() {
        cancelDwell()
        guard isEnabled else { return }
        dwellTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(self.hoverDelay))
            guard !Task.isCancelled, self.isEnabled, !self.expanded else { return }
            self.dwellTask = nil
            self.onTrigger?()
        }
    }

    private func scheduleExit() {
        guard exitTask == nil else { return }
        exitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.exitDelay)
            guard let self, !Task.isCancelled else { return }
            self.exitTask = nil
            guard self.expanded else { return }
            self.onExit?()
        }
    }

    private func cancelDwell() {
        dwellTask?.cancel()
        dwellTask = nil
    }

    private func cancelExit() {
        exitTask?.cancel()
        exitTask = nil
    }

    private func screen(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    }
}
