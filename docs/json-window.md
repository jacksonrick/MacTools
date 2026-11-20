# JSON 工作台（窗口型）

> 2026-11 由浮层改为常规窗口，并加入 Java / Python 代码生成。本文记录**为什么这么改**
> 和**生成规则**，实现细节看代码。

## 1. 为什么从浮层挪到窗口

浮层的三条设计前提（不抢焦点、失焦即收、单行输入条）在这个工具上全是负作用：

| 浮层的假设 | JSON 的实际用法 |
|---|---|
| 打开 → 操作 → 收起，一次三五秒 | 贴一段接口响应，切到浏览器核字段，再切回来改，来回十几次 |
| 失焦就收 | 一按 ⌘Tab 去对照，正在比的两栏全没了 |
| 顶部单行输入框够用 | 原文几百行，需要多行、可滚动、能选中局部 |

所以它归到 `.window`：真实窗口、抢焦点、`⌘C`/`⌘V`/`⌘W` 走系统主菜单、人工关闭。
代价是打开期间 Dock 多一个图标（与 SSH / 图片工具一致，见 `ActivationPolicy`）。

## 2. 与浮层版的行为差异

| | 浮层版 | 现在 |
|---|---|---|
| 输入 | 顶部单行 `NSTextField`，借 `HUDRouter` 的文本通道 | 左栏多行编辑器，状态在 `JSONController.source` |
| 结果 | 一份，可双击进入编辑 | 右栏四选一（格式化 / 压缩 / Java / Python），**只读** |
| 关闭 | `didLeave` 清空 | 关窗保留内容（只在内存，不落盘），下次打开还在 |
| 折叠 | 保留 | 保留（仅格式化结果；压缩是一行、代码没有可折叠块） |

输出只读是刻意的：左边已经能改，右边再改一遍只会出现「两边不一致」这种无解状态，
旧版的 `beginEditing` / `commitEdit` / `updateEditedText` 因此整体删掉。

## 3. 数据流

```
updateSource(左栏回写) ──280ms 防抖──▶ refresh() ──▶ output ──▶ 右栏(折叠版式)
setOutputKind / rootName / javaGetters ──立即──▶ refresh()
```

- **解析成功**才替换右栏；**解析失败**只更新状态行（橙色），右栏保留上一次的合法结果。
  边打字边清空右栏会一直闪，这条规则就是为了掐掉那个闪烁。
- 「自动」开关默认开。关掉后只有 `⌘↩` / 切输出形态 / 改根类型名才会重算。
- `isStale` 表示「原文改过、右栏还是旧的」，状态行会说明，不冒充最新。

## 4. 生成器（`JSONCodeGenerator`）

### 为什么要自己解析

`JSONSerialization` 把对象解析成 `NSDictionary`：键序按哈希重排、数字统一成 `NSNumber`。
生成类时字段顺序每次都不一样，`1.50` 这种写法也会丢。所以有一套递归下降的有序解析器
（`JSONNodeParser`），产出 `JSONNode` 树，保留键序与数字字面量，报错带行列。

格式化那条路**没有**换成这个解析器：`JSONFormatter` 的字符扫描能保证格式化幂等、
保留原始排版习惯，两者解决的不是同一个问题。

### 数组元素判定用「形状」而不是「相等」

`[{"sku":"A-1"},{"sku":"B-2"}]` 的值并不相等，但它们是同一个类。用 `==` 判会把所有
对象数组退化成 `List<Object>` / `List[Any]`。判定走 `sameShape`：键名、嵌套结构、
值类型一致即可，值本身不比。

### 命名与类型

| 规则 | Java | Python |
|---|---|---|
| 字段名 | `user-name` / `user_name` → `userName`；关键字加 `_` | → `snake_case`；关键字加 `_`；被改写时行尾注释原键名 |
| 类名 | `upperCamel`，数组元素按单数（`items` → `Item`） | 同左 |
| 对象 | `public class` / 嵌套 `public static class` | 平铺 `@dataclass` |
| 数组 | `List<T>`，元素不统一 → `List<Object>` | `List[T]`，不统一 → `List[Any]` |
| 整数 | `Integer` / 超 `Int32` → `Long` | `int` |
| 小数 | `Double` | `float` |
| 布尔 / null | `Boolean` / `Object` | `bool` / `Optional[Any]` |

两个必须记住的坑：

1. Python 生成的父类字段会引用后面才定义的子类（`owner: Owner`），所以输出里固定带
   `from __future__ import annotations`，否则 import 那一刻就 `NameError`。
2. Java 的存取器写成多行标准样式。单行 `public void setX(T x) { ... }` 七十多个字符，
   在 940 宽窗口的半栏里正好折行 —— 代码视图一折行，行号就和逻辑行对不上。

生成结果做过实测：Java 用 `javac`、Python 用 `python3` 导入并构造对象，均通过。

## 5. 键盘

窗口型没有 `HUDRouter` 的按键派发通道，本应用也没有手写主菜单，所以用局部监视器
（基类 `ToolWindowController` 的 `installMonitor`），且**只认三个组合**，其余原样放行给输入法
（共用约定见 `tool-windows.md`）：

| 组合 | 动作 |
|---|---|
| `⌘↩` | 立即重算 |
| `⌘⇧U` | 去除转义（原地改左栏） |
| `⌘⇧C` | 复制结果（`⌘C` 留给文本框复制选中） |

方向键、选择、`⌘V`、撤销全是 `NSTextView` 自己的行为，不再重写一遍。

## 6. 装配点（改这个模块时要一起看的地方）

- `ModuleID.presentation` → `.window`；`usesTextInput` 不再包含 json
- `HotkeyManager.Action.init?(module:)` 放行 `.window`（JSON 仍需可绑快捷键）
- `SettingsPages`：快捷键页把它从「工具浮层」挪到「独立窗口」
- `MenuBarController`：**不加**菜单项（2026-11 起窗口型入口只走网格与快捷键页）
- `AppEnvironment.openToolWindow` → `jsonWindow.show()`；窗口生命周期在 `ToolWindowController`
- `DebugSelfTest` 13f–13h：模型层断言 + 真实窗口的行号栏命中测试
- `AppDelegate` 快照 state：`json` / `json-collapsed` / `json-java` / `json-python` / `json-empty`
