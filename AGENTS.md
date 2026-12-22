# AGENTS.md — MacTools 开发契约

> 本文件是接手这个项目的**唯一规范来源**。AI 与人一视同仁：动手前读 §1–§4，新增功能照 §6 的清单走，提交前跑 §10。  
> 当代码与本文冲突时，**改代码**，不要把现状当规范抄一遍。

---

## 0. 30 秒读懂

MacTools 是一个**从刘海展开的 macOS 菜单栏工具集**。没有 Dock 图标、没有主窗口、没有欢迎页。鼠标移到刘海附近 → 垂下一片 7 列网格 → 点格子 → 得到工具。所有交互都在"不抢当前应用焦点"的前提下设计，只有一个例外：需要长期工作、需要键盘的**窗口型工具**（SSH）。

技术上是 SwiftUI + AppKit 混合：外层窗口、焦点、键盘、拖拽用 AppKit（SwiftUI 在这些地方做不到位），内容与布局用 SwiftUI。数据落在**一个** SQLite 文件里。

---

## 1. 七条不变式（违反即返工）

| # | 不变式                                 | 为什么                                 | 落地检查                                                                                                    |
| - | ----------------------------------- | ----------------------------------- | ------------------------------------------------------------------------------------------------------- |
| 1 | 应用是 `.accessory`，无常驻 Dock 图标        | 菜单栏工具的定位；一旦常驻 Dock，产品形态就变了          | `Info.plist` 的 `LSUIElement`；**只有 `ActivationPolicy` 一个地方能改**，且仅在有真窗口时临时改（见 §9）                         |
| 2 | 岛是**发现层**，不是操作层：展开不抢焦点，点外部即收        | 鼠标扫过菜单栏不该让用户正在打的字丢失                 | `IslandGridPanel` 是 non-activating；网格里没有输入框、没有弹窗、没有需要键盘的控件                                              |
| 3 | 所有持久数据进**一个** `settings.sqlite`     | 备份/迁移/权限只有一处；旧版本 `clips.sqlite` 已合并 | 不新增 UserDefaults / CoreData / 第二个库文件                                                                    |
| 4 | 无遥测、无后台联网                           | 用户信任是这类工具的全部资产                      | 网络只出现在翻译、天气（以及未来 SSH 连接）里，且均由用户动作触发                                                                     |
| 5 | Swift 6 严格并发；UI 与控制器全部 `@MainActor` | 编译期把数据竞争挡掉                          | 跨线程只传 `Sendable` 值；共享状态用 `actor` 或 `@MainActor` 类                                                       |
| 6 | 关掉即释放，不常驻                           | 冷启动快、内存低是这类工具的体感基础                  | 浮层关闭 `teardown()`；窗口关闭摘 `contentView` + 释放窗口（工作台窗口只留 model，"关窗不清内容"指的就是这份 model）；只有菜单栏项、网格窗口、各 Store 常驻 |
| 7 | **卡片只做展示与入口，不做任何设置**                | 岛不抢焦点、面积只有几格；卡片上每多一个可配置点，误触代价就多一分   | 卡片内禁止：`＋`、增删改、开关、输入框、长按菜单配置（详见 §3.3）                                                                    |

---

## 2. 技术栈与命令

| 项         | 值                                                    |
| --------- | ---------------------------------------------------- |
| 系统 / 语言   | macOS 26.0+ / Swift 6.0（严格并发）                        |
| UI        | SwiftUI（内容）+ AppKit（窗口、面板、焦点、拖拽、光标）                  |
| 数据        | GRDB 7 + SQLite（WAL，`synchronous=NORMAL`）            |
| 表达式       | SoulverCore 2（计算器）                                   |
| 截屏        | ScreenCaptureKit（Retina 物理像素）                        |
| 热键        | Carbon `RegisterEventHotKey`（无需辅助功能权限）               |
| 签名        | Hardened Runtime 开，App Sandbox 关（需要 `~/.ssh`、任意路径读写） |
| Bundle ID | `dev.mactools.MacTools`                              |

```bash
./scripts/build.sh Debug      # 需要完整 Xcode（@Observable 宏插件在 Xcode.app 里）
./scripts/typecheck.sh        # 离线全量类型检查（Release + Debug）
./scripts/typecheck.sh --layout   # 追加布局内核断言（45 条）
./scripts/selftest.sh         # 无人工交互的状态机/存储断言（需先 build）
./scripts/install.sh          # 签名并装到 /Applications
```

**typecheck 的原理必须知道**：它用 `scripts/typecheck/GRDBStub.swift` 与 `SoulverStub.swift` 两个最小桩顶掉 SPM 依赖，其余源文件全量参与 `swiftc -typecheck`。所以**新增任何外部依赖都要同步加桩**（或明确排除该模块），否则这条"断网也能全量查错"的能力就废了。桩只需覆盖用到的 API，不求完整。

调试开关：`MACTOOLS_DEBUG_TRACE=1` 打开 `Log.trace`；`MACTOOLS_DEBUG_SOLID=1` 用实体材质渲染（无录屏权限时截窗口位图检查版式）；`MACTOOLS_DEBUG_SELFTEST=1` 跑自检。

---

## 3. 三层模型（本项目最重要的心智模型）

### 3.1 卡片形态（网格里长什么样）

| 形态  | 判定                   | 网格表现                       | 谁处理点击                  |
| --- | -------------------- | -------------------------- | ---------------------- |
| 图标卡 | `gridSpan == 1×1`    | 圆角方块 + SF Symbol + 单色 tint | 网格统一转发给 `activate(_:)` |
| 组件卡 | `cellCount > 1`      | 自身就是完整内容（月历、读数、宫格、SSH 快捷位） | 卡片内部自己处理，**不转发**       |
| 窗口卡 | 组件卡 + 功能类型 `.window` | 同上，但点击的结果是开一个真窗口           | 卡片内部：主机位直连、空白开窗        |

尺寸只能是 `1×1`、`2×1`、`3×1`、`2×2`、`3×2`（7 列 × 76pt 定宽，见 §7）。

### 3.2 功能类型（`ModulePresentation`）

| 类型        | 语义             | 点一下                                  | 快捷键                          | 有浮层 | 例子                                 |
| --------- | -------------- | ------------------------------------ | ---------------------------- | --- | ---------------------------------- |
| `.page`   | 有独立浮层，用完即收     | 开 non-activating 浮层，接管键盘             | 可绑（`Action.targetModule` 非空） | 是   | 剪贴板 / 翻译 / 计算器 / 快捷应用              |
| `.action` | 按下即执行，无界面      | 直接执行                                 | 可绑（`targetModule == nil`）    | 否   | 截图 / 取色                            |
| `.widget` | 格子本身是完整内容      | 什么都不发生（`opensPageFromGrid == false`） | 不绑                           | 否   | 日历 / 快捷应用 / 系统监控              |
| `.window` | 点格子开常规 mac 窗口（工作台/工具） | 开常规 mac 窗口（`NSApp` 临时 `.regular`）    | 绑（`openToolWindow` 分支）       | 否   | 开发工具（JSON / 编解码 / 加解密）/ SSH / 图片工具 / 天气 |

判定三问：

1. 它需要键盘持续输入吗？→ 是：`.window`（浮层那套"失焦即收"会毁掉终端）
2. 它点开就完事吗？→ 是：`.action`
3. 它的内容在格子里就放得下、且没有第二层操作吗？→ 是：`.widget`；否：`.page`

### 3.3 交互层级（禁止越级）

```
卡片（岛内）          只展示 + 入口
  ↓ 点
二级页（工具窗口/浮层）  完整操作：列表、表单、拖拽、右键、批量
  ↓ 配置
设置页（设置窗口）      所有持久配置、默认值、管理入口
```

| 层级  | 允许                                  | 禁止                                  |
| --- | ----------------------------------- | ----------------------------------- |
| 卡片  | 展示状态与内容；点击进入二级页或直接执行一个动作；hover 视觉反馈 | `＋` 按钮、增删改、开关、输入框、搜索框、"设置"弹窗、长按配置菜单 |
| 二级页 | 增删改查、拖拽排序、右键菜单、批量操作、行内编辑            | 改全局配置（字号、刷新间隔这类）——那是设置页的事           |
| 设置页 | 所有持久化配置、默认值、全局开关、数据管理（清空、导入）        | 承担日常高频操作（会让人天天开设置）                  |

**这条规则的两个反例**（都真实发生过讨论）：

- ❌ "SSH 卡片上加一个 ＋ 快捷主机位，点了开表单" → 卡片做了增删改。正确做法：快捷位是主机的**数据属性** `quickIndex`，由「主机管理」里一个**集合级**小窗口（侧栏底部「卡片」，`SSHQuickPicker`）统一勾选，卡片只读这份标记。
- ❌ "把'固定到卡片'挂在每台主机的右键菜单 / 编辑表单 / 详情页上" → 同一件事散在三个地方，而且用户看不到"另外两台是谁"。**集合级设置必须有一个集合级入口**，不要按对象打散。
- ❌ "天气卡片上点城市名换城市" → 卡片做了配置。正确做法：设置 → 天气。

**唯一豁免**：`⌘K` 这类"快速连接"属于二级页内的快捷操作，不是卡片上的东西。

---

## 4. 现有功能清单（2026-11）

| 模块   | 功能类型      | 网格  | 默认快捷键    | 二级页                                                                                                                                                             | 数据                                           | 设置页                 |
| ---- | --------- | --- | -------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------- | ------------------- |
| 剪贴板  | `.page`   | 1×1 | 未绑       | 浮层：历史 + 搜索 + 预览                                                                                                                                                 | `clips` / `clips_fts`                        | 剪贴板（上限、单条长度区间、显示条数） |
| 截图   | `.action` | 1×1 | `⌥⇧4`    | 无（直接进选区）                                                                                                                                                        | 文件存盘                                         | 通用（保存目录、是否存剪贴板）     |
| 翻译   | `.page`   | 1×1 | `⌥T`（划词） | 浮层：原文/译文/历史                                                                                                                                                     | `kv` 凭据 + 历史                                 | 翻译（引擎、目标语言、发音）      |
| 计算器  | `.page`   | 1×1 | 未绑       | 浮层：表达式 + 结果 + 历史                                                                                                                                                | `kv` 计算历史                                    | —                   |
| 日历   | `.widget` | 2×2 | —        | 无                                                                                                                                                               | 无                                            | —                   |
| 快捷应用 | `.widget` | 3×2 | —        | 无（管理在设置里）                                                                                                                                                       | `kv` 应用列表                                    | 快捷应用（增删、拖拽排序）       |
| 系统监控 | `.widget` | 2×2 | —        | 无                                                                                                                                                               | 无                                            | 灵动岛（刷新间隔 1–5s）      |
| 天气   | `.window` | 2×1 | —        | 常规窗口（纯展示）：实时天气 + 未来 7 天逐日预报（省+市全称与当前时间、更新时间、当前温度/现象/高低温、7 天图标与高低温）；点组件即开窗并强制刷新（绕过 10 分钟冷却、不使用缓存），无其它交互 | `kv` 配置 + 快照（7 天预报只在内存，每次开窗重拉） | 天气（Host、Key、城市）     |
| SSH  | `.window` | 3×1 | `⌥S`     | 常规窗口：侧栏主机管理（分组 / CRUD / 测试连接）+ 终端标签 + SFTP 双栏                                                                                                                   | `ssh_groups` / `ssh_hosts` / `ssh_bookmarks` | SSH（字号、滚回行数、常用目录）   |
| 开发工具 | `.window` | 1×1 | 未绑       | 常规窗口：一级 JSON / 编解码 / 加解密，二级为各工具功能页（JSON：格式化 / 压缩 / Java / Python；编解码：URL / Base64 / Unicode / JWT；加解密：摘要 / AES / RSA）                                           | 无（纯内存，关窗保留一级标签、清空内部数据）                       | —                   |
| 图片工具 | `.window` | 1×1 | 未绑       | 常规窗口：转换 / 压缩（输出格式、JPEG 质量、PNG 减色、长边上限、输出目录，可另存 / 替换源文件）+ Base64 图片（Base64 → 图片 / 图片 → Base64，输入上限均 1 MB）+ 二维码（文字生成上限 1000 字符，可保存 / 复制图片；剪贴板 / 拖入 / 选文件识别），可拖入文件 | 无（`UserDefaults` 只记上次目录）                     | —                   |
| 取色   | `.action` | 1×1 | 未绑       | 无（全屏覆盖层，单击即复制 `rgb()`）                                                                                                                                          | 剪贴板                                          | —                   |

当前默认布局 7×4 = 28 格中占 26 格：SSH 的 3×1 落在第 4 行左端（`(0,3)`），其后是图片工具（`(3,3)`）与取色（`(4,3)`），第 4 行末尾两格留空。**模块顺序即默认落位**：前 5 个单格（剪贴板 / 截图 / 翻译 / 计算器 / 开发工具）先铺首行，再排组件，最后才排图片工具 / 取色 —— 这套三段式由 `ModuleID.prefersLeadingRow` 控制，删掉它会让默认布局退回 5 行 6 洞。加模块只能追加在 `ModuleID` 末尾，除非同时更新断言与迁移逻辑。JSON / 编解码 / 加解密已合并为「开发工具」，布局版本 `islandLayoutVersion` 随之为 5。

---

## 5. 目录与依赖方向

```
MacTools/
  App/            应用入口、AppDelegate、AppEnvironment（唯一装配点）、菜单栏、自检
  Core/
    Island/       网格：ModuleID、布局算法、窗口、几何、拖拽、格子视图
    Panel/        HUD：路由、面板、位置、按键输入、工具页外壳、工作台窗口基类
    Hotkey/       Carbon 热键 + 录制器
    Settings/     设置状态与设置窗口
    Storage/      数据库、各 Store、Keychain、旧数据迁移
    Permissions/  权限协调、粘贴服务
    Log.swift
  DesignSystem/   玻璃材质、排版、动效、刘海外壳（无业务逻辑）
  Modules/<功能>/ Model / Store / Controller / View 全在模块内
```

依赖方向（单向，禁止反向 import）：

```
App → Modules → Core → DesignSystem
```

- `Core` 不认识任何具体模块（不 `import` 模块、不写 `case .clipboard` 以外的业务分支）。
- 模块之间不互相引用；需要共享就下沉到 `Core` 或 `Modules/Shared`。
- `DesignSystem` 不含业务判断，只提供 token 与修饰器。
- 视图不直接开数据库/发网络请求，一律经 Controller 或 Store。

装配只在 `AppEnvironment` 里做：所有长生命周期对象在那里 new 出来并注入，视图层不持有可变全局状态。新模块**懒加载**（第一次用到才建），别拖慢菜单栏启动。

---

## 6. 新增一个工具：标准清单

按顺序做，每步都能单独验证。

1. **`ModuleID`**：加 `case`（**追加在末尾**，位置影响默认布局），补齐 `title` / `symbol` / `subtitle` / `tint` / `presentation` / `gridSpan` / `opensPageFromGrid` / `usesTextInput` 八处。编译器会把全项目所有 `switch` 报错列出来，逐个补——这是设计好的，不要用 `default` 糊过去。
2. **布局**：确认默认落位（`makeDefault` 先放 1×1 再放大组件，`firstFree` 按行扫描）。若改了已有格子的尺寸，必须 bump `SettingsStore.Key.islandLayoutVersion` 并写迁移，否则老用户存档会错位。
3. **热键**（仅 `.page` / `.action` / `.window`）：`HotkeyManager.Action` 加 case，补 `displayName`、`targetModule`、`init?(module:)` 三处；在 `SettingsStore.defaultShortcuts` 给默认值（不给也行）。`.window` 与 `.page` 共用同一条路：`targetModule` → `HUDRouter.open` → `presenter.openToolWindow`，窗口自己负责前置（见 `ToolWindowController.show()`）；`.action` 才需要在 `perform()` 的 switch 里单列分支。
4. **控制器**：`@Observable @MainActor final class XxxController`，持有 Store，暴露给视图的是只读快照。
5. **视图**：浮层用 `ModuleCard`；组件用满铺自绘（参考 `QuickAppsWidgetView`）；工作台窗口用 `ToolWindowController` + `WorkbenchShell`（见 `docs/tool-windows.md`），其余独立窗口用 `NSWindowController` + `NSHostingView`。
6. **设置**：`SettingsPage` 加 case（`title` / `symbol` 两处），`SettingsStore` 加属性 + `Key`（命名 `<domain>.<key>`，如 `ssh.fontSize`），`didSet` 里 `persist`。
7. **装配**：`AppEnvironment` 加 `let`、`router.register(...)`（仅 `.page`）、`perform()` 分支、`toolContent` / `islandTileContent` 分支。
8. **入口**：网格图标 + 快捷键页「独立窗口」组各一条，**不往菜单栏加**。菜单栏只留「打开 MacTools / 设置 / 关于 / 退出」四个人人都用的项；窗口型工具多了以后逐条列进去只会把菜单撑长。
9. **测试**：`scripts/typecheck/main.swift` 补布局断言；`DebugSelfTest` 补存储/状态机断言；外部依赖补桩。
10. **文档**：更新本文件 §4 的清单；有独立方案的写 `docs/<模块>.md` 并在 README 功能段补一段。

---

## 7. UI 规范

### 7.1 网格度量（定值，不要改）

| 项        | 值               |
| -------- | --------------- |
| 列数       | 7（硬上限，横向不再扩）    |
| 格子       | 76×76           |
| 间距       | 8               |
| 岛左右内边距   | 12（岛宽 604）      |
| 刘海肩部     | 44              |
| 上 / 下内边距 | 8 / 12          |
| 圆角       | 格子 20，组件 22     |
| 行高上限     | 6 行（再多会把网格顶出屏幕） |

派生尺寸：`2×1 = 160×76`，`3×1 = 244×76`，`2×2 = 160×160`，`3×2 = 244×160`。计算一律用 `IslandMetrics.size(for:)`，不要手写数字。

### 7.2 字号

| 场景       | 字号 / 字重                 |
| -------- | ----------------------- |
| 组件标题     | 10.5 semibold           |
| 组件主数字    | 13–15 semibold（rounded） |
| 组件次要行    | 8.5 regular，`.tertiary` |
| 列表行      | 13 regular              |
| 列表元信息    | 10 regular monospaced   |
| 状态行 / 提示 | 11 / 10.5               |
| 键帽       | 10.5 semibold rounded   |

**8.5pt 是岛内小字的下限**：再小中文会糊。放不下就截断 + `.help()` 补全，不要缩字号。

### 7.3 材质与颜色

- 岛内与浮层：`GlassBackground`（Liquid Glass）+ 必须处理 `accessibilityReduceTransparency` 与 `forceSolidSurfaces` 两个降级。
- **常规窗口不用 Liquid Glass**：用 `NSVisualEffectView`（`.sidebar` / `.underWindowBackground`），才像 mac 应用。
- 图标 tint 用系统语义色（`.blue` / `.teal` / `.orange`…），深浅色由系统反相，不维护两套配色。
- 描边统一 `Color.primary.opacity(0.08–0.12)`，分隔线 0.5–1pt。

### 7.4 动效

所有动画经 `Motion.resolve(_:reduceMotion:)`，`accessibilityReduceMotion` 为真时返回 `nil`。常用值：设置切换 0.18–0.22 spring，网格布局 spring(0.30, 0.82)，浮层淡出 `Motion.dismissDuration`。

**网格 ↔ 功能页是同一段过渡**：点格子时网格收（`hide()`，0.16s easeIn，缩回刘海）+ 功能页开（`ToolPanel.playEntrance`，0.26s `(0.16, 1, 0.3, 1)`，从菜单栏下沿一条 6pt 细边垂到全高）**并发**。不是"先关一个窗、再开另一个窗"。Debug 用 `MACTOOLS_DEBUG_ENTRANCE=1.5` 放慢，才截得到中间帧。

### 7.5 文案

中文、短句、动词开头；不用感叹号；不写"请"；按钮写结果（"保存""移出"）不写过程（"确定"）。错误提示必须说**下一步做什么**，例如"取词需要「辅助功能」权限：在「隐私与安全性 → 辅助功能」里勾选 MacTools"。

---

## 8. 数据与存储规范

### 8.1 迁移

`AppDatabase.migrate` 里用 `migrator.registerMigration("v3.ssh")` 这样的**只增不改**命名。已发布的迁移一个字都不能改（老库靠标识跳过）。新表必须自带索引；外键关系用 `groupID TEXT` 这种软引用，删除时手动落到 `NULL`，不用 `ON DELETE CASCADE` 悄悄删数据。

### 8.2 kv 键名

`<domain>.<key>`，全小驼峰：`clip.maxClips`、`island.layout`、`weather.apiKey`、`ssh.fontSize`。常量集中放 `SettingsStore.Key`，不要散落字符串。

### 8.3 表设计惯例

- 主键 `TEXT`（UUID 字符串），不用自增（要跨设备/导入导出时不打架；剪贴板例外，它用自增 + FTS 行号）。
- 排序列统一 `sortIndex INTEGER NOT NULL`。
- 时间列 `DATETIME`，存 `Date`，读取时允许为 `NULL`。
- 目录 `0700`、文件 `0600`（`AppDatabase.restrictPermissions` 已做，新文件也要走）。

### 8.4 敏感数据

密码/口令按产品决策存 SQLite（不走 Keychain），代价由两条纪律兜住：

1. **任何日志不得打印整行记录**（`Log.trace` 只打 id 与字段名）。
2. **不做导出、不做同步**，避免把库带出这台机器。

翻译凭据同理。新增敏感字段时在代码注释里写明这两条。


### 8.5 日志

只用 `Log.trace`（Debug + `MACTOOLS_DEBUG_TRACE=1` 才输出，Release 编译成空）。禁止 `print`、禁止把日志写文件。日志要写"为什么关心这件事"，不是复述代码。

---

## 9. 窗口与焦点模型

| 窗口         | 类型                   | 抢焦点    | 失焦自动收   | Dock 图标 | 主菜单 |
| ---------- | -------------------- | ------ | ------- | ------- | --- |
| 网格         | non-activating panel | 否      | 是（鼠标移出） | 无       | 无   |
| 工具浮层       | non-activating panel | 是（点开后） | 是       | 无       | 无   |
| 设置         | 常规窗口                 | 是      | 否       | 有       | 有   |
| 窗口型工具（SSH） | 常规窗口                 | 是      | 否       | 有       | 有   |

**所有激活策略切换都走 `Core/Panel/ActivationPolicy.swift`，不要在窗口控制器里各写一遍。** 它是 `.accessory` ↔ `.regular` 的唯一开关，按"持有者"计数：

```swift
ActivationPolicy.shared.acquire(self)       // 打开真窗口前
ActivationPolicy.shared.present(window)     // 前置 + 两步激活（见下）
ActivationPolicy.shared.release(self, closing: window)  // windowWillClose
```

为什么不各写各的：两个真窗口（设置 + SSH）同时开着时，先关的那个不能把策略还回去，否则另一个变成没有主菜单的孤儿；重复 `setActivationPolicy(.regular)` 还会让 Dock 图标闪。

`present()` 里的"两步激活"是必需的：从状态栏菜单项触发时菜单还开着（`performClick` 未返回），此刻 `activate()` 会被系统吞掉 —— 表现就是"点设置，窗口有时候不在最前"。所以同步一次 + 60ms 后补一次。

最后一个小窗关闭 → 切回 `.accessory`。`isReleasedWhenClosed = false`，controller 自己持有窗口。

**连带影响（容易漏）**：切到 `.regular` 后本应用成为激活应用，`NSEvent.addGlobalMonitorForEvents` 就再也收不到鼠标事件（它只转发"发给其他应用"的事件），刘海悬停会静默失效。`NotchSensor` 因此在本应用激活期间改用 10Hz 轮询补位，失活即停。

**不要复用 `HUDRouter`**：它的 `Level` 只有 `hidden/module`，按键派发绑在隐形输入框上，`close()` 会整个拆窗。窗口型工具加 `.window` 分支，在 `HUDRouter.open` 里直接交给 presenter；快捷键走 `AppEnvironment.perform()` 的独立分支。

---

## 10. 提交前验证

1. `./scripts/typecheck.sh` —— Release + Debug 都 0 error / 0 warning（警告也算失败）。
2. `./scripts/typecheck.sh --layout` —— 布局断言全绿；改了 `ModuleID` / `gridSpan` / 默认顺序必须同步改断言。
3. `./scripts/build.sh Debug` —— 真实编译（含 SPM 与宏）。
4. `./scripts/selftest.sh` —— 状态机与存储断言。
5. 手动：网格展开/收起不抢焦点；浮层 Esc 关闭；深浅色各看一遍；Reduce Motion / Reduce Transparency 下不崩。

**禁止**：为了让检查通过而注释掉断言、把新模块整个排除出 typecheck、用 `default:` 吞掉 `switch` 的穷举警告。

---


## 11. 已知坑（踩过，别再踩）

1. **终端/高频输出必须合批**：`onData` 里直接 `feed()`，`cat` 一个大文件就能把主线程打死。攒 8ms 或 64KB 再喂。
2. **`switch` 穷举是特性**：加 `ModuleID` case 会报十几处错，逐个补；漏一处就是运行时静默错误。
3. **激活策略切换顺序**：先 `.regular` 再 `activate()`，反了窗口可能不在最前。
4. **SwiftUI 根视图只构建一次**：根视图要传 `SettingsStore`（引用）而不是快照值，否则后续改动静默失效。
5. **点击吞噬**：组件卡里要有 `Color.clear.contentShape(Rectangle()).onTapGesture {}`，否则点空白会把整个岛关掉。
6. **macOS 的 `Button` 没有 hover**：自定义 `ButtonStyle` + `@State hovered` + `NSCursor.pointingHand`。
7. **浮层高度由内容量出来**：`NSHostingView.fittingSize` 夹在 `minPanelHeight...maxPanelHeight`，列表类固定 400 保持不跳。
8. **`SecureField` ↔ `TextField` 互换会丢焦点**：用 `@FocusState` + `.id(isRevealed)`，切完把焦点还回去。
9. **FTS5 中文**：分词器对中文不切词，中文查询要回退 `LIKE`。
10. **SPM 桩**：新增依赖不加桩，`typecheck.sh` 直接红。桩要照着真实签名写（含 `@autoclosure`、`Sendable` 与否），桩写得太"宽容"会把真实构建的问题放过去。
11. **全局鼠标监听在本应用激活后静音**：`addGlobalMonitorForEvents` 只转发"发给其他应用"的事件。打开 SSH / 设置窗口（切 `.regular` 并激活）后，悬停刘海唤不出网格、移开也不收。`NotchSensor` 在 `didBecomeActive` 期间开 10Hz 轮询、`didResignActive` 停掉。
12. **`Picker(.segmented)` 不要用 `.fixedSize()`**：它会按**选中项**的宽度收缩，未选中的段直接被裁掉（只剩一个按钮）。要"按内容宽、靠左"就给固定宽度（如 132）+ `alignment: .leading`。
13. **端口 / 端口号这类标识符不能有千分位**：`TextField(value:format: .number)` 会把 2222 显示成 2,222，用 `.number.grouping(.never)`。
14. **`Text("\(int) 单位")` 也会加千分位**：字面量插值的 `Text` 走 `LocalizedStringKey`，2000 会渲染成 "2,000 行"。要原样显示就写 `Text(verbatim:)`（这也是端口、条数、格数这类标识符的统一写法）。
15. **`nonisolated(unsafe) let` 不是保险丝**：类型本身 `Sendable` 时它只是条多余注解（编译警告）。`Process` 在当前 SDK 就是 Sendable；Citadel 的 `SSHAuthenticationMethod` 不是。判断标准是编译器的 warning，不是直觉。
16. **同一个 `Task` 闭包里 `guard let self` 之后不能再写 `self?`**：会报 "explicit use of 'self' is required when 'self' is optional"。要么全程可选，要么全程解包。
17. **`[weak self]` 混用会触发 `#ImplicitStrongCapture`**：外层已 `guard let self` 时，内层 `Task` 就别再 `[weak self]`，直接强捕获（`self` 是 MainActor 类，本来就能跨 `@Sendable` 边界）。
18. **SwiftTerm 锁 1.10.1**：1.99.x 带 build plugin，命令行 `xcodebuild` 会因为插件校验失败而构建不出来；1.10 的 `TerminalViewDelegate` 还是非隔离协议，方法要 `nonisolated` + `MainActor.assumeIsolated`。
19. **`OTHER_SWIFT_FLAGS` 在命令行传是全局 override**：会顺手把 SPM 包自己的 `-enable-experimental-feature Lifetimes` 冲掉，报一堆 `@_lifetime is only valid when...`。要加就加到 pbxproj 的 target 级。
20. **非激活面板里的快捷键**：Carbon 热键只走 `perform()`，不要指望面板的 keyDown。
21. **SFTP 依赖 `known_hosts`**：终端走系统 `ssh`、SFTP 走 Citadel，两边共用 `ssh-keygen -F` 查来的信任库。没确认过指纹的主机必须**明确拒绝**，不许 `.acceptAnything()` 静默连。
22. **挂起的 `DispatchSource` 不能随对象释放**：`suspend()` 过的源在 release 时会让 libdispatch `abort`（`BUG IN CLIENT: Release of an inactive object`），栈在 `SSHTerminalProcess.deinit → _xref_dispose`。表现就是"ssh 里敲 `Ctrl-D` / 关标签 → 整个 App 闪退"。写事件源要么按需创建、写完就 `cancel()`，要么在 `deinit` 里 `resume()` 再 `cancel()`；不要"创建后挂着、要用再 resume"。
23. **`ssh-keygen` 没有 `-p`**：查非 22 端口的 known_hosts 要自己拼 `[host]:port`（IPv6 一律带方括号），传 `-p` 会 "Too many arguments" 退回 1，于是"终端里连过了，SFTP 还说没确认过指纹"。
24. **单击 + 双击手势共存会让单击慢半拍**：`.onTapGesture` 与 `.onTapGesture(count: 2)` 同时存在时，SwiftUI 必须等一小段时间才能判定这是单击还是双击的第一次点击（约 0.5s），高亮看起来像卡了。**所有可双击的列表行**（SFTP 文件行、侧栏主机行）都只挂单选手势，自己在行内比较两次点击的间隔（0.35s）来识别双击。
25. **`ByteCountFormatter` 要缓存**：初始化走 ICU，列表每行每帧新建一个会明显拖慢滚动。
26. **Swift 枚举错误的 `NSError.code` 不是 case 序号**：编译器给每个 case 分配的是一个稳定的哈希值，顺序完全不像源码顺序。实测 Citadel 0.12.1：`unknownMessage=3 / invalidPayload=0 / invalidResponse=4 / noResponseTarget=5 / connectionClosed=6 / missingResponse=7 / fileHandleInvalid=8 / unsupportedVersion=2`。所以 `Citadel.SFTPError error 6.` 是**连接被关掉**，不是"文件句柄失效"。判断错误类型只能 `as?` + `switch`，不能拿数字猜，也不能指望 `localizedDescription`。
27. **第三方错误不能直接丢到界面上**：`(error as NSError).localizedDescription` 对 Swift 枚举只有 "The operation couldn’t be completed. (X.Y error 6.)"。所有 Citadel / NIO 错误都先过 `CitadelFailure` 翻成「哪一步 + 服务端原话 + 自查命令」，Debug 构建再附一行 `String(reflecting:)`。
28. **别把「集合级设置」在详情页再展示一遍**：卡位在侧栏底部的「卡片」小窗口里改，详情页只显示主机自身的事实（认证 / 分组 / 备注 / 上次连接）。同一份状态出现在两处，改完一处另一处不改就会显得像 bug。
29. **自己定死格式的时间不要用 `.formatted(date:time:)`**：它跟随系统区域设置，同一个界面里能出现 `2026/11/15 14:39`、`15 Nov 2026` 两种风格。要固定就 `DateFormatter` + `dateFormat` + `en_US_POSIX` locale，并且缓存实例。
30. **同一句错误不要在两处各贴一遍**：SFTP 连不上时曾出现过"面板底部状态条 + 窗口底部状态条"两行一模一样的红字。规则：**详情只留一处**（能折行、能整段选中的那块），状态栏只给状态词（「连接失败」）。`SFTPSession.failureReason` 返回 `nil` 就是干这个的——协议字段不等于"必须填"。
31. **列表排序的三条硬规则**：目录恒在文件之前（只在同类之间比大小/时间）；**换列时用该列的默认方向**（名称升序，时间与大小降序——点"大小"的人想找最大的）；名称列本身也要认升降序，别只写一个"升序兜底"就当成实现了。排序状态放视图层（本地/远端各一份 `@State`），不改数据源顺序，刷新后不会打回原形。
32. **玻璃外壳自己不裁剪内容**：`.glassEffect(_:in:)` 只约束"玻璃画成什么形状"，既不约束它那张 backdrop 底图（按整块矩形铺），也不约束内容自带的 `.shadow`。`notchShell()` 里的 `clipShape` 必须放在 `background` **之后**，把内容和外壳一起裁；放前面（或干脆没有）就会在圆角外面露出一块方方正正的底色 —— 用户的原话是"圆角外还存在直角"。
33. **窗口贴屏幕顶会被菜单栏压住**：菜单栏是 WindowServer 画在所有窗口之上的。工具功能页曾经和网格一样贴屏幕顶 + 顶角直角，结果顶上那条永远看不见、圆角也露不出来，只剩"下摆圆、上沿方"。现在功能页贴 `visibleFrame.maxY`（菜单栏下沿）且四角全圆（`notchShell(topCorners: .rounded)`）；网格仍贴屏幕顶（它是从刘海里长出来的那一层），两者刻意不同。
34. **关标签要有确认**：连着 / 正在传输的标签被误关，代价是远端命令被打断、传到一半的文件留在服务器上。判据集中在 `SSHTab.closingWarning`（有值才拦），UI 只负责"有值就弹窗"（`SSHRootView.requestClose`）；批量关（其他 / 全部）合成**一条**确认，别弹三次。已断开（`detached`）或连失败的标签不拦。
35. **窗口动画 ≠ 视图位移动画**：入场要动窗口 frame（`NSAnimationContext` + `setFrame`），投影才会每帧跟着重算；SwiftUI 里 `.offset` 位移不会带着窗口投影走，那 0.2 秒里投影会孤零零停在原地。窗口变矮期间还要保证内容不重新布局：hosting 放进 `ToolPanelContainer`（翻转坐标 + `autoresizesSubviews = false`），窗口只是裁它。
36. **终端的内边距要用容器 NSView 算，不能用 SwiftUI 的 `.padding()`**：SwiftTerm 的绘制内容存在图层 contents 里，只有它自己 invalidate 时才更新；SwiftUI 改 frame 不会走到那条 invalidation 上。所以内边距做成 `TerminalContainerView`：`layout()` 里 `bounds.insetBy(dx:dy:)` 摆孩子，**并在几何变化时 `terminal.display()`**（只 `needsDisplay = true` 不够，内容会停在旧位置）；容器自己 `draw` 终端底色，内边距那一圈才不会是窗口背景。
37. **别用 `cacheDisplay` 快照判断终端版式**：对 SwiftTerm 这种自带 layer contents 的视图，`bitmapImageRepForCachingDisplay` 画出来的文字会整体偏移几十点（实测 +48pt，同级 SwiftUI 控件却完全正常），照着它调参只会越调越歪。终端要看实机：`CGWindowListCopyWindowInfo` 拿窗口 ID / 位置，再 `screencapture -x -R x,y,w,h` 裁那一块。同一套快照对 SFTP、侧栏、设置页是可信的，只对终端不可信。
38. **状态点的颜色只有一份**：侧栏主机行和标签栏说的是同一件事（这台连没连），颜色映射写成两个 `switch` 早晚会走散 —— 标签绿了、侧栏还灰着，用户读到的不是"两种显示"，而是"没连上"。统一走 `SSHPhaseDot`；多标签合成一个状态时按优先级取（`SSHSessionManager.dominant`：已连接 > 连接中 > 失败 > 已断开 > 准备中），**不能取最后一个标签**，否则刚连上的绿会被一个断掉的旧标签压回灰。`nil` = 这个窗口里没开过会话，保持原灰点。
39. **OSC 7 给的是 URL，不是路径**：终端上报的"当前目录"长这样 `file://主机名/home/user`，拿 `abbreviatingWithTildeInPath` 处理没用（它不是路径），原样贴到状态栏就像一条报错。要么解析成路径（注意主机名和 URL 里的转义），要么就别显示 —— 现在选后者，状态栏只留 `user@host · 状态`。SwiftTerm 的 `hostCurrentDirectoryUpdate` 是**必需** delegate 方法，删不掉，留空实现并写清原因。
40. **目录传输的进度按"整个目录"报**：远端建目录要按相对路径逐级来（SFTP 的 `mkdir` 不建父目录；用 `stat` 判断已存在，别靠 catch 错误 —— v3 的状态码分不出 `EEXIST`）。进度按单文件报的话，中间那条进度会在每个文件开头从 0 跳一次，看起来像传了很多遍。递归循环里放 `Task.checkCancellation()`，取消后 `catch is CancellationError` 不要标成失败（那多半是新任务顶掉了旧任务）。
41. **SwiftTerm 的滚动条不能用，得自己画**：它挂的是 `legacy` 样式的 `NSScroller`（15pt 宽、上下带箭头），独立于 `NSScrollView`，画出来只是右下角一块孤零零的白色圆角 —— 实测被当成"横向滚动条"，而且 `knobProportion` 随滚回量缩到 0.01，滚动越多越"不跟手"。改 `scrollerStyle = .overlay` 不会变好：AppKit 的 overlay 外观要靠 `NSScrollView` 驱动淡入，单独挂着**一个像素都不画**。正解是隐藏它、在那 15pt 轨道里自绘一根 4pt 滑块（`TerminalScrollbarView`），位置/比例/可滚性读 `scrollPosition` / `scrollThumbsize` / `canScroll`，拖动调 `scroll(toPosition:)`。注意 `getEffectiveWidth` 按 `scroller.frame.width` 扣列宽且是 private，**那 15pt 收不回来** —— 正好当右内边距（`rightInset = 0`），别再叠加 12pt，否则右边明显比左边宽。
42. **终端预览内容要等真实列数出来再喂**：`MacTerminalView` 建出来是默认 80 列，`makeNSView` 里立刻 `feed` 会先按 80 列折行，之后拉宽也只是把断行重新排成更碎的竖排单词。要等第一次 `sizeChanged(source:newCols:newRows:)`（那是 SwiftUI 布局完、`setFrameSize` 跑过之后的真实列数）再喂。抓终端版式快照必须用 `MACTOOLS_DEBUG_SNAPSHOT_STATE=ssh-scroll`（`SSHSession.preview` 造 400 行滚回）—— 没有滚回内容 `canScroll` 为假，滚动条根本不出现，截出来会以为"没生效"。

---

## 12. 术语表

| 词       | 含义                                          |
| ------- | ------------------------------------------- |
| 岛       | 刘海下方垂下的整片网格窗口（`IslandGridPanel`）            |
| 格子 / 卡片 | 网格中的一个模块占位（`IslandTileView` + 模块内容）         |
| 组件      | `cellCount > 1` 的卡片，自身即内容                   |
| 浮层      | 工具自己的 non-activating 面板（`KeyboardHUDPanel`） |
| 二级页     | 模块的完整操作界面（浮层内容或独立窗口）                        |
| 窗口型工具   | 需要常规窗口的工具（当前只有 SSH）                         |
| 快捷位     | 卡片上固定展示的常用项（SSH 主机），由数据属性决定，不是卡片上的配置        |
| 合批      | 把高频小块输出攒成一批再交给渲染层                           |
