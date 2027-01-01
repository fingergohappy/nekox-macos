# Nekox macOS 原生客户端设计文档

> **定位**：**Rex 级 macOS 原生多主机终端工作台 + `libghostty` Metal 画布 + NekoX 全键盘盯盘灵魂**。  
> 不只是 Agent 监控器——**普通终端（本机原生 zsh、远端 tmux shell / nvim / 日志）与 Coding Agent 无缝同台共存**，可以直接替代 Kitty 成为主力日常终端。  
> **目录**：`~/code/mycode/macos/Nekox`  
> **状态**：设计草案 v2（含混合顶部 Tab 栏 + 普通终端全支持，待老大确认静态图后派单实施）

---

## 1. 产品愿景与核心原则

NekoX（Go + Bubble Tea + Kitty）验证了“多主机树状盯盘 + 全键盘秒切”的工作流，但受限于单右侧 PTY 复用、Kitty 多层键位竞争和 TUI 字符网格渲染天花板。  
新版 **Nekox.app** 将外壳升级为纯 Swift 6 原生 macOS 应用 + `libghostty`（`GhosttyKit.xcframework`），同时坚持以下 **6 条设计铁律**：

1. **既是主力终端，也是 Agent 控制台**：既能像 Ghostty 一样按 **`⌘T`** 随时开干净的本机原生终端 Tab（不依赖 tmux，支持 `⌃⌥V`/`⌃⌥S` 原生分屏），也能在左侧树里统管本机与多台远端主机上的 **所有 tmux 普通终端**（`zsh` / `nvim` / `docker logs` / `htop`）与 **Coding Agent**（`claude` / `codex` / `agy` / `pi` / `opencode`）。
2. **全键盘第一公民**：鼠标可用，但**所有高频操作必须 100% 纯键盘闭环**；中文 IME 激活时侧边栏单键导航（`j`/`k`/`h`/`l` 等）照样秒响应；焦点在右侧终端时除全局热键外 100% 键位无损直通 `libghostty`。
3. **零迁移兼容现有生态**：直接对接现有 `tmux` 会话、共享 `~/.config/nekox/config.toml` 与 `~/.config/nekox/hidden.json`，沿用零抓屏 Hook 变量（`@nx_state`、`@nx_state_ts`、`@nx_state_msg`）。
4. **多 Tab 常驻 Surface + `tmux -CC` 流式引擎，全窗口 0ms 瞬切**：右侧采用 **VS Code / Zed 式混合顶部 Tab 栏**——`j/k` 扫盘复用单一斜体**预览 Tab**，按 `Enter`/`l`/`t` 固化为独立 Tab，按 `⌘T` 新开本机原生 Tab。远端 tmux 会话主走 **`tmux -CC`（Control Mode）** 实时分流至各 pane 的 `AppTerminalView`（隐藏 Tab 调 `setSurfaceVisible(false)` 停 GPU 渲染保缓冲），实现**全机器全窗口 0ms 瞬切、零闪烁、单 pane 独立视图与实时事件推送**；`tmux < 3.1` 或 Mosh 自动降级为 grouped `_nx_` PTY。
5. **零抓屏状态驱动**：绝不调用 `tmux capture-pane` 或屏幕正则猜状态，完全由生命周期 Hook 写入 tmux pane 变量驱动 `waiting` / `running` / `done` / `idle`。普通终端保持克制素雅，Agent 带品牌徽标与状态，层次分明。
6. **清冷原生视觉 + 热门主题预设**：摒弃发黄纸色，默认采用苹果风 **Nekox Crisp Light / Dark**（浅色纯白 `#FFFFFF` + 冷灰侧栏 `#F5F6F8`；深色碳黑 `#111214` + 石墨侧栏 `#181A1E`；钴蓝/青色焦点指示条），并内置 **12 套热门主题预设** + `GhosttyTheme` 485 套扩展，按 `T` 即可全键盘实时预览并热切换 UI 与所有 `libghostty` 画布。

---

## 2. 静态 UI 预览图

| 场景 | 预览图 | 重点看点 |
| :--- | :--- | :--- |
| 主界面 · 浅色 · **侧栏聚焦 + 混合 Tab 栏** | ![主界面浅色侧栏聚焦](./mockups/01-main-light-sidebar-focus.png) | **Crisp Light 纯白零发黄**、Agent 彩色 + 普通终端素雅、右侧混合顶 Tab |
| 主界面 · 深色 · **`⌘T` 原生本地终端聚焦** | ![主界面深色原生终端聚焦](./mockups/02-main-dark-terminal-focus.png) | **Crisp Dark 冷感碳黑**、右侧激活原生 `local · zsh`（含 `⌘D` 分屏） |
| **搜索跳转 (`/`) & 偷看隐藏 (`H`)** | ![搜索跳转与偷看隐藏](./mockups/03-search-and-peek-hidden.png) | 侧栏虚线「隐藏」标记清晰可读，右侧悬浮毛玻璃搜索面板同时匹配 Agent 与普通终端 |
| **Zen 收起模式 & `K` 杀进程树确认** | ![Zen模式与杀进程树确认](./mockups/04-zen-mode-and-kill-confirm.png) | `⌘B` 隐藏侧栏后变身极简多 Tab 原生 Ghostty 终端 + `K` 进程树清理确认 + macOS 通知 |
| **主题预设选择器 (`T` · Tokyo Night 预览)** | ![主题预设选择器](./mockups/05-theme-presets-picker.png) | 12 套热门精选预设（带 5 色色卡）+ 485 套 `GhosttyTheme` 扩展，UI 与终端实时同步预览 |

---

## 3. 架构总览与技术选型

### 3.1 技术栈

| 层 | 选型 | 说明 |
| :--- | :--- | :--- |
| 语言 & 运行时 | **Swift 6.4+**, macOS **14.0+** (arm64) | 严格并发隔离（`@MainActor` / `actor`），匹配本机 Xcode 27.2 |
| 工程生成 | **XcodeGen** (`project.yml`) + SwiftPM | 无手工 `.xcodeproj` 合并冲突，一行 `xcodegen generate` 还原 |
| 终端引擎 | **[`Lakr233/libghostty-spm`](https://github.com/Lakr233/libghostty-spm)** (`>= 2.2.2026121401`) | 预编译 `GhosttyKit.xcframework`（**无需本机装 Zig**），提供 `GhosttyTerminal` 与 `GhosttyTheme` |
| UI 框架 | **AppKit (`NSWindow` / `NSSplitViewController`) + SwiftUI** | 顶层窗口、焦点路由、终端容器用 AppKit 确保键盘零延迟；侧栏、Tab 栏、弹窗用 SwiftUI 精细排版 |
| 配置解析 | **`TOMLKit`** | 无损读写现有 `~/.config/nekox/config.toml` |
| 持久化 | JSON atomic write (`Data.write(.atomic)`) | 兼容 `~/.config/nekox/hidden.json` |
| 系统通知 | `UserNotifications` (`UNUserNotificationCenter`) | 支持点击通知直达对应 Host/Session/Pane |

### 3.2 模块架构

```mermaid
flowchart LR
    subgraph UI["AppShell (AppKit + SwiftUI)"]
        FR["FocusRouter<br/>(NSEvent local monitor)"]
        SB["SidebarView<br/>(SwiftUI Tree & Overlays)"]
        TB["TabBarView<br/>(Hybrid Tabs: Preview / Pinned / Local)"]
        STG["StageContainer<br/>(Metal Surface Stack & Splits)"]
    end

    subgraph Core["核心引擎 (Swift Concurrency)"]
        ST["StateStore<br/>(config.toml / hidden.json / tabs / unread)"]
        DE["DiscoveryEngine<br/>(actor, 双通道 SSH 轮询)"]
        SP["TabSurfacePool<br/>(preview + committed tmux + local PTY)"]
        NT["NotificationManager<br/>(UNUserNotificationCenter)"]
        SG["SiliGoSync<br/>(可选双向会话名同步)"]
    end

    subgraph Remote["本机 / 远端"]
        LC["本机原生 Login Shell<br/>(⌘T, 无 tmux 依赖)"]
        TM["tmux >= 3.2<br/>(Agent + 普通终端 + @nx_state*)"]
        SH["SSH ControlMaster<br/>nekox-ctl-%C / nekox-tty-%C"]
    end

    FR -->|sidebar / overlay 键位| SB
    FR -->|tab 热键| TB
    FR -->|terminal 键位直通| SP
    SB <--> ST
    TB <--> ST
    SB -->|select / promote / rename / kill / new| DE
    SB -->|preview / activateTab| SP
    DE -->|状态快照 + unread 迁移| ST
    ST -->|waiting / done 通知| NT
    ST <-->|可选| SG
    DE --> SH
    SP -->|local native PTY| LC
    SP -->|InMemoryTerminalSession + PTY| SH
    SH --> TM
```

### 3.3 `TabSurfacePool` 三类终端 Surface

采用 **`InMemoryTerminalSession` + 自管 POSIX PTY**（`openpty` + `posix_spawn` + `DispatchSourceRead` + `ioctl(TIOCSWINSZ)`），同时支持三类标签页：

| Tab 类型 | 触发方式 | 底层后端 | 生命周期与切换 |
| :--- | :--- | :--- | :--- |
| **预览 Tab**（斜体标题，全局最多 1 个） | 侧栏 `j/k` 上下移动防抖触发 | 按 Host 复用常驻预览 Surface（grouped `_nx_` session） | 跨主机 **0ms 瞬切**；同主机 `switch-client` + `select-pane`（~60–120ms）；绝不把顶栏塞满临时 Tab |
| **固化 tmux Tab**（正体标题 + host 标签） | 侧栏按 `Enter` / `l` / `t` 固化 | 独立 `AppTerminalView` + 专属 SSH/tmux viewer PTY | **同机不同窗口 + 跨主机全部 0ms 瞬切**；`⌘W` 仅关闭本地查看器并 detach（单分屏与多分屏均不杀远端 pane/进程；关闭当前分屏用 `⌃⌥Q`，杀进程树用 `K`） |
| **本机原生终端 Tab**（`⌘T`，无 tmux） | `⌘T` 或点顶栏 `+` | 直连本机 login shell（如 `/bin/zsh -l`），支持 `⌃⌥V` / `⌃⌥S` 原生分屏树 | 满血 Ghostty 体验；`⌘W` 干净结束本地 shell 进程 |

**剪贴板**：在终端里拖选，松手即复制（`copy-on-select`）。程序用 OSC 52 写剪贴板，只有它所在的窗格有键盘焦点、上面没有浮层时才生效，不弹确认；刚离开的窗格在 500 毫秒内还能写，除非离开时上面有浮层，或剪贴板已经有了新内容。读剪贴板一律拒绝。拖选期间到达的快照等松手后再显示，后续输出超过 1 MB 时不再等；没有按键的鼠标移动不会让窗格收回自己的尺寸。

**多台设备同时打开一个窗格**：尺寸跟着最近有人操作的那台。按键、输入法、粘贴、拖放、点击、滚轮，或切到这个窗格、这个窗口，才收回尺寸，每次只收一次；终端自己写出的内容、标题变化和别处改的布局都不算。新窗格和重连后的窗格等第一个快照到了，知道尺寸归谁，才发自己的。其他设备按那个尺寸显示，放不下时露出底部和左侧。

**光标**：只有键盘焦点所在的终端显示光标；焦点在别处、上面有浮层或 Nekox 不在前台时完全不显示。Ghostty 没有这个设置，所以由 `TerminalOutput` 在输出里插入 `?25l`，并记住程序自己要不要光标。

**链接**：按住 `⌘` 时链接有下划线和手形，点击后松手在本机打开（只限 `http`、`https`、`mailto`；Markdown 在文档窗口打开）；松手前移开或放开 `⌘` 则不打开。程序占用鼠标时也一样，这次点击不发给程序。`Shift` 加鼠标始终用于选择文字，程序不能要走。

- **资源上限与 GPU 省电**：所有非前台 Tab 立即设 `setSurfaceVisible(false)`（仅暂停 Metal 绘制，保留滚动缓冲与连接）。固化 tmux Tab 软上限 `12` 个，超限时按 LRU 回收最久未访问的非本地/非活跃 Surface（Tab 元数据保留，下次切回透明重连）。
- **主推流式后端 `tmux -CC`**：统一通过 `TerminalBackendProtocol` 抽象，远端 SSH 默认支持 **`tmux -CC`（Control Mode）**（详见 **6.5 节**），自动对 `tmux < 3.1` / Mosh / `control_mode = false` 回退为 grouped `_nx_` PTY 后端。

---

## 4. 全键盘流交互与焦点状态机

### 4.1 焦点区域（`FocusZone`）

```swift
enum FocusZone: Equatable {
    case sidebar
    case terminal
    case overlay(OverlayKind) // .search, .renameAgent, .renameWindow, .killConfirm, .hiddenManager, .help, .newSession
}
```

### 4.2 顶层按键分发优先级（`FocusRouter`）

通过 `NSEvent.addLocalMonitorForEvents(matching: .keyDown)` 在窗口最顶层统一拦截，严格按以下顺序路由：

| 优先级 | 规则 | 行为 |
| :---: | :--- | :--- |
| **1** | **全局热键**（任意焦点生效） | 见下表 4.3；消费事件（返回 `nil`） |
| **2** | **`.overlay(kind)`** | 由当前浮层专属处理器接收（`Esc` 永远关闭并回到上一个焦点区） |
| **3** | **`.terminal`** | **100% 原样返回 `event` 直通 `AppTerminalView`**（`F8`、`⌃⌥H/J/K/L`、CSI-u、中文 IME 全部无损） |
| **4** | **`.sidebar`** | 走单键 Vim 导航表（见 4.4）；**匹配 `keyCode` / `charactersIgnoringModifiers`，无视中文输入法状态** |

> **IME 防坑铁律**：在 `.sidebar` 模式下，**禁止**依赖 `event.characters` 匹配 `j`/`k`/`h`/`l`/`p`/`r`/`t` 等单键；必须使用物理 `event.keyCode` 或 `event.charactersIgnoringModifiers?.lowercased()`，且侧边栏本身不是 `NSTextInputClient`。只有进入 `/` 搜索或 `r`/`R` 行内重命名时，才把 First Responder 切到 `NSTextField` 开启中文输入。

### 4.3 全局热键（任意焦点生效）

| 快捷键 | 功能 | 说明 |
| :--- | :--- | :--- |
| `⌥H` / `⌃⇧H` | 聚焦左侧边栏 | 若侧栏已收起则自动展开，并把焦点切至 `.sidebar` |
| `⌥L` / `⌃⇧L` | 聚焦右侧终端 | 立即把 First Responder 交给当前 Tab 前台 `AppTerminalView` |
| `⌘T` | **新建本机原生终端 Tab** | 直接在右侧打开干净的本机 `libghostty` zsh（不依赖 tmux） |
| `⌘W` | **关闭标签页 / 本地分屏** | 远端标签（含多分屏、Axon/tmux）仅关闭本地查看器不杀远端 pane/进程；混合分屏仅移出焦点 pane；本地原生 Tab 结束焦点 shell（关闭当前分屏用 `⌃⌥Q`，杀进程树请用 `K`） |
| `⌘⇧[` / `⌘⇧]` | 切换上一个 / 下一个顶栏 Tab | 0ms 瞬切（含本机原生 Tab 与固化 tmux Tab） |
| `⌃Tab` | 切回上一个打开的 Agent | 只记焦点进过终端的（含侧栏里的普通终端），侧栏预览不算；跳过已关闭、离线、已隐藏的；只存在内存里，最多 64 个；正在输入文字的浮层里不生效 |
| `⌘1`..`⌘9` | 直达顶部第 1..9 个 Tab | 无视焦点位置，直达并保持/切换至终端 |
| `⌃⌥V` / `⌃⌥S` | 原生水平 / 垂直分屏 | 针对当前 `⌘T` 本机原生终端 Tab 执行原生分屏 |
| `⌘B` / `⌥\` | 收起 / 展开侧边栏 | 收起时进入 Zen 禅模式：极简多 Tab 原生 Ghostty 终端占满 100% 宽度 |
| `⌥[` / `⌥]` / `⌥=` | 缩小 / 加宽 / 重置侧栏宽度 | 步进 20pt，范围 `[220, 480]` pt，默认 `318pt`（持久化） |
| `⌘F` | 打开全局快速跳转面板 | 任意位置瞬间呼出 `/` 模糊搜索（同时搜 Agent 与普通终端） |
| `⌘Q` | 干净退出 Nekox | 关闭本地 PTY、并行 detach 远端 `_nx_`（Mosh 立即退场），保存 `hidden.json` |
| `⌃⌥E` | 挑选文字 | 从当前终端（含临时终端）的画面和历史里挑网址、路径、词或行。只在按下时从 Ghostty 读，后台解析，关闭即释放；不向 Axon 或 tmux 发请求 |
| `⌃⌥Esc` | 停止桌面控制 | 系统级，别的应用在前时也有效；只在桌面控制开着时注册。取消全部操作并收回所有允许 |

> **避让用户 tmux 键位**：绝不注册 `⌃⌥H/J/K/L`、`⌃⌥V/S`、`F8`、`⌃⌥,` 等用户 tmux 常用绑定。

### 4.4 侧边栏键盘操作表（`.sidebar` 焦点）

| 按键 | 功能 |
| :--- | :--- |
| `j` / `k`、`↓` / `↑` | 树中上下移动；停顿超过 `follow_debounce_ms`（默认 450ms）自动更新斜体**预览 Tab** |
| `g` / `G` | 跳至列表顶部 / 底部 |
| `Enter` / `l` | 在终端/Agent 上：**固化为顶部独立 Tab 并聚焦终端**（Host/Session 行上 `Enter` 为折叠/展开，`l` 不折叠） |
| `t` | 将当前选中项**在后台打开为独立 Tab**（焦点仍留在侧栏，方便连续挑多个） |
| `→` | 终端/Agent：固化并聚焦 · Host/Session：展开或步入子节点 |
| `Space` / `z` / `←` | 折叠/展开节点（在子节点上折父 Session；在已折 Session 按 `←` 跳到 Host） |
| `Z` | 全部折叠会话 / 全部展开 |
| `p` | 置顶 / 取消置顶至顶部 `★ PINNED`（持久化，始终显示 `%paneID`） |
| `r` | 行内重命名 Agent / 终端显示名（启用 SiliGo 时双向同步）或 Session |
| `R` | 直接重命名底层 tmux window 名 |
| `⌃R` | 立即强制刷新所有主机 |
| `M` | 静音 / 恢复 macOS 系统通知 |
| `1`..`9` | 直达侧边栏第 1..9 个可见项并聚焦右侧 |
| `Tab` | 跳至下一个 `waiting` / `unread` Agent（自动展开父节点） |
| `a` / `b` / `w` / `s` | 标签页：`全部` / `待办` / `工作中`；`s` **切换仅 Agent vs 含普通终端** |
| `f` | 循环切换主机过滤 |
| `/` | 打开毛玻璃快速模糊搜索（同时匹配 Agent 与普通终端，支持中文 IME） |
| `o` | 切换视图模式：折叠树（`Host → Session → Item`）↔ 状态平铺 |
| `h` | 按当前节点隐藏 Pane / Session / Host（`H` 偷看模式时用于**取消隐藏**） |
| `u` | 撤销上一条隐藏规则 |
| `H` | 开启 / 关闭行内偷看已隐藏项（自动展开含隐藏项的分组并标「隐藏」） |
| `v` | 打开隐藏规则管理器（`1–4` 新增、`Enter`/`d` 删除、`C` 清空） |
| `x` | 向选中 pane 发送 `Esc` |
| `K` | 弹出进程树清理确认框（`y`/`Enter` 执行，`Esc`/`n` 取消，空格展开进程列表） |
| `n` | 在 tmux 中新建 window（光标在 Host 行时新建 session） |
| `N` | 在 tmux 中新建 session |
| `[` / `]` / `=` | 缩小 / 加宽 / 重置侧栏宽度 |
| `\` | 收起侧栏（Zen 模式） |
| `T` | 打开**主题选择器**（`h/j/k/l` 实时热预览 UI + 终端，`Enter` 写入 `config.toml`，`Esc` 还原） |
| `?` | 打开 / 关闭快捷键帮助（设置的快捷键页也能打开）。全局快捷键取自当前设置，侧栏部分有测试与 `FocusRouter` 对照 |
| `q` | 干净退出 |

---

## 5. 视觉设计与 Design System

### 5.1 布局骨架（`1440×900` 基准）

- **窗口形态**：圆角 `14pt`，融合透明标题栏（高 `44pt`），交通灯垂直居中嵌入左上角（侧栏收起进入 Zen 模式时自动移至顶栏最左侧）。
- **左侧边栏**：默认宽 `318pt`（可调 `220–480pt`，可收起至 `0pt`），包含：
  1. **顶栏 (`44pt`)**：红黄绿交通灯 + `Nekox` + 静音图标（静音时）；
  2. **标签页**：`全部 a` · `待办 b` · `工作中 w`，下面一行列出生效中的条件（显示隐藏项、显示子 Agent、主机），点一下取消；Agent/Shell 与来源的筛选在搜索框右侧的菜单里；
  3. **主体滚动区**：滚动时只有会话行吸附在顶部，并带上主机名；
     - `全部`：`★ PINNED` → `HOSTS` 折叠树，两段一起滚动；
     - `待办`：待处理一组、未读一组，只列顶层 Agent；派它的 Agent 还在的（含无头 worker）一律不列，等确认的也不列。标为已读后该行离开，光标移到相邻一行；
     - `工作中`：运行中的平铺一组，不带标题；停止运行 15 秒后才离开；树里收起的子 Agent 不列；
     - 后两页互不排斥：未读又接着运行的两页都有；`z` / `c` 在这两页不起作用。状态是单值，所以运行中与待处理不会同时成立，只在停下后的 15 秒里两页都有；
     - **选中块换行**：前进方向的边先到、后面的边跟上，所以中途会拉长；两条边各用一个弹簧，叠加在同一个图层的位置和大小上，由系统播放，Nekox 自己不逐帧计算。中途再按时从当前的位置和速度接着走，只留最新的一组动画。移动途中只有这个图层在变，行不重绘；停下并到达后，行才换上自己的选中样式（标题加粗也在这时）。行的位置在排版时记下，按键时直接用它滚动和移动。列表内容变化、目标不在视野内、焦点不在侧栏或系统开了“减弱动态效果”时直接到位；
     - **Agent 的状态**：只有一处画法 `AgentStatus.swift`，侧栏、标签、菜单栏、搜索、拉入 Pane、步骤、派单关系图共用。工作中：徽标外一圈工作色描边（无头 Agent 是虚线）；空闲：徽标变灰变淡，标题不变；待处理、未读、失败：右边出现小猫头（原色带红点 / 绿色笑眼 / 橙色垂耳），其余时候右边什么都没有。休眠：徽标和空闲一样，右边是月亮，不放小猫；结果未读时月亮前加绿点，待处理或无法唤醒时加三角；唤醒中和工作中一样是描边。全部静止，不做动画也不淡入：窗口里只要有东西一直在动，macOS 就会不停重画整个屏幕；
     - **角色的动作**：终端右上角的角色是上一条的例外，格式见 `docs/skins.zh-CN.md`。每个动作只是几张预先解码的图直接替换，不补间，两次之间什么都不跑；Agent 休眠或正在唤醒、盖子还在时角色离开，计时器也全部停掉，醒来后按当时的状态回来；盖子上的猫也听“动画”开关；工作时每秒 2 下，尽量和终端刷新赶在同一帧。打字、看不见、离开 1 分钟、关掉“动画”或系统开了“减弱动态效果”时停住；
     - **视觉层级**：Coding Agent 保留彩色品牌徽标；普通 tmux 终端（`zsh` / `nvim` / `htop` / `docker`）采用**低饱和单色小图标 + 极简标题**，信息齐全但不抢 Agent 注意力。
  4. **底栏 (`28pt`)**：在线主机数和工作中的 Agent 数，右侧是快捷键帮助。
- **右侧混合 Tab 栏 (`44pt`)**：
  - 固化 tmux Tab：正体标题 + 轻量主机小标（如 `linux` / `mini`）；徽标同侧栏，有小猫时由它代替徽标，悬停提示写明是哪种 Agent 和状态；
  - 本机原生终端 Tab：单色 `>_` 终端图标 + `local · zsh`（支持 `⌘D` 分屏角标）；
  - 预览 Tab：**斜体标题 + 虚线淡描边**，提醒用户它会被下一次 `j/k` 替换，按 `Enter`/`t` 可固化；
  - 右侧常驻：`+ ⌘T` 新建按钮 + 焦点提示胶囊（`⌥L 进入终端` / `TERMINAL · ⌥H 回列表`）+ Zen 模式下显示 `◆ N 待处理`。
- **终端画布**：`AppTerminalView` 铺满剩余区域，内边距 `18pt × 22pt`，背景色与主题无缝融合。

### 5.2 默认主题：Nekox Crisp Light / Dark（纯白/碳黑，零发黄）

| Token | Crisp Light（默认浅色） | Crisp Dark（默认深色） | 用途 |
| :--- | :--- | :--- | :--- |
| `bg.terminal` | `#FFFFFF` | `#111214` | 右侧 `libghostty` 终端画布 |
| `bg.sidebar` | `#F5F6F8` | `#181A1E` | 左侧边栏底色 |
| `bg.header` | `#FAFAFB` | `#14161A` | 顶栏 Tab 条与侧栏底栏 |
| `bg.elevated` | `#ECEEF2` | `#23262D` | 键帽底色、搜索输入框、悬浮卡片 |
| `bg.selected` | `#EAF2FF` | `#1C273A` | 当前键盘选中行背景胶囊 |
| `border.subtle` | `#E5E7EB` | `#272A32` | 分割线、Tab 描边 |
| `border.focus.sidebar` | `#2563EB` (Cobalt) | `#3B82F6` | 侧栏聚焦顶条 / 选中行左缘 |
| `border.focus.terminal` | `#0891B2` (Cyan) | `#22D3EE` | 终端聚焦顶条 / 激活 Tab 底线 |
| `text.primary` | `#111827` | `#E6EAF0` | 主标题、终端前景 |
| `text.secondary` | `#64748B` | `#8B93A3` | 副标题、session 名、普通终端图标 |
| `text.muted` | `#94A3B8` | `#5C6474` | 输入框占位文字、装饰图标。对比度不足 4.5，要读的字用 `text.secondary` |
| `state.waiting` | `#EA580C` | `#FB923C` | 提醒：重连中、隐藏项、配置出错（Orange） |
| `state.running` | `#0891B2` | `#22D3EE` | 工作中的描边（Cyan） |
| `state.done` | `#16A34A` | `#34D399` | 完成未读 / 就绪（Emerald） |
| `state.danger` | `#DC2626` | `#F87171` | 待处理的 Agent、错误、`K` 关闭 Pane（Red） |
| `brand.shell` | `#64748B` | `#8B93A3` | 普通终端 / 编辑器（克制中性灰） |

### 5.3 内置 12 套热门精选主题预设（`T` 实时切换 + 自定义）

按 `T`（或在 `⌘F` 中搜索 `Theme`）打开毛玻璃主题选择器，UI 壳子与所有 `libghostty` 终端画布同步热切换，同时支持在 `/` 中检索 `GhosttyTheme` 附带的 **485 套社区终端配色**并自动映射生成匹配的侧栏/顶栏色板：

| 预设 ID | 名称 | 类型 | 终端底色 | 侧栏底色 | 主文字 | 强调蓝/紫 | 成功绿 |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| `crisp-light` | **Crisp Light**（默认浅色） | 浅 | `#FFFFFF` | `#F5F6F8` | `#111827` | `#2563EB` | `#16A34A` |
| `crisp-dark` | **Crisp Dark**（默认深色） | 深 | `#111214` | `#181A1E` | `#E6EAF0` | `#3B82F6` | `#34D399` |
| `tokyo-night` | **Tokyo Night** | 深 | `#1A1B26` | `#16161E` | `#C0CAF5` | `#7AA2F7` | `#9ECE6A` |
| `catppuccin-mocha` | **Catppuccin Mocha** | 深 | `#1E1E2E` | `#181825` | `#CDD6F4` | `#CBA6F7` | `#A6E3A1` |
| `catppuccin-latte` | **Catppuccin Latte** | 浅 | `#EFF1F5` | `#E6E9EF` | `#4C4F69` | `#1E66F5` | `#40A02B` |
| `nord` | **Nord** | 深 | `#2E3440` | `#272C36` | `#D8DEE9` | `#88C0D0` | `#A3BE8C` |
| `one-dark-pro` | **One Dark Pro** | 深 | `#282C34` | `#21252B` | `#ABB2BF` | `#61AFEF` | `#98C379` |
| `rose-pine` | **Rosé Pine** | 深 | `#191724` | `#1F1D2E` | `#E0DEF4` | `#C4A7E7` | `#9CCFD8` |
| `dracula` | **Dracula** | 深 | `#282A36` | `#21222C` | `#F8F8F2` | `#BD93F9` | `#50FA7B` |
| `gruvbox-dark` | **Gruvbox Dark** | 深 | `#282828` | `#1D2021` | `#EBDBB2` | `#83A598` | `#B8BB26` |
| `github-light` | **GitHub Light** | 浅 | `#FFFFFF` | `#F6F8FA` | `#1F2328` | `#0969DA` | `#1A7F37` |
| `github-dark` | **GitHub Dark** | 深 | `#0D1117` | `#161B22` | `#E6EDF3` | `#58A6FF` | `#3FB950` |

> 配置项支持 `theme = "auto"`（跟随系统浅深色自动切 `crisp-light` / `crisp-dark`）、指定任意预设 ID，或 `[theme.custom]` 覆写单个色值。

### 5.4 CJK 排版与自适应右标签

- 右侧 `%paneID` 标签设为 `layoutPriority(1)` + `fixedSize()`，左侧名称 `.truncationMode(.tail)`，确保中文标题绝不挤掉右侧标签。
- **三档自适应右标签**：`< 260pt` → `host·%pane` / `%pane`；`260–319pt` → `host·win.pane %pane` / `win.pane %pane`；`>= 320pt` → `host·sess:win.pane %pane` / `win.pane %pane`。

### 5.5 浮层

共用控件都在 `OverlayChrome.swift`，新浮层从里面取，不另画：

- 卡片 `OverlayGlassCard`（圆角 `16pt`，贴顶的离顶 `52pt`），标题前 `OverlayIconTile`，列表行 `.overlayRow`（圆角 `8pt`，选中为 `bg.selected` 加强调色描边），输入框 `.overlayField`，按钮 `OverlayButton`（高 `32pt`，键写在按钮里）。
- 底部 `OverlayFooter`：键帽加两三个字，最右是 `Esc`；放不下时从后面的开始省去。空列表用 `OverlayEmptyText`，一句话。高度跟着行数走的列表包在 `OverlayListHeight` 里。
- 颜色只取自主题，遮罩和阴影除外。实心强调色上的字用 `textOnAccent`，薄底色用 `veil`。
- 状态的名称和颜色只有一处：`AgentState.title` 和 `palette.color(of:)`，失败在 `AgentStatus`。待处理红、工作中青、未读绿、失败橙、空闲灰。写成文字时用 `palette.readable(_:)`：浅色主题里压深到对比度 4.5，圆点和底色不变。
- 界面上不写解释性文字，中英文都走 `L10n.s`。

### 5.6 桌面控制

让 agent 看和操作这台 Mac，默认关。代码在 `Features/Desktop/`，不知道 Axon；和 Axon 的连接在 `AxonDesktopAdapter`，由 `DesktopCenter` 接到一起。

- `DesktopRules` 是全部规则，只看传进来的事实。`DesktopControl` 收集事实、排队提问、执行；碰系统的部分都在 `DesktopParts` 的协议后面，测试用假的。
- 用户允许的 30 分钟覆盖普通应用里的普通操作。只有认出风险才每次问，认不出不算风险；连应用都认不出来才算不确定。菜单栏归前台应用。不要为了少数认不出的情况加询问：每步都问，用户就不看了。
- 判断风险只看目标自己，或包着它的最近一个按钮、链接、菜单项：标题、描述、帮助、内部文字，不穿过里面的按钮和菜单。打开下拉框和菜单不问，点里面的「删除」才问。回车看打开的菜单里选中的那一项。
- 每个调用有一张 `DesktopPass`。急停、关开关、撤销、调用方放弃、到时间都收回它。发事件、按控件、起程序、记下允许之前都要过它，不要另外写停止的判断。
- 允许只对当时那个位置有效：每段输入前、Tab 和回车之后等焦点停稳都重新查（多行文本里回车后焦点没动就不等）。从输入框开始的输入只留在那个输入框里，只有文字自己的 Tab 能带到下一个；换了地方又需要问就停。打开的是确认时查到的那个文件和应用，不再查第二次。
- 三个面板盖在所有应用上，都不拿键盘焦点，也不进 agent 的截图：顶部提示（谁、在哪个应用、停止）、目标窗口的描边（点得穿，提问时就有）、确认框。
- 确认框的按钮用 `onUserClick`：只拒绝 agent 的点击，也就是 Nekox 自己发出的，或能查到来自 Axon 及其子进程的（`DesktopProcess`），并记一行日志。远程桌面、鼠标工具、VoiceOver 都是用户，查不到来源的也放行；不要改成「只认硬件」。真正挡住 agent 的是整个窗口不接受操作。没有快捷键。内容没滚到底，「允许」不能点。
- 不接受 agent 操作的：确认框、顶部提示、语音浮窗、设置窗口、打开着启动器、模板或会话历史的主窗口、`config.toml`。新加的界面如果能决定 Nekox 运行什么命令，加进 `MainWindowController.windowsForTheUserAlone`；如果有令牌之类的秘密，加进 `windowsWithSecrets`，agent 也读不到、截不到；它一出现或开始显示秘密就要调 `onSecret`，正在进行的截图和读取会作废。
- 语音浮窗的内容 agent 也看不到；桌面控制开着时，发送、允许、拒绝同样用 `onUserClick`，关着时是普通按钮。Nekox 临时占用的全局键（语音快捷键、停住动作时的 Esc）写进 `DesktopNekoxWindows.shortcuts`，agent 按不了：事件到不了前台应用，只会替用户做决定。急停只停桌面控制，Esc 只管语音。
- 密码管理器和钥匙串：读控件、截单个窗口每次问，全屏截图里没有它们的窗口。
- 查系统授权不弹系统窗口，只有设置页里的按钮才请求。
- 语音和桌面控制都默认关，由 `MainWindowController.applySwitches` 在启动和每次改设置后照配置处理。没开过就什么都没有：不创建对象，不请求，不注册快捷键，不查授权。例外只有桌面控制的设置页，打开时才建 `DesktopCenter`。设置窗口关掉后视图还在，页面里的轮询要跟着窗口停。

---

## 6. 后端与兼容性契约

- **`config.toml`**：沿用 `~/.config/nekox/config.toml` 全部字段，并新增可选 `theme`（`"auto"` 默认跟随系统 `crisp-light`/`crisp-dark`，或指定任意预设 ID / `[theme.custom]` 覆写色值）。原生版默认显示全部 tmux 终端（普通 shell + Agent），如用户显式设置 `show_bare_shells = false` 则仍尊重其偏好（运行时随时按 `s` 切换）。
- **`hidden.json`**：100% 沿用 `panes` / `sessions` / `hosts` / `providers` / `collapsedHosts` / `collapsedSessions` / `pinned` / `customNames`。
- **双通道 SSH ControlMaster**：`nekox-ctl-%C`（发现/脚本）与 `nekox-tty-%C`（交互 PTY）。
- **零抓屏 Hook**：读取 `@nx_state`、`@nx_state_ts`、`@nx_state_msg`；普通终端无 Hook 时安静显示当前前台命令与窗口名。
- **`K` 完整进程树回收**：快照 `#{pane_pid}`、`#{pane_tty}`、最深优先子孙 PID、同 TTY 孤儿及启动时间 → `tmux kill-pane` → `SIGTERM → 600ms → SIGKILL`（防 PID 复用）。

### 6.5 `tmux -CC`（Control Mode）极速流式引擎设计

目标：**远端零新依赖、零新 server**，用 tmux 原生 Control Mode 把多窗口输出流式缓存进本机 `libghostty` Surface，达成与 Rex 同级甚至更快的 **全窗口 0ms 瞬切 + 单 pane 独立渲染 + 实时事件推送**：

1. **连接拓扑与流控参数**：
   - 每台远端主机的活跃 session 走独立 SSH ControlMaster **`nekox-cc-%C`**（与轮询 `nekox-ctl-%C`、回退交互 `nekox-tty-%C` 完全隔离），执行 `tmux -CC attach-session -t <session>`。
   - 连接建立后立刻下发流控开关：`refresh-client -f pause-after=5,read-size=65536`——当某个后台 pane 疯狂刷日志落后 >5s 时，tmux 自动发 `%pause` 暂停该 pane，**彻底防止单窗口日志洪水堵死整条 SSH 连接**；用户切回前台时下发 `refresh-client -A '%<paneID>:continue'` 瞬间恢复。
2. **协议状态机（`TmuxCCParser`）**：
   - `%begin` / `%end` / `%error`：按 FIFO 队列匹配下发命令与响应体（严格区分命令输出与异步通知）。
   - `%output %<id> <data>` / `%extended-output`：八进制 `\ooo` 解转义为原始字节流，直接喂给对应 pane 的 `InMemoryTerminalSession`。
   - 实时结构化事件：`%window-add`、`%window-close`、`%window-renamed`、`%layout-change`、`%session-changed`、`%exit`，实时更新 `AppState` 树结构，大幅削减定时 SSH 轮询开销。
3. **低延迟输入与按窗口独立尺寸**：
   - 键盘输入经 `send-keys -H -t %<paneID> <hex...>`（分片 `≤256B`）写入 `-CC` stdin，单程无额外 fork，Tailscale 下约 `3–7ms`。
   - 尺寸同步走 `50ms` 节流的 `refresh-client -C @<winID>:<cols>x<rows>`（tmux >= 3.1），每个窗口独立对齐本机视口，绝不劫持其他终端 client。
4. **首屏历史回填（Cold Hydration）**：
   - 首次挂载某个 pane 时，经同一条 `-CC` 管道发**一次性** `capture-pane -e -p -J -S -2000 -t %<paneID>` 回填现有屏幕与 2000 行滚屏到 `libghostty`（**仅用于初始化画布渲染，绝不用于猜 Agent 状态**；状态判定依然 100% 依赖 `@nx_state*` Hook），此后完全靠 `%output` 增量推送。
   - 因每个 `%paneID` 独立接收自己的字节流，天然支持**“右侧只看单个 pane、不带同 window 其他分屏”**。
5. **优雅降级与断线自愈**：
   - 检测到 `tmux < 3.1`、`transport = "mosh"`、或用户在 `config.toml` 显式配置 `control_mode = false` 时，自动无缝降级为 grouped `_nx_` PTY 后端。
   - SSH 闪断后按指数退避重连（`1s → 2s → 4s`，上限 `15s`），重连期间保留本机 `libghostty` 已有屏幕与滚屏缓冲不闪白屏。

---

## 7. 工程目录结构

```text
~/code/mycode/macos/Nekox/
├── project.yml                         # XcodeGen 工程描述 (macOS 14+, Swift 6)
├── docs/
│   ├── DESIGN.md                       # 本设计文档
│   └── mockups/                        # 4 张高保真静态 UI 图与 HTML 源
├── Sources/
│   ├── App/
│   │   ├── NekoxApp.swift              # 入口、主菜单、生命周期与干净退出
│   │   ├── MainWindowController.swift  # 无边框融合标题栏 + 分栏宽度持久化
│   │   └── FocusRouter.swift           # 顶层 NSEvent 监听与 IME 安全全键盘路由
│   ├── Theme/
│   │   ├── ThemeRegistry.swift         # 主题注册表、GhosttyTheme 485 套映射、自定义覆写
│   │   └── ThemePresets.swift          # Crisp Light/Dark + 10 套热门精选预设色板
│   ├── Core/
│   │   ├── ConfigStore.swift           # config.toml 读取与默认值规范化
│   │   ├── HiddenStore.swift           # hidden.json 原子读写、置顶/折叠/重命名
│   │   ├── AppState.swift              # @MainActor 单一数据源、Tab 模型、过滤、unread
│   │   └── Models.swift                # HostConfig / PaneInfo / AgentItem / TabItem
│   ├── Engine/
│   │   ├── ShellRunner.swift           # 本机 / SSH ControlMaster 执行封装
│   │   ├── DiscoveryScripts.swift      # 发现、杀进程树、新建/重命名/切换脚本构建
│   │   ├── DiscoveryEngine.swift       # actor 并发防重入轮询 + provider/state 判定
│   │   ├── PTYProcess.swift            # openpty + posix_spawn + DispatchSourceRead + TIOCSWINSZ
│   │   ├── TerminalBackend.swift       # 后端协议 (Local / SSH PTY / tmux -CC)
│   │   ├── TmuxCCParser.swift          # tmux -CC 协议解析器 (%begin/%end/%output/%pause/事件)
│   │   ├── TmuxCCBackend.swift         # tmux -CC 多 pane 流式后端、流控与冷启动回填
│   │   └── TabSurfacePool.swift        # 预览 / 固化 tmux / 本机原生 Tab Surface 池与 LRU
│   ├── Features/
│   │   ├── Sidebar/
│   │   │   ├── SidebarView.swift       # 标签页、PINNED / HOSTS 树（Agent + 普通终端）、待办与工作中
│   │   │   ├── AgentRowView.swift      # Agent 徽标、普通终端简洁行、CJK 自适应右标签
│   │   │   └── ProviderIcons.swift     # Claude / Codex / Agy / Pi / OpenCode / Shell / Editor 图标
│   │   ├── Stage/
│   │   │   ├── StageViewController.swift # 混合顶栏 + 多 Surface / 分屏容器 + 冷连 spinner
│   │   │   └── TabBarView.swift        # 固化/预览/原生本地 Tab 条 + + ⌘T + 焦点徽标
│   │   ├── Overlays/
│   │   │   ├── SearchPaletteView.swift # / / ⌘F 毛玻璃模糊搜索（Agent + 普通终端）
│   │   │   ├── KillConfirmView.swift   # K 进程树清理确认浮层
│   │   │   ├── RenameInlineField.swift # r / R 行内重命名输入（支持中文 IME）
│   │   │   ├── HiddenManagerView.swift # v 隐藏规则管理
│   │   │   ├── ThemePickerView.swift   # T 主题选择器（实时预览 UI + libghostty）
│   │   │   └── HelpOverlayView.swift   # ? 快捷键速查
│   │   ├── Notifications/
│   │   │   └── NotificationManager.swift # UNUserNotificationCenter + 点击直达
│   │   └── SiliGo/
│   │       └── SiliGoClient.swift      # 可选会话名双向同步
│   └── Tests/
│       └── NekoxTests/                 # 配置、状态机、Tab 固化/LRU、FocusRouter 单测
└── Makefile                            # generate / build / test / install
```

---

## 8. 分阶段实施里程碑（M1–M6）

| 里程碑 | 核心交付 | 验收标准（DoD） |
| :---: | :--- | :--- |
| **M1 · 骨架、`libghostty` & 原生 `⌘T` Tab** *(已完成 `722c3cc`)* | `project.yml`、集成 `libghostty-spm`、`PTYProcess`、`TabBarView`、多本机原生 `⌘T`/`⌘W`/`⌘⇧[]` Tab + `⌘D` 分屏、`ThemePresets`（Crisp Light/Dark） | `xcodebuild` 零错误；13/13 测试通过，可直接当作多 Tab 原生 Ghostty 终端使用 |
| **M2 · 发现引擎 & 配置兼容** *(进行中)* | `ConfigStore`、`HiddenStore`、`DiscoveryEngine`（双通道 SSH ControlMaster）、Agent + 普通终端发现、Hook 状态与 unread 状态机 | 直接读取 `~/.config/nekox/` 配置，准确发现所有主机上的 Agent 与普通 tmux 终端，全套单测与隔离 tmux 集成测试全绿 |
| **M3 · 原生侧栏、混合 Tab 池 & 全键盘路由** | `FocusRouter`（IME 安全）、`SidebarView`（Agent + 普通终端分层展示）、`TabSurfacePool`（预览复用 + `Enter`/`l`/`t` 固化 0ms 瞬切） | 拔掉鼠标可完整完成：扫盘预览、固化多个同机/跨机 Tab 0ms 瞬切、`⌘T` 开本地 Tab、`⌥H/⌥L` 互切、`⌘B` Zen 模式 |
| **M4 · `tmux -CC` 极速流式引擎** | `TmuxCCParser`、`TmuxCCBackend`（`nekox-cc-%C`、`pause-after` 流控、`capture-pane` 仅首屏回填、按 pane 独立视图、`send-keys -H`、事件推送、tmux < 3.1 / Mosh 自动回退） | 隔离 tmux `-CC` 测试覆盖 `%output` 八进制解转义、`%pause` 流控与断线重连；任意远端窗口切换 **0ms 零闪烁** |
| **M5 · 高级键盘浮层 & 运维能力** | `/` / `⌘F` 模糊搜索、`p` 置顶、`r`/`R` 重命名、`h/u/H/v` 隐藏与偷看、`n/N` 新建 tmux、`K` 杀进程树弹窗、macOS 通知直达、`⌘Q` 退出 | 隔离 tmux 集成测试验证 `K` 完整回收进程树；`H` 自动展开隐藏组；退出零残留 PTY / `_nx_` session |
| **M6 · 精修与安装** | 动画打磨、宽窄自适应、`T` 主题选择器（12 预设 + 485 `GhosttyTheme`）、App 图标与打包 `/Applications/Nekox.app`、可选 SiliGo 同步 | 连续切换 3 台主机 + 本地 Tab 20 次无闪烁/泄漏（空闲 <2% CPU），多主题视觉对齐 `docs/mockups/*.png` |

---

## 9. 关键决策已确认

1. **视觉与默认配色**：采用 **Nekox Crisp Light / Dark**（纯白/碳黑零发黄）+ 12 套热门精选预设 + `GhosttyTheme` 485 套扩展（`T` 实时预览）。
2. **默认显示全部终端**：普通 tmux 终端与 Coding Agent 同台展示（`s` 一键切回仅 Agent），`⌘T` 原生本地终端支持 `⌃⌥V`/`⌃⌥S` 分屏。
3. **底层切换架构**：正式将 **`tmux -CC`（Control Mode）** 纳入 **M4** 独立里程碑，达成全窗口 0ms 瞬切 + 单 pane 独立视图 + 实时事件推送，并保留 grouped `_nx_` PTY 作为优雅降级。
