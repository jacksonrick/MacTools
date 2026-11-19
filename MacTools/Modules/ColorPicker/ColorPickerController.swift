import AppKit
import Observation

/// 取色：点网格图标 → 收网格 → 抓屏 → 全屏覆盖层 → 单击复制 → 回。
///
/// 与截图是同一类工具（`.action`），也是同一条链路、同一套屏幕录制权限，
/// 所以不会多一个授权弹窗、不会多一个系统面板。
///
/// **没有屏幕录制权限时不拦路**：不弹授权面板（用户只是想取个色，
/// 不该被一个系统设置页拦住），直接降级到系统的 `NSColorSampler`。
/// 代价是没有实时 loupe 与色值预览，位置靠系统自带的放大镜。
@MainActor
final class ColorPickerController {

    private let screenshot: ScreenshotController
    private let permissions: PermissionCoordinator

    /// 本轮取色彻底结束（取到色 / 取消 / 降级吸管也走完）时回调。
    /// 装配层用它解除网格的悬停抑制 —— 抑制过早解除，网格会在覆盖层下面复活，
    /// 覆盖层一收就冒出来。
    var onEnd: (() -> Void)?

    private var overlay: ColorPickerOverlay?
    private var isPicking = false

    init(screenshot: ScreenshotController, permissions: PermissionCoordinator) {
        self.screenshot = screenshot
        self.permissions = permissions
    }

    func begin() {
        guard !isPicking else { return }
        isPicking = true

        if permissions.hasScreenRecording {
            presentOverlay()
        } else {
            Log.trace("[colorpicker] 无屏幕录制权限，降级系统吸管")
            sampleWithSystemPicker()
        }
    }

    // MARK: - 覆盖层

    private func presentOverlay() {
        Task { @MainActor [weak self] in
            guard let self else { return }

            // 与截图同样重试一次：SCK 冷启动（进程刚起来、XPC 还没热）第一次可能拿不到画面。
            var shots: [ScreenCaptureShot] = []
            for attempt in 1...2 {
                shots = await self.screenshot.captureScreens()
                if !shots.isEmpty { break }
                if attempt == 1 {
                    try? await Task.sleep(for: .milliseconds(260))
                }
            }

            guard !shots.isEmpty else {
                // 有权限却抓不到：当成瞬时故障，退回系统吸管，而不是"点了没反应"。
                Log.trace("[colorpicker] 抓屏失败，降级系统吸管")
                self.sampleWithSystemPicker()
                return
            }

            let overlay = ColorPickerOverlay(
                shots: shots,
                onFinish: { [weak self] in
                    self?.end()
                },
                onCancel: { [weak self] in
                    self?.end()
                }
            )
            self.overlay = overlay
            overlay.show()
        }
    }

    private func end() {
        overlay = nil
        isPicking = false
        onEnd?()
    }

    // MARK: - 仅 DEBUG

    /// 抓版式用：直接塞一批假抓屏进覆盖层，既不碰屏幕录制权限也不联网。
    @discardableResult
    func debugPresent(shots: [ScreenCaptureShot]) -> ColorPickerOverlay? {
        guard !shots.isEmpty else { return nil }
        let overlay = ColorPickerOverlay(shots: shots, onFinish: {}, onCancel: {})
        self.overlay = overlay
        isPicking = true
        overlay.show()
        return overlay
    }

    // MARK: - 降级
    private func sampleWithSystemPicker() {
        Task { @MainActor [weak self] in
            let color = await NSColorSampler().sample()
            guard let self else { return }
            self.isPicking = false
            defer { self.onEnd?() }

            guard let color, let srgb = color.usingColorSpace(.sRGB) else {
                // 用户按 Esc 取消了吸管：什么都不做。
                return
            }

            let red = Int((srgb.redComponent * 255).rounded())
            let green = Int((srgb.greenComponent * 255).rounded())
            let blue = Int((srgb.blueComponent * 255).rounded())

            let text = "rgb(\(red), \(green), \(blue))"
            PasteService.copy(text)
            ToastHUD.shared.show("已复制 \(text)", swatch: srgb)
        }
    }
}
