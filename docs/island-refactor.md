# MacTools 灵动岛重构方案 v2

> 相较 v1 的根本变化：**从「单窗口多状态」改为「常驻网格 + 按需浮层」**。
> 网格只负责发现与排布，工具各自是独立窗口，用完即销毁。
> 本文是实现依据，标注「待定」的条目需要产品决策。

---

## 0. 本轮确认

| # | 决策 | 影响 |
| --- | --- | --- |
| 1 | 悬停展开**不抢键盘焦点** | 网格永不成为 key window |
| 2 | **去掉 ⌥Space**，网格纯鼠标激活 | `Action.toggleHUD` 删除，全局唤起键不再存在 |
| 3 | 天气暂缓，先做**快捷应用 + 日历** | 不引入网络与定位权限 |
| 4 | 网格常驻内存，**每次激活不重新渲染** | 动画改走 CALayer，视图不依赖展开状态 |
| 5 | 工具**各自独立浮层**，关窗释放资源 | 单窗口多层级模型作废 |
| 6 | 充分利用 macOS 动画 / Liquid Glass / 双主题 | 视觉层重做 |
| 7 | 设置页重构，**每个有浮层的工具可绑快捷键** | 设置页新增「工具快捷键」区块 |
| 8 | 回车语义**按工具配置**，不统一 | `ToolSpec.commitsAndCloses` |
| 9 | 工具浮层**从岛下方垂下**，顶部贴齐屏幕 | 需 44pt 刘海肩部 |
| 10 | **Tab 切工具彻底删除** | `SpotlightBarView` 只留输入框 |
| 11 | 网格**没有键盘入口**，接受 | 鼠标发现层 + 快捷键快车道 |

### 决策 1 + 2 + 11 的合并结论

> **网格是纯鼠标的发现层，键盘完全走工具快捷键。**
> 因此「键盘用户列举所有功能」这条能力被有意放弃——这是明确取舍，不是遗漏。
> 如果以后反悔，恢复成本很低：给 `HotkeyManager` 加回一个 `.showGrid` 的 `Action` 即可，
> 但**不要**默认绑定任何键位。

### 决策 8 的具体配置

| 工具 | `↩` 行为 | `commitsAndCloses` |
| --- | --- | --- |
| 剪贴板 | 粘贴到前台应用 | `true` |
| 计算器 | 结果键入到光标处 | `true` |
| 翻译（无译文） | 发起翻译 | `false` |
| 翻译（有译文） | 译文键入到光标处 | `true` |
| JSON | 格式化（原地变换） | `false` |
| 日历 / 快捷应用 | 无操作 | — |

翻译的两次回车本来就是现有行为，这次只是把「第二次之后关窗」写进规则。

---

## 1. 架构总览

三类窗口，生命周期完全不同——这是本次重构的核心。

| 对象 | 数量 | 生命周期 | 能否成为 key | 内容 |
| --- | --- | --- | --- | --- |
| `IslandGridPanel` | 1，常驻 | 启动时创建，**永不销毁** | 否 | `IslandGridView` |
| `ToolPanel` | 0..1 | 打开时创建，**关闭即销毁** | 是 | `ToolPageView` |
| `SettingsWindow` | 0..1 | 现有实现 | 是 | 设置页 |

```
AppEnvironment
 ├─ IslandGridController ──── IslandGridPanel（常驻）
 │                             └─ NSHostingView(IslandGridView)  ← 只建一次
 ├─ NotchSensor（全局 mouseMoved，无窗口）
 ├─ ToolPanelController（按需建/销）
 │                             └─ ToolPanel: KeyboardHUDPanel 子类
 │                                  └─ NSHostingView(ToolPageView)
 └─ HUDRouter（只管工具浮层 + 键盘派发）
```

关键点：

- 网格与工具浮层**不共用窗口**，也不共用状态机。网格关掉、浮层弹出是两个独立动作。
- `KeyboardHUDPanel` 的 `canBecomeKey` 动态切换机制**原样保留**，只是从「唯一面板」变成「每个 ToolPanel 各持一份」。粘贴时序（`closeForAction`）不受影响。
- `IslandGridPanel` 是另一个轻量 NSPanel，`canBecomeKey` 恒为 `false`，永远不抢焦点。

---

## 2. HUDRouter 从三态简化为两态

原来：`hidden / bar / module`。`bar` 是工具条空态，`module` 是功能页，Tab 在两者间循环。

现在工具条不存在了，网格取代了 `bar`，且网格根本不归 router 管。所以：

```swift
enum Level {
    case hidden
    case module(ModuleID)
}
```

**可以整体删除的代码**（约 120 行）：

| 成员 | 原因 |
| --- | --- |
| `Level.bar` | 网格取代 |
| `cycle(by:)` | Tab 切工具**已确认删除** |
| `handleInBar(_:)` | 同上 |
| `switchTo(_:)` | 同上 |
| `orderedModules` / `primaryModule` 的读取 | 顺序改由网格布局表达 |
| `⌘1–N` 切工具分支 | 同上 |
| `SpotlightBarView.inputWidth` 里的按钮宽度计算 | 圆钮删除 |

**保留不动**：`applyText` / `setText` / `textToken` / `focusToken` / `flashStatus` / `closeForAction` / `dismissImmediately` / `handleFocusLoss` / `requestFocus`。这些是和粘贴时序、输入框同步绑死的，一行都别碰。

新增：

```swift
func open(_ tool: ModuleID, seed: String? = nil)   // 建窗 → 定位 → 进模块 → 抢焦点
func close()                                       // 淡出 → orderOut → 销毁窗口
func launch(_ tool: ModuleID)                      // 无浮层的动作型工具（截图）
```

`router.panel` 的类型从 `KeyboardHUDPanel` 改为 `ToolPanel?`（子类，API 一致）。

---

## 3. 网格：常驻、零重渲染

目标是「第二次之后的每一次展开，CPU 开销接近一个 `orderFront`」。

### 3.1 视图不依赖「是否展开」

这是零重渲染的前提。SwiftUI 只要 body 里读了「可见性」这个状态，展开就是一次全量 diff。

**禁止**：

```swift
if isVisible { grid }                    // 条件插入/移除子树
ForEach(tiles) { ... }.id(level)         // 身份变化 = 全量重建
.opacity(isOpen ? 1 : 0)                 // 读展开状态
```

**允许**：视图树恒定，开合只体现在**窗口层**：

```swift
// 打开：只做这三件事，不碰 SwiftUI 状态
window.orderFrontRegardless()
animateLayerIn(hostingView.layer)        // CASpringAnimation
window.alphaValue = 1
```

### 3.2 开合动画走 CALayer，不驱动 SwiftUI

```swift
func animateLayerIn(_ layer: CALayer) {
    let spring = CASpringAnimation(keyPath: "transform")
    spring.fromValue = CATransform3DMakeScale(0.94, 0.62, 1)
    spring.toValue = CATransform3DIdentity
    spring.mass = 1
    spring.stiffness = 260
    spring.damping = 22
    spring.duration = spring.settlingDuration   // 让弹簧自己算时长
    layer.add(spring, forKey: "open")
}
```

- 锚点在顶部中心：`layer.anchorPoint = CGPoint(x: 0.5, y: 1)`，并把 `position` 同步补回差值（macOS 是左下原点）。
- 配合 `NSAnimationContext` 的 `animator().alphaValue` 做透明度。
- 这是纯 GPU 路径，不触发 layout、不重新求值 body、不分配视图。
- 玻璃材质在缩放期间由系统按屏幕坐标采样，视觉上不会跟着糊。

**为什么不用 `NSWindow.setFrame(_:animate:)`**：系统那个动画时长不可控，且每帧都要走 WindowServer 的 resize 路径，比 CALayer 贵一个数量级。

### 3.3 局部状态隔离

- `hoveredTile` 放在 `IslandTileView` 自己的 `@State` 里，用 `.onHover` 更新。这样鼠标在格子上移动只重算那一个格子的 body。
- 拖动会话是唯一需要全局状态的场景，放在 `IslandDragController`（`@Observable`），且只在拖动期间被订阅。
- 日历/快捷应用的「当前月份」「应用列表」由各自的 controller 持有，网格 body 只读它们的稳定引用。

### 3.4 图标预渲染

15 个 88×88@2x 图标若每次 body 求值都调 `NSWorkspace.icon(forFile:)`，会卡在磁盘 IO 上。

```swift
final class IconCache {
    private let cache = NSCache<NSString, NSImage>()
    func icon(for path: String, size: CGFloat) -> NSImage   // 命中直接返回
}
```

- 定尺寸预缩放，不要缓存原图再让 SwiftUI 缩。
- 快捷应用图标在**扫描完成时**一次性预热，不在渲染路径上。
- 内存估算：15 × 176²×4B ≈ 1.9MB，可接受；若紧张降到 64×64（约 1MB）。

### 3.5 预算

| 指标 | 目标 | 测量方式 |
| --- | --- | --- |
| 展开一次的 CPU | < 3ms，且无堆分配 | Instruments Time Profiler |
| 展开动画帧率 | 60fps（ProMotion 屏 120fps） | Xcode GPU 帧捕获 |
| 常驻内存增量 | < 8MB | `footprint` |
| 空闲 CPU | < 0.1%（不含剪贴板轮询） | Activity Monitor 5 分钟均值 |
| mouseMoved 单次处理 | < 5µs | 早退路径只做一次 `CGRect.contains` |

---

## 4. 工具浮层

### 4.1 结构

浮层与网格同一锚点：**顶边贴齐屏幕顶**，从刘海处垂下。视觉上是「网格换成了功能页」，没有位移跳跃。

```
ToolPanel (820 × H, 顶部 y = screen.maxY)
 ├─ 44pt 刘海肩部   左：工具图标 + 名称   右：⎋ 提示 / 快捷键角标
 ├─ 58pt 搜索框（SpotlightBarView 去掉圆钮，宽度拉满 788）
 ├─ 12pt 间距
 ├─ 内容卡片（现有 *ModuleView，788 宽，左右布局原样保留）
 └─ 16pt 底部留白

H = 44 + 58 + 12 + cardH + 16
  剪贴板 cardH=400 → 530（与现状 540 几乎一致）
```

**肩部是必须的**：刘海在屏幕顶部正中占 37pt，如果搜索框贴顶，输入光标会被物理遮挡。
无刘海屏肩部收窄到 12pt，其余不变。

「左右布局与现有一致」——剪贴板已经是 `HStack { 列表 300 + 预览 flex }`，翻译是上下双卡，计算器是单卡，JSON 是代码视图。这些都**零改动**。

`SpotlightBarView` 去掉圆钮后，输入框宽度就是 788 全长，原来那段 `inputWidth` 计算整块删除。

### 4.2 生命周期

```swift
func open(_ tool: ModuleID, seed: String?) {
    grid.close(animated: true)                 // 网格先收，避免两个窗口叠着
    let panel = ToolPanel(tool: tool)          // 建窗 + 装 NSHostingView
    panel.positionOnActiveScreen()
    panel.engageKeyboard()
    router.panel = panel
    router.level = .module(tool)
    controllers[tool]?.didEnter(router: self)
    requestFocus()
}

func close() {
    guard !isDismissing else { return }
    isDismissing = true
    let tool = currentModule
    panel?.releaseKeyboard()
    panel?.fadeOutAndOrderOut(duration: 0.14) { [weak self] in
        guard let self else { return }
        tool.map { controllers[$0]?.didLeave(router: self) }
        panel?.teardown()                      // 摘 contentView，释放 NSHostingView
        panel = nil
        level = .hidden
        isDismissing = false
    }
}
```

`teardown()` 必须做三件事，否则会漏内存：

1. `contentView = nil`（NSHostingView 持有整棵 SwiftUI 树，不断开就活着）；
2. 取消该工具 controller 里所有 `Task`（搜索防抖、翻译请求、历史加载）；
3. `orderOut` 之后再 `close()`，让 NSPanel 被释放。

### 4.3 关闭条件

| 触发 | 处理 |
| --- | --- |
| 失焦 | **160ms 二次确认**后再关（沿用现有 `handleFocusLoss` 的延迟模式，否则自己让出 key 会误关） |
| `Esc` | 直接关 |
| 回车提交 | 按 `ToolSpec.commitsAndCloses` 决定（配置见 §0） |
| 点击浮层外 | 关 |
| 再次悬停网格并点另一个工具 | 先关旧窗再开新窗 |

### 4.4 粘贴时序（最容易踩坏的地方）

现在窗口是临时创建的，`PasteService.paste` 绝不能出现「窗口还没离场就合成 ⌘V」。
`closeForAction` 的顺序必须是：

```
releaseKeyboard() → alpha 动画 → orderOut（同步生效）→ 执行 action（合成 ⌘V）→ teardown()
```

`orderOut` 是同步的，是这条链路的唯一可靠锚点。**不要**在 `orderOut` 之前 `teardown`，否则窗口对象在动画回调里已经没了。

---

## 5. 视觉规范

### 5.1 双主题取值

| 元素 | 深色 | 浅色 |
| --- | --- | --- |
| 岛体外壳 | `glassEffect(.regular)` + `white 0.02` | 同（系统自动反相） |
| 岛体描边 | `white 0.10` @0.5pt | `black 0.08` @0.5pt |
| 组件底板 | `white 0.06` | `black 0.04` |
| 组件描边 | `white 0.08` | `black 0.06` |
| 主文字 | `white 0.92` | `black 0.88` |
| 次文字 | `white 0.55` | `black 0.55` |
| 悬停态 | `white 0.05` 叠加 | `black 0.04` 叠加 |
| 强调选中 | `accentColor 0.16` 填充 + `0.35` 描边 | 同 |

现有 `SolidSurface` / `GlassBackground` 已内置 `colorScheme` 分支与 `reduceTransparency` 降级，**直接用，不要另写一套**。

### 5.2 Liquid Glass 的使用边界

- 只给**浮动层外壳**：网格外壳、工具浮层外壳、设置页侧栏。
- **不叠玻璃**：格子里、卡片里都用 `solidSurface`。两层玻璃互相采样会发灰，且每多一层就是一次 backdrop 采样，直接顶穿性能预算。
- 网格外壳圆角：顶边 0（贴屏幕顶），底边 28 连续圆角。
- 工具浮层：四角 28（浮在屏幕中间时四角都要圆）。

### 5.3 动画清单

| 场景 | 做法 |
| --- | --- |
| 网格开合 | `CASpringAnimation`（§3.2） |
| 格子悬停 | `matchedGeometryEffect` 背景 + `spring(0.22, 0.86)` |
| 点击图标 | `symbolEffect(.bounce)` + `scaleEffect(0.94)` 按压反馈 |
| 拖动落位 | `spring(0.30, 0.80)`，略微过冲提示「已吸附」 |
| 工具浮层出现 | `CASpringAnimation` 缩放 0.96→1 + 透明度，锚点顶部 |
| 设置页切页 | 内容 `opacity` + `offset(y: 6)` 交错入场，40ms 错开 |
| 数字变化（计算器/计时） | `contentTransition(.numericText())` |
| 侧栏选中 | `matchedGeometryEffect` 药丸滑块 |

全部走 `Motion.resolve(_:reduceMotion:)`，开启「减弱动态效果」时降级为交叉淡化。
「降低透明度」时 `glassEffect` 全部退回 `windowBackgroundColor` 实色（现有封装已做）。

---

## 6. 网格布局

沿用 v1 的数值，去掉顶部搜索框后高度重算：

```
columns = 8 · cell = 88 × 88 · gap = 12
content  = 8×88 + 7×12 = 788
islandW  = 788 + 2×16 = 820
rowPitch = 100

gridH(n) = 44(刘海肩部) + 8 + (n×88 + (n-1)×12) + 16
5 行 → 556pt，6 行 → 656pt（上限）
```

`GridSpan` / `TilePlacement` / 落位算法 / 向上紧凑化：与 v1 §7 一致，不重复。

新增一条：**布局变更时才重建视图**。`IslandGridView` 订阅 `layout`，用引用比较（`IslandLayout` 是 class 或带 `==`）避免同值刷新。

---

## 7. 快捷键

去掉 `toggleHUD` 之后，`Action` 只剩工具维度：

```swift
enum Action: Hashable, Codable {
    case module(ModuleID)          // 打开工具浮层
    var storageKey: String { "module.\(module.rawValue)" }
}
```

| 工具 | 默认 | 说明 |
| --- | --- | --- |
| 截图 | `⌥⇧4` | 动作型，无浮层，保留 |
| 翻译 | `⌥T` | 划词取词，保留 |
| 剪贴板 | 空 | 由用户录 |
| 计算器 | 空 | |
| JSON | 空 | |
| 日历 / 快捷应用 | 空 | 绑了也只是打开浮层 |

约束：

- **只对有浮层的工具开放录制**（需求 4 明确）。截图是动作型，单独一行标「动作」，不可录制。
- 冲突检测：遍历 `settings.hotkeys` 全表，同一 `Shortcut` 出现两次即抛 `conflict`（现有 `applyShortcut` 已有骨架，改遍历源即可）。
- 迁移：`hud.hotkeys` 的旧 key 映射到 `module.<id>`，`toggleHUD` 直接丢弃；写 `meta.hotkeysMigratedV2`。
- 岛内角标：有绑定的格子右下角显示 9pt 灰字 `⌥C`。

---

## 8. 新工具（本期只做两个）

### 8.1 快捷应用（3×3）

- 扫描 `/Applications`、`/System/Applications`、`~/Applications`，过滤 `.app`、排除 `.` 开头。
- 图标：后台 `Task` 取 → 定尺寸 → 进 `IconCache`。**绝不在渲染路径同步取**。
- 打开：`NSWorkspace.shared.openApplication(at:configuration:)`（不要用 `open(_:)`，那会走 URL scheme）。
- 添加：从 Finder 拖 `.fileURL` 到空格子（`.onDrop(of: [.fileURL])`）；默认预置 6 个系统 App。
- 刷新：`NSWorkspace.didLaunch/didTerminate` 通知 + 手动刷新按钮；**不装定时器**。
- 九宫格严格对齐：格子 88 + 间隔 12，容器 288×288 正好 3×3 单元。

### 8.2 日历（3×2）

- `EventKit`，`NSCalendarsFullAccessUsageDescription`（macOS 14+ 的 key，旧的 `NSCalendarsUsageDescription` 已不够）。
- 视图：左「当月迷你月历 + 今日大字」，右「今日日程最多 2 条」。
- 刷新：`EKEventStoreChanged` 通知；月历只在**打开时**校验月份是否变化，不跑定时器。
- 无权限降级：只显示月历 + 一行「授权后显示日程」，点击跳系统设置。
- 查询范围严格限制当日 ±1 天。

---

## 9. 设置页重构

### 9.1 结构

```
通用 | 灵动岛 | 工具快捷键 | 剪贴板 | 翻译 | 关于
```

- 侧栏 156pt，`ultraThinMaterial`，选中态用 `matchedGeometryEffect` 药丸滑块 + `spring(0.28, 0.85)`。
- 内容区滚动，分组卡片用 `solidSurface`，**不要**每张卡都套玻璃。
- 切页：内容 `opacity(0→1)` + `offset(y: 6→0)`，40ms 交错；`reduceMotion` 时直接切换。

### 9.2 「工具快捷键」页

一行一个工具：

```
[图标] 剪贴板            搜索历史与预览        [ ⌥C ]  [ × ]
```

- 复用现有 `ShortcutRecorder`，冲突时输入框描边变红 + 下方灰字「已被「翻译」占用」。
- 未绑定时显示「未绑定」，点击进入录制态。
- 截图独立成组，标「动作型 · 直接进入选区」，不提供录制。

### 9.3 「灵动岛」页

- 悬停触发开关
- 悬停延迟：0.1 / 0.16 / 0.25s
- 全屏 App 中禁用（默认开）
- 重置布局
- **不做**可视化网格编辑器（拖拽已在岛内完成，两处实现必然不一致）

---

## 10. 文件清单

### 新增

```
MacTools/Core/Island/
  NotchGeometry.swift        刘海 / 触发区计算（含无刘海退化）
  NotchSensor.swift          全局 mouseMoved + 三道闸门 + 240ms 离开判定
  IslandGridController.swift 网格窗口生命周期（常驻）
  IslandGridPanel.swift      轻量 NSPanel，canBecomeKey 恒 false
  IslandLayout.swift         GridSpan / TilePlacement / 落位 / 紧凑化 / 序列化
  IconCache.swift            定尺寸图标缓存
MacTools/Core/Island/UI/
  IslandGridView.swift       网格容器（无可见性分支）
  IslandTileView.swift       1×1 圆角图标 + 局部 hover 态
  IslandDragController.swift 拖动会话
MacTools/Core/Panel/
  ToolPanel.swift            KeyboardHUDPanel 子类，加 teardown()
  ToolPanelController.swift  按需建/销
  ToolPageView.swift         搜索框 + 内容（替代 HUDRootView）
MacTools/Modules/Calendar/   CalendarWidgetView + Controller
MacTools/Modules/QuickApps/  QuickAppsWidgetView + AppScanner
```

### 改动

| 文件 | 量级 | 内容 |
| --- | --- | --- |
| `HUDRouter.swift` | **大（减 120 行）** | 三态→两态，删 cycle/switchTo/handleInBar |
| `KeyboardHUDPanel.swift` | 小 | 加 `teardown()`，其余不动 |
| `SpotlightBarView.swift` | 中 | 删圆钮与宽度计算，只留输入框 |
| `HUDRootView.swift` | 删除 | 由 `ToolPageView` 取代 |
| `PanelPositioner.swift` | 中 | 加网格/浮层两套定位 |
| `HotkeyManager.swift` | 中 | `Action` 只剩 module |
| `SettingsStore.swift` | 中 | 新 key + 布局读写 + 迁移 |
| `SettingsPages.swift` | **大** | 重构导航 + 新增两页 |
| `AppEnvironment.swift` | 中 | 装配 grid controller / sensor |
| `DebugSelfTest.swift` | 中 | 断言改写（见 §13） |
| `README.md` | 小 | 交互重写 |

**完全不动**：五个 `*ModuleView` / `*Controller`、`PasteService`、`SelectionOverlay`、`AnnotationCanvas`、`ClipboardStore`、`TranslationService`。

---

## 11. 分期

| 阶段 | 内容 | 验收 |
| --- | --- | --- |
| **P0** | `IslandLayout` + 落位/紧凑化 + 迁移；`ToolPanel` 拆出；`HUDRouter` 简化 | 编译过，自检绿，旧的仍能用 |
| **P1** | 网格常驻 + CALayer 开合 + `NotchSensor` | 悬停能开，点图标能开工具浮层 |
| **P2** | 拖拽排序 + 快捷键泛化 + 设置页「工具快捷键」 | 布局可拖、可绑键 |
| **P3** | 快捷应用 + 日历 | 异构尺寸混排稳定 |
| **P4** | 双主题校对 + 设置页动效 + 性能实测 + 自检补齐 | 达标 §3.5 预算 |

P0 不碰 UI，P1 不加新工具。

---

## 12. 风险

| 风险 | 影响 | 处置 |
| --- | --- | --- |
| 临时窗口 + 粘贴时序 | **高** | `orderOut` 之后再合成 ⌘V；`teardown` 放在回调最后 |
| 失焦关闭误触发 | 高 | 160ms 二次确认（现有模式） |
| SwiftUI body 读到可见性 → 每次全量重算 | 高 | 视图树恒定，开合只在窗口层（§3.1） |
| 玻璃叠玻璃掉帧 | 中 | 内容层一律 `solidSurface` |
| 全局 mouseMoved 需权限 | 中 | 先 spike 验证；不可用降级为 8Hz 轮询 |
| 漏内存（hosting 未释放） | 中 | `teardown` 三段式 + Instruments 泄漏检查 |
| 网格无键盘入口 | 中 | 已确认接受；日后加回 `.showGrid` 即可，默认不绑键 |
| 去掉 Tab 切工具 | 低 | 已确认删除 |
| `DebugSelfTest` 227 条断言大面积失败 | 中 | P0 阶段先跑基线，记录哪些断言依赖 `level == .bar` |

---

## 13. 自检补充

1. `open(tool)` → `panel.isVisible`，`level == .module(tool)`。
2. `close()` 后 `panel == nil`，`contentView == nil`，`level == .hidden`。
3. 连开连关 50 次，`footprint` 无单调增长（漏内存检测）。
4. 粘贴：`closeForAction` 回调触发时 `panel.isVisible == false`。
5. `launch(.screenshot)` 网格必须先 `orderOut`（不能入镜）。
6. 落位：目标被占 → 最近空位；无空位 → nil；紧凑化幂等。
7. 迁移：空库生成默认布局；旧 `moduleOrder` 顺序正确。
8. 快捷键冲突：同键绑两工具抛 `conflict`。
9. `pageModules` 不含 widget/action。

调试快照新增：`island-grid` / `island-hover` / `island-edit` / `island-light`。

---

## 14. 决策记录

| 问题 | 结论 |
| --- | --- |
| 回车语义 | 按工具配置（§0 表格） |
| 浮层位置 | 从岛下方垂下，顶部贴齐屏幕，44pt 刘海肩部 |
| Tab 切工具 | 彻底删除 |
| 网格键盘入口 | 不提供，接受 |

### 实现顺序上的两个提醒

1. **先删再加**。P0 阶段先把 `Level.bar` / `cycle` / `switchTo` / Tab 相关分支删干净，
   让编译错误把残留引用全部暴露出来，再开始加新代码。反过来做会在两种模型之间来回打补丁。
2. **`DebugSelfTest` 里 227 条断言中，依赖 `level == .bar` 与 Tab 循环的那批会直接失效**，
   P0 第一件事就是跑一遍基线、把这些断言标出来重写，不要等到 P4。
   实施结果：重写后共 231 条，全绿（新增网格开合、布局内核、动作型工具语义、双击延迟等断言）。

---

## 15. 实施记录（v2 已落地）

本节记录**实际写出来的东西**与前面设计的差异。设计是意图，这里是事实。

### 15.1 已完成的改动

| 模块 | 文件 | 说明 |
| --- | --- | --- |
| 模型 | `Core/Island/ModuleID.swift` | 从 `HUDRouter` 抽出，新增 `calendar` / `quickApps`，加 `presentation` / `gridSpan` / `usesTextInput` / `enterClosesPanel` |
| 布局内核 | `Core/Island/IslandLayout.swift` | `GridSpan` / `IslandPlacement` / 落位 / 上浮紧凑化 / 存档清洗 |
| 几何 | `Core/Island/IslandGeometry.swift` | 刘海反推、触发带、网格 frame、菜单栏隐藏判定 |
| 网格窗口 | `IslandGridPanel` / `IslandGridController` | 常驻，`canBecomeKey` 恒 false，开合走 CALayer 弹簧 |
| 悬停 | `NotchSensor.swift` | 全局 mouseMoved + 三道闸门 + 240ms 离开判定 + 轮询兜底 |
| 网格 UI | `IslandGridView` / `IslandTileView` / `IslandIconContent` | 绝对定位、局部 hover 态、拖动落位预览 |
| 拖动 | `IslandDragController.swift` | 位移 → 取整到格 → 合法性校验 → 松手提交 |
| 浮层 | `ToolPanel` / `ToolPageView` / `SpotlightBarView` | 按需建销，`teardown()` 摘 contentView |
| 路由 | `HUDRouter.swift` | 三态 → 两态，删除 `cycle` / `switchTo` / `handleInBar` / `back` |
| 新工具 | `Modules/Calendar` / `Modules/QuickApps` | EventKit 日历、九宫格启动器 |
| 设置 | `SettingsPages.swift` | 六页：通用 / 灵动岛 / 工具快捷键 / 剪贴板 / 翻译 / 关于 |

### 15.2 与设计不一致的地方（逐条理由）

1. **浮层肩部固定 44pt**，没有按有无刘海在 44 / 12 之间切换。
   无刘海屏上多出的 24pt 顶部留白看起来像刻意留白，而按屏幕切换会让浮层高度在换屏时变化，
   收益不抵复杂度。
2. ~~**`enterClosesPanel` 只对日历为 true**~~ → **该属性已删除**。日历改成纯组件后不再有浮层，
   "回车关窗"也就没有适用对象了；其余工具都在各自 `handle` 里决定回车行为
   （粘贴后关、求不出值时不动），路由不再兜底。
3. **截图的快捷键仍可录制**（设计表写的是"不可录制"）。它是个全局热键，`⌥⇧4` 与系统截图
   冲突时用户必须能改；禁录是能力回退，不是简化。设置页把它归到「动作」分组并注明"按下即执行"。
4. **设置页有一个只读布局预览**。设计里写"不做可视化网格编辑器"，预览不是编辑器：
   它只按真实比例缩小显示当前排列，不响应拖拽，避免两处布局实现必然分叉。
5. **拖动不做"其余格子实时让位"**，只显示虚线落位框、松手后重排。
   实时让位需要在拖动每一帧重算受影响格子的位置，且与"松手才落库"的模型冲突；
   虚线框已经能准确表达"会落到哪"。
6. **紧凑化只上移不左移**。左移会打乱用户刻意保留的分栏关系，上移是可预期的。
7. **网格窗口层级用 `.statusBar`**（高于菜单栏）。网格是从刘海垂下来的，压在菜单栏之下会露出半截。
8. **悬停感知带 10Hz 轮询兜底**。设计里说"先 spike 验证鼠标事件是否需要辅助功能"——
   这里做成两条路：全局监听可用时事件驱动、空闲零开销；返回 nil 时自动退化为轮询。
9. **删掉了两个 Tab 时代的调试钩子**（`MACTOOLS_DEBUG_FLOW=shot-key` / `tab-calc`）。
   `shot-key` 的语义是"连按两次 Tab 到截图再回车"，Tab 切工具删掉后它只会打空；
   `tab-calc` 直接就是"翻译态按 Tab 进计算器"，功能已不存在。两者保留反而误导排查。
   截图链路仍有 `shot-direct`（不建窗直采）与 `shot-real` / `shot-enter`（真实按键 → 回车）三条。

### 15.3 验证到了什么、没验证到什么

网络恢复后，SPM 依赖（GRDB / SoulverCore）能正常拉取，**真机构建与运行时自检已经跑通**。
离线类型检查作为快速回路保留（秒级反馈、不依赖网络）：

```sh
./scripts/typecheck.sh --layout     # 离线：类型检查 + 布局断言
./scripts/build.sh Debug && ./scripts/selftest.sh   # 真机：编译 + 运行 231 条断言
```

| 手段 | 覆盖 | 结果 |
| --- | --- | --- |
| `xcodebuild -configuration Debug` | 全 target 编译 + 链接 | **BUILD SUCCEEDED** |
| `xcodebuild -configuration Release` | 同上（优化打开，能暴露 Debug 掩盖的链接问题） | **BUILD SUCCEEDED** |
| `MACTOOLS_DEBUG_SELFTEST=1` 运行时自检 | 路由两态、窗口生命周期、网格布局、文本通道、存贮、标注、性能 | **231/231 通过**（连跑 3 次稳定） |
| `swiftc -typecheck` 离线全量检查（`scripts/typecheck/` 桩模块 + Xcode SDK + 宏插件） | 全部源文件，RELEASE 与 `-D DEBUG` 各一遍 | 0 error / 0 warning |
| 布局内核独立断言（`ModuleID` + `IslandLayout` + `IslandGeometry` + `PanelPositioner`） | 默认布局、越界、占用、紧凑化幂等、序列化、清洗、尺寸/位置常量 | 34/34 通过 |
| `MACTOOLS_DEBUG_SNAPSHOT` 逐界面出图（网格 / 剪贴板 / 日历 / 快捷应用 / 设置，深色 + 浅色） | 版式、对齐、文字可读性、重复提示 | 修掉 1 处重复 `⎋ 关闭`，其余无缺陷 |

**仍然只能用眼睛确认的**（自检与快照都覆盖不到）：

- 悬停触发的手感与外接屏行为（含是否需要辅助功能权限）
- 网格开合动画的锚点是否正确（`NSView` backing layer 的 anchorPoint 在 resize 时是否被复位）
- 拖拽手势与点击手势的竞争（`minimumDistance: 6` 是否够，尤其 3×3 快捷应用格子里）
- 粘贴时序在"临时窗口"下的真实表现（`orderOut → ⌘V → teardown` 链路）
- `EKEventStore` 首次授权弹窗、`NSOpenPanel` 拖入
- 240ms 离开判定在快速划过时是否误收

### 15.4 手动验收清单

```sh
./scripts/build.sh Debug && ./scripts/install.sh Debug
```

1. 鼠标停在刘海中央 0.16s → 网格垂下；横扫菜单栏不触发
2. 点剪贴板 → 网格收起、浮层从岛下方出现、输入框有光标
3. `Esc` 关闭；再开一次，观察是否有可见的重新构建卡顿（目标：无）
4. 拖动一个图标到空格 → 虚线框跟随 → 松手落位 → 重启后仍在原位
5. 给计算器绑一个快捷键 → 任意应用里按下 → 浮层直接出现
6. 剪贴板里按 `↩` → 内容粘贴到前台应用（关键：不能粘回自己的窗口）
7. 日历首次打开 → 系统授权弹窗 → 授权后出现今日日程
8. 快捷应用从访达拖一个 `.app` 进浮层 → 九宫格多一格
9. 深色 / 浅色各看一遍；打开"减弱动态效果"再展开网格（应无缩放动画）

### 15.5 真机构建之后才暴露的三个问题

类型检查（`-typecheck`）**不做链接**、也**不跑代码**，所以下面三条只有真编译真运行才会现形。
记在这里，因为每一个都不是"手滑"，而是这次架构改动带来的必然副作用。

**1. 链接失败：`Undefined symbols ... full type metadata for ToolPanel`**

`KeyboardHUDPanel.fadeOutAndOrderOut(duration:completion:)` 带 `@MainActor @Sendable` 闭包参数。
定义侧算出的 mangling 是 `(Double, (() -> ())?)`，而子类 `ToolPanel` 元数据里那个「继承来的
vtable 槽位」算出的却是 `(Double, (@isolated(any) @Sendable () -> ())?)`，两者对不上，
链接期就成了未定义符号。类型检查跑得再干净也看不到——它不生成符号表。

修法：把方法标成 `final`。final 方法不进 vtable，子类元数据不再引用它，绕开不一致；
真子类本来也不该覆写"关闭动画"这种地基行为。同类方法（`engageKeyboard` / `releaseKeyboard` /
`resetAfterDismiss`）没有闭包参数，mangling 一致，不需要动。

**2. 打开浮层后没有光标：`firstResponder` 不是 field editor**

"每次打开新建一个 `ToolPanel`" 之后，`makeKey()` 不再同步生效：窗口还没成为 key 时
`makeFirstResponder(输入框)` 只把输入框设成 responder，装不上 field editor。表现是浮层开了、
却没有光标，第一次按键也进不去。旧的常驻窗口开机就 key，所以这个问题一直不存在。

修法：`focusKeyField()` 里加一条**有界重试**（最多 5 次、每次 40ms，只在 `currentEditor() == nil`
时重试）。这是自愈式的，不做无谓 sleep。自检里对应断言「open → 输入框持有焦点」原本就是间歇性
失败（三次里挂一次），修完连跑三次全绿。

**3. 自检自身的两处错误**

- 「紧凑化幂等」原来写成 `compact(x) == x`，但 x（json 被拖到第 5 行）本来就不是紧凑态，
  一 compact 必然变——断言写错了，不是实现错了。改成「先 compact 一次 → 再 compact 是否不变」，
  并补一条「悬空块会被上提（7,4 → 7,2）」来证明它真的在干活。
- 「← 移动光标后能在中间插入」失败的原因在测试夹具：合成方向键事件时没带 `.function` 修饰符，
  AppKit 把 `\u{F702}` 当普通字符而不是 `moveLeft:`。真实键盘的方向键都带这面旗标。
  顺带给 `expect` 加了 autoclosure 的 detail 参数，失败时能直接看到实际值，不用再改代码复现。

**4. 快照里看见的重复提示**

自检只看状态，不看画面。用 `MACTOOLS_DEBUG_SNAPSHOT` 把六个界面渲成 PNG 逐个看，才发现
工具浮层的「⎋ 关闭」出现了两次：一次在肩部右上角（`ToolPageView`），一次在输入框右侧
（`SpotlightBarView.trailingHint` 的 else 分支）。并排两个"关闭"会让人以为它们不等价。

修法：输入框这一侧的提示只在**绑定了快捷键**时显示键位（回答"下次怎么直达这个工具"），
没绑定就留空；"怎么关闭"统一由肩部回答。

顺带修了快照工具本身的两个失效点（都是这次改架构带出来的）：

- 快照目标窗口在 `switch` **之前**就取了 `environment.activeWindow`，而工具浮层现在是打开时才新建，
  于是所有工具状态截到的都是背后的网格窗口。改成先让各分支自己指定、最后兜底再取。
- `MACTOOLS_DEBUG_SNAPSHOT_STATE` 缺 `island` / `calendar` / `quickApps` 三个状态，
  新界面根本截不到。已补齐（`screenshot` / `bar` 保留为 island 的别名）。

---

## 16. 第一轮真机试用后的修正

试用手感问题集中暴露在三个地方：**悬停根本不该这么难触发**、**展开方向是反的**、
**尺寸和中文名不对**。逐条记录原因，因为其中两条是"设计上想当然、实测才现形"。

### 16.1 悬停：两个独立原因叠在一起

1. **触发区只有屏幕最顶 6pt**。用户把鼠标移到刘海上时一般落在刘海中部（约 `maxY - 16`），
   根本进不了那条 6pt 细带 —— 表现就是"偶尔能弹出来"（必须一路推到屏幕绝对顶边才行）。
   改成整个刘海本体（左右各放宽 56pt）；无刘海屏用菜单栏高度作为窄带高度。
2. **停留计时被鼠标微动不断重置**。旧逻辑是"位移 > 4pt 就重排计时"，本意是排除"路过"，
   实际效果是光标在触发区里抖一下就回 0，160ms 永远攒不满。改成"进入触发区开始计时、
   离开才取消"，判定的是停留时长而不是静止程度。

其余闸门不变：按住鼠标键不触发；`Esc` 或移出岛后 240ms 收起。

### 16.2 展开动画：CALayer 锚点在 NSView 里不可靠

原来的做法是把 backing layer 的 `anchorPoint` 挪到顶边再缩放，注释里写着"从刘海长出来"。
实测方向是从下往上 —— 因为 `isGeometryFlipped` 只反映图层**自身**设置，而等效朝向取决于
祖先链（`NSHostingView` 是翻转视图，它的图层在翻转的父层里，y 轴实际是向下的），
所以 `anchorPoint.y = 1` 落在**底边**。

现在改成直接动画**窗口 frame**：顶边固定在屏幕顶，只改高度（6pt → 全部）。屏幕坐标是
y 向上、定义明确的，方向由几何保证，不再依赖任何翻转推断。附带好处是网格视图本身有固定
frame，窗口变矮只是裁剪它，SwiftUI 不会重新布局 —— 依然满足"开合不重渲染"的初衷。

### 16.3 尺寸收紧

| 参数 | 旧 | 新 |
| --- | --- | --- |
| 格子 cell | 88 | 76 |
| 间距 gap | 12 | 8 |
| 左右边距 | 16 | 12 |
| 圆角 | 28 | 22 |
| 岛宽 / 内容宽 | 820 / 788 | 688 / 664 |
| 1×1 图标字号 | 25 | 21 |
| 九宫格图标 | 44 | 38（`size * 0.52`，跟着格子走） |

网格不再与浮层内容宽相等：浮层放的是列表和代码，宽度该另算，两者本来就不必对齐。

### 16.4 快捷应用名：只能从 Spotlight 拿

中文系统上 `Music.app` 应该显示「音乐」，但：

- `Bundle.localizedInfoDictionary` → `Music`（英文）
- `FileManager.displayName(atPath:)` → `Music.app`
- `LSCopyDisplayNameForURL` → `Music.app`

原因是 macOS 的系统应用**不再自带 `InfoPlist.strings`**（`Notes.app/zh_CN.lproj` 里只有
`WelcomeScreenDisclaimer.rtf`），本地化名只存在 LaunchServices / Spotlight 的索引里。
`NSMetadataItem` 的 `kMDItemDisplayName` 拿到的是 `备忘录.app`，去扩展名即可：
邮件 / 备忘录 / 日历 / 音乐 / 系统设置 / Safari浏览器。

代价是单次查询约 8ms，所以：先渲染文件名兜底 → 后台 `Task.detached` 批量解析 →
结果写进静态缓存并替换列表（只触发一次重绘）。渲染路径上不碰 IO。

### 16.5 日历降级为纯组件

需求变了：只要本月、要星期和农历、全中文、不要内页也不要快捷键。

于是给 `ModuleID` 加了第三种呈现类型 **`.widget`**（原来只有 `.page` / `.action`）：
点它不建窗、不收起网格、不参与快捷键录制。日历因此彻底脱离 EventKit ——
`EKEventStore`、日程查询、授权流程、`NSCalendarsFullAccessUsageDescription` 全部删除。

月历本身：中文标题（2026年11月）、`日一二三四五六` 表头（跟随系统首周日）、
日期 + 农历小字（初一出月名：正月/二月…，闰月标"闰"），今天用强调色块高亮。
跨零点用一个"睡到次日 0:00"的任务刷新一次，不装轮询定时器。

### 16.6 浮层高度自适应

计算器、翻译底部那片空白来自固定的 540 高。现在改成量出来：

```swift
hosting.layoutSubtreeIfNeeded()
let height = min(max(hosting.fittingSize.height, 220), 620)
panel.setContentSize(NSSize(width: panelWidth, height: height))
```

列表类工具（剪贴板 / JSON / 快捷应用）的卡片本身固定 400，量出来仍是 530+；
计算器量出来约 320，翻译约 380 —— 不再留白。`ToolPageView` 相应去掉固定高度。

### 16.7 设置页两处

- **菜单栏图标切换无效**：`NSStatusItem` 不会自己重读设置。`SettingsStore.menuBarIconMode`
  的 `didSet` 新增 `onMenuBarIconChanged` 回调，`AppEnvironment` 转发到 `refreshIcon()`。
  自检里补了一条断言（切换必须触发回调）。
- **快捷键录制控件顶出卡片**：一行里塞了"图标 + 名称 + 说明 + 冲突提示(132) + 录制(132)"，
  设置窗口只有 680 宽、减去侧栏后放不下。把冲突提示挪到独立一行，录制控件收到 108×32。

### 16.8 中文朗读不是普通话

`AVSpeechSynthesisVoice(language:)` 在语言码不在系统列表里时返回 **nil**，
而 `utterance.voice = nil` 等于"用系统默认语音"——港区/粤语系统读中文就是粤语。
现在中文固定一条候选链 `zh-CN → zh-TW → zh-HK`，第一个能用的就是普通话优先，
并把实际选中的 voice 打进 trace 日志。

> **这条归因是错的**，候选链也就没起作用。真正的根因是 `AVSpeechSynthesisVoice(language:)`
> 对所有中文码都返回同一条粤语语音（Sinji / yue-HK），见 §17.5。

---

## 17. 第二轮试用反馈

### 17.1 浮层底部没有留白

高度改成 `fittingSize` 之后，**最后一个子视图的下边界就是面板的下边界**，
之前 VStack 末尾只有 `Spacer(minLength: 0)`（测量时为 0），于是卡片直接贴上圆角切边。

补一条固定高度的占位 `Color.clear.frame(height: bottomPad)`，让 16pt 留白参与测量。
后面仍保留 `Spacer(minLength: 0)`：窗口被最小高度（220）兜住时比内容高，
这条 Spacer 负责把外壳铺满窗口，否则底部会露出一截透明。

### 17.2 「快速甩到刘海就不弹」——是状态机 bug，不是灵敏度

`hide()` 的收起动画是异步的（0.16s + completion 里 `orderOut`）。如果这段时间鼠标又回到刘海：

1. `show()` 把 `isOpen` 设回 true 并开始展开；
2. 上一轮的 completion 随后执行 `orderOut(nil)` —— **把刚打开的窗口关掉**；
3. 于是 `isOpen == true` 但窗口不可见，之后每次 `show()` 都被 `guard !isOpen` 挡掉。

表现就是"时灵时不灵，点一下菜单栏图标又好了"（菜单栏走 `toggle()`，会先把 `isOpen` 掰回 false）。
快速进出刘海的鼠标轨迹正好高频触发这个交错。

三处一起改：

| 改动 | 作用 |
| --- | --- |
| `generation` 代次计数 | completion 只在"本轮仍是最后一轮"时执行，被后续开合接管就什么都不做 |
| `show()` 的进入判断换成"窗口真的可见且不透明" | 状态与可见性不一致时自愈，而不是永久卡死 |
| `cancelAnimations(at:)` | 窗口可见时先用零时长动画终结在跑的收起，否则旧动画会在新 `setFrame` 之后继续把窗口收回去 |

**性能代价**：第一版把 `cancelAnimations` 无条件放在 `show()` 开头，网格再展开从 1.4ms 涨到 7.2ms
（自检的 ≤5ms 目标直接报警）。改成"仅当窗口可见时才取消"，常规路径回到 1.41ms。

另外补了一条 `burst` 轮询：`mouseMoved` 只在指针移动时派发，快速甩过去停住的那一刻
未必还有事件送达（尤其靠近菜单栏）。现在指针进入屏幕顶部 320pt 后按 20Hz 补盯 1.2s
（从最后一次真实事件算），中部区域完全不轮询，空闲依旧零开销。

### 17.3 日历：周一起始 + 行高均分

- 表头固定 `一 二 三 四 五 六 日`，不再跟随系统首周日；`slots` 的 leading 按
  `(weekday - 2 + 7) % 7` 算（`Calendar` 里 1 = 周日）。
- 每个星期行 `.frame(maxHeight: .infinity)`：4 行的月份行变高、6 行的月份自动收窄，
  不再"上面挤成一团、下面空一块"。
- 日期 9.5pt、农历 6.5pt，今天用 6pt 圆角强调色块。

### 17.4 快捷应用：3×2 + 滚动，管理收进设置

- `gridSpan` 3×3 → 3×2，默认布局因此从 4 行变成 **3 行**（岛高 392 → 308）。
- 组件内改三列纵向滚动，两行可视（行高 69 = (160 - 8×2 - 6) / 2）；
  去掉添加按钮，空白处用一个空 tap 手势吞掉点击 —— 既不跳内页，也不会误把整个岛关掉。
- `ModuleID.opensPageFromGrid` 新增：日历与快捷应用为 false，`AppEnvironment.activate`
  直接返回。快捷应用的浮层仍然保留（快捷键可开，可搜索启动），只是网格不再往里跳。
- 新增「设置 → 快捷应用」页：列出全部应用（图标 / 本地化名 / 路径）、上移下移、删除、
  「添加应用…」（`NSOpenPanel` 限 `.application`）、「恢复默认」，整页支持
  `onDrop(fileURL)` 从访达拖入。`QuickAppsController.move(from:to:)` 负责重排。

### 17.5 中文朗读成粤语：真正的原因

上一轮归因成"`AVSpeechSynthesisVoice(language:)` 返回 nil 导致回落系统默认"，**这是错的**。
在这台机器上实测（macOS 26 / 简体中文系统，18 个中文语音）：

```
language("zh-CN") → Sinji / yue-HK
language("zh-TW") → Sinji / yue-HK
language("zh-HK") → Sinji / yue-HK
已安装的中文语音里有 Tingting / zh-CN、Meijia / zh-TW……
```

这个初始化器对任何中文码都返回**同一个粤语语音**，而且不返回 nil，
所以"候选链 zh-CN → zh-TW → zh-HK"完全无效 —— 三条都命中同一条粤语。

改法：遍历 `AVSpeechSynthesisVoice.speechVoices()` 按 `language` 精确匹配，
同一语言里排除 `.eloquence.` 系列（Eddy / Flo / Grandma 那些玩具音），
按 `quality`（premium > enhanced > default）+ compact 加权选最优。
找不到就返回 nil，不再回落到会读错语言的默认语音。自检里加了"选中语音不能是 Sinji"的断言。

### 17.6 快捷键录制控件仍然溢出卡片

`RecorderView.intrinsicContentSize` 是 156×40，而外部 `.frame` 给的是 108×32。
`NSViewRepresentable` 的默认 `sizeThatFits` 会拿 NSView 的固有尺寸当答案，
于是部分行按 156×40 布局 —— 截图里前两行的盒子明显比后三行大 1.5 倍，直接顶出卡片右边界。

修法：实现 `sizeThatFits` 直接回报提案尺寸（提案就是外层 frame 给的），
把固有尺寸收到 118×30，行内的 `.frame` 与常量共用同一组值。

## 18. 第三轮试用反馈

### 18.1 「工具快捷键」里去掉快捷应用

宫格内点击不再跳页之后，快捷应用的浮层就没有任何入口了（`opensPageFromGrid == false`，
网格不跳；快捷键是唯一剩下的路）。留着那一行只会让用户多一个"按了没反应"的设置项，
所以直接删掉 `HotkeyManager.Action.quickApps`：

- `Action` 少一个 case，`init?(module:)` 里 `.quickApps` 归到 `return nil` 一组；
- `ToolShortcutSettingsView.pageTools` 不再按 `presentation == .page` 过滤，改成按
  `HotkeyManager.Action(module:) != nil` —— "能不能绑"由热键层说了算，设置页不再自己判断，
  以后再有这类"有浮层但没入口"的组件也不会漏。
- 旧存档里若存过快捷应用的键，读回时找不到对应 case，会被静默丢弃（`Action` 是
  `RawRepresentable`，未知 rawValue 解不出来），不需要额外迁移。

### 18.2 日历加高到 3×3

上一轮给日期行加了"均分剩余高度"，但容器只有 244×160：6 行的月份每行 22pt，
字号一放大就顶格，视觉上仍然是"标题挤在顶上、最后一行贴着底边"。

- `gridSpan` 3×2 → **3×3**（244×244），行高来到约 30pt；
- 四周留白从 9/10 提到 **12**，日期与农历字号 9.5/6.5 → **11/7.5**，行距 1 → 2；
- 今天的高亮改成"贴着内容"的圆角块（先画背景再加 `maxWidth/maxHeight: .infinity`），
  否则格子一高，那个色块就是一大片蓝补丁。

默认布局仍是 **3 行 / 岛高 308**：日历落在 (5,0)、快捷应用 (0,1)，3×3 刚好占满右侧三行。
老存档里日历可能在中间（例如 (3,1)），高度一变就多出一行 —— 新增
`island.layoutVersion`（现值 2）：旧版本升上来时跑一次 `compact()` 并把结果写回，
把"上方留洞、下方多一行"的落位抬上去。

### 18.3 点菜单栏图标：网格掉下来又立刻缩回去

`toggleIsland()` 走的是 `grid.show()`，但指针还停在菜单栏图标上 —— 那**不在**岛内。
`NotchSensor` 的 `burst` 轮询是 20Hz，展开后第一次采样就判"离开"，
240ms 后 `onExit` → 收起。观感就是"刚下来又上去了"。

根因是把两件事当成了一件：**"还没进去"** 和 **"已经离开"**。
修法是加一个 `hasEnteredIsland`：展开后先把"判离开"挂起，指针真正进入过岛内才生效；
点别处（`leftMouseDown` 在岛外）、`Esc`、打开工具浮层依旧立刻收起。
自检 13d-1 用假 `isInsideIsland` 直接驱动 `evaluate`，锁住这两条：
岛外→不收起，进岛再出岛→收起。

### 18.4 验收

| 项 | 结果 |
| --- | --- |
| `./scripts/typecheck.sh --layout` | 0 error / 0 warning，布局断言 34/34 |
| `./scripts/build.sh Debug` / `Release` | BUILD SUCCEEDED |
| `./scripts/selftest.sh` | 248/248，连跑三次稳定 |
| 快照 | 日历 3×3 深/浅色、工具快捷键页（无快捷应用行、录制控件不溢出） |

## 19. 快捷应用：列表里按住拖动排序

「设置 → 快捷应用」原来是每行右侧两个上移 / 下移箭头。条目一多，点箭头点到手酸，
所以改成**按住一行直接拖**：拖到哪一行，被拖的那一行就立刻让到那个位置，松手即落位。
箭头退到右键菜单（上移 / 下移 / 移除），给不方便拖的场景留一条精确通道。

### 19.1 为什么不用 `List` + `.onMove`

这一页是 `Form(.grouped)`：分组卡片、页脚说明、底部按钮区都是靠 Section 拼的。
为了排序把整页换成 `List` 会打散这些版式，`onMove` 又只在 List 里生效。
所以改成行级 `onDrop`，用 `dropEntered` 做实时重排 —— 观感与系统列表一致。

三个关键决定：

1. **不记"正在拖哪一行"的状态。** 最早版本用 `@State draggedID`，结果留了个尾巴：
   把行拖到窗口外松手（取消）时 `performDrop` 不会回调，那个状态永远挂着，
   之后随便拖点什么进来都会误重排一行（还会让源行永久变淡）。
   现在被拖的是哪一行**从拖拽数据里读**（`onDrag` 放的就是应用路径），
   读出来不是已知应用就什么都不做 —— 天然自愈。
2. **不做变淡。** 拖动反馈交给跟手的预览（图标 + 应用名 + `.regularMaterial` 卡片）。
   行本身不参与"被拖走"的样式，取消拖拽就不会留下视觉残留。
3. **提交是即时的。** 每挪一次就写一次 `settings.quickApps`，岛上的宫格立刻跟着变。
   代价是"拖出窗口松手"不会还原顺序（顺序已经随着拖动过程提交了）——
   这和"实时重排"是同一个设计的两面，接受。

`dropEntered` 里取字符串是异步的（`NSItemProvider.loadObject`），
但数据在本进程内，微秒级返回，重排在下一帧生效，手感上仍然是"拖到哪、哪就让位"。
外部拖进来的纯文本也会走到行级 drop，查不到对应应用就忽略；
从访达拖 `.app` 进来仍是页面级 `onDrop(fileURL)` 那条路（类型不同，互不抢）。

### 19.2 顺带加的调试入口

`MACTOOLS_DEBUG_SETTINGS=<page>`（仅 DEBUG）：把设置窗口停在指定页并保持运行，
配合 `CFFIXED_USER_HOME=/tmp/xxx` 用临时库，方便用合成的鼠标事件验证拖拽这类交互。

### 19.3 验收

用合成鼠标事件（`CGEvent` 按下 → 24 步拖动 → 松开）在真实窗口里跑通：
- 第 0 行拖到第 2 行：`[Safari, Mail, Notes, …]` → `[Mail, Notes, Safari, …]`
- 第 3 行拖到第 1 行：`Calendar` 落到第 1 位
- 顺序写回 `settings.sqlite` 的 `quickApps.items`，岛上的宫格同步为新顺序
- `typecheck` 0 error / 0 warning，`build.sh Debug`/`Release` 通过，`selftest` 248/248

## 20. 第四轮试用反馈

### 20.1 计算器：功能页与历史页高度不一致

两种形态原来各自决定卡片高度：编辑态是「结果 + 最近 + 示例」的自然高度，历史态是写死的
`ScrollView.frame(height: 200)`。于是按 `↓` 进历史，卡片立刻矮一截 —— 窗口高度是按编辑态量出来的
（见 `AppEnvironment.presentToolPanel`），多出来的那截就成了窗口底部的一片空白。

修法不是"给历史也写死一个高度"（写死就得猜一个数字，记录少的时候卡片又会空），而是让**编辑态
替两种形态定高**：

```swift
ZStack(alignment: .topLeading) {
    editor.hidden()          // 只参与测量，不绘制、不接收点击
    if mode == .history { historyList } else { editor }
}
```

- `.hidden()` 的视图仍然参与布局，所以卡片高度恒等于编辑态的自然高度；
- 历史列表去掉固定高度，改成 `.frame(maxHeight: .infinity)`，按卡片剩下的空间铺满、超出滚动；
- 结果区、示例区都加了 `maxHeight: .infinity`，编辑态在变高的卡片里也仍然"结果居中、示例贴底"。

第一次实现把 `historyList` 也放进了 ZStack 占位，结果树里多了一个**永远不会滚动的 NSScrollView**，
自检 `findVerticalScrollView` 抓到的正好是它 —— 断言「历史列表跟随高亮滚动」直接失败。
占位只留编辑态：历史列表的理想高度本来就是 0（ScrollView 在弹性轴上不贡献高度），不需要占位。

### 20.2 菜单栏图标加到五种

`MenuBarIconMode` 从 2 个 case 扩到 5 个：魔杖 / 圆点 / 剪贴板 / 截图 / 计算器，后三个直接复用
工具自己的 SF Symbol（`ModuleID.symbol` 那套命名）。菜单栏那一格只有 16pt 宽，抽象图标辨识度低，
工具图标一眼就能和"这个 App 是干什么的"对上。设置页的 Picker 改成 `ForEach(allCases)` + `Label`，
新增样式不用再改界面。

### 20.3 悬停延迟档位 0.10–0.50

`hoverDelayOptions` 由 `[0.10, 0.16, 0.25]` 改成 `[0.10, 0.15, 0.20, 0.25, 0.30, 0.40, 0.50]`，
默认 0.20；设置页的 Picker 直接由这个数组驱动。老存档里的 0.16 不在档位里，按默认 0.20 处理
（`contains(savedDelay) ? savedDelay : 0.20`），迁移不需要单独一段代码。

顺带修了同一节的说明文案：早就没有"位移小于 4pt"这道闸门了（详见 §16.2），
说明里还留着，会让人以为移动鼠标会重置计时。

### 20.4 外壳的两个角

**红框（底角旁有直角）**：不是形状画错了，是投影被窗口裁掉了。`.shadow` 会画到视图边界之外，
而窗口 frame 严格等于外壳尺寸（透明区域会吃掉菜单栏的点击，不能留白边）。投影被裁之后，圆角
外侧只剩角上一小块深色、边界还是直的 —— 看起来就是"圆角旁边有个直角"。

现在投影交给窗口自己投：`hasShadow = true`，外壳不再画 `.shadow`。窗口级投影由 WindowServer
按窗口的 alpha 形状合成，既不裁也不占 frame，窗口尺寸变化时 `invalidateShadow()` 让它重算。
实测（`screencapture` 抓真实屏幕）：底角外侧是连续的柔化渐变，没有硬边。

**绿框（顶部加向外的圆角）**：`NotchShellShape` 的顶角从"直角"改成**外扩的凹角**
（⚠️ 这一改在下一轮被回退了，原因见 §21）：

```
顶边 ─────────────────────────────┐
  ╲                               │   ← 上半段：向外张开的凹角
   ╲                              │
    │                             │   ← 下半段：直边 + 底部圆角
```

- 外扩 14pt、张开段高 26pt：走正圆弧时"外扩"在视觉上几乎看不出来（曲线在十几个点内就收回去了），
  拉长成椭圆弧才像"从屏幕顶边长出来"；
- 张开的那一段落在岛体之外，所以**窗口比岛体宽 2×14**：网格 688 → 716，工具浮层 820 → 848；
  窗口宽度变了，命中区域（`islandFrame`）自然跟着变宽，顶部那一小条也算"在岛内"；
- 设置页的布局缩略图要按 `scale` 一起缩，否则默认的 14pt 外扩会把第一行图标切掉。

### 20.5 自检新增的 5 条

- 「进出历史不改变窗口高度」+「历史列表铺满卡片高度（不再是固定 200）」—— 锁住 20.1；
- 「悬停档位覆盖 0.10–0.50 且递增」「菜单栏图标五档且符号不重复」—— 锁住 20.2 / 20.3；
- 「外壳顶角是直角、只有底角圆」（直接用 `Path.contains` 打四个角）—— 锁住 20.4 的几何前提
  （§21 回退后断言改成这一条）。

### 20.6 验收

| 项 | 结果 |
| --- | --- |
| `./scripts/typecheck.sh --layout` | 0 error / 0 warning + 布局断言 34/34 |
| `./scripts/build.sh Debug` / `Release` | BUILD SUCCEEDED |
| `./scripts/selftest.sh` | 253/253（连跑三次；新增 5 条：两态同高、历史列表不再写死 200、档位递增、图标五档、外壳顶角几何） |
| 快照 | 计算器编辑态/历史态均 846px 高（同高）；网格 1432×616；设置页浅色 |
| 真机截屏 | 底角无直角阴影，窗口投影连续柔和 |

## 21. 第五轮试用反馈：顶角外扩回退

§20.4 的外向凹角上线后第一眼就被否了。原因不难理解：凹角要在岛体外侧占 14pt，
那 14pt 是**实打实的暗色**，不是渐变 —— 在真实桌面上看，顶边两侧各挂了一小块，
既不像"从屏幕里长出来"，也破坏了矩形外壳的干净边界。

回退到 §20.4 之前的形态，并且把外扩这套东西**整条链路删掉**，不留半截参数：

| 删除项 | 原用途 |
| --- | --- |
| `IslandMetrics.topFlare` / `topFlareDrop` | 外扩宽度 / 张开段高度 |
| `IslandMetrics.shellWidth` | 窗口宽 = 岛宽 + 2×外扩 |
| `PanelPositioner.shellFlare` / `shellWidth` | 工具浮层的同一套宽 |
| `NotchShellShape.flare` / `flareDrop` | 形状里的凹角贝塞尔段 |
| `IslandGridView` / `ToolPageView` 的 `.padding(.horizontal, …)` | 给外扩让位的那圈内边距 |

现在 `NotchShellShape` 就是"上沿直角 + 下沿 22pt 圆角"，窗口宽度与可见外壳严格相等：
网格 688、工具浮层 820（改之前是 716 / 848）。形状本身只剩四段线 + 两个圆角弧，
收起动画里 6pt 高的极端尺寸也只是圆角被夹小，不会画出反向曲线。

设置页的布局缩略图同步去掉 `flare` 参数，圆角仍按 `scale` 缩。

### 21.1 验收

| 项 | 结果 |
| --- | --- |
| `./scripts/typecheck.sh --layout` | 0 error / 0 warning + 布局断言 34/34 |
| `./scripts/build.sh Debug` / `Release` | BUILD SUCCEEDED |
| `./scripts/selftest.sh` | 254/254（新增的 2 条替换了原来的"窗口宽度公式"） |
| 快照 | 网格 1376×616（= 688×2）、计算器 1640×846（= 820×2）；顶角行 alpha 全宽 255 |
| 真机截屏 | 上沿与屏幕顶边齐平、无缺口，底角投影连续 |

## 22. 新组件：系统监控（2×2）

第四节需求：网格里加一块 CPU / 内存 / 磁盘 / 网速的监控块，2×2、每格带小图标，
**只在网格可见时采样**，默认 2 秒、磁盘只读一次、间隔用 1–5 秒的滑块配置；
顺带把「设置 → 灵动岛」里那个没用的布局预览删掉。

### 22.1 数据从哪来

全部走 mach / POSIX，不引入任何依赖，也不需要权限：

| 指标 | 调用 | 说明 |
| --- | --- | --- |
| CPU | `host_statistics(HOST_CPU_LOAD_INFO)` | 整机时间片累计值（user/system/idle/nice），两次做差 |
| 内存 | `host_statistics64(HOST_VM_INFO64)` | `active + wired + compressed` ÷ 物理内存 |
| 磁盘 | `attributeOfFileSystem(forPath: "/")` | 根卷 `used / total`，**只读一次** |
| 网速 | `getifaddrs` + `if_data` | 所有 `IFF_UP`、非 `IFF_LOOPBACK` 的 `AF_LINK` 接口收/发字节，两次做差 ÷ 间隔 |

三个容易踩的点：

1. **必须按 `AF_LINK` 过滤。** 同一个接口会在 `getifaddrs` 里出现多次（IPv4 / IPv6 / link 各一条），
   按地址族全加一遍就是好几倍重复计数。回环（`lo0`）也要排掉，否则本机进程间通信能把"网速"顶到几百兆。
2. **内存别把 inactive 算进去。** 很多示例代码写的是 `active + inactive + wired + compressed`，
   那样会把"缓存文件"也算成已用，常驻 90%+，与活动监视器差得远，用户第一眼就觉得数字不对。
   这里取 `active + wired + compressed`（App 内存 + 联动 + 压缩），与活动监视器的"已用内存"接近。
3. **累计值会回绕。** CPU 滴答是 32 位、网卡计数器也是 32 位。采样间隔只有 1–5 秒，两次之间
   回绕在物理上不可能，但差值仍按 `max(delta, 0)` 夹一次——时间调整、休眠唤醒都可能让计数跳变。

### 22.2 采样器的开关只有"网格是否可见"

需求里最硬的一条是"浮层消失停止监控"，做法不是让 SwiftUI 视图去猜（`.onAppear` / `.onDisappear`
在窗口层开合时**根本不会触发**：视图树恒定，收起只是窗口 `orderOut`），而是在窗口层加一条信号：

```swift
// IslandGridController
var onVisibilityChanged: ((Bool) -> Void)?     // show() → true，hide()/hideImmediately() → false
```

`AppEnvironment` 把它接到 `systemMonitor.setVisible(_:)`。于是"停止监控"只有一条路径，
不存在"某个退出分支忘了停"：窗口都收了，回调必然发过。

采样循环本身是 `Task` + `Task.sleep(interval)`：

```
start() → Task { 取基线 · 读磁盘 → 睡 200ms → while !cancelled { 采样 · 发布 → 睡 interval } }
stop()  → task.cancel()，保留最后一次读数
```

- **200ms 的基线窗口**：CPU 与网速都是差值，没有基线第一个数字算不出来。基线在任务体开头取，
  再睡 200ms 就出第一个可信值——不用干等一整个 2 秒。
- **基线与磁盘首读放在任务体里，不放在 `start()` 里**：`getifaddrs` 有几百微秒到 1ms 的开销，
  而展开路径有硬指标（自检「网格再展开 ≤5ms」）。放进任务体后，`show()` 只是启动一个任务就返回，
  实测 1.59ms / 1.76ms，与加功能前一致。
- **收起后保留最后一次读数**：下次展开的首帧直接显示旧值，200ms 后刷新成新值，比先闪一屏 "—" 稳。

采样全部在主线程执行：`host_statistics` / `getifaddrs` 单次都是微秒级，两秒才一次，
为这点开销开线程反而要处理跨线程回灌 UI 的时序问题。

### 22.3 版式

2×2 = 160×160，四格各 80×80，中间一条 1px 细线（`primary` 的 6–10% 透明度，深浅色都成立）。
每格是"小图标 + 名称 → 数值"的一组，**整组横竖都居中**。这里踩了两次：

1. 最初把名称顶到角上、数值压到底边，中间空出一大块，看着像两件不相干的东西 → 改成整组垂直居中；
2. 但 `frame(alignment: .leading)` 只管了垂直，横向还是靠左，80pt 的格子里右半边全空着，
   观感就是"内容漏在了左上角"，用户直接指出来了 → 去掉 alignment 回到默认的 `.center`，
   名称、数值各自居中；网络格的三行先在内部左对齐（箭头成一列），再把整块居中。

网络格放不下单值，拆成 `↑ / ↓` 两行；两行共用一个 9pt 的箭头列 + 38pt 的值最小宽度，
否则 `0K/s` 和 `12.3M/s` 宽度不同，箭头每两秒会左右挪一格。

数值统一等宽字形：两秒刷一次，比例字体会让整格左右微跳。字号的取值是"最长的字符串也要放得下"——
`100%`（16pt）和 `1024M/s`（10.5pt）是各自的边界，超出走 `minimumScaleFactor`。

默认布局里它落在 (3,1)：首行是 5 个图标 + 日历（2×2），第二行是快捷应用（3×2）+ 系统监控（2×2），
刚好填满 8 列，行数仍是 3 行（岛高 308），和加功能之前完全一样。

### 22.4 单位文案

| 输入 | 输出 | 规则 |
| --- | --- | --- |
| 0.2249 | `22%` | 四舍五入到整数 |
| 147 KB/s | `147K/s` | < 1M 用 K/s，< 10 保留一位小数 |
| 24.4 MB/s | `24.4M/s` | ≥ 1M 用 M/s，< 100 保留一位小数 |
| 1024 MB/s | `1024M/s` | ≥ 100 不保留小数（小数点在这个量级只是噪声） |
| 未采样 | `—` | 占位符，不显示 0% 假装是真实读数 |

### 22.5 删掉「当前布局」预览

那一段是只读的缩略图：岛屿本身就在屏幕顶部，要看排列抬头即可，而且它跟"拖动换位"这条交互
重复。删掉 section 和 `IslandLayoutPreview`（约 40 行），腾出来的位置放系统监控的刷新间隔滑块。

### 22.6 自检新增的 6 条 + 布局断言 2 条

- 「系统监控占 2×2」「系统监控是组件型」「系统监控没有快捷键入口」「落在第二行中间 (3,1)」—— 锁住模块定义与默认落位；
- 「百分比四舍五入 / 未采样显示占位」「网速按 K/s 与 M/s 换算」—— 锁住 22.4 的格式化规则；
- 「网格展开触发监控启动 / 网格收起触发监控停止」—— 用**真实窗口回调**驱动，而不是只测采样器自己：
  `grid.show()` → 等 `isRunning` → `grid.hide()` → 等 `!isRunning`；
- 「收起后停止采样」「磁盘首次展开即有值」—— 采样次数与磁盘单次读取；
- 布局断言脚本里补「系统监控落在 (3,1)」「2×2 尺寸 160」。

### 22.7 验收

| 项 | 结果 |
| --- | --- |
| `./scripts/typecheck.sh --layout` | 0 error / 0 warning + 布局断言 36/36 |
| `./scripts/build.sh Debug` / `Release` | BUILD SUCCEEDED |
| `./scripts/selftest.sh` | 269/269（连跑三次） |
| 快照 | 深/浅色网格 1376×616；系统监控块 160×160，四格文字无截断 |
| 真机 | 间隔 3 秒连拍三张：网速 99K/s → 5.5K/s、内存 58% → 57%，磁盘恒为 22%（只读一次） |

## 23. 日历缩到 2×2（第三轮改尺寸）

### 23.1 为什么又改回去

3×3 是为了"行高够 30pt"才加的，代价是一块 244×244 的方块压在首行右侧，比旁边 5 个 76 的图标
加起来还显眼。需求是"日历也改成四宫格（2×2）、整体缩小" —— 目标其实是**让两块组件一样大**，
八个格子看起来才是一套东西。

### 23.2 160 见方里怎么塞下一个月历

可用只有 ~143pt（横竖留白 9 / 8）：标题 13、星期 9、六行每行 ~18.5。关键是**不要按面积比例缩字号**
（线性比例 0.65 会把 11pt 的日期缩到 7pt，等于看不见），而是按"放得下且认得出"重新取：

| 元素 | 3×3 时 | 2×2 现在 |
| --- | --- | --- |
| 标题 | 12 | 10.5 |
| 星期 | 9 | 7.5 |
| 日期 | 11 | 9.5 |
| 农历 | 7.5 | 6 |
| 留白 / 行距 | 12 / 2 | 9 · 8 / 1 |
| 今天高亮圆角 | 8 | 5 |

农历 6pt 是这条路上最激进的一步：再小就只剩灰点。它只在 160 见方的格子里成立，
如果以后再把日历放大，字号要跟着回去。

标题（`2026年11月`）改成**居中**：160 宽的格子里从左上角起排，整块内容会朝左下坠；
星期行和日期格本来就铺满宽度，居中后三者落在同一条中轴上。

### 23.3 布局：8 列 × 3 行必然空 5 格

内容 5（工具）+ 4（日历）+ 6（快捷应用）+ 4（系统监控）= 19 格，而 8×3 = 24。
行数压不掉：5 个工具占满首行后，快捷应用和系统监控都需要连续两行，日历也只能吃掉其中两列。
所以右下角必然留白：

```
行0: [剪][截][译][算][JSON][ 日历 ][ ]
行1: [   快捷应用   ][ 监控 ][ 日历 ][ ]
行2: [   快捷应用   ][ 监控 ][  ][  ][ ]
```

用户确认**先留着**（以后加新组件正好填进去），所以没做"收成 7 列"那种更彻底的改法
（8 列 → 7 列能把留白压到 2 格，但岛宽、落位、文档全要跟着动）。

> 后来天气（2×1）正好落在 (5,2)，把那块留白吃掉 2 格 —— 见 §24。
>
> 再后来收成 7 列，21 格严丝合缝，留白彻底归零 —— 见 §25。

### 23.4 顺手修掉的一个坑：`compact()` 会重排数组

旧实现 `placements = ordered`（按行列排序写回），所以"位置没变、数组顺序变了"，
第二次调用结果不相等 —— 幂等性靠的是巧合（旧的默认布局恰好排好序）。
日历缩到 2×2 后，右列整条空出来，json 从 (7,4) 一路提到 (7,0)，数组顺序被打乱，
自检「紧凑化幂等」立刻失败。

改成"按 (row, col) 决定**处理顺序**，但不改数组顺序"：数组顺序是用户排的工具顺序，
不该被一次上提悄悄改掉；幂等性也从"碰巧成立"变成"结构上成立"。

### 23.5 验收

| 项 | 结果 |
| --- | --- |
| `./scripts/typecheck.sh --layout` | 0 error / 0 warning + 布局断言 38/38（新增「日历与系统监控同尺寸」「紧凑化不改工具顺序」） |
| `./scripts/build.sh Debug` | BUILD SUCCEEDED |
| `./scripts/selftest.sh` | 272/272 |
| 快照 | 深/浅色网格 1376×616：日历 160×160，标题/星期/六行日期+农历均无截断 |


## 24. 天气组件（2×1）：第一次接外部数据

### 24.1 为什么是"自备 Key"

先排除了三条更省事的路：

| 方案 | 结论 |
| --- | --- |
| 读系统天气 App 的数据 | 不行。Weather.app 没有公开接口，本地只有沙盒容器里的**加密缓存**，格式随系统版本变 |
| WeatherKit（官方 SDK） | 不行。要 Apple Developer Program 会员 + App ID 开 WeatherKit capability + 签名里带 `com.apple.developer.weatherkit`；本项目是 ad-hoc 签名（`DEVELOPMENT_TEAM` 为空），调不通 |
| Shortcuts 的「获取当前天气」 | 能用，但要用户自建快捷指令、每次 1–3 秒，属于"能跑但不好用" |

所以在免费服务里选：和风（0–5 万次/月、3000+ 市县区、预警、AQI，要 Key）对比
Open-Meteo（1 万次/天、无 Key、仅非商用，中国是格点插值）、高德（约 5000 次/月、无逐小时）、
心知（免费只 370 城市）、彩云（强在分钟级降水）。要"国内准 + 有预警"就只剩和风，
于是设置页给两项：**API 地址 + 密钥**（外加城市）。

### 24.2 API 地址为什么是单独一栏

2025 年 4 月起和风把免费订阅并入按量计费，并改用**账号专属 Host**
（`xxx.re.qweatherapi.com`），公共域名 `devapi.qweather.com` 只对老账号有效。
地址是账号绑定的，不能写死，所以做成配置项而不是常量；`QWeatherClient.normalize`
会吃掉用户一起粘进来的 `https://` 和路径。填错时的报错必须说人话：

| 码 | 含义 | 界面上 |
| --- | --- | --- |
| 401 | 鉴权失败 | "API Key 无效（鉴权失败）" |
| 402 | 余额不足 | "额度或余额不足" |
| 403 | 无权限 | "请确认 API Host 与 Key 属于同一账号"（**最常见的一条**） |
| 404 | 地区不存在 | "查询的城市不存在" |

城市名 → LocationID 走一次 GeoAPI 就缓存下来（`weather.resolvedID`），
不每次刷新都查 —— 纯数字输入直接当 ID 用，换城市名才重新解析。

### 24.3 刷新策略：可见 + 10 分钟冷却

和系统监控共用同一条 `onVisibilityChanged`，但**语义不同**：监控是"可见就采样直到收起"，
天气是"可见就检查一次要不要刷新"。冷却 600 秒，冷却窗口内展开多少次都不发请求。

这不是定时器：网格一直开着也不会自己变。天气 10 分钟变不了多少，
而每次刷新是 2 个接口（实时 + 3 天），定时器只会白烧额度。
144 次/天 × 2 个接口，离 5 万次/月还不到 1%。

失败也记冷却，避免网络断了以后每次展开都卡 12 秒超时；但**保留旧快照**，
只在超过 3 小时时于右上角点一个小橙点。

### 24.4 160×76 里放什么

三列：图标（32）/ 温度 + 天气文字（自适应）/ 高低温（右对齐两行）。
温度 22pt 是这张卡片唯一的大字，其余 10.5–11pt。底部另有一行 `城市 · 时间`（§25.2）。

- 图标**不能**用 `multicolor`：多色里云是白的，浅色玻璃上直接消失；
  单色 `hierarchical` 又会把 `cloud.sun.fill` 的太阳也画成灰的。
  多层符号改用 `palette`（第一层云走主色 50%，第二层太阳/雨滴给暖/冷色），
  单层符号（`sun.max.fill`）才用 `hierarchical`。
- 高低温来自 3 天预报第一天，那个接口失败时只隐藏右列，不影响温度。
- 没有数据时温度是 `—`（**不带度数符号**：破折号和 `°` 并排时度数会飘上去，读起来像两个字符）。
- 未配置时的副标题用短句"未配置和风天气"：完整的"未填 API 地址或密钥"在 160 宽里会被压到 8pt。

### 24.5 落位

天气是 2×1，`placeFirstFree` 扫到第三行右侧 (5,2) —— 正好是 §23.3 里日历下方那块空。
右侧第 7 列仍空 3 格，行数不变（还是 3 行 / 岛高 308），所以**不用升布局版本**，
`ensureAllModules` 在旧存档上补齐就能落对位置。

### 24.6 验收

| 项 | 结果 |
| --- | --- |
| `./scripts/typecheck.sh --layout` | 0 error / 0 warning + 布局断言 42/42（新增 2×1 尺寸、天气落位 (5,2)、组件型） |
| `./scripts/build.sh Debug` / `Release` | 均 BUILD SUCCEEDED |
| `./scripts/selftest.sh` | 289/289（新增 17 条：跨度 / 落位 / 图标分段映射 / 错误码 / 地址归一化 / 10 分钟冷却 / 未配置不发请求 / 过期判定 / 缺高低温） |
| 快照 | 深/浅色网格 1376×616：天气 160×76，图标配色与三列对齐均正常；未配置态文案不截断 |

## 25. 网格收到 7 列 + 天气右下角城市/时间

### 25.1 为什么 7 列，以及为什么这次要重排而不是 `compact()`

数一遍现有内容：5 个 1×1 工具 + 日历 4 + 快捷应用 6 + 系统监控 4 + 天气 2 = **21 格**，
而 7×3 正好 21。8 列时右下角永远空 3–5 格（§23.3 那块被天气吃掉 2 格后又剩 3 格）。

收成 7 列之后：

```
行0: [剪][截][译][算][JSON][ 日历 ][ ]
行1: [   快捷应用   ][ 监控 ][  日历  ]
行2: [   快捷应用   ][ 监控 ][  天气  ]
```

（实际排出来是日历 (5,0)、快捷应用 (0,1)、监控 (3,1)、天气 (5,2)，行列都贴边、零留白。）
岛宽 688 → **604**，高度仍是 3 行 / 308。列数从此是硬上限 —— 新组件只能往第 4 行落，
`maxRows` 才是会长大的那个维度。

**列数变了，升版动作也得换。** 前两次改版（日历 3×3、缩回 2×2）只是格子变大变小，
旧落位按新尺寸摆好后 `compact()` 上提一次就能把洞填掉。这次是宽度变了：
8 列下的落位在 7 列里可能越界、也可能在第 6 列留一条孤零零的洞，而 `compact()`
只上提不左移，修不了 —— 所以 v4 升级改成 `makeDefault(order: layout.modules)`：
**工具顺序（数组顺序）保留，落位重算**。

### 25.2 天气右下角：城市名与更新时间

需求是右下角一行 `上海 · 22:13`，城市名要用接口返回的中文名。

| 来源 | 为什么不用 |
| --- | --- |
| `settings.weatherCity` | 用户填的是"朝阳""101010100"，不是展示名 |
| `weatherResolvedLabel` | 带省份（"北京市·北京"），160 宽放不下 |
| **GeoAPI 的 `location[0].name`** | 接口原样给的"上海"，正好 |

所以 `lookup` 的返回值从 `(id, label)` 扩成 `ResolvedCity{id, label, name}`，
多存一个 `weather.resolvedName`；`label` 仍然给设置页（区分同名城市）。

城市名塞进**快照**（`WeatherSnapshot.cityName`）而不是每次现读设置：
`上海 · 22:13` 描述的是"这份数据是上海的、22:13 取的"，拆成两个来源会出现
"名字已经换成新城市、温度还是旧的"。

时间取 `snapshot.updatedAt`（上次**成功**刷新的时刻），不是 `Date()`：
取当前时间的话，断网时那行字每分钟都在跳，看起来比实际新鲜。
格式固定 `HH:mm`、`en_US_POSIX` —— `Text(date, format:)` 跟随系统地区，
12 小时制下会变成 `10:13 PM`，一格宽 160 里又长又挤。

排布上踩了一个隐性的坑：一开始把城市时间塞进右侧那一列（高低温下面），
结果 `上海 · 22:13` 要 ~50pt 宽，把温度列挤到只剩 30 出头，`26°` 开始缩字号 ——
横条里最该大的字反而最先瘦。改成竖排三层：上面 HStack（图标 / 温度 / 高低温），
`Spacer`，最底下一行右对齐，城市时间独占整行宽度；温度列给 `.layoutPriority(1)` 兜底。
没有城市名（用户直接填 LocationID）时只显示时间；没有快照时整行不出现。

### 25.3 顺手修的一条自检

「默认未配置」这条断言原来读 `environment.settings`（真实库）。用户一旦在设置里填了
Key，它就会失败 —— 而这恰恰是"没配就不发请求"的唯一防线。改成用 `AppDatabase.inMemory()`
的临时设置，和库里的真实配置彻底解耦。

### 25.4 验收

| 项 | 结果 |
| --- | --- |
| `./scripts/typecheck.sh --layout` | 0 error / 0 warning + 布局断言 **44/44**（新增「7 列是硬上限」「7×3 正好装满 21 格」） |
| `./scripts/build.sh Debug` / `Release` | 均 BUILD SUCCEEDED |
| `./scripts/selftest.sh` | **291/291**（新增「右下角是城市 · 时:分」「没有城市名时只显示时间」） |
| 快照 | 深/浅色网格 **1208×616**（= 604×2）：7×3 零留白；天气卡右下角 `上海 · 19:30` 不截断 |

## 26. 悬停触发区收到岛体本身：进岛即展开

### 26.1 现象

"鼠标**靠近**刘海就弹" —— 触发区是 `notchRect.insetBy(dx: -56, dy: 0)`，缺口左右各外扩
56pt。缺口两侧那是菜单栏的空白区：鼠标从屏幕中上部斜着去点左侧菜单时，只要从那里擦过，
岛就垂下来了。用户要的很具体：**指针完全进到岛里，才展开，且不要停留等待**。

那次外扩的来源是 §16.1 的第一条 —— 但那条真正修的是**高度**（早期只取屏幕最顶 6pt 的
细带，落在刘海中部就命不中）。横向外扩是顺手加的，一直没有独立理由。

### 26.2 改法

- `IslandGeometry.triggerRect` 有刘海屏时**原样返回缺口矩形**，不内缩不外扩。
  触发区 = 收起态唯一可见的岛体，语义从"在附近"变成"在里面"。
- 无刘海屏没有可见岛体（收起后一块像素都没画），仍退化为菜单栏居中 280pt 窄带 ——
  那块区域是岛唯一会长出来的地方，用户没有别处可瞄。
- `hoverDelay` 加 **0 档并作为默认**（档位 0 / 0.10 / … / 0.50，共八档）。0 档下
  `evaluate` 直接调 `onTrigger`，不排 `Task`：少一次 actor 跳转就是少一帧，
  而"即刻"正是这个档位唯一的意义。
- 设置页文案跟着改：开关叫「鼠标移入灵动岛时展开」，Picker 叫「展开延迟」，0 档显示「立即」。

### 26.3 保留的两道闸门

1. **按住鼠标键不触发**（`!isButtonDown`）：拖着窗口 / 文件从顶部经过不会弹，这条比延迟有用得多。
2. **`hasEnteredIsland`**（§18.3）：从菜单栏图标或快捷键唤起时指针还在岛外，
   不会被 20Hz 的 `burst` 轮询判成"离开"。

去掉外扩后，"误触"就只剩下一种：不按键、横向划过刘海正上方。这属于用户主动瞄准岛体，
且想更保守的人还能把延迟调回 0.10–0.50。

### 26.4 自检

- `13d-0`：档位断言从「0.10–0.50」改成「0–0.50」，仍然严格递增。
- `13d-1b`：触发区 `== notchRect`（有刘海屏时）；`hoverDelay = 0` 时 `evaluate` 一次即
  `onTrigger`；`isButtonDown = true` 时不触发。

### 26.5 验收

| 项 | 结果 |
| --- | --- |
| `./scripts/typecheck.sh --layout` | 0 error / 0 warning，布局断言 **47/47** |
