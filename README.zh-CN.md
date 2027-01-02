<div align="center">
  <img src="Resources/AppIconMaster.png" width="96" alt="Nekox 图标" />
  <h1>Nekox</h1>
  <p><strong>Vibe, everywhere.</strong></p>
  <p><strong>基于 libghostty 与 Axon 的原生 macOS 多主机终端与 Coding Agent 工作台</strong></p>

  <p>
    <a href="https://github.com/fingergohappy/nekox-macos/releases"><img src="https://img.shields.io/github/v/release/fingergohappy/nekox-macos?include_prereleases&style=flat-square" alt="Release" /></a>
    <a href="https://github.com/fingergohappy/axon"><img src="https://img.shields.io/badge/backend-Axon%20(MIT)-22c55e?style=flat-square" alt="Axon Backend" /></a>
    <a href="https://apps.apple.com/app/id6849102298"><img src="https://img.shields.io/badge/iOS-App%20Store-0d96f6?style=flat-square&logo=apple" alt="iOS App Store" /></a>
    <img src="https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple" alt="macOS 14+" />
    <img src="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-2f81f7?style=flat-square" alt="arm64 | x86_64" />
    <img src="https://img.shields.io/badge/Swift-6.0-f05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6.0" />
  </p>

  <p><a href="README.md">English</a> | <strong>简体中文</strong> · <a href="https://fingergohappy.github.io/nekox-macos/">官网</a> · <a href="https://github.com/fingergohappy/axon">Axon 仓库</a> · <a href="https://apps.apple.com/app/id6849102298">iOS App Store</a></p>
</div>

---

Nekox 是一款原生 macOS 工作台，用于在单个毛玻璃窗口中统一管理本机与远端多台主机上的 Coding Agent（Claude Code、Codex、AGY、Pi 等）及终端会话。

> 如果你在找早期的独立 Kitty + tmux TUI 版本，请访问 [`fingergohappy/nekox`](https://github.com/fingergohappy/nekox)。

## 核心特性

- **GPU 加速终端与灵活分屏**：基于 `libghostty` 渲染，支持原生标签页、左右/上下分屏（`⌃⌥V` / `⌃⌥S`）、分屏缩放（`⌃⌥Z`），以及跨主机/跨后端并排分屏（`⌃⌥P` / `⌃⌥B`）。
- **Axon + `tmux -C` 双栈多主机引擎**：同时接入 **[Axon](https://github.com/fingergohappy/axon)** 原生 PTY pane（WebSocket 实时状态同步）与传统 SSH/Mosh **`tmux -C`** 控制模式 pane。
- **3 个标签页与点击直达通知**：
  - 侧边栏有 3 个标签页：**`全部`（置顶和主机/会话树）｜ `待办`（先待处理、后未读，有待处理时带红点）｜ `工作中`**。
  - “待办”只列等你处理的。Agent 派出的 Agent 不在这里，仍在“全部”里派它的 Agent 下面。还没读又接着干活的，两页都有。
  - 停下来的 Agent 会在“工作中”多留 15 秒，列表不会因为短暂停顿跳动。
  - 侧边栏选中 Agent 行按 **`Space`** 直接标为已读（不抢焦点，适合连按清未读：在“待办”里，光标会移到相邻一行）；在主机/会话行上仍为折叠/展开。
  - 菜单栏状态下拉框 + 应用内毛玻璃横幅 + macOS 系统通知，点击通知直接唤起并跳转到对应 pane（含 docked 分屏）。
- **子 Agent 缩进显示与派单关系画板（`⌘G` / `d`）**：
  - 同一个窗口里的分屏框在一起，并带分屏图标；正在看的窗口，每一格都不弹通知。
  - Agent 用 `axon send <图片>` 发来的图，会在右上角自动展开；点图放大，再点一下看原始大小（也可以双指捏合或按 `+` / `-`），点按钮收起。
  - 其他 Agent 临时拉起的子 Agent（`parentPaneKey != nil`）缩进显示在启动它的 Agent 下面，可用 `z` 收起，屏蔽常规完成未读噪音；**但一旦进入 `waiting` 待确认状态，强制穿透到父行红色箭头、菜单栏与系统通知**。
  - `⌘G` 从左到右画出谁派了谁，卡片上写着派给它的任务。`h` / `j` / `k` / `l` 移动，`Enter` 打开；已关闭的默认不画，点右上角的数字才显示。
  - 无头 Agent（`axon` worker）也列在派它的 Agent 下面，图标是虚线框；`Enter` 看它的步骤，`j` / `k` 滚动，`Esc` 关闭。
  - 仅接收派单的常驻窗口绝不隐藏。
  - 毛玻璃关系画板以实线绘制派生子 Agent、虚线绘制跨窗口派单，支持 `h/j/k/l` 移动、`↵` 跳转与 `v` 拉入分屏。
- **跨机贴图**：`⌘V`（Agent 窗口里 `⌃V` 也行）或直接拖入，剪贴板里的图会存到 pane 所在的主机，并填入路径，另一台机器上的 Agent 可以直接打开。复制的文件也能这样发给远端 pane。
- **Markdown 文档窗口，任意主机可用**：
  - 用 `⌘O`、在终端里 `⌘` 点击路径，或由 Agent 执行 `axon send <文件.md>` 打开文档。支持表格、代码高亮、Mermaid 和 LaTeX，配色跟随主题，文件变化时自动更新。
  - 按 `i` 用 Vim 键位编辑，`:w` 存回文件所在的主机。
  - 按 `c` 给段落或选中的文字写批注，`⌘↵` 一次发给写文档的 Agent。
  - **设置 → 通用 → Markdown** 可以改用自己的命令打开，例如 `markpad {host}:{path}`。`{host}` 是 Axon 里的机器名，`{path}` 是绝对路径；没有 `{host}` 时只用于本机文件。命令不经过 shell。在 `⌘O` 的列表里按 `⌘↵` 仍用内置窗口打开，在内置窗口里按 `o` 用命令打开。
- **全局搜索、历史续聊与持久化**：
  - **`⇧⌘F`**：Axon 跨节点全局搜索（屏幕 / 对话 / 元数据）。
  - **`⇧⌘H`**：历史会话搜索与一键续聊。
  - **`⇧⌘P` / `P`**：切换 Agent 持久化，重要对话重启后自动恢复。
- **中文输入法免疫的全键盘操作**：侧边栏单键 Vim 导航与非文本浮层基于物理 `keyCode` 匹配，激活中文输入法时照常秒响应。
- **主题同步与手机配对**：
  - 12 套精选预设 + 约 485 套 Ghostty 内置主题，终端/侧栏/设置同步配色，支持独立 Light/Dark 配对及可配置荧光边框。
  - 角色皮肤：黑猫或[你自己的皮肤](docs/skins.zh-CN.md)会坐在新建 Agent 的窗口上，也可以显示在终端右上角。
  - 内置二维码配对，可快速连接已上架 App Store 的 **[Nekox iOS 版](https://apps.apple.com/app/id6849102298)**。

## 下载安装

### 1. 安装 Nekox macOS 端

前往 [**GitHub Releases**](https://github.com/fingergohappy/nekox-macos/releases) 下载对应架构的安装包：

| Mac 芯片架构 | 安装包 |
| --- | --- |
| Apple Silicon（M1 / M2 / M3 / M4，`arm64`） | `Nekox-<version>-macos-arm64.dmg` |
| Intel（`x86_64`） | `Nekox-<version>-macos-x86_64.dmg` |
| 校验文件 | `SHA256SUMS.txt` |

打开 `.dmg`，将 **Nekox.app** 拖入 **Applications（应用程序）** 即可。

Nekox 每天向 GitHub 查询一次自己和 Axon 有没有新版本，有的话在侧边栏底部显示一个图标。你点击之前，它不会下载，也不会安装。在「设置 → 更新」里可以关掉每天的检查，也可以更新 Nekox 和每台机器上的 Axon。自己编译的 Nekox 不会更新自己。

### 2. 安装并启动 Axon 后端（推荐）

[**Axon**](https://github.com/fingergohappy/axon)（MIT 开源，Rust 编写）是去中心化对等守护进程与单 pane `axon-shim` PTY 宿主，负责多主机实时同步、Agent 状态检测、跨节点全局搜索/历史续聊、无头 Worker 以及 iOS 客户端直连。Nekox 启动后会自动连接本机 `~/.local/state/axon/axon.sock`。*（只使用传统 SSH `tmux -C` 主机时也可以不装 Axon。）*

#### 一键安装（macOS 与 Linux）

```bash
curl -fsSL https://fingergohappy.github.io/nekox-macos/axon.sh | sh
```

[脚本](./site/axon.sh)会下载最新版本，用 `SHA256SUMS.txt` 校验，安装到 `~/.local/bin/axon` 并启动服务。以后可以在 Nekox 的设置里更新，或运行 `axon update`。

#### 方式 A：下载预编译包

前往 [**Axon GitHub Releases**](https://github.com/fingergohappy/axon/releases) 下载对应平台产物（可用 `SHA256SUMS.txt` 校验）：

```bash
# macOS（以 Apple Silicon 为例；Intel 请选 x86_64-apple-darwin）
tar -xzf axon-<version>-aarch64-apple-darwin.tar.gz
install -m 755 axon-<version>-aarch64-apple-darwin/axon ~/.local/bin/axon

# Fedora (.rpm)
sudo dnf install ./axon-<version>-1.fc*.<arch>.rpm

# Debian / Ubuntu / Raspberry Pi OS (.deb，静态 musl)
sudo apt install ./axon_<version>_<arch>.deb
```

#### 方式 B：从源码构建（需 Rust 1.88+）

```bash
git clone https://github.com/fingergohappy/axon.git
cd axon

# macOS 推荐脚本：编译、稳定签名、安装到 ~/.local/bin/axon 并重启服务
./scripts/install-macos.sh

# 或在 macOS / Linux 手动编译安装
cargo build --release --features quic -p axon-cli
install -m 755 target/release/axon ~/.local/bin/axon
```

#### 启动服务并验证

```bash
axon service install    # macOS 注册 launchd / Linux 注册 systemd --user（自动安装 Agent hooks）
axon service status
axon peers              # 查看已连接的 Mesh 节点
```

- 如果不安装系统服务而是手动运行 `axon daemon`，请先执行一次 `axon setup` 安装 Agent hooks（支持 `claude`、`codex`、`agy`、`pi`）。
- 如需**多机协同**，在每台同一局域网或 Tailscale 网络内的 Linux / macOS / WSL2 机器上安装 `axon` 即可；对等节点与 TLS/WSS/QUIC 配置详见 [**Axon README**](https://github.com/fingergohappy/axon)。

#### 安装 skill

Axon 会连同 hook 一起装好这些 skill。v0.2.1 及更早的版本不会，需要自己复制到各个 Agent 的 skill 目录，以 Claude Code 为例：

```bash
git clone https://github.com/fingergohappy/axon.git
mkdir -p ~/.claude/skills
cp -R axon/skills/* ~/.claude/skills/
```

- `lane-lead`：和你对话，拆分任务，一个任务开一个 Agent。
- `agent-crew`：开几个 Agent 并行执行，或分头审查同一份改动。
- `axon-dispatch`：把任务派给已经打开的 Agent，可以跨机器，完成后回报。

### 3. 配对 Nekox iOS 端（可选）

1. 在 iPhone 前往 App Store 下载 [**Nekox iOS 版**](https://apps.apple.com/app/id6849102298)（中国大陆区备案中，暂不能下载）。
2. 确保 iPhone 与你的 Axon 节点处于同一局域网或 Tailscale 网络。
3. 在终端执行 `axon pair`（或在 Nekox macOS **设置（`⌘,`）→ 手机** 中打开二维码），用 iOS 端扫码配对。

- 正在使用电脑时手机不响。请求 20 秒没有处理，才推送到手机；推送经过苹果的服务器，内容是标题和最多 160 字的预览。
- 语音使用 Google 的 Gemini Live，需要在 App 里填自己的 API key。说的话和它查到的会话内容由手机直接发给 Google，不打开就不会发送。

## 从源码构建

环境要求：
- macOS 14.0+
- Xcode（Swift 6 工具链）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）

```bash
git clone https://github.com/fingergohappy/nekox-macos.git
cd nekox-macos

# 运行单元测试
make test

# Release 编译并安装到 /Applications/Nekox.app
make install

# 手动打包 DMG
./scripts/package_dmg.sh /Applications/Nekox.app dist/Nekox-local.dmg "Nekox"
```

## 配置文件

可直接编辑 `~/.config/nekox/config.toml` 或在应用内按 **`⌘,`** 打开设置。没填的令牌取自环境变量 `AXON_TOKEN`；用默认 socket 时，再取自本机 Axon 的配置：

```toml
poll_interval_ms = 1500
show_bare_shells = true
follow_debounce_ms = 450
theme = "github-light"
language = "zh-Hans"
axon_socket_path = "~/.local/state/axon/axon.sock"
terminal_focus_glow_color = "phosphor"

[[hosts]]
id = "local"
label = "mac"
local = true

[[hosts]]
id = "devbox"
label = "devbox"
ssh = "devbox"
control_mode = true
```

## 常用快捷键

### 全局快捷键（任意焦点生效）

| 快捷键 | 功能 |
| --- | --- |
| `⌘J` / `⌘K` | 侧边栏下一个 / 上一个窗口，在终端里也能用 |
| `⌃Tab` | 切回上一个打开的 Agent，再按一次切回来。正在输入文字的浮层里不生效；终端里的程序收不到这个键，需要的话可在设置里改键 |
| `⌘F` | 快速模糊跳转面板。`⌘↵` 把选中那个的 ID（`host:p-…`）填进当前终端，`⌘Y` 复制它，都不离开当前终端；`⇧⌘F` 里也一样。`⇥` 在「全部 / 待办 / 工作中」之间切换 |
| `⇧⌘F` | Axon 跨节点全局搜索，右栏显示选中结果的前后文，`⌃D` / `⌃U` 翻右栏 |
| `⇧⌘H` | 历史会话搜索与续聊 |
| `⌘G` | Agent 派单关系画板 |
| `⇧⌘J` | 待办 |
| `⌘O` | 从当前 pane 所在目录里选一个 Markdown 文档打开 |
| `⌘T` | 新建终端 Tab（优先复用/创建本机 Axon `default` 会话，离线回退本地终端） |
| `⌘W` | 远端标签（含多分屏）仅关闭本地查看器，不杀远端 pane/进程；本机标签关闭焦点 shell/分屏；混合分屏移出焦点 pane |
| `⌘E` / `⌥H` | 聚焦左侧边栏 |
| `⌥L` | 聚焦右侧终端 |
| `⌘B` / `⌥\` | 禅模式（收起/展开侧边栏） |
| `⌃⌥V` / `⌃⌥S` | 左右 / 上下分屏 |
| `⌃⌥H/J/K/L` | 在分屏间移动焦点 |
| `⌃⌥P` / `⌃⌥B` | 拉入 Pane 并排 / 将分屏移到新窗口或其他窗口（并排 Pane 则直接移出） |
| `⌃⌥Z` | 缩放 / 还原当前分屏 |
| `⌘U` / `⌘D` | 终端向上 / 向下翻页（Claude Code、Codex 等全屏程序收到的是 PageUp / PageDown） |
| `⌥Space` | 临时终端，开在当前 Agent 所在的机器上，每台机器各一个。从屏幕顶部滑下，和主窗口的终端区一样宽，在任何应用里都能呼出 |
| `⌥⇧Space` | 语音，任何应用里都能用：短按开始或结束，按住说话。先在设置里打开，并在 Axon 里配置 Gemini key |
| `⌥⌘Y` | 复制模式（Axon 窗口）：`hjkl` `w` `b` `e` 移动，`v` `V` `⌃V` 选择，`/` 搜索，`y` 复制，`q` 退出 |
| `⌃⌥E` | 从终端里挑网址、路径、词或行（所有终端，包括临时终端）：打字筛选，`⇥` / `⇧⇥` 换类别，`↵` 复制，`⌘↵` 填进终端 |
| `⌘Y` | 复制当前 Pane ID |
| `j` / `k` · `d` / `u` · `gg` / `G` · `]]` / `[[` | 在文档窗口里：下一段 / 上一段 · 向下 / 向上半页 · 开头 / 结尾 · 下一个 / 上一个标题。正文左边的竖线标出当前段落，按 `i` 从这一段开始编辑 |
| `⌘/` | 在文档窗口里：在预览和编辑之间切换 |
| `c` · `n` / `N` · `⌘↵` | 在文档窗口里：给选中的文字（没有选中时给当前段落）写批注 · 下一条 / 上一条 · 一次发给写文档的 agent。选中一条后 `e` 改、`x` 删，`⌘Z` 恢复；`a` 换 agent，`b` 收起列表 |
| `⇧⌘P` | 切换当前 Agent 持久化 |
| `⇧⌘S` | 休眠当前 Agent；已休眠时唤醒 |
| `⌘,` | 打开设置 |

### 侧边栏导航

| 按键 | 功能 |
| --- | --- |
| `j` / `k` · `↑` / `↓` | 移动光标并防抖预览 |
| `↵` / `l` / `→` | 打开独立 Tab 并聚焦终端 |
| `t` | 在后台 Tab 打开 |
| `Space` | Agent 标为已读（在主机/会话行上折叠/展开） |
| `z` / `h` / `←` · `Z` | 折叠 / 展开节点 · 全部切换 |
| `Tab` | 进入下一个待确认/未读 Agent 的终端 |
| `d` | 打开当前 Agent 相关的派单关系画板 |
| `p` / `P` | 置顶 / 切换持久化 |
| `z` / `c` | 展开 / 收起选中 Agent 的子 Agent |
| `y` | 复制 Pane ID |
| `r` / `R` | 重命名显示名 / 窗口名 |
| `n` / `N` | 新建 window / session |
| `a` / `b` / `w` | 标签页：全部 / 待办 / 工作中 |
| `s` | 显示或隐藏普通 Shell |
| `f` / `o` | 切换主机 / 按主机分组或按状态平铺（待确认里等得最久的在前，然后是未读、运行中、空闲，最近打开的在前） |
| `T` / `?` | 主题选择器 / 快捷键速查 |

## 发布 Release

Release 在装有 Xcode 26 的 Mac 上构建，不使用 GitHub Actions。脚本会构建 Apple Silicon 与 Intel 两个 DMG，并连同 `SHA256SUMS.txt` 一起发布。每个 DMG 还有一份带签名的清单 `appcast-*.xml`，Nekox 从这里得知有没有更新。签名需要 [Sparkle](https://github.com/sparkle-project/Sparkle/releases) 的工具和钥匙串里的钥匙，缺了就不会发布：

```bash
git tag -a v0.2.0 -m "Nekox v0.2.0"
git push origin v0.2.0
SPARKLE_BIN=<Sparkle 的目录>/bin ./scripts/release.sh --publish v0.2.0
```

官网的下载按钮指向 `site/build.py` 里 `RELEASE` 写的版本。发布后改掉它，运行 `python3 site/build.py` 并提交。`site/publish.sh` 把已提交的网站发布到 GitHub Pages。

## 致谢

- [Ghostty](https://github.com/ghostty-org/ghostty)：Nekox 的终端由它的 libghostty 驱动（MIT，Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors）。
- [libghostty-spm](https://github.com/Lakr233/libghostty-spm)：把 libghostty 打包成 Swift 包（MIT）。
- [iTerm2-Color-Schemes](https://github.com/mbadolato/iTerm2-Color-Schemes)：485 套终端主题（MIT）。

## 许可证

基于 [MIT License](./LICENSE) 开源。第三方内容沿用各自的许可证：`Resources/Fonts`、`site/assets/fonts`、`Resources/DocumentViewer/vendor` 和 `.agents/skills`。`Resources/Providers` 里的标志归各自所有者所有。
