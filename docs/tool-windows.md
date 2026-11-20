# 工作台窗口（JSON / 编解码 / 加解密）

> 2026-11 起，这三个工具从浮层改为常规窗口，并共用同一套外壳与生命周期。
> 本文记录共同约定与差异；JSON 的生成规则另见 `json-window.md`。

## 1. 为什么偏偏是这三个

浮层的三条设计前提对它们全是负作用：

| 浮层的假设 | 这三个工具的实际用法 |
|---|---|
| 打开 → 操作 → 收起，一次三五秒 | 贴一段、切到浏览器 / 终端核对、再回来改，来回十几次 |
| 失焦就收 | 一按 `⌘Tab` 去对照，正在比的内容全没了 |
| 顶部单行输入框够用 | 原文几百行 / JWT 1KB / PEM 二十多行，都要多行、可滚动、能选中局部 |

其余三个浮层（剪贴板 / 翻译 / 计算器）的高频用法仍然是"取一条就走"，
浮层那套「不抢焦点、`↩` 直接把内容粘贴回原应用」是它们的核心体验，所以**不动**。

## 2. 共用骨架

```
ToolWindowController            Core/Panel/ToolWindowController.swift
  ├─ 建窗：titled + closable + miniaturizable + resizable，setFrameAutosaveName
  ├─ 激活：ActivationPolicy.acquire / present / release（关窗还回 .accessory）
  ├─ 快捷键：局部 NSEvent 监视器，只在事件落在本窗口时转发给 handleKey
  └─ 关闭：摘 contentView、释放窗口、windowDidClose() 给子类收尾

WorkbenchShell<Toolbar, Content>  Modules/Shared/WorkbenchShell.swift
  ├─ 工具栏（各模块自己给）＋ 分隔线
  ├─ 工作区（各模块自己给，自己加内边距）
  └─ 状态行：左状态（WorkbenchTone: normal / warning / notice）＋ 右按键提示
```

子类只实现三件事：`makeContentView()`、`handleKey(_:)`、`windowDidClose()`。
新增第四扇工作台窗口时照抄 `CodecWindowController` 即可，不要另写一套窗口生命周期。

## 3. 快捷键桥

窗口型没有 `HUDRouter` 那条「按键先给控制器」的通道，本应用也没有手写主菜单，
所以组合键由 `ToolWindowController.commandKey(for:)` 把事件翻成 `HUDKey`
（**只认 `⌘x` 与 `⌘⇧x` 的单字符**），再交给控制器的 `handle(_ key: HUDKey)`。

刻意不认的：`⌘C`（留给系统复制选中片段，整体复制一律 `⌘⇧C`）、`⌘A` / `⌘Z`、
方向键、`↩`。窗口里的编辑器要正常输入，多认一档就会把系统语义截走。
`⌘↩` 由 JSON 单独接（自动刷新关着时的唯一触发方式）。

## 4. 三扇窗的差异

尺寸都按「最小内容能不能站住」定，不按「有多大地方」定：三扇窗共用一张桌子，
占去半个屏幕反而挡着要对照的东西。改小过一次（2026-11-20），
所以 autosave 名带 `.v2`——不换名字的话，老用户上次存的旧尺寸会盖掉新默认值，
"调小"对他们等于没发生。


| | JSON | 编解码 | 加解密 |
|---|---|---|---|
| 默认尺寸 / 最小 | 940×600 / 850×500 | 880×560 / 760×470 | 960×610 / 860×500 |
| autosave 名 | `MacTools.JSONWindow.v2` | `MacTools.CodecWindow.v2` | `MacTools.CryptoWindow.v2` |
| 关窗后的内容 | **保留**（只在内存，不落盘） | **保留**（编好一段常要回贴浏览器） | **清空**（密钥与明文没有"留着下次用"的价值） |
| 页签 | 输出形态四选一 | URL / Base64 / Unicode / JWT | 摘要 / AES / RSA |
| 特有条目 | `⌘↩` 重算、`⌘⇧U` 去转义 | `⌘R` 反转方向 | 页签在关窗时回到「摘要」 |

关窗清空那条是 `CryptoWindowController.windowDidClose()` 调的
`clearSensitiveContent()`：先回摘要页再清内容，避免下次开窗看到一张
"密钥已空、看起来却还能接着用"的半截表单。

## 5. 装配点（改这三个模块时要一起看的地方）

- `ModuleID.presentation` → `.window`；`usesTextInput` 不含它们
- `HotkeyManager.Action.init?(module:)`：`.page` 与 `.window` 都放行
- `SettingsPages` → 快捷键页「独立窗口」组（不出现在「工具浮层」组）
- `AppEnvironment.openToolWindow` → 对应的 `xxxWindow.show()`
- `AppEnvironment.toolContent` 里**没有**它们的分支（到了就是 bug）
- `MenuBarController` 不再为窗口型工具加菜单项：入口是网格图标 + 快捷键页
- `DebugSelfTest`：窗口型断言（开的是真窗口、不进浮层、关窗内容策略）
- `AppDelegate` 快照 state：`json*` / `codec*` / `crypto*`
