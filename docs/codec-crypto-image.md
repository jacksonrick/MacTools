# 编解码 / 加解密 / 图片工具 / 取色 —— 实施设计

> 目标版本：macOS 26 / Swift 6 / 严格并发。本文所有结论都对照过本仓代码与实机跑过的验证，
> 与代码冲突时以代码为准（但先确认不是代码该改）。

---

## 0. 这一版的关键变化

上一版按"三个 `.page` 浮层"设计，需要一套 `FilePicker` + `withFocusSuspended`
去对抗"浮层失焦 160ms 即收"。这一版按你的决定重新分型后，**那套机制整个不需要了**：

| 决定 | 落地 | 副作用 |
|---|---|---|
| WebP 暂不支持 | 格式转换只做 PNG ⇄ JPEG；`.webp` / `.heic` 仍可**读入**再转出 | 无 |
| 图片 Base64 双向，输入 ≤ 1 MB | 「Base64 图片」页（还原图片 / 图片转 Base64）；超限拒绝并报实际大小 | 无 |
| Bcrypt 不做 | 加解密 3 页（摘要 / AES / RSA） | 无 |
| 新增 JWT 解码 | 编解码 4 页（URL / Base64 / Unicode / JWT），只解码不验签 | 无 |
| 快捷键默认不绑，用户自行到设置页绑 | 4 个工具都进设置页「快捷键」 | `HotkeyManager.Action` +4 case |
| **取色独立成工具**，点图标直接全屏取色，点一下即复制 RGB | 新增 `ModuleID.colorPicker`，`.action` 型 | 复用截图覆盖层的底层件 |
| **图片工具改独立窗口**，与 SSH 一致，可选文件也可拖入 | `ModuleID.imageTools`，`.window` 型 | 拖拽天然可用，不用绕焦点 |

**结论：删掉 `withFocusSuspended`、`FilePicker`、`focusSuspensions`。**
这四个工具里，`.action` 和 `.window` 没有浮层（不涉及失焦关闭），两个 `.page`
（编解码 / 加解密）不需要打开系统面板。上一版那个"必须封在唯一入口"的工程约束自动消失。

---

## 1. 分型（照 §3.2 的三问走）

| 工具 | `ModuleID` | 类型 | 网格 | 点一下发生什么 | 为什么不是别的 |
|---|---|---|---|---|---|
| 编解码 | `.codec` | `.page` | 1×1 | 开 non-activating 浮层，两栏边打边转 | 单次输入→看结果，不需要键盘常驻 |
| 加解密 | `.crypto` | `.page` | 1×1 | 开浮层，三页 | 同上；RSA 生成密钥 1–3s 是异步，但不需要独立窗口 |
| 图片工具 | `.imageTools` | `.window` | 1×1 | 开常规 mac 窗口（`ActivationPolicy` 临时 `.regular`） | **要拖拽**。拖拽必须有自己的窗口与普通焦点模型，浮层那套"失焦即收"会毁掉拖到一半的手势 |
| 取色 | `.colorPicker` | `.action` | 1×1 | 收网格 → 全屏冻结画面 → 单击即复制 → 回 | 没有第二层操作，取完就结束；与截图同一类 |

四处穷举 `ModuleID` 的 `switch` 会编译报错，这是好事——它会把所有需要照顾的地方点出来：

```
Core/Island/ModuleID.swift          title / symbol / subtitle / tint / presentation
                                    gridSpan / opensPageFromGrid / usesTextInput
Core/Panel/HUDRouter.swift          text / applyText / resetText
App/AppEnvironment.swift            toolContent / openToolWindow / launchAction
Core/Hotkey/HotkeyManager.swift     Action.init?(module:)
```

---

## 2. 编解码（`.page`，4 页）

### 2.1 形态

不用顶部输入条（`usesTextInput = false`）——顶部那条是单行 `NSTextField`，装不下多行、
也装不下 JWT 那种 1KB 的串。输入在卡片内的等宽编辑器里。

卡片固定 430 高，两栏「输入 ⇄ 输出」，**实时转换**，没有执行按钮：

```
┌ 编解码 ────────────────── URL · Base64 · Unicode · JWT ── ⎋ ┐
│ ┌ URL  ⌘1 ┐ Base64 ⌘2 ┐ Unicode ⌘3 ┐ JWT ⌘4 ┐   [编码|解码] │
│ ├──────────────────────────────────────────────────────────┤
│ │ 输入 12 字符                 │ 输出 32 字符        复制    │
│ │ ┌──────────────────────────┐ │ ┌────────────────────────┐ │
│ │ │ MacTools 编码工具        │ │ │ TWFjVG9vbHMg57yW56CB… │ │
│ │ └──────────────────────────┘ │ └────────────────────────┘ │
│ │ 字母表 [标准|URL-safe]  解码容错 ⏻                  │
│ │ 已转换 · UTF-8 · 输出不含 data URI 前缀            │
└──────────────────────────────────────────────────────────────┘
```

### 2.2 四页的行为

| 页 | 编码方向 | 解码方向 | 选项 |
|---|---|---|---|
| URL | 组件编码（默认）/ 整串编码 | 容错：非法转义原位报错 | `%20` vs `+` |
| Base64 | 标准 / URL-safe；每 76 字符换行 | **容错**：缺 `=`、含换行、含空格都能解 | 字母表、MIME 换行 |
| Unicode | `\uXXXX` / `\u{XXXXX}` / HTML 实体；仅转非 ASCII | 解 `\uXXXX` 与代理对 | 大写、emoji 用代理对 |
| JWT | —（只解码） | 拆 3 段，header / payload 各自 pretty-print | 显示 `exp` 剩余时间；段数≠3 原位报错 |

几个必须写死的点：

- **不自动猜方向**。`abc` 既是合法 Base64 也是合法文本，猜错比不猜更烦。方向是显式两态，
  `⌘R` 反转。
- **Unicode 用 UTF-16 代理对**，与 `JSON.stringify` 输出一致：`🚀` → `\ud83d\ude80`。
  Swift 的 `String` 是标量视图，代理对只能从 `utf16` 取。
- **JWT 只解码、不验签**。页脚常驻这句话——否则用户会把"能解开"当成"token 有效"。
  签名段原样保留展示，不做任何处理。
- 标签页切换**不丢**各自内容：四份输入各存各的。

### 2.3 键盘

`⇧↩` = 换行，纯 `↩` = 反转方向，`⌘⇧C` 复制结果。

这里有个必须改的既有代码：`AppEnvironment.handlePanelKey`（第 527–536 行）在窗口层
截获 Return / Esc，卡片内的 `NSTextView` 永远收不到回车。所以要在那一支里放行
`⇧` 的组合——**纯 ↩ 仍归 controller 当"执行"，⇧↩ 落到编辑器换行**。

---

## 3. 加解密（`.page`，3 页）

| 页 | 内容 | 依赖 |
|---|---|---|
| 摘要 | MD5 / SHA-1 / SHA-256 / SHA-512 **四行同屏一次算完**，各自带复制 | `CryptoKit`（SHA）+ `CommonCrypto`（MD5） |
| AES | CBC / GCM / ECB；密钥编码（文本 / hex / base64）；随机 IV | CBC/ECB → `CommonCrypto`，GCM → `CryptoKit` |
| RSA | 加密 / 解密 / 生成密钥；PKCS#1 v1.5 + OAEP-SHA256 双 padding | Security `SecKey` |

实机验证过的三条：

1. `import CommonCrypto` + `CCCrypt` 在本仓 typecheck 目标下**零错零警告**。
   `CryptoKit` 只有 AES-GCM，**没有 CBC/ECB**，所以 CBC/ECB 必须走 CommonCrypto，不引第三方库。
2. `_CryptoExtras` 的 RSA 加密**只有 OAEP**，没有 PKCS#1 v1.5。而后端联调最常用的是
   `RSA/ECB/PKCS1Padding`，所以加解密走 Security 的 `SecKey`。
   PEM 解析仍可用 `_CryptoExtras`（`derRepresentation` 就是 PKCS#1 DER，能直接喂 `SecKeyCreateWithData`）。
3. 整个模块只有 **RSA 生成 4096 位**需要异步（1–3 秒），其余瞬时。

安全相关的界面决策（都写在注释里，别后来被人"优化"掉）：

- **密钥不落盘**，不提供"密码 → 密钥"的隐式派生（会让人误以为安全）。关闭即清空。
- IV 必须显式给，另配一个随机生成按钮；GCM 的 nonce 12 字节。
- RSA 实时提示单块上限：`密钥字节 - 11`（PKCS#1 v1.5，2048 位 = 245 字节）。
  **超过上限明确报错，不静默截断。**

---

## 4. 图片工具（`.window`）

### 4.1 为什么改成窗口

拖拽是这一版的核心诉求，而拖拽在浮层模型下是**做不到**的：你按下鼠标那一刻 Finder
就抢走了 key，`didResignKey` → 160ms → 浮层已收，拖到一半目标没了。
给浮层加"钉住"能绕，但那是给一个不适合的东西打补丁。

窗口型没有这个问题：`NSWindow` 自己的 drag destination，与 App 激活状态无关。

规格照 `SSHWindowController` 抄：

```swift
let window = NSWindow(
    contentRect: NSRect(origin: .zero, size: NSSize(width: 760, height: 580)),
    styleMask: [.titled, .closable, .miniaturizable, .resizable],
    backing: .buffered, defer: false)
window.minSize = NSSize(width: 660, height: 480)
window.isReleasedWhenClosed = false
window.hidesOnDeactivate = false
window.tabbingMode = .disallowed
window.setFrameAutosaveName("MacTools.ImageToolsWindow")
// 关闭时：contentView = nil（下一轮 runloop），ActivationPolicy.shared.release(...)
```

不常驻：第一次 `show()` 才建窗（AGENTS.md §1 第 6 条）。

### 4.2 两个页签

取色独立出去后只剩两页。「格式转换」和「图片压缩」曾是两页，但两者操作的是同一份输入、
同一条编码管线，只是参数不同 —— 合成一页后一次编码就能把格式、尺寸、质量、减色全解决，
不必先转一次、再切页压一次、中间还落一份临时文件。

```
┌ MacTools 图片工具 ──────────────────────────────────────────────┐
│ [转换 / 压缩] [Base64 图片] [二维码]                              │
├──────────────────────────────────────────────────────────────────┤
│  ┌──────────────┐   输出格式  [PNG] [JPEG]                       │
│  │  photo.png   │   质量      ─────●────  82        （JPEG）      │
│  │              │   透明背景  [白] [黑]              （JPEG）      │
│  │   预览图      │   颜色数    [原始] [256] [64]      （PNG）       │
│  │  （输出图）    │   长边上限  [原尺寸] [2560] [1920] [1280]      │
│  └──────────────┘                                                │
│                     源 photo.png   551 KB                        │
│                     →  photo.jpg    26 KB  ▬─── 节省 95%         │
│                     输出目录 …/Desktop        [源目录] [选择…]    │
│                     [保存] [另存为…] [替换源文件]                 │
└──────────────────────────────────────────────────────────────────┘
```

预览块显示的是**输出图**（不是原图）：缩放有没有生效、画质掉了多少，只有在结果上才看得出来。
输出格式默认跟随源文件 —— 拖进一张 PNG 就想压它，不该先被改成 JPEG。

落盘三条路，各管一件事：

| 动作 | 行为 |
|---|---|
| 保存 | 写进输出目录（默认源文件旁边），文件名保持原名只换扩展名；**绝不覆盖**，撞名自动 `-2` |
| 另存为… | 自选位置与文件名；存完把输出目录跟过去 |
| 替换源文件 | 仅当输出格式与原文件一致时可用；确认 → 备份 `.orig` → 原子写入 → 重新读回 |

**空态**（还没加载文件）：整块换成大虚线框「拖入图片，或点击选择」。
点它 → `NSOpenPanel`。**不自动弹面板**——自动弹会挡住拖拽，而那正是你要的能力。

### 4.3 拖拽

窗口级拖拽，与当前在哪一页无关：拖进来一张图片 → 自动切到「转换 / 压缩」并加载。

用 SwiftUI `.onDrop(of: [.fileURL], isTargeted:)`。三件事必须处理：

- **拖入的非图片**（`.txt`、文件夹）：不加载，窗口内联提示，不弹 alert（打断拖拽节奏）。
- **多文件**：v1 只取第一张，状态栏注明「已取第 1 张」。
- 拖拽高亮：`isTargeted` 驱动虚线框变实心 + 强调色，别让用户猜能不能放。

### 4.4 Base64 图片（≤ 1 MB 输入；含 Base64 → 图片、图片 → Base64 与二维码生成 / 识别）

```
┌ Base64 ─────────────────────────┬ 预览  1440×900 · PNG · 201 KB ┐
│ iVBORw0KGgoAAAANSUhEUgAABaAAA…  │ ┌───────────────────────────┐ │
│ （粘贴区，等宽，自动剥离 data:    │ │        缩略图              │ │
│   前缀与换行/空白）               │ └───────────────────────────┘ │
│ 268 KB / 上限 1 MB               │ [存为 PNG] [存为 JPEG]        │
└─────────────────────────────────┴───────────────────────────────┘
```

- 上限按**输入文本** ≤ 1 MB 算（解码后约 762 KB；实机：1040000 字符 → 780000 字节）。
  超过直接拒绝并报实际大小，**不截断**——截断出来的图是坏的，比拒绝更糟。
- 先量后解：`text.utf8.count > 1_048_576` 直接拦，不做 `Data(base64Encoded:)`。
- 解码容错：去 `data:image/xxx;base64,` 前缀、去所有空白、补 `=` 填充。
  实机 `Data(base64Encoded:)` 解 1MB 只要 **0.3ms**，性能不是问题。
- 输出：存 PNG / 存 JPEG / 复制图片（`NSPasteboard` 放 `.png` + `.tiff`）。

### 4.5 输入区用 `PlainTextEditor`，不用 `TextEditor`

`TextEditor` 绑定 1MB `String` 会在每次更新时全量 diff + 重排，拖滚动条都卡。
`PlainTextEditor` 是 `NSTextView` 包装（`Modules/Shared/`），关键点：

- `isRichText = false`、关掉全部智能替换与拼写检查（同 `CodeTextView` 第 50–56 行的理由）。
- `updateNSView` 里**先比较再写**（`appliedText`），否则每次 SwiftUI 重算都会重置光标，
  表现为"打字时光标乱跳"。
- 解析用 150ms 防抖：粘贴是单次事件，但手打 base64 时不该每个字符都解码一次。

---

## 5. 取色（`.action`）

### 5.1 链路

```
点网格 icon
 → router.open(.colorPicker)
 → presentation == .action
 → dismissIsland(animated: false)        // 网格半透明会被拍进去
 → ColorPickerController.begin()
 → 抓屏（复用 ScreenshotController）→ 每屏一个覆盖层 → 单击 → 复制 → 关
```

与截图**同一条链路、同一套权限**（ScreenCaptureKit / 屏幕录制），所以：
不会多一个权限申请，不会多一个系统弹窗。

### 5.2 覆盖层

复用截图的三件底层设施，不重写：

| 复用 | 位置 | 需要改什么 |
|---|---|---|
| `ScreenCaptureShot` | `SelectionOverlay.swift:5` | 不动 |
| `SelectionWindow`（`.borderless` + `.nonactivatingPanel`，level `.screenSaver`） | `SelectionOverlay.swift:839` | `private` → `internal` |
| `FrozenBackdropView`（冻结底图） | `SelectionOverlay.swift:953` | 加 `dim` 参数，取色传 `0` |

**取色不压暗**。压暗会让"看到的颜色"和"取到的颜色"不一致，这是取色工具最不能犯的错。

放大镜（loupe）跟鼠标，偏移 18pt，贴边自动翻到另一侧：

```
        ┌─────────────┐
        │  ▓▓▓▓▓▓▓▓▓  │  15×15 像素放大到 150×150
        │  ▓▓▓▓█▓▓▓▓  │  中心像素白框标出
        │  ▓▓▓▓▓▓▓▓▓  │
        └─────────────┘
          #FF8A5C
          rgb(255, 138, 92)
```

### 5.3 像素读取（唯一容易做错的地方）

**必须做色彩管理**。Retina Mac 的屏幕是 Display P3，直接读 `CGImage` 原始字节拿到的
是 P3 分量，当成 sRGB 复制出去颜色会偏（纯红会变成 234,51,35 那类值）。

做法：抓屏后立刻把每屏 `CGImage` 重绘到 sRGB 8bpc 缓冲，之后只读缓冲：

```swift
// 实机验证：Display P3 纯红经这一步得到 255,0,0；3024×1964 耗时 22.6ms（一次性）
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8,
          bytesPerRow: w * 4, space: srgb,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
    .draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
```

**坐标要翻转一次**。视图是左下原点（y 向上），图像缓冲是顶行优先（y 向下）：

```swift
let scale = CGFloat(cgImage.width) / view.bounds.width
let px = min(max(Int(point.x * scale), 0), w - 1)
let py = min(max(Int((view.bounds.height - point.y) * scale), 0), h - 1)
let i = (py * w + px) * 4     // 乘 4：带 alpha 时 stride 不是 3
```

loupe 的显示**用原 `CGImage` 直接裁一小块画**（不要用 sRGB 缓冲另造图）：
屏幕是 P3，画 P3 原图才对得上肉眼所见；色值走 sRGB 缓冲。两条路各管一头，都不妥协。

### 5.4 复制什么

按你说的"直接复制 rgb 颜色值"，默认：

```
单击   → rgb(255, 138, 92)      ← 能直接粘进 CSS / 传给设计
⇧ 单击 → #FF8A5C
⎋     → 取消，什么都不复制
```

覆盖层底部常驻一行提示：`单击复制 rgb(…) · ⇧ 复制 HEX · ⎋ 取消`。
不弹二次确认——取色要的就是快，确认框会把"点一下"变成"点两下"。

### 5.5 无权限时降级

取色需要屏幕录制权限。没有权限时：

1. **不弹授权面板**（用户只是想取个色，不该被一个系统设置页拦住）。
2. 降级到 `NSColorSampler`（系统自带吸管，不需要屏幕录制）：

```swift
let color = await NSColorSampler().sample()   // 异步，会接管鼠标
guard let color = color?.usingColorSpace(.sRGB) else { return }
copy("rgb(\(Int(color.redComponent * 255)), …)")
```

降级态没有实时 loupe 和色值预览，位置靠系统放大镜。

### 5.6 取完给反馈

`router.flashStatus` 只在 `ToolPageView` 里显示（`ToolPageView.swift:57`），
而取色完成后浮层已关——**那个提示没人看得到**。所以新增 `ToastHUD`：
无边框、非激活、忽略鼠标、1.4s 淡出的小胶囊，显示 `已复制 rgb(255, 138, 92)`。
（图片工具保存成功也复用它。）

---

## 6. 网格落位

现状 24 格：`7×3` 装满 + SSH 3×1 独占第 4 行左端。第 4 行右侧空 4 格。

新增 4 个 1×1 正好填进去：

```
row0: [剪贴板][截图][翻译][计算器][JSON][ 日历  ][ 日历  ]
row1: [ 快捷应用  ][ 快捷应用 ][ 快捷应用 ][监控][监控][日历][日历]
row2: [ 快捷应用  ][ 快捷应用 ][ 快捷应用 ][监控][监控][天气][天气]
row3: [    SSH     ][    SSH   ][  SSH   ][编解码][加解密][图片][取色]
```

`rowCount` 仍是 4，窗口高度仍是 **392**（`IslandMetrics.islandHeight`）。

### 6.1 怎么放进去

直接加进 `ModuleID.allCases` 会让 `makeDefault` 出问题：它是"1×1 先铺、组件后放"
（`IslandLayout.swift:135`），9 个单格会占满首行并把组件整体推下去，默认布局变成 5 行 6 个洞。

加一条 `ModuleID.prefersLeadingRow`：

```swift
/// 默认布局里是否参与"首行先铺"。老的 5 个单格 true，新增的 4 个 false。
/// 这样 `makeDefault` 先放前 5 个（首行）、再放组件、最后把新单格补进剩下的空位，
/// 现有 9 个格子的落位一格都不用动。
var prefersLeadingRow: Bool { ... }
```

```swift
static func makeDefault(order: [ModuleID] = ModuleID.allCases) -> IslandLayout {
    var layout = IslandLayout(placements: [])
    let leading  = order.filter { $0.gridSpan.cellCount == 1 && $0.prefersLeadingRow }
    let widgets  = order.filter { $0.gridSpan.cellCount > 1 }
    let trailing = order.filter { $0.gridSpan.cellCount == 1 && !$0.prefersLeadingRow }
    for m in leading  { _ = layout.placeFirstFree(m) }
    for m in widgets  { _ = layout.placeFirstFree(m) }
    for m in trailing { _ = layout.placeFirstFree(m) }
    return layout
}
```

**不要 bump `islandLayoutVersion`**。旧存档靠 `ensureAllModules()` 的 `placeFirstFree`
补进来，正好落在第 4 行空位；bump 版本会走 `makeDefault(order:)` 全量重排，
把用户手动排过的布局清掉。

---

## 7. 新增的共享件

| 文件 | 职责 | 为什么要共享 |
|---|---|---|
| `Modules/Shared/PlainTextEditor.swift` | `NSTextView` 包装，大文本友好 | 编解码 / 加解密 / 图片工具 Base64 三处都要 |
| `Modules/Shared/TabStrip.swift` | 浮层与窗口内共用的页签条（⌘1–4 角标） | 三处页签视觉必须一致 |
| `Modules/Shared/ResultBlock.swift` | 只读结果块 + 复制按钮 + 复制反馈 | 每页都有"输出 + 复制" |
| `Modules/Shared/ReadOnlyTextView.swift` | 只读等宽展示（JWT payload、密文） | 可选中但不可编辑 |
| `Core/Panel/ToastHUD.swift` | 无浮层时的轻提示 | 取色、图片工具保存 |

---

## 8. 文件清单

### 新增（16 个源文件）

```
Modules/Codec/CodecModuleView.swift              四页外壳 + ⌘1–4
Modules/Codec/CodecController.swift              状态、防抖、路由注册
Modules/Codec/CodecEngine.swift                  URL / Base64 / Unicode / JWT 纯函数（可单测）
Modules/Crypto/CryptoModuleView.swift            三页外壳
Modules/Crypto/CryptoController.swift
Modules/Crypto/HashEngine.swift                  MD5(CC) + SHA1/256/512(CryptoKit)
Modules/Crypto/AESEngine.swift                   CBC/ECB(CC) + GCM(CryptoKit)
Modules/Crypto/RSAEngine.swift                   SecKey 加密/解密/生成 + PEM 解析
Modules/ImageTools/ImageToolsWindowController.swift
Modules/ImageTools/ImageToolsRootView.swift      两页 + 拖拽 + 空态
Modules/ImageTools/ImageToolsController.swift    加载/转换/保存
Modules/ImageTools/Base64Image.swift             解码 + 1MB 闸门 + 剥离前缀
Modules/ColorPicker/ColorPickerController.swift  抓屏 → 覆盖层 → 复制
Modules/ColorPicker/ColorPickerOverlay.swift     全屏覆盖层 + loupe + 像素读取
Modules/Shared/{PlainTextEditor,TabStrip,ResultBlock,ReadOnlyTextView}.swift
Core/Panel/ToastHUD.swift
```

### 修改（10 个文件）

```
Core/Island/ModuleID.swift                     +4 case，+prefersLeadingRow，补 8 个 switch
Core/Island/IslandLayout.swift                 makeDefault 三段式
Core/Panel/HUDRouter.swift                     text/applyText/resetText 补 case
App/AppEnvironment.swift                       装配 + openToolWindow/launchAction/toolContent
Core/Hotkey/HotkeyManager.swift                Action +4 case
Core/Settings/SettingsPages.swift              独立窗口组 +imageTools，动作组 +colorPicker
Modules/Screenshot/SelectionOverlay.swift      SelectionWindow 提权、FrozenBackdropView 加 dim
Modules/Screenshot/ScreenshotController.swift  暴露 grabScreens()
scripts/typecheck/main.swift                   断言 24→28，+4 条落位断言
AGENTS.md                                      §4 功能清单 +4 行
```

Xcode 工程用文件系统同步组，新文件自动进 target，**不用手改 pbxproj**。

---

## 9. 断言要改的地方

`scripts/typecheck/main.swift`：

```swift
// 改：24 → 28（第 4 行被 SSH + 4 个新单格占满）
expect("默认 28 格：7×4 装满",
       ModuleID.allCases.reduce(0) { $0 + $1.gridSpan.cellCount } == IslandLayout.columns * 4)

// 新增：4 个新工具落在第 4 行右侧，且现有落位一格未动
expect("编解码落在 SSH 右侧第一格",
       def.placement(of: .codec) == IslandPlacement(module: .codec, col: 3, row: 3, span: .single))
expect("加解密紧随其后", def.placement(of: .crypto)?.col == 4 && def.placement(of: .crypto)?.row == 3)
expect("图片工具是窗口型", ModuleID.imageTools.presentation == .window)
expect("图片工具仍是从网格可点的图标卡", ModuleID.imageTools.opensPageFromGrid)
expect("取色是动作型", ModuleID.colorPicker.presentation == .action)
expect("4 行高度仍是 392", IslandMetrics.islandHeight(rows: def.rowCount) == 392)
```

`scripts/selftest.sh` 追加：Base64 解码容错、JWT 三段校验、MD5 / URL / Unicode 的官方向量。

### 9.1 一个照抄 SSH 就会踩的坑

`opensPageFromGrid` 对 `.window` **不必然是 `false`**：

| 模块 | 网格 | `opensPageFromGrid` | 原因 |
|---|---|---|---|
| SSH | 3×1 | **false** | 它是组件卡，卡片自己渲染（`SSHIslandCard`），点击由卡片内部处理 |
| 图片工具 | **1×1** | **true** | 它是普通图标卡（`IslandIconContent`），点击必须转发给 `activate` |

`AppEnvironment.activate`（第 240 行）第一句就是
`guard module.opensPageFromGrid else { return }`。如果照 SSH 写成 false，
图片工具的图标点了**什么都不会发生**，而且不报错、不留日志——这类 bug 最难查。

同理 `.usesTextInput` 两个新工具都是 `false`（没有浮层，不为它们建隐形输入框）。

---

## 10. 分期

| 段 | 内容 | 完成判据 |
|---|---|---|
| **M0** | `ModuleID` + `prefersLeadingRow` + 布局 + 4 个空壳 + 共享件 | `typecheck --layout` 全绿，4 个图标落位正确，点开不崩 |
| **M1** | 编解码 4 页（纯函数引擎先行） | 四页可用，JWT 报错与 `exp` 到期正确 |
| **M2** | 加解密 3 页 | MD5 对官方向量；AES-CBC 与 `openssl` 互通；RSA 与后端 PKCS#1 v1.5 互通 |
| **M3** | 图片工具窗口（拖拽 + 转换 + Base64） | 拖入即转、1MB 闸门、保存目录记忆 |
| **M4** | 取色（覆盖层 + 像素 + 降级） | 取到的 RGB 与设计软件一致（P3 屏验证）、无权限走 `NSColorSampler` |

M3 与 M4 可以并行——它们没有共享代码路径，只共用 `ToastHUD`。

---

## 11. 待确认（不阻塞开工）

1. **图片工具打开时是否自动弹文件面板**：我按"不自动弹"设计——空态大虚线框同时接受
   点击与拖拽。自动弹会挡住拖拽，而拖拽是这次改成窗口的理由。若你希望"点图标即选文件"，
   改成打开即 `beginSheetModal` 即可，但要接受拖拽得先 Esc。
2. **批量转换**：v1 单张。窗口空间够，批量是这类工具的高频需求，建议 v1.1。
3. **取色能否连续取多个**：v1 取一次就退出。连续模式（取完留在覆盖层、累积色板）留 v1.1。
