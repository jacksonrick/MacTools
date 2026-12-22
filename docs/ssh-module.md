# SSH 工具模块 · 实施规格（v1 定稿）

> 状态：方案已定稿，待开工。本文是唯一实现依据，改动请直接改这里。

## 0. 决策记录

| # | 决策 | 连带影响 |
|---|------|---------|
| 1 | 凭据（密码/密钥口令）存 SQLite，不进 Keychain；密码框默认脱敏 + 眼睛按钮看明文 | 新增 `ssh_hosts.password` 列；`SSHCredentialStore` 取消，改为 `SSHStore` 直读；沿用现有 `settings.sqlite` 库（目录 0700 / 文件 0600） |
| 2 | SFTP 用进程内 Citadel | 新增 SPM 依赖 `Citadel`（含 `NIOSSH`）；`scripts/typecheck` 需要新桩或排除目录；SFTP 与终端是两条独立连接，共用一套凭据与 known_hosts |
| 3 | 标签栏自绘 | 不用 `NSTabView` / 系统 window tabbing；`TabBarView` 自己管 hover、拖拽重排、右键菜单 |
| 4 | 关窗 = 断开所有会话 | 窗口 `windowWillClose` 里逐个 `terminate()`；session 生命周期严格短于窗口 |
| 5 | 网格里是 **3×1 卡片**（第四行左端），**只读展示**被标记为快捷的主机，点击即连 | `ModuleID.presentation = .widget`（不是 `.page`）；`gridSpan = (3,1)`；热键不再走 `HUDRouter.open`；新增 `quickIndex` 字段 |
| 6 | 卡片内**不加任何快捷主机增删改**；快捷位是主机的数据属性，在「主机管理」里标记 | 卡片没有 `＋`、没有编辑、没有右键配置；`quickIndex` 只由主机管理写，卡片只读。遵循 `AGENTS.md` §3.3「卡片只做展示与入口」 |

四条硬约束，后面所有设计都从它们推导：

- **岛内不能抢焦点**。卡片上的"点击即连"只负责发指令，真正抢键盘的是随后弹出的独立窗口。
- **卡片只读**。快捷位显示的是一份查询 결과（`quickIndex` 非空的主机），卡片的任何点击都不写数据；增删改一律在二级页（主机管理）里发生。
- **网格 21 格已满**。加 3 格 → 24 格，7×4 = 28，第四行留 4 个空位。
- **SSH 窗口与所有 HUD 浮层是两套世界**。不要复用 `HUDRouter` 的 level / 按键派发 / 焦点模型。

---

## 1. 入口

### 1.1 岛内 3×1 卡片

尺寸 244×76（3×76 + 2×8），与天气 2×1（160×76）同高，圆角与材质沿用现有组件（`IslandTileView` 的 span 分支 + `GlassStyle`）。

```
┌──────────────────────────────────────────┐ 244×76
│ ▣ SSH                          管理 ›    │ 头部 13pt
│ ┌────────┐ ┌────────┐ ┌────────┐         │
│ │● web-01│ │  db-01 │ │        │         │ 三个快捷位 42pt
│ │ 10.0.1…│ │ 10.0.1…│ │        │         │
│ └────────┘ └────────┘ └────────┘         │
└──────────────────────────────────────────┘
```

**卡片只读**：显示哪三台由 `ssh_hosts.quickIndex` 决定，唯一修改入口是侧栏底部「卡片」小窗口（`SSHQuickPicker`，全部主机 + 勾选框 + 上限 3）。卡片里**没有** `＋`、没有编辑、没有排序、没有长按菜单——`AGENTS.md` §3.3 的硬规则。

**度量**（按 8pt 栅格）：

| 元素 | 值 |
|---|---|
| 内边距 | 8（上下左右） |
| 卡片内边距 | 水平 12 / 垂直 10（格子圆角 22，8pt 会让左上角内容压在弧线上） |
| 头部行高 | 13 |
| 头部图标 | 13×13，圆角 4，`terminal` 符号，tint `.blue` |
| 头部标题 | 10.5pt semibold；右侧"管理 ›" 9pt，仅在 hover 时淡入 |
| 头部与快捷位间距 | 3 |
| 快捷位高度 | 40，间距 6，等分剩余宽度（三个各 69）；40 = 76 − 10×2 − 13 − 3 |
| 快捷位圆角 | 8，填充 `Color.primary.opacity(0.06)`，描边 `0.5pt primary.opacity(0.10)` |
| 位内主行 | 主机名 10.5 semibold，尾部截断 |
| 位内次行 | `user@host` 8.5 regular，`.tertiary`，尾部截断 |
| 状态点 | 4pt，贴位左上角内 6pt |

**快捷位五种状态**：

| 状态 | 表现 |
|---|---|
| 空闲（无会话） | 灰点；hover 时整位底色提到 0.10 |
| 已连接 | 绿点（`Color.green`） |
| 连接中 | 黄点 + 点位呼吸（`Motion` 已有 curve，1.2s 循环） |
| 失败 | 红点，3 秒后回落为灰；再点一次即重连 |
| 空位（固定不足 3 台） | 只留 6% 底色占位，**无文字、无图标、不可单独点**；点它等同卡片空白 → 开窗 |

**交互**：

| 操作 | 结果 |
|---|---|
| 单击主机位 | 直连 SSH：建标签 → 窗口前置 → 焦点进终端 |
| `⌥` + 单击主机位 | 直连 SFTP |
| 右键主机位 | 连接 / 打开 SFTP / 在管理中查看（开窗并选中该主机） |
| 单击卡片其他位置（头部、空位、间距） | 打开 SSH 窗口（主机管理），不建会话 |
| 悬停 | 仅视觉反馈，不浮出按钮、不弹菜单 |

**空态**（没有任何主机被固定）：卡片中央 `terminal` 16pt + "主机管理" 9pt，点击开窗。**不弹新建表单**——新建是二级页的动作。

> 为什么空白区开窗而不是"开窗并新建会话"：卡片的第一职责是**管理入口**，快捷位才是"快"。空白区误触的代价必须低。
>
> 为什么卡片上不放 `＋`：加/删/改快捷位本质是编辑主机数据，应该和主机表单在同一处完成；卡片每多一个可操作点，误触成本就多一分，也违背"卡片不做设置"。用户第一次找不到入口的补偿是**空态文案 + 菜单栏最近连接**，不是往卡片里塞按钮。

### 1.2 布局算法影响

- `gridSpan = GridSpan(3, 1)` → `cellCount == 3`，在 `makeDefault` 里归入"大组件"，**排在 `weather` 之后**（`case ssh` 必须放在枚举最后，否则默认落位会变）。
- 落位推演（`makeDefault`：先 1×1，后大组件，`firstFree` 按行扫描）：
  - 行 0：clipboard / screenshot / translation / calculator / json（col 0–4）+ calendar 2×2（col 5–6）
  - 行 1：quickApps 3×2（col 0–2）、systemMonitor 2×2（col 3–4）
  - 行 2：weather 2×1（col 5–6）
  - 行 3：**ssh 3×1 → (col 0, row 3)**，其余 4 格空
- 老用户（已存布局）：`ensureAllModules()` 的 `placeFirstFree` 同样会落到 (0,3)；但若用户手动重排过，可能落在别处——**不要强制纠正**，交给 `compact()` 与用户。
- `rowCount` 由 3 变 4，岛高 +84pt，`grid.syncRows()` 自动跟随。
- `scripts/typecheck.sh --layout` 的 44 条断言里涉及默认行数的需要更新（新增：ssh 默认落位 (0,3)、3×1 越界拒绝）。

### 1.3 热键与菜单栏

- `HotkeyManager.Action` 新增 `.ssh`，`displayName = "SSH"`，建议默认 `⌥S`（仍走现有应用内冲突检测）。
- `Action.targetModule` 返回 `.ssh`，但 **`perform()` 里要提前拦**：

```swift
func perform(_ action: HotkeyManager.Action) {
    if action == .ssh {
        openSSHWindow()            // 已开 → 前置；未开 → 建窗
        return
    }
    ...
}
```

原因：`router.open(.ssh)` 对 `.widget` 是空操作（`HUDRouter.open` 第一分支直接 return），快捷键会变成哑键。

- `MenuBarController` 右键菜单只放一项「打开 SSH」：菜单栏是"随手打开一个东西"的地方，把主机列表搬进去只会越拉越长（挑主机在窗口里做——有分组、有搜索）。⌥S 的全局入口照旧。
- `Action.init?(module:)` 里 `case .ssh: return nil`（它不是 page 型），所以设置页「快捷键」里**单独一组「独立窗口」**放它，见 §6。

---

## 2. 主机管理

### 2.1 数据模型（GRDB migration `v3.ssh` + `v4.sshDefaultPath`）

```sql
CREATE TABLE ssh_groups (
    id         TEXT PRIMARY KEY,
    name       TEXT NOT NULL,
    sortIndex  INTEGER NOT NULL
);

CREATE TABLE ssh_hosts (
    id              TEXT PRIMARY KEY,
    groupID         TEXT,                          -- NULL = 未分组
    name            TEXT NOT NULL,
    host            TEXT NOT NULL,
    port            INTEGER NOT NULL DEFAULT 22,
    username        TEXT NOT NULL,
    authKind        TEXT NOT NULL,                 -- "auto" | "password" | "key"
    identityPath    TEXT,                          -- authKind == key 时
    password        TEXT,                          -- 决策 1：同库明文，靠文件权限保护
    defaultRemotePath TEXT,                        -- v4：SFTP 连上后进入的目录（NULL = 登录目录）
    remark          TEXT,
    quickIndex      INTEGER,                       -- 0/1/2 = 快捷位；NULL = 不在卡上
    lastConnectedAt DATETIME,
    sortIndex       INTEGER NOT NULL
);

CREATE INDEX idx_ssh_hosts_group ON ssh_hosts(groupID, sortIndex);
CREATE UNIQUE INDEX idx_ssh_hosts_quick ON ssh_hosts(quickIndex) WHERE quickIndex IS NOT NULL;

CREATE TABLE ssh_bookmarks (                       -- SFTP 左栏常用目录
    id        TEXT PRIMARY KEY,
    path      TEXT NOT NULL,
    sortIndex INTEGER NOT NULL
);
```

- `defaultRemotePath` 单独加一列（`ALTER TABLE … ADD COLUMN`），不塞进 `remark`：它是连接参数，要能原样回填进表单，混进备注就再也拆不出来。**"默认远端目录"属于主机**（`/var/www/site`），**"常用目录"属于本机**（`~/Downloads`），两者不要合并。

- `quickIndex` 用**局部唯一索引**保证"一格一个主机"；`setQuick(hostID:enabled:)` 取 0→1→2 中第一个空位，已满 3 个时返回 `.full` 由调用方提示。做成"设为某值"而不是 toggle：勾选框必须能表达"已经是这个状态"，toggle 在重复调用时会把状态翻掉。**只有卡片设置窗口调用它**，卡片不写库。
- 密码明文入库是决策后的既定事实。两条纪律：**任何 `Log.trace` 不得打印 host 整行**；**不做导出/同步**（避免把库带到别处）。
- `authKind` 三档：`auto`（新默认，不存凭据，交给 ssh）、`password`、`key`。**填不填凭据是便利，不是前置条件** —— `isConfigured` 只看 `host` 与 `username`，所以"只填地址和用户名"就能保存。这一档是后来加的：之前强制二选一，恰好把最常见的场景（agent 里已有密钥 / `~/.ssh/config` 已配好）挡在表单外面。

### 2.2 主机表单（Sheet，宽 460）

字段顺序：名称 / 分组（下拉，含"未分组"）/ 地址 + 端口（端口 `.number.grouping(.never)`，不能出现 2,222）/ 认证方式（三段分段控件 174 宽、靠左，**不要 `.fixedSize()`**）/ 该档的说明灰字 /（密码 `SecureField`，或密钥路径 + 口令）/ 默认目录 / 备注。

- 三档各自的说明写在 `SSHAuthKind.hint` 里，表单直接取用：`auto` 说明"交给 ssh：agent / config / 默认私钥 / 终端里输密码"，`password` 说明"留空也可以，那时在终端里输入"，`key` 说明"口令留空表示私钥没有加密"。没有这行字，"自动"会被读成"没配置好"。
- 密码/私钥都允许留空：留空等于"这次不保存凭据"，连接时该问什么就问什么，和系统终端一致。表单**不拦**这种保存。

**「默认目录」**：SFTP 标签连上后直接进这个目录（`~` 开头按登录目录解释，见 §5.2）。留空 = 登录目录；填了但服务器上不存在 / 不是目录时回落到登录目录，并在状态栏明确说一句 —— 静默换目录会让人以为连错了机器。标签列宽 54pt：4 个汉字在 11pt 下刚好一行，窄了会折行、整块表单跟着变高。

**表单里没有「固定到卡片」**：卡片显示是集合级设置，见下面的小窗口。

**密码框交互**（决策 1 的具体落地）：

- 已有密码时初始显示 `••••••••`（服务端不真读，用一个 `hasStoredPassword` 标记控制占位）。
- 右侧一个 16pt 眼睛按钮：`eye` ↔ `eye.slash`，点击切换 `TextField` / `SecureField`。
- 两者互换会丢焦点、丢光标位置 → 用 `@FocusState` + `.id(isRevealed)`，切换后把焦点还给输入框并把光标移到末尾：

```swift
@FocusState private var focus: Field?
@State private var isRevealed = false

Group {
    if isRevealed {
        TextField("密码", text: $password).focused($focus, equals: .password)
    } else {
        SecureField("密码", text: $password).focused($focus, equals: .password)
    }
}
.textFieldStyle(.roundedBorder)
.onChange(of: isRevealed) { _, _ in focus = .password }
```

- 编辑态留空 = **不修改**（保存时跳过该列），输入任何字符 = 覆盖。删除密码用一个单独的"清除"按钮，避免"空 = 清空"的歧义。

### 2.3 分组规则

- 一级分组，无嵌套。删除分组时组内主机落到 `groupID = NULL`（"未分组"伪分组，不可删）。
- 分组名唯一（大小写不敏感），改名即时落库。
- 分组顺序 `sortIndex`，拖动排序（P1；v1 用"上移/下移"右键菜单即可）。

### 2.4 右键菜单（主机行）

连接 · 连接并打开 SFTP · 复制 `ssh user@host -p port` · 编辑… · 移到分组 › · 删除（`⌫` 亦可，带确认）。**没有"固定到卡片"**：它不属于单台主机，见「卡片显示」小窗口。

### 卡片显示（`SSHQuickPicker`，sheet 400×自适应高）

侧栏底部第三个按钮：「卡片」，列出**全部主机**，每行一个勾选框，勾选即占卡片一位，上限 3：

```
┌────────────────────────────────────────┐
│ 网格卡片                                │
│ 勾选最多 3 台主机，按勾选顺序显示在…    │
├────────────────────────────────────────┤
│ ☑ web-01                deploy@10.0.1.12│
│ ☑ db-01                   root@10.0.1.31│
│ ☑ staging    ubuntu@staging.example.com…│
│ ☐ jenkins              admin@ci.internal│ ← 满 3 台后 0.4 透明禁用
├────────────────────────────────────────┤
│ 已选 3/3  最多 3 台，先取消一台   [完成] │
└────────────────────────────────────────┘
```

- 高度 = `行数 × 33 + 16`（最多 8 行后滚动）。**不要固定 440**：四台主机时空出半屏，像没画完。
- 满 3 台时未选中行 `disabled` + 0.4 透明，比"点了没反应"或"点了弹错误"更清楚。
- 顺序按 `store.sections` 铺开，与左侧侧栏同序；位次由 `setQuick` 取第一个空位，所以取消再勾 = 移到末位（副标题已写明"按勾选顺序"）。
- 详情页只留一行**只读**信息「卡片：第 1 位 / 未显示」，不放按钮。

---

## 3. 窗口

### 3.1 结构

单窗口 + 自绘标签栏，默认 1080×680，最小 860×520。

- 左侧栏默认 208pt（**可拖拽调宽**，范围 184–320，双击分隔线归位；宽度记在 `ssh.sidebarWidth`）：搜索（`⌘F` 聚焦）→ 分组 → 主机行（状态点 / 名称 / `user@host`）→ 底部「＋ 新建主机 / 分组 / 卡片」。不到 192pt 时底部三颗按钮自动只留图标（文字会被压成省略号）。
- 主机行的状态点和标签栏**共用 `SSHPhaseDot`**：这台主机有会话时按 `SSHSessionManager.dominant` 的结果上色（已连接绿 / 连接中黄 / 失败红 / 断开灰），没开过会话才是一颗灰点。同一台机器开着终端和 SFTP 时取优先级最高的那个 —— 只要有一个连着就是绿，不能让一个断掉的旧标签把绿压成灰。颜色映射只有一份，改一处两边同步（见第七轮修复表）。
- 右侧：标签栏（34pt）+ 内容区（终端或 SFTP）+ 状态条（22pt，SFTP 才显示）。终端自带 12pt 横向 / 9pt 纵向内边距（`TerminalMetrics`），文字不贴边；内边距由 `TerminalContainerView` 算，不用 SwiftUI `.padding()`（见 AGENTS.md 坑 36）。窗口最底那条状态条只写 `user@host · 状态`：OSC 7 报的"当前目录"是 `file://主机/路径` 这种 URL，直接贴上去像一条报错，已经拿掉（见第八轮修复表）。
- 空态 = 主机管理主页：最近 3 条 + `⌘K 快速连接` + 新建按钮。
- 材质：`NSVisualEffectView`（`.sidebar` / `.underWindowBackground`），**不要用**岛内的 Liquid Glass 外壳——这是常规应用窗口。
- 标题栏：原生，`titleVisibility = .visible`，标题固定 "MacTools SSH"；`isReleasedWhenClosed = false`，由 `SSHWindowController` 持有。

### 3.2 激活策略

```swift
NSApp.setActivationPolicy(.regular)
NSApp.activate(ignoringOtherApps: true)
window.makeKeyAndOrderFront(nil)
```

- 最后一个 SSH 窗口关闭 → `NSApp.setActivationPolicy(.accessory)`。
- 代价：打开期间 Dock 出现一个图标。接受（真窗口必须有主菜单，否则 `⌘C`/`⌘V`/`⌘Q` 全废）。
- 注意顺序：先切策略再激活，否则窗口可能起来了但不在最前。

### 3.3 关闭语义（决策 4）

`windowWillClose` →

1. `sessionManager.closeAll()`：每个 tab 先 `terminate()` 传输、再释放 SwiftTerm view；
2. 切回 `.accessory`；
3. 释放 controller（下次开窗重建，与现有"关掉即销毁"的哲学一致）。

若存在活动会话，弹一次系统样式确认（"关闭窗口将断开 N 个会话"），设置页可关掉这条确认。

### 3.4 标签栏（决策 3）

| 项 | 规格 |
|---|---|
| 高度 | 34 |
| 标签宽度 | 自适应，最小 96，最大 180，超出横向滚动（不做收缩变窄） |
| 内容 | 状态点 6pt + 标题（主机名或自定义）+ 关闭 ×（hover 出现） |
| 选中态 | 底材 `.primary.opacity(0.08)` + 底部 2pt accent 条（与现有设置页药丸动效一致） |
| 图标 | SSH 用 `terminal`，SFTP 用 `folder`（12pt，accent 色） |
| 切换 | `⌘1`–`⌘9`、`⌃Tab` 循环、滚轮横滑 |
| 关闭 | `⌘W`、中键、hover ×；右键：重连 / 克隆 / 重命名 / 关闭其他 / 关闭全部 |
| 重连 | 断开态的标签点击标签体 = 重连（不需要右键） |
| 拖拽 | 标签间拖动重排（v1 可省） |

标题默认 = `host.name`；重复连接同一主机时追加序号（`web-01 (2)`）。

---

## 4. 终端

### 4.1 选型

**SwiftTerm 渲染 + 系统 `/usr/bin/ssh` 通过 PTY 承载**。

理由：真正难的不是加密，而是 `~/.ssh/config`、agent、FIDO 密钥、`keyboard-interactive`（2FA）、`known_hosts` 交互、ProxyJump、算法协商、locale。交给系统 ssh，行为与 Terminal.app 逐字节一致，且零加密代码。

代价（明确接受）：密码/口令提示本质上发生在终端里。要做"存了密码就静默登录"，靠的是临时 `SSH_ASKPASS` 脚本 + `SSH_ASKPASS_REQUIRE=force`（见 `SSHAskpass`），不是 `sshpass`。

密码自动填与指纹确认这两件事的关系，是这块最容易踩反的地方：

| 指纹状态 | 自动接受开关 | ssh 会问什么 | 能不能用 askpass |
|---|---|---|---|
| 已记录 | 任意 | 只问密码 | 能 |
| 没记录 | 开 | **不问**（`accept-new` 自己写盘） | 能 —— 因此首次连接一次就进去 |
| 没记录 | 关 | 先问 `yes/no`，再问密码 | **不能**，否则密码会被当成指纹问题的答案（第十轮修复表） |

开关是 `SettingsStore.sshAutoAcceptHostKey`（默认开，落在 `kv` 表 `ssh.autoAcceptHostKey`），终端与 SFTP 共用同一个值：终端把它翻成 `-o StrictHostKeyChecking=accept-new`，SFTP 用它决定要不要放行 `known_hosts` 守卫。「测试连接」只把文案对齐，仍然不写信任库。

### 4.2 PTY 实现

- `forkpty()` 一步拿到 master 与子进程：它在子进程里做 `login_tty`（setsid → **TIOCSCTTY** → dup2 0/1/2），所以 pty 是这个会话的**控制终端** —— 少了 TIOCSCTTY，`ssh` 打不开 `/dev/tty`，指纹确认与密码提示这类 tty 交互全废（见第十轮修复表）。argv/envp 在 fork **之前** `strdup` 好，子进程里只调 `setsid` / `dup2` / `close` / `execve` / `_exit` 这些 async-signal-safe 的调用，不碰 malloc/objc —— GUI 进程 fork 的老坑就是这么绕开的。父进程把 master 设非阻塞。
- master 设 `O_NONBLOCK`；读用 `DispatchIO(type: .stream)`，写用手写循环处理 `EAGAIN`（攒 `pendingWrite`，等 `DispatchIO.write` 回调再续）。
- `read == 0` 或 `waitpid` 返回 → `onExit(status)`；`status != 0` 且不是用户主动关闭时，标签转"已断开"并保留缓冲。
- 参数：`/usr/bin/ssh -p <port> [-i <identityPath>] -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o TCPKeepAlive=yes <user>@<host>`。
- 环境：继承父进程（保 `SSH_AUTH_SOCK`、`LANG`），强制 `TERM=xterm-256color`、`COLORTERM=truecolor`。
- resize：`ioctl(master, TIOCSWINSZ, &winsize)`；内核自动给前台进程组发 `SIGWINCH`。首次 `start` 就要按当前 view 的 cols/rows 设置，否则首屏是 80×24 再跳一次。

```swift
// Transport/SSHTerminalProcess.swift
final class SSHTerminalProcess {
    private(set) var master: Int32 = -1
    private var pid: pid_t = 0
    var onData: (@Sendable (ArraySlice<UInt8>) -> Void)?
    var onExit: (@Sendable (Int32) -> Void)?

    func start(_ host: SSHHost, cols: Int, rows: Int, env: [String: String]) throws
    func write(_ bytes: ArraySlice<UInt8>)
    func resize(cols: Int, rows: Int)
    func terminate()   // kill(pid, SIGHUP) → 200ms 后 SIGKILL 兜底 → close(master)
}
```

### 4.3 SwiftTerm 集成

- 用 `TerminalView`（不是 `LocalProcessTerminalView`，IO 自己管），`NSViewRepresentable` 包一层。
- 实现 `TerminalViewDelegate`：`send(source:data:)` → `process.write`；`sizeChanged(source:newCols:newRows:)` → `process.resize`；`clipboardCopy` / `clipboardCopy` 走 `NSPasteboard`。
- **输出合批（性能关键）**：不要在 `onData` 里直接 feed。攒 8ms 或 64KB 再喂主线程：

```swift
private var pending = [UInt8]()
private var flushScheduled = false

func ingest(_ bytes: ArraySlice<UInt8>) {
    pending.append(contentsOf: bytes)
    guard !flushScheduled else { return }
    flushScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(8)) { [weak self] in
        guard let self else { return }
        self.flushScheduled = false
        let chunk = self.pending; self.pending.removeAll(keepingCapacity: true)
        self.terminalView.feed(byteArray: chunk[...])
    }
}
```

- 配色：跟随系统深浅（`configureNativeColors()` 后按 `NSApp.effectiveAppearance` 覆盖前景/背景/光标色）；字体默认 `SF Mono 12`，设置页可改（字号 10–18）。
- 滚回行数默认 2000，设置范围 1000–10000。
- **滚动条自己画**（`TerminalScrollbarView`）：SwiftTerm 挂的那条 `NSScroller` 是 `legacy` 样式（15pt 宽、上下带箭头）且独立于 `NSScrollView`，外观是坏的 —— 实测在窗口右下角画出一小块白色圆角，被当成"横向滚动条"；换 `overlay` 样式则一个像素都不画。所以隐藏它、在它本来占的 15pt 轨道里画一根 4pt 圆角滑块：比例读 `scrollThumbsize`、位置读 `scrollPosition`、拖动调 `scroll(toPosition:)`，只在 `canScroll` 为真时出现。**`getEffectiveWidth` 是按 `scroller.frame.width` 扣列宽的（private），所以那 15pt 拿不回来** —— 正好当右内边距用（`TerminalMetrics.rightInset = 0`），否则右侧会比左侧宽出一截。
- `optionAsMetaKey = true`（`⌥` 发 `Esc+`，`vim`/`emacs` 用户必需）。
- 右键菜单：复制 / 粘贴 / 全选 / 清屏 / 查找（P1）/ 断开。

### 4.4 键位

由主菜单承担（这也是必须切 `.regular` 的原因）：`⌘C` `⌘V` `⌘A` `⌘K` `⌘W` `⌘1–9` `⌘+/-/0`（字号）、`⌘F`（SFTP 搜索 / 终端查找 P1）。

---

## 5. SFTP

### 5.1 连接与认证

- 依赖：`Citadel`（SPM），本质是 NIOSSH + SFTP v3 封装。
- 认证：`authKind == .password` → `.passwordBased(user:password:)`；`.key` → 读 `identityPath`，用 `Curve25519.Signing.PrivateKey`（ed25519）或 RSA 私钥，口令取 `passphrase` 字段（同表存）。
- **主机密钥校验不要 `acceptAnything()`**：用 `ssh-keygen -F <host>` 查系统 `known_hosts`，命中即连；未命中弹指纹确认（SHA256），确认后 append 到 `~/.ssh/known_hosts`（与终端那条 ssh 共用同一份信任库，不会出现"终端信了 SFTP 还问"）。
- 连接串行化：一个 `SFTPSession` actor 持有一条 `SSHClient` + 一个 `SFTPClient`，所有调用 `await` 串行。

### 5.2 双栏交互

- 左：本地目录，顶部 chips 是常用目录（`ssh_bookmarks`），`+` 添加（`NSOpenPanel` 选目录），右键"从常用目录移除"；路径面包屑可点。栏头那颗**眼睛**控制是否显示点文件（`.env` / `.gitignore` / `.github`），**默认显示**：要传的常常正是这些文件，藏起来的结果是"我明明有这个文件，工具里却找不到"；开关落 `UserDefaults`（`ssh.sftp.showsHiddenLocal`），跨标签、跨启动一致。
- 右：服务器目录，路径可编辑（回车跳转），`⟳` 刷新，`+` 新建目录。初始目录取主机的「默认目录」（`expand` 把 `~` 折成相对路径 → `getRealPath` → `getAttributes` 确认是目录），不可用则回落到登录目录并提示。
- 中间：上传 `→` / 下载 `←`，只判"有没有选中"（文件和目录都能传），没选就置灰；双击目录进入，双击文件 = 下载到左栏当前目录并 `open`。
- 列表：**三列 —— 名称 / 更新时间 / 大小**，点表头排序：同一列再点翻方向，换列用该列的默认方向（名称升序、时间与大小降序——点"大小"是想找最大的，给升序等于白点一次）；本地与远端各记一份排序；**目录恒在文件之前**，只在同类之间比大小/时间；排序在本地做，不重新请求。
- 状态条：左边是连接/传输状态，右边是当前目录项数；**连接失败时这里不重复错误文案**（失败原因只在右栏失败态里说一次，窗口底部只留「连接失败」四个字）。
- 拖拽：**从访达把文件 / 目录拖到右栏就上传**（`.dropDestination(for: URL.self)`，一次可带多个，文件和目录混着也行，落到右栏当前目录）；拖动经过时整块虚线高亮并写明"松开上传到哪个目录"，否则鼠标下面全是行视图，分不清松手会发生什么。远端 → 本地仍是"下载到左栏当前目录"。
- 左栏读不出来时**必须说清是哪一种空**：`~/Documents` / `~/Desktop` / `~/Downloads` 受「文件与文件夹」权限保护，被拒时 `contentsOfDirectory` 抛 EPERM，界面给一张状态卡（点了去系统设置 › 隐私与安全性 › 文件与文件夹，附「重试」按钮 + 打开设置按钮）；被「隐藏点文件」挡掉时提示点栏头的眼睛；只有真的没东西才写"这个目录是空的"。三者的判定在 `SFTPSession.loadLocal` + `describeLocalFailure`。
- 删除：`⌫` 或右键，带确认（列出前 3 个名字 + "共 N 项"）。

### 5.3 传输

- 单文件 32KB 分块、顺序写（`withFile` 里一个 offset 循环），进度节流到 256KB 一次。
- **目录是递归传的**：`uploadDirectory` 先按相对路径逐级 `mkdir`（`ensureDirectory` 用 `stat` 判断存在、同名文件明确报错），再逐个文件上传；`downloadDirectory` 先扫一遍远端树拿到总大小，再逐个文件落盘。进度报的是**整个目录的累计字节数**，否则中间那条进度会在每个文件开头从 0 跳一次。
- **拖一批东西进来**：`SFTPConnection.upload(items:to:progress:)` 先把每一项要传的清单点清（目录走 `localFiles` 递归列一遍，这份清单直接复用，不重复扫树），再按**整批**累计字节报进度；目录合并策略与单条上传一致（远端同名目录往里补、同名文件覆盖）。
- 中间那列**不再画竖向进度条**：底部状态栏已经有一条横向进度 + 文件名 + 百分比，两处同时跳只会让人分心（见第八轮修复表）。
- 同名冲突：默认先问一句（目录是"合并覆盖"）。覆盖 / 跳过 / 重命名这套 P1 再做。
- 取消：`Task.checkCancellation()` 落在每个文件开头和每 256KB 一次；被新任务顶掉不算失败（`catch is CancellationError` 直接返回）。

### 5.4 线程

SFTP 全在 actor 内；UI 只读不可变快照（`[RemoteEntry]`）。列表刷新用"取整目录 → 排序 → 一次性赋值"，不做增量 diff。

---

## 6. 与现有工程接入（文件级清单）

| 文件 | 改动 |
|---|---|
| `Core/Island/ModuleID.swift` | `case ssh` **放最后**；`gridSpan (3,1)`、`presentation .widget`、`opensPageFromGrid = false`、`usesTextInput = false`、`symbol "terminal"`、`tint .blue`、`subtitle "主机 · 终端 · SFTP"` |
| `Core/Island/IslandLayout.swift` | 注释里"21 格严丝合缝"改为 24 格；断言补 3×1 |
| `Core/Hotkey/HotkeyManager.swift` | `case ssh` + `displayName` + `targetModule`（`init?(module:)` 返回 nil） |
| `Core/Settings/SettingsStore.swift` | `defaultShortcuts[.ssh] = ⌥S`（可选）；新增 `sshFontSize` / `sshScrollback` / `sshConfirmOnClose` / `sshConfirmPasteMultiLine` |
| `Core/Panel/HUDRouter.swift` | `ModulePresentation` 加 `.window`；`open()` 增加分支 → `presenter.openToolWindow(_:)`；`text` / `applyText` / `resetText` 三个 switch 补 `.ssh`（返回空串/直接 return） |
| `Core/Panel/ToolPresenting.swift`（实为 `HUDRouter.swift` 内的协议） | 协议加 `func openToolWindow(_ tool: ModuleID)`，由 `AppEnvironment` 实现 |
| `App/AppEnvironment.swift` | 装配 `SSHStore`、`SSHSessionManager`、`SSHWindowController`（**懒加载**）；`perform()` 顶部拦 `.ssh`；`islandTileContent` 加 `.ssh` 分支 |
| `App/MenuBarController.swift` | 菜单加一项「打开 SSH」（不列主机） |
| `Core/Settings/SettingsPages.swift` | 新页 `ssh`（图标 `terminal`），只有两组：终端（字号 / 滚回行数）、常用目录；快捷键统一在「快捷键」页的「独立窗口」组里录 |
| `Core/Island/UI/IslandGridView.swift` | 3×1 卡片的 hover/drag 命中（沿用现有 span 逻辑，确认阈值） |
| `Modules/Shared/ModuleCard.swift` | 若需要 3×1 的卡片外壳 |
| `scripts/typecheck/` | 新增 `SwiftTermStub.swift`（~70 行）、`CitadelStub.swift`（~90 行） |
| `scripts/selftest` / `DebugSelfTest.swift` | 新增断言：默认落位 (0,3)、快捷位上限 3、关窗后 session 归零 |
| `README.md` | 功能表、快捷键表、目录结构、数据库表、"SSH 需要读 ~/.ssh" |

新增目录：

```
MacTools/Modules/SSH/
  Model/      SSHHost、SSHGroup、SSHBookmark
  Store/      SSHStore（GRDB + migration v3）
  Transport/  SSHTerminalProcess（openpty+ssh）、SFTPConnection（Citadel）
  Session/    SSHSessionManager、TabSession、TerminalTab、SFTPTab
  UI/         SSHWindowController、SSHRootView（含 SSHColumnSplitter / SSHColumnWidth）、
              SSHTabBar、TerminalPane（含 TerminalContainerView / TerminalMetrics）、SFTPPane、
              SFTPListSorting（三列排序 + 时间格式）、SSHHostEditor、SSHQuickPicker、SSHIslandCard
```

---

## 7. 流畅度 checklist

1. 终端输出合批 8ms / 64KB（§4.3）。
2. 滚回行数默认 2000；标签数 > 8 时提示（不做硬上限）。
3. SFTP 大目录用 `LazyVStack` + 后台排序，不每帧 diff。
4. SSH 模块懒初始化，不拖慢菜单栏启动（现有冷启动已很快，别毁在这）。
5. 卡片状态点靠 `SessionManager` 的事件驱动，**不要**每秒轮询；无会话时卡片不产生任何定时器。
6. 关窗时同步 `terminate()`，不等待 `waitpid` 阻塞主线程（放后台，最多 200ms 后 SIGKILL）。

---

## 8. 里程碑（每步都可独立验收）

| 阶段 | 内容 | 验收 |
|---|---|---|
| M1 骨架 | `ModuleID.ssh` + 3×1 卡片占位 + 热键 + 空窗口（侧栏假数据、标签栏可切） | 岛上出现卡片，点开有窗口，能关回 accessory，Dock 图标消失 |
| M2 主机管理 | `SSHStore` + migration v3 + 侧栏 CRUD + 表单（含脱敏/眼睛）+ 快捷位 | 重启后数据在；快捷位最多 3；密码看得到明文 |
| M3 终端 | PTY + ssh + SwiftTerm + 多标签 + 断线重连 + 键位/菜单 | `vim` / `htop` / 中文 / `yes` 不卡；resize 正确；⌘C/⌘V 可用 |
| M4 SFTP | Citadel 连接 + 双栏 + 上传下载 + 新建/删除 + 书签 | 100MB 文件有进度；同名冲突可选；连接失败有可读原因 |
| M5 收尾 | 设置页、菜单栏最近连接、自检断言、README、typecheck 桩 | `./scripts/typecheck.sh --layout` 与 `selftest.sh` 全绿 |

### 落地状态（2026-11-15）

M1–M5 全部完成，`./scripts/typecheck.sh --layout`（47/47）与 `./scripts/selftest.sh`（308/308）全绿。实际落地与计划的差异：

- **卡片**：不写"快捷主机"入口，改为在主机管理里标记卡位（`quickIndex`），卡片纯只读展示（§3.3 三层模型）。
- **卡位设置**：改成独立小窗口（`SSHQuickPicker`，列出全部主机 + 勾选框，最多 3 台），不散落在编辑页/详情页里。
- **测试连接**：计划外新增。三段式（TCP → banner → 认证），不改 `known_hosts`、不写任何东西。
- **设置项收敛到 3 组**：字号、滚回行数、常用目录。主机数据不进设置页。
- **SFTP 书签**：全局一份（`ssh_bookmarks` 表），不按主机分 —— "我常从 ~/Downloads 传东西"是本机习惯。
- **滚回行数**只对新标签生效：改 `options.scrollback` 必须 `resetToInitialState()`，会清空当前输出，所以不就地改。

### 体验修复（第二轮，2026-11-15）

| 现象 | 根因 | 处理 |
|---|---|---|
| 卡片 hover 冒出"管理 ›" | 多余的提示文字 | 删掉；整张卡片仍是入口，只留手型光标 |
| `Ctrl-D` 退出 / 关标签 → 整个 App 闪退 | 写事件源长期 `suspend()`，随 `SSHTerminalProcess` 释放时 libdispatch `abort`（`Release of an inactive object`） | 写源改成"EAGAIN 时创建、写空即 `cancel()`"，永不 `suspend`；`deinit` 兜底 cancel；`close()` 强引用自己保证清理跑完 |
| 终端连过了，SFTP 还说"没确认过指纹" | `ssh-keygen` 没有 `-p` 参数，非 22 端口必须自己拼 `[host]:port` | 按 OpenSSH 的写法拼查询串（IPv6 一律带括号），并用 `ssh -G` 取**生效的** known_hosts 文件列表 |
| SFTP 单击高亮慢半拍 | `.onTapGesture` 与 `.onTapGesture(count: 2)` 共存，SwiftUI 要等一个双击窗口（约 0.5s） | 行内只挂单选手势，自己比较两次点击间隔（0.35s）识别双击 |
| 栏头图标不像按钮 | 裸 `Image` + 只有系统 tooltip | `HeaderIconButton`：悬停底色 + 手型光标 + tooltip；上传/下载按钮加悬停描边与放大 |
| 同名标签分不清 SSH / SFTP | 9pt 灰色小图标 | 16pt 类型色块（绿=终端、蓝=SFTP）+ 类型文字标签 `SSH` / `SFTP` |
| 空分组从侧栏消失 | `sections` 过滤掉了空组 | 空组常驻，并给一行"＋ 新建主机"直达该组 |
| 测试连接失败信息看不全 | 徽标只有一行 | 失败改成弹窗（首行 `user@host:port`，下面是完整原因）；通过 / 半通仍留在按钮右侧

### 体验修复（第三轮，2026-11-15）

| 现象 | 根因 | 处理 |
|---|---|---|
| 详情页"上次连接"格式不固定 | 用的是 `.formatted(date:time:)`，跟随系统区域设置 | `DateFormatter` 定死 `yyyy年MM月dd日 HH:mm:ss`（`en_US_POSIX`、24 小时制、实例缓存）；详情页去掉重复展示的「卡片」行——卡位只在「卡片」小窗口里改 |
| 侧栏主机行没有悬停反馈、单击慢半拍 | 和 SFTP 行同一个毛病：`.onTapGesture` + `.onTapGesture(count: 2)` 共存 | 抽出 `SSHHostListRow`：悬停底色 + 只手势 + 行内比较点击间隔识别双击 |
| 标签上的 `SSH` / `SFTP` 文字多余、标签偏宽 | 上一轮为了区分同名主机加了类型文字 | 只留 16pt 类型色块（绿 / 蓝），标签宽 168 → 120；类型靠 tooltip 补 |
| 中间上传 / 下载是上下箭头 | 两栏是左右排的，上下箭头会被读成"进上一级/下一级目录" | 改成 → / ←，和两栏相对位置一致 |
| SFTP 报 `Citadel.SFTPError error 6.` | **那个 6 是编译器给 case 编的号，不是协议状态码**；实测 6 = `connectionClosed`（服务端收下 sftp 子系统请求后没回数据就关通道） | 新增 `CitadelFailure`：按 case 展开成人话、带上服务端状态码与原话、附一条自查命令（`sftp -P port user@host`）；`connectionClosed` 时用全新 SSH 连接重开一次；Debug 构建再附 `String(reflecting:)` |

**SFTP 排障工具**（新增，只在 Debug 存在）：`SFTPProbe` 走真实那条 Citadel 代码路径，不建界面直接出结果——

```bash
CFFIXED_USER_HOME=/tmp/probe \
MACTOOLS_DEBUG_SFTP_PROBE="test.rebex.net:22:demo:password" \
./build/Build/Products/Debug/MacTools.app/Contents/MacOS/MacTools
```

它会打印 connect / realpath / list 哪一步失败、原始错误类型，以及 `SFTPError` 各 case 对应的 `NSError.code` 表（这张表就是上面"6 = connectionClosed"的依据）。已经用它对着公测服务器 `test.rebex.net` 跑通，说明客户端这条路本身没问题。

### 体验修复（第四轮，2026-11-15）

| 现象 | 根因 | 处理 |
|---|---|---|
| SFTP 连不上时同一句错误出现两遍 | 面板底部状态条贴 `notice`，窗口底部状态条又贴 `failureReason`，右栏失败态再贴一次 | SFTP 的 `failureReason` 返回 nil（窗口状态条只显示「连接失败」）；`phase == .failed` 时面板状态条不再输出文案，详情只留在右栏失败态里（能折行、能选中复制） |
| 列表只有"名称 + 大小"，看不出改过时间，也不能排序 | 行视图里时间列从来没做，排序固定死在名称 | 三列（名称 / 更新时间 / 大小）+ 表头点击排序；`SFTPFileSort` 管方向与目录优先，`SFTPTimestamp` 固定格式并缓存 formatter（当年 `MM-dd HH:mm`、跨年 `yyyy-MM-dd`） |
| 菜单栏 SSH 子菜单列一堆主机 | 早先按"最近连接最高频"做的 | 只留「打开 SSH」：挑主机在窗口里做（有分组、有搜索），菜单栏越短越好扫 |
| 设置里 SSH 唤出快捷键只能看不能改；SSH 页有一组"行为"只读说明 | 快捷键行当初写在 SSH 页里，只读展示；行为那一组没有开关 | 「工具快捷键」改名「快捷键」，SSH 归到新组「独立窗口」可录制；SSH 页删掉「行为」整组（关窗即断会话这类固定语义不占设置项） |

### 体验修复（第五轮，2026-11-15）

| 现象 | 根因 | 处理 |
|---|---|---|
| 「卡片」小窗口把主机一条龙平铺，主机一多只能靠肉眼扫 | 直接 `sections.flatMap { $0.hosts }` 铺开，分组信息在展示层被丢了 | 按分组分节 + 标题吸顶（`LazyVStack(pinnedViews: .sectionHeaders)`）；顺序、空分组过滤规则与侧栏一致（空组不画）；列表高度按"主机行 + 分组标题"算 |
| 标签上的 × 只有 13pt，误点就断，SFTP 传到一半也会被关掉 | 关闭直接落到 `SSHSessionManager.close`，没有任何检查 | `SSHTab.closingWarning` 统一判据（终端：`ready`/`connecting` 才拦；SFTP：**传输中优先报进度和文件名**，其次才是"连接还开着"）；`SSHRootView.requestClose` 负责弹窗，× / 右键关闭 / 关闭其他 / 关闭全部 / ⌘W 全部走它；批量关合成一条确认。已断开 / 连失败的标签不拦 |

### 体验修复（第六轮，2026-11-15）

| 现象 | 根因 | 处理 |
|---|---|---|
| 终端输出贴着左边缘和标签栏，像被挤住 | SwiftTerm 从 `bounds` 原点开始画字，没有 contentInsets 这类参数；之前为了"终端就该铺满"完全没留白 | 新增 `TerminalMetrics`（横向 12 / 纵向 9）与 `TerminalContainerView`：容器铺终端底色、把孩子按内缩摆进去。**不能用 SwiftUI `.padding()`** —— 它只改 frame，图层的 contents 还停在旧几何，文字会整体偏移、右边反而被切（排查时踩了个大坑，见 AGENTS.md 坑 36/37） |
| 左侧主机列表太宽、没法定制 | 侧栏写死 240pt，分隔线只是个 `Divider()` | 默认收窄到 208（原来约 30pt 是空气）；分隔线换成 `SSHColumnSplitter`：1pt 线 + 11pt 拖拽热区（overlay 外扩，不占布局）、左右箭头光标、双击归位；宽度落 `@AppStorage("ssh.sidebarWidth")`，读出来再 `SSHColumnWidth.clamp` 夹一次（184–320，NaN 落回默认）。窄于 192pt 时底部按钮只留图标 |

**核对版式用的钩子**（都只在 Debug 存在）：

```bash
# 关标签确认弹窗（造一条"传输中"的文案，不需要真连接）
MACTOOLS_DEBUG_SSH_SEED=1 MACTOOLS_DEBUG_SSH_SHEET=close \
MACTOOLS_DEBUG_SNAPSHOT=/tmp/close.png MACTOOLS_DEBUG_SNAPSHOT_STATE=ssh ./MacTools

# 「网格卡片」小窗口（分组 + 吸顶标题）
MACTOOLS_DEBUG_SSH_SEED=1 MACTOOLS_DEBUG_SSH_SHEET=quick \
MACTOOLS_DEBUG_SNAPSHOT=/tmp/quick.png MACTOOLS_DEBUG_SNAPSHOT_STATE=ssh ./MacTools
```

功能页入场动画正常速度只有 260ms，截不到中间帧；`MACTOOLS_DEBUG_ENTRANCE=1.6` 放慢后再 `screencapture`。

### 体验修复（第七轮，2026-11-15）

| 现象 | 根因 | 处理 |
|---|---|---|
| 左侧列表每行前那颗点永远是灰的，连上了也看不出来 | 点写死成 `Color.secondary.opacity(0.35)`，侧栏根本没有会话状态的数据 | 抽出 `SSHPhaseDot`（标签栏与侧栏共用一套颜色映射），侧栏按 `SSHSessionManager.phase(hostID:)` 上色；多标签合成用 `dominant` 定优先级（已连接 > 连接中 > 失败 > 已断开 > 准备中），避免绿点被断掉的旧标签压回灰；`nil`（没开过会话）仍是原来的灰点 |

核对版式：`MACTOOLS_DEBUG_SSH_SNAPSHOT_STATE=ssh-sftp` 会造一条"假已连接"的 SFTP 会话，侧栏第一行即绿：

```bash
MACTOOLS_DEBUG_SSH_SEED=1 MACTOOLS_DEBUG_SNAPSHOT=/tmp/dot.png \
MACTOOLS_DEBUG_SNAPSHOT_STATE=ssh-sftp ./MacTools
```

### 体验修复（第八轮，2026-11-16）

| 现象 | 根因 | 处理 |
|---|---|---|
| 中间那列箭头底下还挂着一条竖向进度条，和底部状态栏的进度重复 | 早先只有这一处能报进度，后来底部有了横向进度条，旧的没删 | 删掉 `verticalProgress`，进度只留在状态栏（横向条 + 文件名 + 百分比）；中间那列只剩两个圆形箭头，垂直居中 |
| 目录传不了，只能一个一个文件传 | `uploadSelection` / `downloadSelection` 都按"单个文件"写，目录被 `guard !isDirectory` 直接挡掉 | `SFTPConnection.uploadDirectory` / `downloadDirectory` 递归传输；上传按相对路径逐级建目录（`ensureDirectory` 先 `stat`，远端有同名文件就明确报错，不让后面写文件报一串莫名其妙的失败）；下载先扫远端树拿总大小；进度按整个目录累计；循环里 `Task.checkCancellation()`。中间箭头与右键菜单都放开目录 |
| 状态栏里挂着一条 `file://主机名/路径`，像报错 | OSC 7 上报的是 **URL**，界面直接当路径显示（`abbreviatingWithTildeInPath` 对 URL 无效，只会把整串原样留下） | 状态栏只留 `user@host · 状态`；`SSHTab.currentDirectory` 整条数据链删掉（SwiftTerm delegate 里那个方法必需保留，写成空实现并注明原因） |

### 体验修复（第九轮，2026-11-16）

| 现象 | 根因 | 处理 |
|---|---|---|
| 终端右侧一小块白色圆角，滚动内容越多它越"不跟手"，被当成横向滚动条 | SwiftTerm 自己挂了一条 `legacy` 样式的 `NSScroller`（15pt 宽、上下带箭头、`knobProportion` 随滚回量缩到 0.01），它不属于任何 `NSScrollView`，画出来就是右下角一个孤零零的滑块。换 `overlay` 样式更糟：AppKit 的 overlay 外观靠 `NSScrollView` 驱动，单独挂着什么都不画 | `SSHTerminalView` 隐藏内置滚动条，用 `TerminalScrollbarView` 接管那 15pt 轨道：4pt 圆角滑块，位置 `scrollPosition` / 比例 `scrollThumbsize` / 可滚动 `canScroll`，点击与拖动调 `scroll(toPosition:)`；`scrolled(source:yDisp:)` 里重画。右侧内边距改为 0（那 15pt 本来就是为滚动条留的） |
| SFTP 左栏看不到 `.env`、`.gitignore` | `loadLocal()` 写死 `skipsHiddenFiles` | 默认显示点文件，栏头一颗眼睛可切回隐藏（`ssh.sftp.showsHiddenLocal`）；**整目录上传仍跳过点文件**，要传就单独选中它 |
| 每次开 SFTP 都要从家目录点进站点目录 | 没有"这台机器的目录"这个概念，只有本机常用目录 | 主机表单加「默认目录」+ `v4.sshDefaultPath` 迁移；连上后 `expand`（`~` → 相对路径）→ `getRealPath` → `getAttributes` 确认为目录才进去，否则回落登录目录并在状态栏说明 |

### 体验修复（第十轮，2026-11-16）

| 现象 | 根因 | 处理 |
|---|---|---|
| 自绘滚动条能用鼠标拖，但滚轮 / 触控板滚半天它不动 | SwiftTerm 的滚动有**两条**通知：`TerminalDelegate.scrolled(source:yDisp:)`（终端内容自己滚，如输出顶动）和 `TerminalViewDelegate.scrolled(source:position:)`（**视图**滚，`scrollTo(row:)` 里发的，滚轮走的正是这条）。只接了前者，`TerminalBridge` 里的后者是空实现 | `TerminalBridge.scrolled(position:)` 转给 `SSHTerminalView.refreshScrollbar()`；`SSHTerminalView` 同时重写 `scrolled(yDisp:)`、`bufferActivated`，三条路径都重画 |
| 有的主机「测试连接」成功，双击却永远停在"连接中"（看不到任何输出） | 两个原因叠在一起：①PTY 用 `posix_spawn` + `POSIX_SPAWN_SETSID` 建的，**没有 `TIOCSCTTY`**，子进程没有控制终端，`ssh` 打不开 `/dev/tty`（`ssh -vv` 里是 `read_passphrase: can't open /dev/tty`），指纹确认既写不出来也读不到；②存了密码时 `SSH_ASKPASS_REQUIRE=force` 把这句指纹确认也交给 askpass，它只会念密码，ssh 拿到不合法答案后内部反复重问，**终端 0 字节输出**（实测 25s 也不出一行） | ①传输层改用 `forkpty()`（setsid + TIOCSCTTY + dup2 一步到位），argv/envp 在 fork 之前 `strdup` 好，子进程里只调 async-signal-safe 的 syscall；②只看 `KnownHosts.contains` —— 指纹没确认过就不用 askpass，让 ssh 照常问 `yes/no`，并在终端里先说明"这次要手输密码，保存的密码下次生效"（`SSHTerminalProcess.deferredPassword`）；③「测试连接」通过时若指纹还没确认，结论补一句"首次连接，终端里还需确认一次主机指纹" |

### 体验修复（第十一轮，2026-11-16）

| 现象 | 根因 | 处理 |
|---|---|---|
| 第一次连一台新机器要手动两遍：先在终端里打 `yes` 确认指纹，再手打一遍已经保存过的密码 | 指纹未确认时为了不踩 askpass 的坑（见第十轮），主动放弃了静默登录。但"确认指纹"和"填密码"本来是两件可以分开自动化的事 | 加「首次连接自动接受主机指纹」（设置 → SSH → 连接，默认**开**）：ssh 参数追加 `-o StrictHostKeyChecking=accept-new`，由 ssh 自己把指纹写进 `known_hosts`，终端里不再有 yes/no；`shouldUseAskpass` 的判据从"指纹已记录"放宽为"指纹已记录 **或** 开了 accept-new"，密码照样走 askpass —— 一次双击直接进 shell。**不是** `=no`：已记录的指纹照旧严格比对，指纹变了会拒绝 |
| 开着自动接受，SFTP 却还报"known_hosts 里还没有指纹" | SFTP 的守卫只看 `KnownHosts.contains`，和终端那边的策略脱节 | `SFTPConnection` 接同一个开关：打开时放行（`autoAcceptHostKey \|\| KnownHosts.contains`）。两条路一套信任标准，否则"终端连上了 SFTP 不认"更像 bug |
| 「测试连接」的提示语和实际行为对不上 | 文案写死"还需确认一次主机指纹" | `SSHConnectionTester.test(..., autoAcceptHostKey:)`：开着说"首次连接会自动记录主机指纹"，关着还是原话。测试本身仍然 `UserKnownHostsFile=/dev/null`，不写信任库 |

### 体验修复（第十二轮，2026-11-16）

| 现象 | 根因 | 处理 |
|---|---|---|
| 新建主机必须先选"密码"或"密钥"并填点东西，否则像"没配置好"；实际很多机器 agent / `~/.ssh/config` 早就配好了 | 认证只有两档，模型上暗示"必须给凭据"；`authKind` 也无法表达"不指定" | `SSHAuthKind` 增加 `.automatic`（DB 值 `auto`，新主机默认），表单变成三段「自动 / 密码 / 密钥」，每档下面一行灰字说明会发生什么。`isConfigured` 本来就只看 host + username，所以"只填地址和用户名"能直接保存 |
| 「自动」档连不上时不知道怪谁 | 没有凭据就不知道 ssh 会怎么做 | 自动档下 `ssh` 不加 `-i`、也不建 askpass：agent 里有密钥就用它，`~/.ssh/config` 里的 `IdentityFile` 照常生效，都没有才在终端里问密码。「测试连接」对自动档单独给文案（"服务器要凭据，但本机没有可用的密钥…"），不写成"配置错了" |
| SFTP 用「自动」档直接报错 | Citadel 是进程内协议实现，**没有 ssh-agent 通道** | 自动档按 `~/.ssh/id_ed25519` → `~/.ssh/id_rsa` 找默认私钥并复用 `.key` 的解析逻辑；都读不到时错误信息里说清"SFTP 读不到 agent，请改成密码或密钥；终端不受影响"，而不是让用户对着"没配置"发呆 |

核对版式：

```bash
# 终端滚动条：造一条"假已连接 + 400 行滚回"的会话（没滚回是不画滑块的）
MACTOOLS_DEBUG_SSH_SEED=1 MACTOOLS_DEBUG_SNAPSHOT=/tmp/scroll.png \
MACTOOLS_DEBUG_SNAPSHOT_STATE=ssh-scroll ./MacTools

# 滑块"跟不跟随滚轮"：`MACTOOLS_DEBUG_SCROLL_LINES` 走的是 `scrollUp(lines:)`，
# 和滚轮同一条路径；截出来的滑块位置应与不滚时不同（底部 → 中部）
MACTOOLS_DEBUG_SSH_SEED=1 MACTOOLS_DEBUG_SNAPSHOT=/tmp/scroll-up.png \
MACTOOLS_DEBUG_SNAPSHOT_STATE=ssh-scroll MACTOOLS_DEBUG_SCROLL_LINES=250 ./MacTools

# 要等联动的东西（ssh 握手、指纹提示、传输进度）就拉长截图前的等待
MACTOOLS_DEBUG_SNAPSHOT_DELAY_MS=8000 ...

# 主机表单（含「默认目录」回填）
MACTOOLS_DEBUG_SSH_SEED=1 MACTOOLS_DEBUG_SNAPSHOT=/tmp/sheet.png \
MACTOOLS_DEBUG_SNAPSHOT_STATE=ssh MACTOOLS_DEBUG_SSH_SHEET=editor ./MacTools
```

### 体验修复（第十三轮，2026-11-30）

| 现象 | 根因 | 处理 |
|---|---|---|
| 左栏进 `~/Documents` 一个文件都看不到，其实里面有一堆；系统设置里「文稿」也像是开着的 | 三层叠在一起：①`Info.plist` 里**没有任何 `NS*FolderUsageDescription`**，桌面 / 文稿 / 下载这三个 TCC 保护目录在缺说明键时可能不弹窗直接拒绝（EPERM），App 也就可能压根没在「文件与文件夹」里留下有效条目；②`loadLocal()` 用 `try?` 把错误吞成空数组，界面上和"空目录"一模一样；③本地那句"没有权限"写在 `notice` 里，紧跟其后的 `reloadRemote()` 成功就把 `notice = nil`，唯一一句提示也被抹掉 | ①`project.pbxproj` 补 `NSDocumentsFolderUsageDescription` / `NSDesktopFolderUsageDescription` / `NSDownloadsFolderUsageDescription` / `NSRemovableVolumesUsageDescription` / `NSNetworkVolumesUsageDescription`（`INFOPLIST_KEY_*`，Debug 与 Release 各一份）；②`loadLocal` 改成 `do/catch`，`describeLocalFailure` 把 EPERM（Cocoa 257 / POSIX EPERM、EACCES）翻成"哪个文件夹 + 去 系统设置 › 隐私与安全性 › 文件与文件夹 + 要不要重开 App + 错误码"，其它错误保留原文与 domain/code；③本地状态独立成 `localNotice`，不再被远端刷新冲掉；左栏空态区分"没权限 / 只有点文件 / 真是空目录"三种，没权限那张卡上直接给「打开系统设置」和「重试」 |
| 想传文件只能先选中再点中间箭头，从访达拖进去没反应 | 右栏从来没注册 drop target（文档里写的"本地 → 远端拖拽"其实一直没实现） | 右栏整块 `.dropDestination(for: URL.self)`：一次可带多个文件 / 目录，落到当前远端目录，走新增的 `SFTPConnection.upload(items:to:)` 批量传（整批算一次进度），拖过时整块虚线高亮并写明"松开上传到哪里"；列表面板、路径栏、空白处都算目标（只认列表的话偏几像素就"有时候能传有时候不能"） |

**若是升级后左栏仍然是空的**（授权记录还挂在旧签名上）：把那条记录清掉再让 App 重新申请。

```bash
# 只清 MacTools 自己的「文稿」授权，不动别的 App
tccutil reset SystemPolicyDocumentsFolder dev.mactools.MacTools
# 桌面 / 下载同理：SystemPolicyDesktopFolder / SystemPolicyDownloadsFolder
```

清完退出重开 MacTools，再进 `~/Documents`：系统会带着「SFTP 双栏的左侧要列出「文稿」里的文件…」这句理由重新问一次。
签名是否稳定可以直接看：`codesign -d -r- /Applications/MacTools.app`，指定要求里是 `certificate root`（不是 cdhash）就说明跨构建能保住授权。

---

## 9. 风险与验证顺序

1. **SwiftTerm 在 Swift 6 严格并发下的编译**：先空工程拉包跑通 `feed`/`send`，确认无 `Sendable` 报错再往下做。若报错严重，退路是给 `TerminalView` 加 `@preconcurrency` 包装层，不改库。
2. **Citadel 的主机密钥校验能力**：它提供 `HostKeyValidator`，但要确认能否直接吃 `known_hosts`。退路：自己实现 TOFU + `ssh-keygen -F` 比对，最差也要做到"首次弹指纹、之后写文件"。
3. **激活策略切换的观感**：Dock 图标闪现是否可接受，实测一次。若不可接受，退路是常驻 `.regular`（改产品形态，不建议）。
4. **两套认证栈的一致性**：终端用系统 ssh、SFTP 用 Citadel，`config` 里的 `User`/`Port`/`IdentityFile` 不会自动生效。v1 明确"以主机记录为准，不读 `~/.ssh/config`"，写进设置页说明。

---

## 10. 不做清单（写下来是为了以后不反复讨论）

云同步 / 团队协作 / AI 补全 / 宏录制 / Zmodem / Mosh / 串口 / Telnet / 端口转发（P2 再议）/ 跳板机（P2）/ 多窗口 / 分屏 / 本地终端标签 / 远程文件外部编辑器回传 / 断点续传。
