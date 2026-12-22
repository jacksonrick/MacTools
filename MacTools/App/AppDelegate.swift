import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var environment: AppEnvironment?
    private var menuBar: MenuBarController?
    #if DEBUG
    private var debugOverlay: SelectionOverlay?
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        #if DEBUG
        setvbuf(stdout, nil, _IONBF, 0)
        // SFTP 连接受力测试：有环境变量就只跑探针，不建界面。
        if SFTPProbe.runIfRequested() { return }
        #endif

        let environment = AppEnvironment()
        self.environment = environment
        let menuBar = MenuBarController(environment: environment)
        self.menuBar = menuBar
        environment.menuBar = menuBar

        #if DEBUG
        let debugEnv = ProcessInfo.processInfo.environment
        if let permPath = debugEnv["MACTOOLS_DEBUG_PERM"] ?? UserDefaults.standard.string(forKey: "debugPermProbePath") {
            // 权限排障探针：把签名形态、启动方式、屏幕录制预检结果写到文件后退出。
            let permissions = environment.permissions
            let lines = [
                "bundle: \(Bundle.main.bundlePath)",
                "signature: \(permissions.codeSignatureKind)",
                "adHoc: \(permissions.codeSignatureKind == .adHoc)",
                "runFromTerminal: \(permissions.isRunFromTerminal)",
                "ppid: \(getppid())",
                "screenRecording: \(permissions.hasScreenRecording)",
                "accessibility: \(permissions.isAccessibilityTrusted)"
            ]
            try? lines.joined(separator: "\n").write(toFile: permPath, atomically: true, encoding: .utf8)
            exit(0)
        }
        if let raw = debugEnv["MACTOOLS_DEBUG_SETTINGS"],
           let page = SettingsPage(rawValue: raw) {
            // 交互排查用：把设置窗口停在指定页并保持运行（配合 CFFIXED_USER_HOME 用临时库）。
            if debugEnv["MACTOOLS_DEBUG_APPEARANCE"] == "light" {
                NSApp.appearance = NSAppearance(named: .aqua)
            } else if debugEnv["MACTOOLS_DEBUG_APPEARANCE"] == "dark" {
                NSApp.appearance = NSAppearance(named: .darkAqua)
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                NSApp.activate()
                environment.openSettings(page: page)
            }
        }
        if debugEnv["MACTOOLS_DEBUG_ISLAND_PROBE"] == "1" {
            // 验证「应用激活时悬停仍能唤出网格」用：每 300ms 打印一次状态，
            // 配合外部把鼠标挪到刘海（`CGWarpMouseCursorPosition`）即可判断。
            Task { @MainActor in
                for step in 1...40 {
                    try? await Task.sleep(for: .milliseconds(300))
                    print("[probe] \(step) active=\(NSApp.isActive) grid=\(environment.grid.isOpen) panel=\(environment.grid.panel.isVisible)")
                }
            }
        }
        if debugEnv["MACTOOLS_DEBUG_SHOW_ISLAND"] == "1" {
            // 交互/投影排查用：展开网格并保持运行（配合 screencapture 看真实窗口投影）。
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                environment.showIsland()
            }
        }
        if let snapshotPath = debugEnv["MACTOOLS_DEBUG_SNAPSHOT"] {
            let state = debugEnv["MACTOOLS_DEBUG_SNAPSHOT_STATE"] ?? "bar"
            let page = SettingsPage(rawValue: debugEnv["MACTOOLS_DEBUG_SNAPSHOT_PAGE"] ?? "") ?? .general
            if debugEnv["MACTOOLS_DEBUG_APPEARANCE"] == "light" {
                NSApp.appearance = NSAppearance(named: .aqua)
            } else if debugEnv["MACTOOLS_DEBUG_APPEARANCE"] == "dark" {
                NSApp.appearance = NSAppearance(named: .darkAqua)
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                // 不能在 switch 之前就取窗口：工具浮层现在是「打开时才新建」的，
                // 提前取到的永远是网格窗口。这里先让各分支自己指定，最后兜底再取。
                var target: NSWindow?
                // 独立于主窗口的小窗口（取色的 loupe），快照时要单独叠上去。
                var overlays: [NSWindow] = []
                // 抓版式用：`MACTOOLS_DEBUG_SSH_SEED=1` 造一批样例主机。
                // 必须配合临时库（`CFFIXED_USER_HOME=/tmp/...`）跑，否则会污染真实记录。
                // `=2` 只造一台必然连不上的主机，用来核对"测试连接失败"的弹窗。
                if debugEnv["MACTOOLS_DEBUG_SSH_SEED"] == "2", environment.sshStore.hosts.isEmpty {
                    environment.sshStore.save(SSHHost(
                        name: "offline", host: "127.0.0.1", port: 9, username: "nobody"
                    ))
                }
                if debugEnv["MACTOOLS_DEBUG_SSH_SEED"] == "1", environment.sshStore.hosts.isEmpty {
                    let prod = environment.sshStore.addGroup(named: "生产环境")
                    let dev = environment.sshStore.addGroup(named: "开发环境")
                    // 空分组：核对"即使 0 台主机也要出现在侧栏"的版式。
                    _ = environment.sshStore.addGroup(named: "归档")
                    let samples = [
                        SSHHost(groupID: prod?.id, name: "web-01", host: "10.0.1.12",
                                username: "deploy", authKind: .key,
                                identityPath: "~/.ssh/id_ed25519", quickIndex: 0,
                                // 固定一个时间戳，方便核对"上次连接"的格式。
                                lastConnectedAt: Date(timeIntervalSince1970: 1_762_000_000),
                                sortIndex: 0),
                        SSHHost(groupID: prod?.id, name: "db-01", host: "10.0.1.31",
                                username: "root", password: "demo",
                                defaultRemotePath: "/var/lib/backups",
                                quickIndex: 1, sortIndex: 1),
                        SSHHost(groupID: dev?.id, name: "staging", host: "staging.example.com",
                                port: 2222, username: "ubuntu",
                                defaultRemotePath: "/var/www/staging",
                                quickIndex: 2, sortIndex: 2),
                        SSHHost(groupID: dev?.id, name: "jenkins", host: "ci.internal",
                                username: "admin", sortIndex: 3),
                    ]
                    for host in samples { environment.sshStore.save(host) }
                    // 常用目录也造两条：抓 SFTP 快照时要能看到书签条。
                    let home = FileManager.default.homeDirectoryForCurrentUser
                    for name in ["Downloads", "Documents", "Desktop"] {
                        environment.sshStore.addBookmark(path: home.appendingPathComponent(name).path)
                    }
                }
                switch state {
                case "clipboard": environment.router.open(.clipboard)
                case "translation": environment.router.open(.translation, seed: "Hello, world.")
                case "translation-result":
                    // 抓「翻译完成」版式用：真打一次接口（设置里得配好凭据），等结果回来再截图。
                    // 超时也照旧截，那时抓到的是「按 ↩ 开始翻译」——正好也能核空态。
                    // `MACTOOLS_DEBUG_TEXT` 换例句，用来核长句折行。
                    let sample = debugEnv["MACTOOLS_DEBUG_TEXT"] ?? "Hello, world."
                    environment.router.open(.translation, seed: sample)
                    environment.translation.translate(router: environment.router)
                    for _ in 0..<25 {
                        if !environment.translation.translatedText.isEmpty { break }
                        try? await Task.sleep(for: .milliseconds(160))
                    }
                case "translation-history":
                    // 抓历史列表版式用。假记录写进当前库——排查时配合
                    // CFFIXED_USER_HOME=/tmp/... 跑，避免污染真实历史。
                    let samples = [
                        ("Hello, world.", "你好，世界。"),
                        ("Good morning.", "早上好。"),
                        ("How are you today?", "你今天好吗？"),
                        ("The quick brown fox jumps over the lazy dog.", "敏捷的棕色狐狸跳过了懒狗。"),
                    ]
                    for (source, translated) in samples {
                        environment.translationHistory.add(
                            source: source,
                            translated: translated,
                            targetLanguage: "zh-CHS"
                        )
                    }
                    environment.router.open(.translation)
                    _ = environment.translation.handle(.arrowDown, router: environment.router)
                case "calculator": environment.router.open(.calculator, seed: "23*4")
                case "calculator-recent", "calculator-history":
                    // 抓「编辑态 + 最近三条」与「历史列表」两种版式用：
                    // 两者的卡片高度必须一致（见 CalculatorModuleView.body）。
                    for (expression, result) in [
                        ("23*4", "92"), ("15% of 200", "30"),
                        ("1.5m to ft", "4.92126"), ("(3+5)*2", "16"),
                    ] {
                        environment.calculationHistory.add(expression: expression, result: result)
                    }
                    environment.router.open(.calculator, seed: "23*4")
                    if state == "calculator-history" {
                        _ = environment.calculator.handle(.arrowDown, router: environment.router)
                    }
                case "quickApps": environment.router.open(.quickApps)
                case "json", "json-collapsed", "json-java", "json-python", "json-empty":
                    // 抓 JSON 页版式用：灌一段嵌套对象，直接开开发工具窗口并停在一级 JSON 标签。
                    // `json-collapsed` 折起第一个块；`json-java` / `json-python` 切到代码生成；
                    // `json-empty` 留着看空态（含「载入示例」入口）。
                    environment.devToolsWindow.show(section: .json)
                    if state != "json-empty" {
                        environment.json.updateSource(
                            "{\"name\":\"MacTools\",\"version\":\"1.0.0\",\"tags\":[\"macos\",\"swift\",\"utility\"],\"nested\":{\"deep\":{\"value\":42,\"enabled\":true}},\"count\":1234,\"ratio\":0.85}"
                        )
                        environment.json.setOutputKind(.pretty)
                        environment.json.refresh()
                    }
                    if state == "json-collapsed", let block = environment.json.foldBlocks.first {
                        environment.json.toggleFold(rawLine: block.startLine)
                    } else if state == "json-java" {
                        environment.json.setOutputKind(.java)
                    } else if state == "json-python" {
                        environment.json.setOutputKind(.python)
                    }
                    if let window = NSApp.windows.first(where: { $0.title == "MacTools 开发工具" }) {
                        target = window
                    }
                case "codec", "codec-base64", "codec-unicode", "codec-jwt":
                    // 抓四页版式用：先开窗口，再摆状态。
                    // 顺序不能反 —— `input` 的读写都落在当前页签的槽位上。
                    environment.devToolsWindow.show(section: .codec)
                    switch state {
                    case "codec-base64":
                        environment.codec.tab = .base64
                        environment.codec.input = "MacTools 编解码 · 全部本地运算，不上传"
                    case "codec-unicode":
                        environment.codec.tab = .unicode
                        environment.codec.input = "中文转 Unicode，ASCII 原样保留"
                    case "codec-jwt":
                        environment.codec.tab = .jwt
                        environment.codec.input = CodecDebugSeed.jwt
                    default:
                        environment.codec.tab = .url
                        environment.codec.input =
                            "https://example.com/search?q=mac tools&lang=zh-CN#results"
                    }
                    if let window = NSApp.windows.first(where: { $0.title == "MacTools 开发工具" }) {
                        target = window
                    }
                case "crypto", "crypto-aes", "crypto-rsa":
                    environment.devToolsWindow.show(section: .crypto)
                    switch state {
                    case "crypto-aes":
                        environment.crypto.tab = .aes
                        environment.crypto.aesInput = "The quick brown fox jumps over the lazy dog."
                        environment.crypto.aesKey = "0123456789abcdef"
                        environment.crypto.aesIV = "fedcba9876543210"
                    case "crypto-rsa":
                        // 生成密钥是秒级异步：给足时间再截，否则抓到的是"正在生成密钥…"。
                        environment.crypto.tab = .rsa
                        environment.crypto.generateRSAKey(size: .bits2048)
                        for _ in 0..<40 {
                            if !environment.crypto.rsaPublicPEM.isEmpty { break }
                            try? await Task.sleep(for: .milliseconds(150))
                        }
                        environment.crypto.rsaInput = "MacTools"
                    default:
                        environment.crypto.tab = .hash
                        environment.crypto.hashInput = "MacTools"
                    }
                    if let window = NSApp.windows.first(where: { $0.title == "MacTools 开发工具" }) {
                        target = window
                    }
                case "imageTools", "imageTools-base64", "imageTools-base64-encode",
                     "imageTools-jpeg", "imageTools-palette",
                     "imageTools-qr", "imageTools-qr-recognize":
                    environment.openToolWindow(.imageTools)
                    if let url = ImageDebugSeed.writeSamplePNG() {
                        switch state {
                        case "imageTools-base64":
                            environment.imageTools.model.tab = .base64
                            environment.imageTools.model.base64Direction = .decode
                            if let text = ImageDebugSeed.sampleBase64(from: url) {
                                environment.imageTools.model.base64Text = text
                            }
                        case "imageTools-base64-encode":
                            environment.imageTools.model.tab = .base64
                            environment.imageTools.model.base64Direction = .encode
                            environment.imageTools.model.loadBase64Source(url: url)
                        case "imageTools-qr":
                            environment.imageTools.model.tab = .qr
                            environment.imageTools.model.qr.mode = .generate
                            environment.imageTools.model.qr.text = "https://mactools.dev"
                        case "imageTools-qr-recognize":
                            environment.imageTools.model.tab = .qr
                            environment.imageTools.model.qr.mode = .recognize
                            if let qrURL = ImageDebugSeed.writeSampleQR("MacTools 二维码识别") {
                                environment.imageTools.model.qr.load(url: qrURL)
                            }
                        case "imageTools-jpeg":
                            // 一步到位：转格式 + 缩放 + 降质量，验证合并后的单次编码。
                            environment.imageTools.model.load(url: url)
                            environment.imageTools.model.targetFormat = .jpeg
                            environment.imageTools.model.quality = 0.6
                            environment.imageTools.model.maxEdge = .px1280
                        case "imageTools-palette":
                            // 验证 PNG 减色：这是 PNG 唯一能真正压下来的旋钮。
                            environment.imageTools.model.load(url: url)
                            environment.imageTools.model.palette = .p256
                        default:
                            environment.imageTools.model.load(url: url)
                        }
                    }
                    // 等转换 / 解码跑完（150ms 防抖 + 后台编码），否则抓到的是"正在…"。
                    for _ in 0..<40 {
                        let model = environment.imageTools.model
                        let busy: Bool
                        switch model.tab {
                        case .convert:
                            busy = model.outputByteCount == nil && model.conversionError == nil
                        case .base64:
                            busy = model.base64Direction == .decode
                                ? model.decoded == nil && model.base64Error == nil
                                : model.base64Source == nil && model.base64EncodeError == nil
                        case .qr:
                            switch model.qr.mode {
                            case .generate:
                                busy = !model.qr.text.isEmpty
                                    && model.qr.qrPNG == nil && model.qr.generateError == nil
                            case .recognize:
                                busy = model.qr.source != nil && model.qr.isRecognizing
                            }
                        }
                        if !busy { break }
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                    if let window = NSApp.windows.first(where: { $0.title == "MacTools 图片工具" }) {
                        target = window
                    }
                case "weather-window":
                    // 配合 MACTOOLS_DEBUG_WEATHER=1 用假数据检查 7 天预报窗口版式。
                    environment.openToolWindow(.weather)
                    if let window = NSApp.windows.first(where: { $0.title == "MacTools 天气" }) {
                        target = window
                    }
                case "colorPicker", "colorPicker-stress", "colorPicker-warp", "colorPicker-multi":
                    // 覆盖层是铺满整屏的，用假桌面而不是真屏：真屏会拍到桌面隐私内容。
                    // `colorPicker-multi` 给每块屏都铺一张假图，专门验证「多屏时 loupe 仍然只有一个」。
                    let screens: [NSScreen] = state == "colorPicker-multi"
                        ? NSScreen.screens
                        : [NSScreen.main ?? NSScreen.screens.first].compactMap { $0 }
                    let shots = screens.map {
                        ScreenCaptureShot(screen: $0, image: DebugScreenMock.image(size: $0.frame.size))
                    }
                    if let screen = screens.first, !shots.isEmpty,
                       let overlay = environment.colorPicker.debugPresent(shots: shots) {
                        // loupe 与色值卡只在鼠标移动后出现，没有这一步截出来永远是空屏。
                        try? await Task.sleep(for: .milliseconds(400))
                        if state == "colorPicker-warp" {
                            // 端到端验一次定位：把光标真正挪到屏幕上的某一点，
                            // 再看覆盖层自己算出来的视图坐标是不是同一点。
                            // 这一步能证明「loupe 跟不跟鼠标」不是靠肉眼看截图猜的。
                            PickerOverlayView.debugFollowCount = 0
                            let origin = NSEvent.mouseLocation
                            let wanted = NSPoint(x: 620, y: 430)
                            CGWarpMouseCursorPosition(
                                CGPoint(x: wanted.x, y: screen.frame.height - wanted.y)
                            )
                            CGAssociateMouseAndMouseCursorPosition(1)
                            try? await Task.sleep(for: .milliseconds(200))
                            let resolved = overlay.debugSyncPointer() ?? .zero
                            print("[warp] 目标 \(wanted) → 视图 \(resolved)"
                                  + " · 系统鼠标 \(NSEvent.mouseLocation)"
                                  + " · 窗口 \(overlay.debugWindows.first?.frame ?? .zero)")
                            // 刷新驱动是否真的在跑（窗口不上屏时它也会 tick，只是提前 return）。
                            print("[warp] 200ms 内刷新驱动 \(PickerOverlayView.debugFollowCount) 次")
                            // 层级顺序：`orderedWindows` 从前往后，loupe 的索引必须更小。
                            let ordered = NSApp.orderedWindows
                            let loupeIndex = overlay.debugLoupeWindows.first
                                .flatMap { ordered.firstIndex(of: $0) } ?? -1
                            let backdropIndex = overlay.debugWindows.first
                                .flatMap { ordered.firstIndex(of: $0) } ?? -1
                            print("[warp] 层级 loupe=\(loupeIndex) backdrop=\(backdropIndex)（越小越靠前）")
                            // 用完挪回去，别把用户的鼠标留在别处。
                            CGWarpMouseCursorPosition(
                                CGPoint(x: origin.x, y: screen.frame.height - origin.y)
                            )
                        } else {
                            overlay.debugHover(at: NSPoint(
                                x: screen.frame.width * 0.42,
                                y: screen.frame.height * 0.62
                            ))
                        }
                        if state == "colorPicker-stress" {
                            // 拖动性能判据：底图必须 0 次重绘，loupe 组面积占比 < 2%。
                            let result = overlay.debugMeasure(frames: 120)
                            let ratio = String(format: "%.2f%%", result.chromeRatio * 100)
                            let perFrame = String(format: "%.2fms", Double(result.milliseconds) / 120)
                            print("[stress] 120 帧 \(result.milliseconds)ms（\(perFrame)/帧）"
                                  + " · 底图重绘 \(result.backdropDraws) 次"
                                  + " · loupe 绘制 \(result.chromeDraws) 次"
                                  + " · 面积占比 \(ratio)")
                        }
                        // 多屏判据：覆盖层每屏一套，loupe 只有一个。
                        print("[picker] 屏 \(shots.count) · 覆盖窗口 \(overlay.debugWindows.count)"
                              + " · loupe 窗口 \(overlay.debugLoupeWindows.count)")
                        if let window = overlay.debugWindows.first { target = window }
                        overlays = overlay.debugLoupeWindows
                    }
                case "island", "screenshot", "bar": environment.showIsland()
                case "ssh", "ssh-sftp", "ssh-sftp-live", "ssh-scroll":
                    environment.openToolWindow(.ssh)
                    if debugEnv["MACTOOLS_DEBUG_SSH_SELECT"] == "1" {
                        environment.ssh.show(selecting: environment.sshStore.hosts.first?.id)
                    }
                    if state == "ssh-sftp", let host = environment.sshStore.hosts.first {
                        // 假会话：只走渲染路径，不联网，用来核对双栏版式。
                        environment.ssh.show(selecting: host.id)
                        environment.ssh.previewSFTP(for: host)
                    }
                    if state == "ssh-scroll", let host = environment.sshStore.hosts.first {
                        // 假会话 + 400 行滚回：核对终端滚动条外观（没内容不画滑块）。
                        environment.ssh.previewTerminal(for: host)
                    }
                    if state == "ssh-sftp-live", let host = environment.sshStore.hosts.first {
                        // 真连一次（配合 seed=2 的 127.0.0.1:9 必失败），核对失败态版式。
                        environment.ssh.connectSFTP(for: host)
                    }
                    // 值给 `1` 连第一台；给主机名（如 `db-01`）就连那一台 ——
                    // 核对"存了密码 + 指纹未确认"这类分支得挑特定的主机。
                    if let raw = debugEnv["MACTOOLS_DEBUG_SSH_CONNECT"], raw != "0",
                       let host = raw == "1"
                        ? environment.sshStore.hosts.first
                        : environment.sshStore.hosts.first(where: { $0.name == raw }) {
                        environment.sshStore.markConnected(hostID: host.id)
                        environment.ssh.openTerminal(for: host)
                    }
                    if let sshWindow = NSApp.windows.first(where: { $0.title == "MacTools SSH" }) {
                        // 核对滚动条是否跟随滚轮：和滚轮走同一条 `scrollUp`。
                        if let raw = debugEnv["MACTOOLS_DEBUG_SCROLL_LINES"], let lines = Int(raw) {
                            try? await Task.sleep(for: .milliseconds(500))
                            environment.ssh.debugScrollActiveTerminal(lines: lines)
                        }
                        if debugEnv["MACTOOLS_DEBUG_SSH_SHEET"] != nil {
                            // sheet 是独立子窗口，要等它挂上再换目标。
                            try? await Task.sleep(for: .milliseconds(700))
                            target = sshWindow.attachedSheet ?? sshWindow
                        } else {
                            target = sshWindow
                        }
                    }
                case "settings":
                    environment.openSettings(page: page)
                    if let settingsWindow = NSApp.windows.first(where: { $0.title == "MacTools 设置" }) {
                        target = settingsWindow
                    }                case "annotate", "annotate-real":
                    let shots: [ScreenCaptureShot]
                    if state == "annotate-real" {
                        shots = await environment.screenshot.debugCaptureShots()
                    } else if let screen = NSScreen.main ?? NSScreen.screens.first {
                        shots = [ScreenCaptureShot(screen: screen, image: DebugScreenMock.image(size: screen.frame.size))]
                    } else {
                        shots = []
                    }
                    if let first = shots.first {
                        let overlay = SelectionOverlay(
                            shots: shots,
                            onFinish: { _, _ in },
                            onCancel: {}
                        )
                        overlay.show()
                        // 选区用比例表示：x,y,w,h ∈ [0,1]，默认避开屏幕边缘。
                        let parts = (debugEnv["MACTOOLS_DEBUG_SELECTION"] ?? "0.16,0.34,0.41,0.35")
                            .split(separator: ",")
                            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                        let frame = first.screen.frame
                        if parts.count == 4 {
                            // MACTOOLS_DEBUG_TOOL=none 用来核「拖动 / 调整选区」状态（工具全部取消激活），
                            // =text 用来核文字属性（字号档位）。
                            let raw = debugEnv["MACTOOLS_DEBUG_TOOL"]
                            let tool: AnnotationTool?
                            if raw == "none" {
                                tool = nil
                            } else if let raw, let parsed = AnnotationTool(rawValue: raw) {
                                tool = parsed
                            } else {
                                tool = .rectangle
                            }
                            overlay.debugFixSelection(NSRect(
                                x: frame.width * parts[0],
                                y: frame.height * parts[1],
                                width: frame.width * parts[2],
                                height: frame.height * parts[3]
                            ), tool: tool)
                        }
                        if let window = overlay.debugWindows.first {
                            target = window
                        }
                        self.debugOverlay = overlay
                    }
                default: environment.showIsland()
                }
                // 默认 900ms 足够让 SwiftUI 铺完版式；要截"跑起来之后"的画面
                // （ssh 握手、指纹提示、传输进度）就用 `MACTOOLS_DEBUG_SNAPSHOT_DELAY_MS` 拉长。
                let settle = debugEnv["MACTOOLS_DEBUG_SNAPSHOT_DELAY_MS"].flatMap(Int.init) ?? 900
                try? await Task.sleep(for: .milliseconds(settle))
                do {
                    let window = target ?? environment.activeWindow
                    // 抓歪了先看这一行：入场动画从 6pt 细边"垂"下来，
                    // 若抓到 6 高就说明截在了动画首帧（或动画根本没推进）。
                    print("[snapshot] 目标窗口 \(window.title) frame=\(window.frame)")
                    try HUDSnapshot.capture(window: window, overlays: overlays, to: snapshotPath)
                    print("[snapshot] \(state) → \(snapshotPath)")
                } catch {
                    print("[snapshot] 失败：\(error)")
                }
                try? await Task.sleep(for: .milliseconds(300))
                if let hold = debugEnv["MACTOOLS_DEBUG_HOLD"], let seconds = Double(hold) {
                    try? await Task.sleep(for: .seconds(seconds))
                }
                exit(0)
            }
        } else if debugEnv["MACTOOLS_DEBUG_SELFTEST"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                await DebugSelfTest.run(environment: environment)
            }
        } else if debugEnv["MACTOOLS_DEBUG_FLOW"] == "shot-direct" {
            // 快捷方式路径：浮窗不在场，直接抓屏。用来对比「回车路径（先 orderOut 浮窗）」
            // 与「快捷键路径」出的覆盖层是否都能真的显示。
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(800))
                print("[direct] 触发前 level=\(environment.router.level) appActive=\(NSApp.isActive)")
                environment.screenshot.beginCapture()
                for step in 1...10 {
                    try? await Task.sleep(for: .milliseconds(200))
                    if environment.screenshot.debugOverlayWindowCount > 0 { break }
                    _ = step
                }
                print("[direct] 覆盖层状态 \(environment.screenshot.debugOverlayState)")
                if let hold = debugEnv["MACTOOLS_DEBUG_HOLD"], let seconds = Double(hold) {
                    try? await Task.sleep(for: .seconds(seconds))
                }
                exit(0)
            }
        } else if debugEnv["MACTOOLS_DEBUG_FLOW"] == "shot-real" {
            // 「真实键盘 → 回车 → 覆盖层」全链路：按键走事件队列（等同真键盘），
            // 结束后把**合成后的屏幕**抓下来，用来确认覆盖层到底有没有真的画在屏上。
            Task { @MainActor in
                let panel = environment.activeWindow
                try? await Task.sleep(for: .milliseconds(600))
                environment.showIsland()
                try? await Task.sleep(for: .milliseconds(450))
                environment.router.open(.screenshot)
                try? await Task.sleep(for: .milliseconds(250))
                print("[real] 回车前 level=\(environment.router.level) appActive=\(NSApp.isActive) panelKey=\(panel.isKeyWindow)")
                Self.postKey(36, characters: "\r", to: panel)
                for step in 1...16 {
                    try? await Task.sleep(for: .milliseconds(200))
                    print("[real] \(step * 200)ms overlay=\(environment.screenshot.debugOverlayWindowCount) appActive=\(NSApp.isActive)")
                    if environment.screenshot.debugOverlayWindowCount > 0 { break }
                }
                try? await Task.sleep(for: .milliseconds(500))
                Self.dumpWindowServer()
                if let path = debugEnv["MACTOOLS_DEBUG_SAVE_SCREEN"],
                   let shot = await environment.screenshot.debugCaptureShots().first,
                   let tiff = shot.image.tiffRepresentation,
                   let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                    print("[real] 合成画面已存 \(path)")
                }
                if let hold = debugEnv["MACTOOLS_DEBUG_HOLD"], let seconds = Double(hold) {
                    let deadline = Date().addingTimeInterval(seconds)
                    while Date() < deadline {
                        try? await Task.sleep(for: .milliseconds(1000))
                        print("[hold] \(environment.screenshot.debugOverlayState)")
                    }
                }
                exit(0)
            }
        } else if debugEnv["MACTOOLS_DEBUG_FLOW"] == "shot-enter" {
            // 「点开截图浮层 → 回车」链路自查：不依赖真实按键，直接驱动路由。
            Task { @MainActor in
                let t0 = CFAbsoluteTimeGetCurrent()
                func stamp() -> String { String(format: "%.0fms", (CFAbsoluteTimeGetCurrent() - t0) * 1000) }
                try? await Task.sleep(for: .milliseconds(500))
                environment.showIsland()
                try? await Task.sleep(for: .milliseconds(400))
                environment.router.open(.screenshot)
                print("[flow] t=\(stamp()) level=\(environment.router.level) panelVisible=\(environment.grid.panel.isVisible)")
                _ = environment.router.handle(.enter)
                print("[flow] t=\(stamp()) 回车已派发，level=\(environment.router.level)")
                for step in 1...24 {
                    try? await Task.sleep(for: .milliseconds(250))
                    let count = environment.screenshot.debugOverlayWindowCount
                    print("[flow] t=\(stamp()) overlayWindows=\(count) level=\(environment.router.level) panelVisible=\(environment.grid.panel.isVisible)")
                    if count > 0 || step == 24 { break }
                }
                exit(0)
            }
        } else if debugEnv["MACTOOLS_DEBUG_FLOW"] == "translate" {
            // 「⌥T 取词」链路自查：只跑取词本身（不触发授权弹窗），
            // 核对失败时归到哪一类原因（未授权 / 安全输入 / 真的没选中）。
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                let permissions = environment.permissions
                print("[flow] accessibility=\(permissions.isAccessibilityTrusted) signature=\(permissions.codeSignatureKind) runFromTerminal=\(permissions.isRunFromTerminal) front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "nil")")
                let result = await TextSelectionService.readSelection()
                switch result {
                case .success(let text):
                    print("[flow] 取词成功，长度=\(text.count) 首行=\(text.split(separator: "\n").first.map(String.init) ?? "")")
                case .failure(let failure):
                    print("[flow] 取词失败 \(failure) → \(failure.errorDescription ?? "")")
                }
                exit(0)
            }
        } else if debugEnv["MACTOOLS_DEBUG_AUTOOPEN"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                environment.showIsland()
                try? await Task.sleep(for: .milliseconds(700))
                self.dumpHUDSnapshot(environment)
            }
        }
        #endif
    }

    #if DEBUG
    /// 直接把 WindowServer 的窗口表打出来：分辨「窗口没上屏」和「整个屏幕列表都是空的」。
    static func dumpWindowServer() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        print("[ws] onScreen 窗口总数=\(onScreen.count)")
        for item in onScreen.prefix(12) {
            let bounds = item[kCGWindowBounds as String] as? [String: Any] ?? [:]
            print("[ws]  #\(item[kCGWindowNumber as String] ?? 0) pid=\(item[kCGWindowOwnerPID as String] ?? 0) layer=\(item[kCGWindowLayer as String] ?? 0) bounds=\(bounds) owner=\(item[kCGWindowOwnerName as String] ?? "-")")
        }
        let mine = onScreen.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }
        print("[ws] 本进程 onScreen 窗口=\(mine.count)")
        for item in mine {
            let bounds = item[kCGWindowBounds as String] as? [String: Any] ?? [:]
            print("[ws]  本进程 #\(item[kCGWindowNumber as String] ?? 0) layer=\(item[kCGWindowLayer as String] ?? 0) bounds=\(bounds) alpha=\(item[kCGWindowAlpha as String] ?? 0)")
        }
    }

    /// 合成按键：投进应用事件队列，让局部监视器 + 窗口派发完整走一遍（等同真实键盘）。
    static func postKey(
        _ keyCode: UInt16,
        characters: String,
        to window: NSWindow,
        flags: NSEvent.ModifierFlags = []
    ) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: NSPoint(x: window.frame.midX, y: window.frame.midY),
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    /// 无 GUI 交互时的自检输出：确认面板确实上屏且拿到 key。
    @MainActor
    private func dumpHUDSnapshot(_ environment: AppEnvironment) {
        let panel = environment.activeWindow
        print("=== HUD snapshot ===")
        print("screens:", NSScreen.screens.map { NSStringFromRect($0.frame) })
        print("level:", environment.router.level)
        print("panelVisible:", panel.isVisible)
        print("panelKey:", panel.isKeyWindow)
        print("panelFrame:", NSStringFromRect(panel.frame))
        print("alpha:", panel.alphaValue)
        print("firstResponder:", String(describing: panel.firstResponder))
        print("activeModule:", environment.router.currentModule?.rawValue ?? "none")
        print("text:", environment.router.text)
        print("====================")
    }
    #endif

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 设置写入是合并提交的（见 `SettingsStore.persist`）：退出前把还攒着的那几笔落库，
    /// 否则「改完设置立刻 ⌘Q」会丢掉最后 200ms 内的改动。
    func applicationWillTerminate(_ notification: Notification) {
        environment?.settings.flush()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}
