import AppKit

/// 菜单栏图标 + 右键菜单。左键唤起浮窗，右键打开菜单。
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {

    private let environment: AppEnvironment
    private let statusItem: NSStatusItem

    init(environment: AppEnvironment) {
        self.environment = environment
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        configureButton()
    }

    /// 按**当前设置**画图标，让"图标长什么样"只有这一处决定。
    private func applyIcon() {
        guard let button = statusItem.button else { return }
        let symbol = environment.settings.menuBarIconMode.symbolName
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "MacTools")
        image?.isTemplate = true
        button.image = image
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }
        applyIcon()
        button.imagePosition = .imageOnly
        button.toolTip = "MacTools · 鼠标移到刘海展开"
        button.target = self
        button.action = #selector(handleClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    func refreshIcon() {
        configureButton()
    }

    @objc
    private func handleClick(_ sender: Any?) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showMenu()
        } else {
            environment.toggleIsland()
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.delegate = self

        // 只有「打开 MacTools」一条入口：工具都在网格里，窗口型工具（JSON / 编解码 /
        // 加解密 / SSH / 图片工具）用快捷键或网格图标进，不必在菜单里再列一遍。
        let openItem = NSMenuItem(title: "打开 MacTools", action: #selector(openHUD), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let aboutItem = NSMenuItem(title: "关于", action: #selector(openAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openHUD() {
        environment.toggleIsland()
    }

    @objc private func openSettings() {
        environment.openSettings()
    }

    @objc private func openAbout() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
