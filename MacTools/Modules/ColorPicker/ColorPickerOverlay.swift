import AppKit

/// 全屏取色覆盖层。与截图共用同一套底层设施：
/// `ScreenCaptureShot`（冻结画面）+ `SelectionWindow`（不激活应用却收键盘的面板）。
///
/// 三处与截图不同，都是有意的：
/// 1. **不压暗**：`dimAlpha = 0`。压暗会让"看到的颜色"和"取到的颜色"不一致。
/// 2. **单击即完成**，没有第二层；`⇧` 单击复制 HEX。
/// 3. **loupe 画原图**（P3），**色值读 sRGB 缓冲** —— 两条路各管一头，都不妥协。
///
/// **loupe 组是独立的小窗口**，不挂在整屏窗口里。
/// 这是性能上唯一站得住的做法：整屏 3024×1964 的透明窗口只要内容有一帧变化，
/// 窗口服务器就得把整块表面重新合成一遍；而鼠标以 60–120Hz 移动，
/// 于是每一帧都在重合成 24MB 的画面 —— CPU 侧再省也没用，体感就是拖不动。
/// 拆开之后整屏那层画一次就永久静止，每帧动的只有 300×132 的小窗口。
@MainActor
final class ColorPickerOverlay {

    /// 一屏一套：冻结画面与事件层合在一个窗口里。
    ///
    /// **loupe 不在这里面**。同一时刻只可能有一个光标位置，按屏各放一个
    /// 只会多出一个停在别处不动的"幽灵 loupe"—— 接外接屏时两块屏上各有一个，
    /// 副屏那个停在原地不动，看起来就像"放大镜跑到屏幕最右边去了"。
    /// loupe 是全局唯一的窗口，跟着光标跨屏移动。
    private struct Surface {
        let screen: NSScreen
        let backdrop: SelectionWindow
        let picker: PickerOverlayView
    }

    private var surfaces: [Surface] = []
    private let shots: [ScreenCaptureShot]
    private let onFinish: () -> Void
    private let onCancel: () -> Void

    /// 全局唯一的 loupe（放大镜 + 色值卡），跨屏跟着光标走。
    private let loupe: NSPanel
    private let chrome: PickerChromeView

    /// 每屏一个刷新驱动：`CADisplayLink` 挂在整屏窗口的 contentView 上，
    /// 频率跟随那块屏的刷新率（ProMotion 屏就是 120Hz）。
    private var tickers: [PickerTicker] = []
    private var displayLinks: [CADisplayLink] = []

    /// 光标与 loupe 之间的留白（loupe 不压住光标，才看得见落点）。
    private static let pointerGap: CGFloat = 18
    private static let edgeInset: CGFloat = 8

    init(
        shots: [ScreenCaptureShot],
        onFinish: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.shots = shots
        self.onFinish = onFinish
        self.onCancel = onCancel

        let chrome = PickerChromeView(frame: NSRect(origin: .zero, size: PickerChromeView.size))
        self.chrome = chrome
        let loupe = Self.makeLoupeWindow()
        loupe.contentView = chrome
        self.loupe = loupe
    }

    func show() {
        for shot in shots {
            let screen = shot.screen

            let backdrop = SelectionWindow(screen: screen)
            backdrop.acceptsMouseMovedEvents = true

            let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            container.wantsLayer = true

            let frozen = FrozenBackdropView(
                frame: container.bounds,
                shot: shot.image,
                dimAlpha: 0
            )
            frozen.autoresizingMask = [.width, .height]
            container.addSubview(frozen)

            let picker = PickerOverlayView(
                frame: container.bounds,
                image: shot.image,
                sampler: PixelSampler(image: shot.image)
            )
            picker.autoresizingMask = [.width, .height]
            picker.onPick = { [weak self] red, green, blue, asHex in
                Self.copy(red: red, green: green, blue: blue, asHex: asHex)
                self?.dismiss()
                self?.onFinish()
            }
            picker.onCancel = { [weak self] in
                self?.dismiss()
                self?.onCancel()
            }
            container.addSubview(picker)

            backdrop.contentView = container
            backdrop.setFrame(screen.frame, display: true)

            // 所有屏的取样都汇到同一个 handle：loupe 由 `sample.screenPoint`
            // 自己判断该跟到哪块屏去，不需要每屏各持一份。
            picker.onSample = { [weak self] sample in
                self?.handle(sample)
            }

            backdrop.orderFrontRegardless()
            surfaces.append(Surface(screen: screen, backdrop: backdrop, picker: picker))
        }

        let activeScreen = PanelPositioner.activeScreen()
        let key = surfaces.first { $0.screen == activeScreen } ?? surfaces.first
        key?.backdrop.makeKeyAndOrderFront(nil)
        key?.backdrop.makeKey()
        // 键盘（Esc）交给覆盖层自己：面板是 non-activating 的，不这么设收不到 keyDown。
        if let picker = key?.picker {
            key?.backdrop.makeFirstResponder(picker)
        }

        // loupe 必须压在整屏层之上。上面那句 `makeKeyAndOrderFront` 会把整屏窗口
        // 提到最前、把 loupe 压到它下面 —— 整屏层画的是不透明的冻结画面，
        // 被压在下面就整块看不见了。这里补一次，别指望后面的异步定位来兜底。
        loupe.orderFrontRegardless()

        // 覆盖层刚出现时系统不会补一个 `mouseMoved`，指针位置得主动取一次。
        // 少了这一步，用户点完图标后要先把鼠标动一下才看得见 loupe。
        DispatchQueue.main.async { [weak self] in
            self?.syncPointer()
        }

        startDisplayLinks()
    }

    /// 每屏一条刷新驱动。
    ///
    /// 拿不到 `CADisplayLink`（窗口还没上屏、离屏渲染）时静默跳过 ——
    /// 此时行为退回到完全由 `mouseMoved` 驱动，与加这条之前一致，不会失效。
    private func startDisplayLinks() {
        for surface in surfaces {
            guard let view = surface.backdrop.contentView else { continue }
            let ticker = PickerTicker()
            ticker.onTick = { [weak picker = surface.picker] in
                picker?.followSystemPointer()
            }
            let link = view.displayLink(
                target: ticker,
                selector: #selector(PickerTicker.tick(_:))
            )
            link.add(to: .main, forMode: .common)
            tickers.append(ticker)
            displayLinks.append(link)
        }
    }

    func dismiss() {
        for link in displayLinks {
            link.invalidate()
        }
        displayLinks.removeAll()
        tickers.removeAll()

        loupe.orderOut(nil)
        for surface in surfaces {
            surface.backdrop.orderOut(nil)
            surface.backdrop.contentView = nil
        }
        surfaces.removeAll()
    }

    /// 一次取样 → 摆 loupe。
    private func handle(_ sample: PickerOverlayView.Sample) {
        // 落位按光标**实际所在的屏**算，不看是哪块屏派发的取样：
        // 光标跨屏的瞬间窗口归属和屏幕归属会差一帧，按屏算才不会把 loupe 顶出边界。
        guard let screen = Self.screen(containing: sample.screenPoint) ?? surfaces.first?.screen else {
            loupe.orderOut(nil)
            return
        }

        let origin = Self.placeChrome(near: sample.screenPoint, in: screen.frame)
        chrome.update(
            crop: sample.crop,
            cropOrigin: sample.cropOrigin,
            pointerPixel: sample.pointerPixel,
            rgb: sample.rgb
        )
        // **先画新内容，再挪窗口**。反过来的话窗口先到新位置、内容还是上一帧的，
        // 视觉上就是 loupe 里的画面比光标慢半拍 —— 这正是"不跟手"的观感来源。
        // 300×132 同步画一次不到 1ms，换掉这半拍是划算的。
        chrome.display()

        if loupe.frame.origin != origin {
            loupe.setFrameOrigin(origin)
        }
        if !loupe.isVisible {
            loupe.orderFrontRegardless()
        }
        // 透明度归零只是隐藏观感，窗口仍参与合成；直接 orderOut 省一次合成。
        if loupe.alphaValue != 1 {
            loupe.alphaValue = 1
        }
    }

    /// 光标所在的屏；落在多屏缝隙里（不可能，但别崩）时返回 nil。
    private static func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    /// 只同步光标所在那一屏的 picker。
    ///
    /// 早先是遍历所有 picker 一律 sync：别的屏会把同一个全局鼠标坐标换算到
    /// 自己窗口里、再夹到边界上，于是那块屏上也算出一份取样，把 loupe 拽过去。
    private func syncPointer() {
        activeSurface()?.picker.syncPointer()
    }

    private func activeSurface() -> Surface? {
        let mouse = NSEvent.mouseLocation
        return surfaces.first { $0.screen.frame.contains(mouse) } ?? surfaces.first
    }

    /// loupe 窗口的落位：贴屏幕坐标里的指针右侧，右边放不下翻左侧，再不够就夹在屏内。
    private static func placeChrome(near point: NSPoint, in screenFrame: NSRect) -> NSPoint {
        let size = PickerChromeView.size
        let inset = edgeInset

        var x = point.x + pointerGap
        if x + size.width > screenFrame.maxX - inset {
            x = point.x - pointerGap - size.width
        }
        x = min(
            max(x, screenFrame.minX + inset),
            max(screenFrame.maxX - size.width - inset, screenFrame.minX + inset)
        )

        let y = min(
            max(point.y - size.height / 2, screenFrame.minY + inset),
            max(screenFrame.maxY - size.height - inset, screenFrame.minY + inset)
        )
        return NSPoint(x: x, y: y)
    }

    private static func makeLoupeWindow() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: PickerChromeView.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // 阴影必须关：否则每次移动窗口，系统都要按新位置重算一遍阴影图。
        panel.hasShadow = false
        // 比整屏层高一级。同层级下"谁在前面"要看 orderFront 的先后，
        // 而整屏窗口会在 `makeKeyAndOrderFront` 时重新提到最前把 loupe 盖掉；
        // 差一级就从根上不存在这个顺序问题。
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        // 让鼠标穿过去，事件仍由下面的全屏窗口接收。
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        // 不要 `.stationary`：那个标志是给"固定在桌面某处"的窗口用的，
        // 系统会为它单独维护一套位置。这是个每帧都在换位置的窗口，带上它只有反作用。
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        return panel
    }

    // MARK: - 仅 DEBUG

    /// 抓版式用：loupe 与色值卡只在鼠标移动后出现，快照里没有鼠标就永远是空屏。
    var debugWindows: [SelectionWindow] { surfaces.map(\.backdrop) }
    /// 全局只有一个 loupe —— 这个数组长度恒为 1，多屏时也一样。
    var debugLoupeWindows: [NSWindow] { [loupe] }

    func debugHover(at point: NSPoint) {
        activeSurface()?.picker.debugMove(to: point)
    }

    #if DEBUG
    /// 让覆盖层按**真实光标**定位一次，并把指针在视图内的位置回显出来。
    func debugSyncPointer() -> NSPoint? {
        syncPointer()
        return activeSurface()?.picker.debugPointer
    }

    /// 拖动成本判据：模拟移动 `frames` 次并强制出一帧，
    /// 返回总耗时、整屏底图重绘次数、loupe 绘制次数、loupe 组面积占比。
    ///
    /// 两个必须成立的上限：底图重绘 **0** 次（整屏层一帧都不该动），
    /// 面积占比 **< 3%**（动的是 300×132 的小窗口，不是整屏）。
    func debugMeasure(frames: Int) -> (milliseconds: Int, backdropDraws: Int, chromeRatio: Double, chromeDraws: Int) {
        guard let surface = activeSurface() else { return (0, 0, 0, 0) }

        FrozenBackdropView.debugDrawCount = 0
        PickerChromeView.debugDrawCount = 0
        let started = CFAbsoluteTimeGetCurrent()
        for index in 0..<frames {
            surface.picker.debugMove(to: NSPoint(x: 240 + CGFloat(index % 60) * 14, y: 420))
            chrome.display()
        }
        let elapsed = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)

        let area = surface.screen.frame.width * surface.screen.frame.height
        let ratio = area > 0
            ? Double(PickerChromeView.size.width * PickerChromeView.size.height / area)
            : 0
        return (elapsed, FrozenBackdropView.debugDrawCount, ratio, PickerChromeView.debugDrawCount)
    }
    #endif

    /// 复制格式：单击 `rgb(255, 138, 92)`，⇧ 单击 `#FF8A5C`。
    ///
    /// `rgb()` 包起来是刻意的 —— 它能直接粘进 CSS / 传给设计，
    /// 而裸数字粘到代码里还得自己补括号。要裸值改这一行即可。
    private static func copy(red: Int, green: Int, blue: Int, asHex: Bool) {
        let text = asHex
            ? String(format: "#%02X%02X%02X", red, green, blue)
            : "rgb(\(red), \(green), \(blue))"
        PasteService.copy(text)

        let color = NSColor(
            srgbRed: CGFloat(red) / 255,
            green: CGFloat(green) / 255,
            blue: CGFloat(blue) / 255,
            alpha: 1
        )
        ToastHUD.shared.show("已复制 \(text)", swatch: color)
    }
}

// MARK: - 像素采样

/// 把抓屏结果重绘到 **sRGB 8bpc** 缓冲后再读。
///
/// 这一步不能省：Retina 屏是 Display P3，直接读 `CGImage` 原始字节拿到的是 P3 分量，
/// 当成 sRGB 复制出去颜色会偏（纯红会变成 234,51,35 那类值）。
/// 实机验证：3024×1964 重绘一次约 22.6ms，一次性成本，只在打开取色时付。
final class PixelSampler {

    private let width: Int
    private let height: Int
    private let pixels: [UInt8]

    init?(image: NSImage) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }

        self.width = width
        self.height = height
        self.pixels = buffer
    }

    /// 视图坐标（左下原点）→ 缓冲区行（顶行优先）。
    ///
    /// **这个翻转不能漏**：视图左下原点（y 向上）、像素缓冲顶行优先（y 向下），
    /// 漏掉的话取到的颜色会上下颠倒 —— 而且在小图上看着"差不多"，很难发现。
    func rgb(at point: NSPoint, in viewSize: NSSize) -> (r: Int, g: Int, b: Int) {
        let scaleX = CGFloat(width) / max(viewSize.width, 1)
        let scaleY = CGFloat(height) / max(viewSize.height, 1)
        let px = min(max(Int(point.x * scaleX), 0), width - 1)
        let py = min(max(Int((viewSize.height - point.y) * scaleY), 0), height - 1)
        // 乘 4：带 alpha 时 stride 不是 3。
        let index = (py * width + px) * 4
        return (Int(pixels[index]), Int(pixels[index + 1]), Int(pixels[index + 2]))
    }

    /// 1 像素 = 多少点（Retina 下为 0.5）。
    func pixelSize(in viewSize: NSSize) -> CGFloat {
        max(viewSize.width, 1) / CGFloat(width)
    }
}

// MARK: - 事件层

/// 覆盖整屏，但**自己不画任何东西**：只收鼠标/键盘事件，
/// 把取样结果交给外面的 loupe 窗口。
final class PickerOverlayView: NSView {

    /// 一次取样的全部结果，直接喂给 `PickerChromeView`。
    struct Sample {
        var screenPoint: NSPoint
        var crop: CGImage?
        var cropOrigin: (x: Int, y: Int)
        var pointerPixel: (x: Int, y: Int)
        var rgb: (r: Int, g: Int, b: Int)
    }

    var onPick: ((_ red: Int, _ green: Int, _ blue: Int, _ asHex: Bool) -> Void)?
    var onCancel: (() -> Void)?
    var onSample: ((Sample) -> Void)?

    private let cgImage: CGImage?
    private let sampler: PixelSampler?
    private var pointer: NSPoint?
    private var currentRGB: (r: Int, g: Int, b: Int) = (255, 255, 255)
    private var tracking: NSTrackingArea?

    init(frame: NSRect, image: NSImage, sampler: PixelSampler?) {
        self.cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        self.sampler = sampler
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    override var acceptsFirstResponder: Bool { true }

    /// 非激活面板上，第一次点击会被系统当成「激活应用」丢掉。取色只有一次点击机会。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    // MARK: - 鼠标 / 键盘

    // 移动事件用事件自带的窗口坐标（零成本）。但覆盖层刚上屏时 `mouseEntered`
    // 里的 `locationInWindow` 偶尔给的是屏幕坐标而不是窗口坐标 —— 再 `convert` 一次
    // 就越界，loupe 会被夹到屏幕最右边。所以 entered 与"上屏后主动定位"
    // 这两条路统一读系统鼠标位置，只有它一个来源。
    override func mouseMoved(with event: NSEvent) {
        move(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        move(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        syncPointer()
    }

    override func mouseDown(with event: NSEvent) {
        // 点击是最终结果，用事件自带的坐标 —— 不读系统鼠标、也不复用上一帧的指针，
        // 少一次"猜"，就少一次取错颜色的可能。
        let point = convert(event.locationInWindow, from: nil)
        if let sampler {
            currentRGB = sampler.rgb(at: point, in: bounds.size)
        }
        onPick?(currentRGB.r, currentRGB.g, currentRGB.b, event.modifierFlags.contains(.shift))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onCancel?()
            return
        }
        super.keyDown(with: event)
    }

    // MARK: - 定位

    /// 读系统鼠标位置并刷新取样结果。覆盖层上屏后主动调一次。
    func syncPointer() {
        guard let window else { return }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        move(to: convert(inWindow, from: nil))
    }

    /// 每帧调一次（由 `CADisplayLink` 驱动）：跟着系统鼠标走。
    ///
    /// 为什么不只靠 `mouseMoved`：那条事件会被 AppKit 合并/节流，鼠标快速划过时
    /// 交付频率低于屏幕刷新率，loupe 就会明显落后于光标。读 `NSEvent.mouseLocation`
    /// 拿的是即时位置，再与 vsync 对齐，跟手性只取决于合成延迟。
    /// 位置没变时 `move` 的判等会直接返回，空闲时不产生任何绘制。
    func followSystemPointer() {
        #if DEBUG
        Self.debugFollowCount += 1
        #endif
        guard let window, window.isVisible, window.occlusionState.contains(.visible) else { return }
        let inView = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        // 光标不在本屏时什么都不做：多屏下每屏各有一个 ticker，
        // 不判断的话非活动屏也会算出夹到边界的坐标。
        guard bounds.contains(inView) else { return }
        move(to: inView)
    }

    #if DEBUG
    /// 刷新驱动真的被调用了几次（离线渲染时窗口不上屏，看这个数才知道
    /// 是"链路没接上"还是"窗口没显示所以主动跳过"）。
    static var debugFollowCount = 0
    #endif

    private func move(to point: NSPoint) {
        guard point.x.isFinite, point.y.isFinite else { return }
        // 视图比窗口大的极端情况（缩放切换的瞬间）会让点落到界外，
        // 不夹取的话 loupe 会被推到屏幕外面。
        let clamped = NSPoint(
            x: min(max(point.x, 0), max(bounds.width, 0)),
            y: min(max(point.y, 0), max(bounds.height, 0))
        )
        guard clamped != pointer else { return }
        pointer = clamped

        let rgb = sampler?.rgb(at: clamped, in: bounds.size) ?? currentRGB
        currentRGB = rgb

        let sampled = sampleWindow(at: clamped)
        onSample?(Sample(
            screenPoint: screenPoint(for: clamped),
            crop: sampled.image,
            cropOrigin: sampled.origin,
            pointerPixel: sampled.pointer,
            rgb: rgb
        ))
    }

    private func screenPoint(for point: NSPoint) -> NSPoint {
        guard let window else { return point }
        return window.convertPoint(toScreen: convert(point, to: nil))
    }

    /// 抓版式用：绕过事件系统把指针位置钉在指定点。
    func debugMove(to point: NSPoint) {
        pointer = nil
        move(to: point)
    }

    /// 当前指针在视图坐标里的位置（定位自检用）。
    var debugPointer: NSPoint? { pointer }

    /// 取指针周围 15×15 像素：走 `CGImage.cropping` 拿一块**引用视图**，
    /// 绘制时只是把 15×15 放大到 132×132，不再让 AppKit 每次去大图里采样。
    private func sampleWindow(
        at point: NSPoint
    ) -> (image: CGImage?, origin: (x: Int, y: Int), pointer: (x: Int, y: Int)) {
        guard let cgImage else { return (nil, (0, 0), (0, 0)) }

        let scaleX = CGFloat(cgImage.width) / max(bounds.width, 1)
        let scaleY = CGFloat(cgImage.height) / max(bounds.height, 1)
        let px = min(max(Int(point.x * scaleX), 0), cgImage.width - 1)
        let py = min(max(Int((bounds.height - point.y) * scaleY), 0), cgImage.height - 1)

        let span = Int(PickerChromeView.span)
        let half = span / 2
        // 用 `intersection` 而不是夹取起点：夹取会让 loupe 中心与指针错位，
        // 用户按中心框读到的颜色就和实际取到的不一致 —— 取色工具最不能犯这个错。
        let wanted = CGRect(x: px - half, y: py - half, width: span, height: span)
        let full = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let rect = wanted.intersection(full).integral
        guard !rect.isEmpty else { return (nil, (0, 0), (px, py)) }

        return (
            cgImage.cropping(to: rect),
            (Int(rect.minX), Int(rect.minY)),
            (px, py)
        )
    }
}

// MARK: - loupe 组

/// 独立小窗口的内容：左边 132×132 放大镜，右边 158×46 色值卡。
///
/// 尺寸恒定 → 移动只改窗口原点，窗口内容只在取样变化时重画；
/// 重画范围永远是这 300×132，与屏幕分辨率无关。
final class PickerChromeView: NSView {

    static let loupeDiameter: CGFloat = 132
    static let span: CGFloat = 15
    static let cardWidth: CGFloat = 158
    static let cardHeight: CGFloat = 46
    static let gap: CGFloat = 10

    /// 圆与窗口边界之间的留白。
    ///
    /// **必须留**：圆是 `stroke` 描出来的，线宽以路径为中心向两侧各扩 `lineWidth/2`，
    /// 圆贴着 bounds 画就等于把外半圈描边画到窗口外面去了 —— 表现为上、左、下
    /// 各缺一小段弧（右侧被色值卡挡着，看不太出来）。抗锯齿边缘还需要额外半像素，
    /// 所以留 4 而不是 2。
    static let ringInset: CGFloat = 4

    static let loupeRect = NSRect(
        x: ringInset,
        y: ringInset,
        width: loupeDiameter,
        height: loupeDiameter
    )
    static let cardRect = NSRect(
        x: ringInset + loupeDiameter + gap,
        y: ringInset + (loupeDiameter - cardHeight) / 2,
        width: cardWidth,
        height: cardHeight
    )
    static let size = NSSize(
        width: ringInset * 2 + loupeDiameter + gap + cardWidth,
        height: ringInset * 2 + loupeDiameter
    )

    private var crop: CGImage?
    private var cropOrigin: (x: Int, y: Int) = (0, 0)
    private var pointerPixel: (x: Int, y: Int) = (0, 0)
    private var rgb: (r: Int, g: Int, b: Int) = (255, 255, 255)

    override var isOpaque: Bool { false }

    func update(
        crop: CGImage?,
        cropOrigin: (x: Int, y: Int),
        pointerPixel: (x: Int, y: Int),
        rgb: (r: Int, g: Int, b: Int)
    ) {
        self.crop = crop
        self.cropOrigin = cropOrigin
        self.pointerPixel = pointerPixel
        self.rgb = rgb
        // 取景内容随指针每帧都变，没有"没变化就跳过"的余地；
        // 好在只是 300×132，四万像素，画一次不到 1ms。
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        #if DEBUG
        Self.debugDrawCount += 1
        #endif
        drawLoupe()
        drawCard()
    }

    #if DEBUG
    /// 压力测试用：确认每一帧真的走到了绘制（`display()` 在窗口没上屏时会直接返回，
    /// 那种情况下测出来的耗时是假的）。
    static var debugDrawCount = 0
    #endif

    private func drawLoupe() {
        let rect = Self.loupeRect
        let circle = NSBezierPath(ovalIn: rect)

        NSGraphicsContext.saveGraphicsState()
        circle.addClip()

        // 底色：裁剪区被屏幕边缘截断时，缺的那一块不至于露出桌面。
        NSColor(calibratedWhite: 0.1, alpha: 1).setFill()
        rect.fill()

        if let crop, let context = NSGraphicsContext.current?.cgContext {
            context.interpolationQuality = .none
            context.draw(crop, in: imageRect(for: crop, in: rect))
        }

        // 像素网格
        let step = rect.width / Self.span
        NSColor(calibratedWhite: 0, alpha: 0.14).setStroke()
        let grid = NSBezierPath()
        grid.lineWidth = 1
        for index in 1..<Int(Self.span) {
            let offset = CGFloat(index) * step
            grid.move(to: NSPoint(x: rect.minX + offset, y: rect.minY))
            grid.line(to: NSPoint(x: rect.minX + offset, y: rect.maxY))
            grid.move(to: NSPoint(x: rect.minX, y: rect.minY + offset))
            grid.line(to: NSPoint(x: rect.maxX, y: rect.minY + offset))
        }
        grid.stroke()

        // 中心像素框：先垫一层深色再加白边，白色区域上才不会整个消失。
        let box = NSRect(
            x: rect.midX - step / 2,
            y: rect.midY - step / 2,
            width: step,
            height: step
        )
        let boxPath = NSBezierPath(rect: box)
        NSColor(calibratedWhite: 0, alpha: 0.4).setStroke()
        boxPath.lineWidth = 3
        boxPath.stroke()
        NSColor.white.setStroke()
        boxPath.lineWidth = 1.5
        boxPath.stroke()

        NSGraphicsContext.restoreGraphicsState()

        // 圆环也是双描边。取色常常对着白色/浅灰界面，
        // 单描白线在那种背景下与背景同色，圆就直接看不见了 ——
        // 外面垫一圈深色，圆在任何背景上都立得住。
        circle.lineWidth = 3.5
        NSColor(calibratedWhite: 0, alpha: 0.35).setStroke()
        circle.stroke()
        circle.lineWidth = 2
        NSColor(calibratedWhite: 1, alpha: 0.92).setStroke()
        circle.stroke()
    }

    /// 把裁剪块按「1 像素 = 1 格」铺到 loupe 里，且**指针所在像素永远落在中心格**。
    ///
    /// 裁剪区在屏幕边缘会被截断（只剩 8×15 这类），此时不能把它拉伸铺满 ——
    /// 那会让中心框对着的像素偏移一格，颜色看起来"取错了"。
    private func imageRect(for image: CGImage, in rect: NSRect) -> NSRect {
        let cell = rect.width / Self.span
        let width = CGFloat(image.width) * cell
        let height = CGFloat(image.height) * cell

        // x：像素列与视图 x 同向。
        let x = rect.midX
            + (CGFloat(cropOrigin.x) - CGFloat(pointerPixel.x)) * cell
            - cell / 2

        // y：视图左下原点，像素顶行优先，所以以裁剪块**底行**为基准往上推。
        let bottomRow = CGFloat(cropOrigin.y + image.height - 1)
        let y = rect.midY
            - (bottomRow - CGFloat(pointerPixel.y)) * cell
            - cell / 2

        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func drawCard() {
        let rect = Self.cardRect
        let background = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        NSColor(calibratedWhite: 0.07, alpha: 0.84).setFill()
        background.fill()

        let hex = String(format: "#%02X%02X%02X", rgb.r, rgb.g, rgb.b)
        let value = "rgb(\(rgb.r), \(rgb.g), \(rgb.b))"

        let hexAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let rgbAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor(calibratedWhite: 1, alpha: 0.6),
        ]

        (hex as NSString).draw(
            at: NSPoint(x: rect.minX + 11, y: rect.midY + 2),
            withAttributes: hexAttributes
        )
        (value as NSString).draw(
            at: NSPoint(x: rect.minX + 11, y: rect.midY - 15),
            withAttributes: rgbAttributes
        )

        // 右侧一块实色，一眼看出取到的是什么
        let swatch = NSRect(x: rect.maxX - 30, y: rect.midY - 8, width: 18, height: 18)
        let swatchPath = NSBezierPath(roundedRect: swatch, xRadius: 5, yRadius: 5)
        NSColor(
            srgbRed: CGFloat(rgb.r) / 255,
            green: CGFloat(rgb.g) / 255,
            blue: CGFloat(rgb.b) / 255,
            alpha: 1
        ).setFill()
        swatchPath.fill()
        NSColor(calibratedWhite: 1, alpha: 0.25).setStroke()
        swatchPath.lineWidth = 1
        swatchPath.stroke()
    }
}

// MARK: - 刷新驱动

/// `CADisplayLink` 的 target 必须是 `NSObject` + `@objc` 方法。
///
/// 回调本身在主线程（display link 挂在主 runloop 上），
/// 用 `assumeIsolated` 把这份既成事实告诉编译器，就不必为它引入一次跳线程。
@MainActor
private final class PickerTicker: NSObject {

    var onTick: (() -> Void)?

    @objc func tick(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            onTick?()
        }
    }
}
