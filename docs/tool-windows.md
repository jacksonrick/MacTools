# 开发工具窗口（JSON / 编解码 / 加解密）

> 2026-12 起，JSON / 编解码 / 加解密三个工具合并成一扇「开发工具」常规窗口，
> 一级标签切换工具、二级标签切换功能页。网格上只剩一个 1×1 图标（占原 JSON 的位置）。

## 1. 为什么聚合

三个工具本来就是同一类东西：顶部切页与选项、中间工作区、底部说状态，
输入都是多行文本、都需要长期开着对照浏览器 / 终端（浮层「失焦即收」不适用）。
以前是三扇几乎一样的窗口 + 三个网格图标；聚合后入口只有一个，窗口只建一次，
切工具不丢各自的模型状态（不关窗时）。

## 2. 分层

```
DevToolsWindowController        Modules/DevTools/DevToolsWindowController.swift
  └─ 继承 ToolWindowController：建窗 / ActivationPolicy / 局部按键监视 / 关窗清场
DevToolsController              Modules/DevTools/DevToolsController.swift
  ├─ section: JSON / 编解码 / 加解密（一级标签，关窗保留）
  ├─ json / codec / crypto 三个子 controller（状态机原样复用）
  └─ 分派状态行、动作快捷键；关窗让三个子 controller reset()
DevToolsWorkbenchView           Modules/DevTools/DevToolsWorkbenchView.swift
  ├─ 第一行：一级 TabStrip（prominence: .primary，带图标与选中底色）
  ├─ 第二行：二级 TabStrip（当前工具的功能页）+ 模块工具控件（XxxPaneControls）
  ├─ 内容区：JSONPaneView / CodecPaneView / CryptoPaneView
  └─ 底部状态行：复用 WorkbenchShell
```

分层依赖：`Modules/DevTools` 是唯一跨模块的聚合层（只组合，不改子工具业务）；
JSON / Codec / Crypto 三个子模块互不引用，各自只暴露 controller + Pane 视图 + PaneControls。

## 3. 一级 / 二级标签

| 一级（工具） | 二级（功能页） | 页内方向 / 模式（工具栏右侧） |
|---|---|---|
| JSON | 格式化 / 压缩 / Java / Python（`JSONController.OutputKind`） | 类名、getter/setter、自动刷新、去转义、格式化、复制 |
| 编解码 | URL / Base64 / Unicode / JWT（`CodecController.Tab`） | 编码 / 解码、反转、复制 |
| 加解密 | 摘要 / AES / RSA（`CryptoController.Tab`） | 大写、加密/解密、RSA 模式、复制 |

**标签切换不绑快捷键**（用户明确要求）。窗口内只保留各工具的动作键：

- JSON：`⌘↩` 重算、`⌘⇧U` 去转义、`⌘⇧C` 复制
- 编解码：`⌘R` 反转方向、`⌘⇧C` 复制
- 加解密：`⌘⇧C` 复制

`DevToolsWindowController.handleKey` 接 `⌘↩` 后转 `DevToolsController.handleCommandReturn()`，
其余 `⌘x` / `⌘⇧x` 经 `commandKey(for:)` 转成 `HUDKey`，由 `handleAction` 按当前一级标签分派。
`⌘C` 仍留给系统复制选中片段。

## 4. 关窗策略

关窗时 `DevToolsWindowController.windowDidClose()` 调 `DevToolsController.resetContentOnClose()`：

- **一级标签保留**：`section` 不清，重开窗口还停在上次用的工具上；
- **内部数据全部清空**：三个子 controller 各自 `reset()` —— 输入、输出、错误、折叠状态、
  AES 密钥 / IV、RSA 密钥对、明文与结果都清掉，二级页签与选项回到默认。

因此不再有旧版「JSON / 编解码关窗保留内容、加解密清空」的差异：统一清空，
密钥与明文不留在内存。内容只在内存里，不落盘。

## 5. 装配点（改这个窗口时要一起看的地方）

- `ModuleID.devTools`（`presentation == .window`、`opensPageFromGrid == true`、`prefersLeadingRow == true`）
- `HotkeyManager.Action.devTools`（唯一入口；旧 `.json/.codec/.crypto` 已删除，旧存档键读取时忽略）
- `SettingsPages` → 快捷键页「独立窗口」组只有一行「开发工具」
- `AppEnvironment`：`devTools` / `devToolsWindow`；`openToolWindow(.devTools)` → `devToolsWindow.show()`
- `IslandLayout` 逐项容错解码；`SettingsStore.islandLayoutVersion = 5`：
  旧存档丢弃 `json/codec/crypto`，`devTools` 继承原 JSON 的坐标，其他工具落位不动
- `DebugSelfTest`：入口链路、一级标签保留、关窗清空、旧布局迁移
- `AppDelegate` 快照 state：`json*` / `codec*` / `crypto*` 改为打开开发工具窗口并定位到对应一级标签
