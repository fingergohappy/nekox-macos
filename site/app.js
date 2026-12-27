(() => {
  const I18N = {
    zh: {
      "a11y.skip": "跳至正文",
      "nav.features": "特性",
      "nav.workflow": "工作流",
      "nav.arch": "架构",
      "nav.quickstart": "快速开始",
      "nav.pricing": "获取",
      "nav.cta": "App Store 下载",
      "hero.eyebrow": "Axon P2P Mesh · libghostty macOS · iOS 已上架 App Store",
      "hero.title": "多机 Coding Agent，从桌面到口袋的原生指挥台",
      "hero.sub": "在一个原生工作台中统一管理多台机器上的 Claude Code、Codex、AGY、Pi 与终端会话。纯自托管 P2P 直连，<strong>Axon 与 macOS 端永久免费，iOS 端现已上架 App Store</strong>。",
      "hero.cta.ios": "前往 App Store 下载 iOS",
      "hero.cta.mac": "免费下载 macOS 版",
      "hero.cta.axon": "Axon 开源仓库",
      "mock.filter.all": "全部",
      "mock.filter.wait": "等待",
      "mock.filter.run": "运行",
      "mock.claude.sub": "待审批 · deploy.sh --env prod",
      "mock.claude.sub.run": "运行中 · cargo test --workspace",
      "mock.claude.sub.done": "已完成 · 2/2 healthy",
      "mock.state.wait": "审批",
      "mock.state.run": "运行",
      "mock.state.done": "完成",
      "mock.agy.sub": "运行中 · swift test",
      "mock.codex.sub": "已完成 · 42 tests passed",
      "mock.worker.sub": "无头 Worker · stream-json",
      "demo.s0": "1. 实时执行",
      "demo.s1": "2. 触发审批",
      "demo.s2": "3. iPhone 批准",
      "demo.s3": "4. 同步完成",
      "phone.cap.running": "实机截图 · 正在执行测试",
      "phone.cap.pending": "实机截图 · 点击屏幕 Allow / Deny",
      "phone.cap.approved": "已远程批准 · 滚动部署中",
      "phone.cap.denied": "已远程拒绝执行",
      "phone.cap.done": "实机截图 · 双向同步完成",
      "phone.reset": "重播",
      "phone.feed1": "mac-mini · codex：单测全绿 (42/42)",
      "phone.feed2": "mac-mini · agy：正在更新 Sidebar",
      "phone.voice": "按住说话 · Gemini Live 实时语音",
      "m1.label": "自托管零云中转",
      "m1.note": "Tailscale / 局域网直连",
      "m2.label": "Rust Axon 常驻内存",
      "m2.note": "单二进制 · 零单点 P2P",
      "m3.label": "内置 Ghostty 主题",
      "m3.note": "12 套精选 + 独立浅深配对",
      "m4.val": "免费 / 上架",
      "m4.label": "macOS 与 Axon 永久免费",
      "m4.note": "iOS 端已上架 App Store",
      "media.eyebrow": "SYNC DEMO",
      "media.title": "Mac ⇄ iPhone 实时消息同步演示",
      "media.sub": "可以直接保存下方高清 GIF 动图或 MP4 视频，拿去发 X / V2EX / 即刻 / GitHub README。",
      "media.meta": "1280×720 · 15 fps · 10 秒无缝循环（真实 iOS App + macOS 实景渲染）",
      "media.dl.gif": "下载 GIF 动图",
      "media.dl.mp4": "下载 MP4 视频",
      "wf.eyebrow": "WORKFLOW",
      "wf.title": "工位上全力输出，离开桌也能掌控全局",
      "wf.sub": "三端协同围绕同一个 Axon Mesh：桌面看全貌、手机处理审批与追问、无头 Worker 并发跑后台。",
      "wf.tab.desktop": "桌面主力 · macOS",
      "wf.tab.mobile": "离开工位 · iOS",
      "wf.tab.headless": "后台自治 · Axon Worker",
      "feat.eyebrow": "FEATURES",
      "feat.title": "为高频多 Agent 开发者打磨的每一处细节",
      "feat.sub": "没有臃肿浏览器壳，全原生 SwiftUI / AppKit + libghostty + Rust。",
      "f1.title": "libghostty GPU 渲染与跨机并排分屏",
      "f1.desc": "丝滑渲染原生标签页、左右/上下分屏与跨主机/跨后端并排分屏。按 ⌥Space 可在任何应用上滑出与主窗口等宽的临时终端。",
      "f2.title": "4 档状态与审批强穿透",
      "f2.desc": "待确认 / 未读 / 运行 / 空闲一目了然。即使子 Agent 被折叠，只要进入 waiting 状态也会强制穿透进红点提醒与系统通知。",
      "f3.title": "子 Agent 折叠与派单关系画板",
      "f3.desc": "派生子 Agent 与无头 Worker 自动归组在父行下方，虚线绘制跨机派单链路，一键跳入目标会话或查看步骤流水。",
      "f4.title": "跨节点全局搜索与历史续聊",
      "f4.desc": "同时检索所有主机的实时屏幕、元数据与各家原生 JSONL 对话历史，找到旧会话即可一键续聊或切换持久化。",
      "f5.title": "iOS 原生灵动岛、语音与 Diff",
      "f5.desc": "锁屏实时追踪运行数与审批提醒，支持实时语音听写与 Gemini Live 语音对话、双向图片传输、代码 Diff 与完整终端视图。",
      "f6.title": "纯自托管隐私边界 · 零第三方云中转",
      "f6.desc": "所有控制面与终端流只在你自己的机器间通过 HTTPS / WSS / QUIC + HMAC 传输，可搭配 Tailscale 组网。不存你的源代码，不上传对话内容，也不劫持 OAuth 凭据——全程运行未修改的官方 CLI。",
      "arch.eyebrow": "ARCHITECTURE",
      "arch.title": "去中心化对等 Mesh，重启也不中断 Agent",
      "arch.sub": "没有中心 Hub 单点，谁运行会话谁就是真相源；任意节点离线，其余机器照常直连。",
      "arch.mesh.label": "Axon P2P Mesh · Tailscale QUIC / WSS + HMAC · 零中心单点",
      "arch.b1": "跨机派单 dispatch",
      "arch.b2": "无头 Worker w-*",
      "arch.b3": "全局搜索 grep",
      "arch.b4": "历史续聊 history",
      "arch.b5": "重启不断线 axon-shim",
      "arch.c1": "libghostty 原生桌面工作台 · 免费",
      "arch.c2": "随身审批 / 语音 / 灵动岛 · App Store",
      "arch.p1.t": "无中心单点",
      "arch.p1.d": "每台机器运行完全对等的 Rust daemon，任意一台离线都不影响其他节点互访与派单。",
      "arch.p2.t": "daemon 重启不断线",
      "arch.p2.d": "每个 PTY pane 由独立极薄的 axon-shim 保活，升级或重启主进程绝不打断正在跑的 Agent。",
      "arch.p3.t": "与现有 tmux 隔离",
      "arch.p3.d": "严格只托管 Axon 自己创建的会话，绝不篡改或接管你在 tmux 里手动维护的窗口。",
      "qs.eyebrow": "QUICK START",
      "qs.title": "三分钟搭好你的跨机工作台",
      "qs.sub": "零复杂数据库部署，单二进制自举，扫个码就能连上 iPhone。",
      "qs.tab.axon": "1. 安装 Axon",
      "qs.tab.mac": "2. 安装 macOS 端",
      "qs.tab.ios": "3. 配对 iOS 端",
      "qs.copy": "复制",
      "qs.copied": "已复制",
      "price.eyebrow": "EDITIONS",
      "price.title": "桌面与底座永久免费，移动端随时伴你出发",
      "price.sub": "先在 Mac 上免费用起来，需要离开工位随身掌控时，再打开 iPhone。",
      "p1.tier": "Axon 后端引擎",
      "p1.price": "开源免费",
      "p1.desc": "部署在你的 Linux / macOS / 树莓派 / WSL2 上的去中心化守护进程。",
      "p1.l1": "零单点 P2P Mesh（HTTPS / WSS / QUIC）",
      "p1.l2": "axon-shim 独立 PTY 保活，升级不中断",
      "p1.l3": "跨机派单总线与无头 Worker",
      "p1.l4": "空载仅约 3–6 MB 内存占用",
      "p1.cta": "查看 Axon GitHub",
      "p2.tier": "Nekox for macOS",
      "p2.price": "永久免费",
      "p2.desc": "基于 libghostty 的原生桌面多主机终端与 Agent 工作台。",
      "p2.l1": "GPU 加速终端与跨机并排分屏",
      "p2.l2": "4 档状态筛选与派单关系画板 (⌘G)",
      "p2.l3": "全局 ⌥Space 滑出临时终端 & 复制模式",
      "p2.l4": "485+ 主题与中文输入法免疫快捷键",
      "p2.cta": "下载 macOS DMG",
      "p3.badge": "已上架 App Store",
      "p3.tier": "Nekox for iOS",
      "p3.price": "App Store",
      "p3.desc": "离开工位时的随身指挥台：推送、审批、语音、看图与完整终端一应俱全。",
      "p3.l1": "灵动岛 Live Activity 实时进度",
      "p3.l2": "远程审批确认与即时通知直达",
      "p3.l3": "语音听写与 Gemini Live 实时对话",
      "p3.l4": "双向图片、代码 Diff 与扫码配对",
      "p3.cta": "前往 App Store 下载",
      "faq.title": "常见问题",
      "faq.q1": "代码和对话会经过第三方云服务器吗？",
      "faq.a1": "不会。Axon 部署在你自己的机器上，macOS 和 iOS 客户端通过局域网或你的私有 Tailscale 网络直接连接 daemon，全程无第三方云中转。",
      "faq.q2": "支持哪些 Coding Agent 和系统？",
      "faq.a2": "自动识别 Claude Code、Codex、AGY、Pi、OpenCode 与普通 Shell。Axon 支持 macOS、Linux（Fedora / Debian / Ubuntu / 树莓派）以及 WSL2。",
      "faq.q3": "必须有公网 IP 或自己买云服务器吗？",
      "faq.a3": "不需要。推荐配合免费的 Tailscale 组网，Mac、Linux 开发机和 iPhone 之间即可加密直连。",
      "faq.q4": "macOS 端和 iOS 端怎么收费？",
      "faq.a4": "Axon 开源底座与 Nekox for macOS 桌面工作台均免费提供；Nekox for iOS 已上架 App Store，具体价格与订阅/解锁项以 App Store 页面为准。",
      "footer.tag": "原生 macOS / iOS 工作台 + 开源 Rust Axon Mesh。",
      "footer.releases": "Releases"
    },
    en: {
      "a11y.skip": "Skip to content",
      "nav.features": "Features",
      "nav.workflow": "Workflow",
      "nav.arch": "Architecture",
      "nav.quickstart": "Quick Start",
      "nav.pricing": "Get Nekox",
      "nav.cta": "App Store",
      "hero.eyebrow": "Axon P2P Mesh · libghostty macOS · iOS Live on App Store",
      "hero.title": "One native workbench for all your coding agents — from Mac to iPhone",
      "hero.sub": "Orchestrate Claude Code, Codex, AGY, Pi, and shells across machines over your own P2P mesh. <strong>Axon and macOS are free forever. iOS is now live on the App Store.</strong>",
      "hero.cta.ios": "Download iOS on App Store",
      "hero.cta.mac": "Download macOS Free",
      "hero.cta.axon": "Axon on GitHub",
      "mock.filter.all": "All",
      "mock.filter.wait": "Wait",
      "mock.filter.run": "Run",
      "mock.claude.sub": "Approval · deploy.sh --env prod",
      "mock.claude.sub.run": "Running · cargo test --workspace",
      "mock.claude.sub.done": "Done · 2/2 healthy",
      "mock.state.wait": "Wait",
      "mock.state.run": "Run",
      "mock.state.done": "Done",
      "mock.agy.sub": "Running · swift test",
      "mock.codex.sub": "Done · 42 tests passed",
      "mock.worker.sub": "Headless worker · stream-json",
      "demo.s0": "1. Live Run",
      "demo.s1": "2. Approval",
      "demo.s2": "3. iPhone Tap",
      "demo.s3": "4. Synced",
      "phone.cap.running": "Real app · running tests",
      "phone.cap.pending": "Real app · tap Allow / Deny",
      "phone.cap.approved": "Approved remotely · rolling out",
      "phone.cap.denied": "Denied remotely",
      "phone.cap.done": "Real app · synced both ways",
      "phone.reset": "Reset",
      "phone.feed1": "mac-mini · codex: 42/42 tests green",
      "phone.feed2": "mac-mini · agy: updating Sidebar",
      "phone.voice": "Hold to speak · Gemini Live voice",
      "m1.label": "Self-hosted, zero relay",
      "m1.note": "Tailscale / LAN direct",
      "m2.label": "Rust Axon idle RSS",
      "m2.note": "Single binary · P2P mesh",
      "m3.label": "Built-in Ghostty themes",
      "m3.note": "12 curated + light/dark pairs",
      "m4.val": "Free / Live",
      "m4.label": "macOS & Axon free forever",
      "m4.note": "iOS live on App Store",
      "media.eyebrow": "SYNC DEMO",
      "media.title": "Mac ⇄ iPhone Real-Time Sync Demo",
      "media.sub": "Download the crisp GIF or MP4 loop below for X, Reddit, Hacker News, or your GitHub README.",
      "media.meta": "1280×720 · 15 fps · 10s seamless loop (Real iOS App + macOS)",
      "media.dl.gif": "Download GIF",
      "media.dl.mp4": "Download MP4",
      "wf.eyebrow": "WORKFLOW",
      "wf.title": "Full velocity at your desk, total clarity on the move",
      "wf.sub": "Three surfaces sharing one Axon Mesh: native Mac workbench, pocket approvals on iPhone, and headless background workers.",
      "wf.tab.desktop": "At Desk · macOS",
      "wf.tab.mobile": "Away · iOS",
      "wf.tab.headless": "Autonomous · Axon Worker",
      "feat.eyebrow": "FEATURES",
      "feat.title": "Crafted for multi-agent developers",
      "feat.sub": "Zero Electron bloat. Native SwiftUI / AppKit + libghostty + Rust.",
      "f1.title": "libghostty GPU Terminal & Cross-Host Splits",
      "f1.desc": "Hardware-accelerated tabs, horizontal/vertical splits, and side-by-side panes across different machines. Press Option+Space anywhere for a drop-down terminal.",
      "f2.title": "4-State Triage & Forced Approval Alerts",
      "f2.desc": "Filter Waiting, Unread, Running, and Idle instantly. Even folded child agents break through red alerts the moment they need approval.",
      "f3.title": "Child Agents & Dispatch Graph",
      "f3.desc": "Spawned sub-agents and headless workers nest neatly under their lead. Open the glass dispatch graph to trace cross-host handoffs and step logs.",
      "f4.title": "Cluster Search & Session Resume",
      "f4.desc": "Search live screens, metadata, and native JSONL conversation history across every node, then resume or persist important agents in one keystroke.",
      "f5.title": "Native iOS Island, Voice & Diffs",
      "f5.desc": "Track running agents on the Lock Screen, talk hands-free with dictation or Gemini Live, approve commands, inspect diffs, and send images both ways.",
      "f6.title": "Private Self-Hosted Security",
      "f6.desc": "Control plane and terminal bytes flow directly between your machines over HTTPS / WSS / QUIC + HMAC via Tailscale. No cloud code storage, no OAuth scraping — only unmodified official CLIs.",
      "arch.eyebrow": "ARCHITECTURE",
      "arch.title": "Peer-to-peer mesh that survives restarts",
      "arch.sub": "No central hub SPOF. Every node owns the sessions it runs; if one machine sleeps, the rest keep working directly.",
      "arch.mesh.label": "Axon P2P Mesh · Tailscale QUIC / WSS + HMAC · Zero SPOF",
      "arch.b1": "Cross-host dispatch",
      "arch.b2": "Headless workers w-*",
      "arch.b3": "Cluster grep",
      "arch.b4": "History resume",
      "arch.b5": "Zero-drop axon-shim",
      "arch.c1": "libghostty desktop workbench · Free",
      "arch.c2": "Pocket approvals / voice / Island · App Store",
      "arch.p1.t": "No central SPOF",
      "arch.p1.d": "Every machine runs an equal Rust daemon. Any offline node never blocks peer discovery or dispatch between the rest.",
      "arch.p2.t": "Zero-drop daemon upgrades",
      "arch.p2.d": "Each PTY pane stays alive inside a tiny axon-shim process, so restarting or upgrading the daemon never interrupts running agents.",
      "arch.p3.t": "Isolated from your tmux",
      "arch.p3.d": "Axon only manages the sessions it creates and never takes over or mutates your personal tmux windows.",
      "qs.eyebrow": "QUICK START",
      "qs.title": "Up and running in three minutes",
      "qs.sub": "No database cluster to babysit. Single binary setup and QR pairing to your iPhone.",
      "qs.tab.axon": "1. Install Axon",
      "qs.tab.mac": "2. Install macOS App",
      "qs.tab.ios": "3. Pair iOS App",
      "qs.copy": "Copy",
      "qs.copied": "Copied",
      "price.eyebrow": "EDITIONS",
      "price.title": "Free desktop & daemon, pocket control when you step away",
      "price.sub": "Start free on your Mac and Linux hosts, then pair your iPhone from the App Store.",
      "p1.tier": "Axon Mesh Engine",
      "p1.price": "Open Source",
      "p1.desc": "Decentralized Rust daemon running on Linux, macOS, Raspberry Pi, and WSL2.",
      "p1.l1": "Zero-SPOF P2P mesh (HTTPS / WSS / QUIC)",
      "p1.l2": "Independent axon-shim PTY persistence",
      "p1.l3": "Cross-host dispatch & headless workers",
      "p1.l4": "~3–6 MB idle RSS footprint",
      "p1.cta": "View Axon on GitHub",
      "p2.tier": "Nekox for macOS",
      "p2.price": "Free Forever",
      "p2.desc": "Native libghostty desktop workbench for multi-host coding agents.",
      "p2.l1": "GPU terminal & cross-host side-by-side splits",
      "p2.l2": "4-state triage & dispatch graph (⌘G)",
      "p2.l3": "Global ⌥Space scratchpad & copy mode",
      "p2.l4": "485+ themes & IME-proof shortcuts",
      "p2.cta": "Download macOS DMG",
      "p3.badge": "Live on App Store",
      "p3.tier": "Nekox for iOS",
      "p3.price": "App Store",
      "p3.desc": "Your pocket command center for approvals, voice, media, diffs, and live terminals.",
      "p3.l1": "Dynamic Island Live Activity status",
      "p3.l2": "Instant approval prompts & push alerts",
      "p3.l3": "Dictation & Gemini Live voice mode",
      "p3.l4": "Two-way images, diffs & QR pairing",
      "p3.cta": "Get on App Store",
      "faq.title": "FAQ",
      "faq.q1": "Do my code or chats pass through a third-party cloud?",
      "faq.a1": "No. Axon runs on your own machines, and both macOS and iOS apps connect directly over LAN or your private Tailscale network.",
      "faq.q2": "Which coding agents and OSes are supported?",
      "faq.a2": "Automatic detection for Claude Code, Codex, AGY, Pi, OpenCode, and shells. Axon supports macOS, Linux (Fedora / Debian / Ubuntu / Raspberry Pi), and WSL2.",
      "faq.q3": "Do I need a public IP or relay server?",
      "faq.a3": "No. Pair with free Tailscale to connect your Mac, dev servers, and iPhone directly with end-to-end encryption.",
      "faq.q4": "How are macOS and iOS priced?",
      "faq.a4": "Axon (MIT) and Nekox for macOS are free. Nekox for iOS is available on the App Store; see the App Store listing for current pricing.",
      "footer.tag": "Native macOS / iOS workbench + open-source Rust Axon mesh.",
      "footer.releases": "Releases"
    }
  };

  // Hero story lines per stage (when viewing claude row)
  const STORY_LINES = {
    zh: [
      [
        { cls: "t-cmd", text: "> 跑一下测试，通过后把 api-server 部署到 production-eu" },
        { cls: "t-muted", text: "" },
        { cls: "t-info", text: "● Read internal/deploy/prod.toml" },
        { cls: "t-info", text: "● Bash(cargo test --workspace)" },
        { cls: "t-ok", text: "✓ test result: ok. 142 passed; 0 failed (3.84s)" },
        { cls: "t-ok", text: "✓ image api-server:v2.4.1 ready → eu-central" }
      ],
      [
        { cls: "t-warn", text: "? Allow Bash(./scripts/deploy.sh --env prod --cluster eu-central)?" },
        { cls: "t-muted", text: "  [y] Allow once   [n] Deny   (synced to Nekox iOS)" }
      ],
      [
        { cls: "t-info", text: "▸ 收到来自 iPhone (Tailscale) 的远程批准: Allow" },
        { cls: "t-muted", text: "  [1/2] pod api-server-v2.4.1-eu0 Ready" }
      ],
      [
        { cls: "t-ok", text: "✓ [2/2] eu-central 切流完成 (p99=18ms)" },
        { cls: "t-ok", text: "✓ [DONE] canary 错误率 0.00%，已双向同步至 iOS" }
      ]
    ],
    en: [
      [
        { cls: "t-cmd", text: "> Run tests, then roll out api-server to production-eu" },
        { cls: "t-muted", text: "" },
        { cls: "t-info", text: "● Read internal/deploy/prod.toml" },
        { cls: "t-info", text: "● Bash(cargo test --workspace)" },
        { cls: "t-ok", text: "✓ test result: ok. 142 passed; 0 failed (3.84s)" },
        { cls: "t-ok", text: "✓ image api-server:v2.4.1 ready → eu-central" }
      ],
      [
        { cls: "t-warn", text: "? Allow Bash(./scripts/deploy.sh --env prod --cluster eu-central)?" },
        { cls: "t-muted", text: "  [y] Allow once   [n] Deny   (synced to Nekox iOS)" }
      ],
      [
        { cls: "t-info", text: "▸ Remote approval received from iPhone (Tailscale): Allow" },
        { cls: "t-muted", text: "  [1/2] pod api-server-v2.4.1-eu0 Ready" }
      ],
      [
        { cls: "t-ok", text: "✓ [2/2] eu-central rollout complete (p99=18ms)" },
        { cls: "t-ok", text: "✓ [DONE] canary error rate 0.00%, synced to iOS" }
      ]
    ]
  };

  const TERM_DATA = {
    agy: {
      tab: "mac-mini:p-0948 · agy",
      backend: "libghostty · native",
      zh: [
        { cls: "t-cmd", text: "> 优化侧边栏子 Agent 折叠交互" },
        { cls: "t-muted", text: "" },
        { cls: "t-info", text: "● Reading Sources/Features/Sidebar/SidebarView.swift" },
        { cls: "t-info", text: "● Editing Sources/Core/AppState.swift" },
        { cls: "t-muted", text: "  - 保留 waiting 状态强制穿透红点提示" },
        { cls: "t-muted", text: "  - 支持 z / c 一键折叠与展开子 Agent" },
        { cls: "t-ok", text: "▸ Running xcodebuild test (arm64)..." }
      ],
      en: [
        { cls: "t-cmd", text: "> Refine sidebar child-agent folding interactions" },
        { cls: "t-muted", text: "" },
        { cls: "t-info", text: "● Reading Sources/Features/Sidebar/SidebarView.swift" },
        { cls: "t-info", text: "● Editing Sources/Core/AppState.swift" },
        { cls: "t-muted", text: "  - Keep waiting state forced through alert badge" },
        { cls: "t-muted", text: "  - Support z / c toggle for nested child agents" },
        { cls: "t-ok", text: "▸ Running xcodebuild test (arm64)..." }
      ]
    },
    codex: {
      tab: "mac-mini:p-46b3 · codex",
      backend: "libghostty · native",
      zh: [
        { cls: "t-cmd", text: "> 补齐跨机配对与 QUIC 回退单元测试" },
        { cls: "t-muted", text: "" },
        { cls: "t-ok", text: "✓ 新增 8 条边界用例，覆盖证书校验与断流重连" },
        { cls: "t-ok", text: "✓ Test Suite 'AxonIntegrationTests' passed" },
        { cls: "t-muted", text: "  Executed 42 tests, 0 failures in 1.84s" },
        { cls: "t-ok", text: "[DONE] 按 Space 直接标为已读并留在当前窗口" }
      ],
      en: [
        { cls: "t-cmd", text: "> Add unit tests for QR pairing and QUIC fallback" },
        { cls: "t-muted", text: "" },
        { cls: "t-ok", text: "✓ Added 8 edge cases for TLS pinning & reconnects" },
        { cls: "t-ok", text: "✓ Test Suite 'AxonIntegrationTests' passed" },
        { cls: "t-muted", text: "  Executed 42 tests, 0 failures in 1.84s" },
        { cls: "t-ok", text: "[DONE] Press Space to mark read without stealing focus" }
      ]
    },
    worker: {
      tab: "fedora-dev:w-8f2a · headless",
      backend: "stream-json · bypass",
      zh: [
        { cls: "t-muted", text: "# axon peek w-8f2a (压缩步骤流水，无原始 JSON 噪音)" },
        { cls: "t-muted", text: "" },
        { cls: "t-info", text: "[09:12:04] Read crates/axon-mesh/src/headless.rs" },
        { cls: "t-info", text: "[09:12:11] Edit crates/axon-mesh/src/headless/text.rs" },
        { cls: "t-ok", text: "[09:12:28] Bash: cargo test -p axon-mesh → 64 passed" },
        { cls: "t-ok", text: "[09:12:35] DONE: 已写入 channel ## Report 并通知 Lead" }
      ],
      en: [
        { cls: "t-muted", text: "# axon peek w-8f2a (compact step log, zero raw JSON)" },
        { cls: "t-muted", text: "" },
        { cls: "t-info", text: "[09:12:04] Read crates/axon-mesh/src/headless.rs" },
        { cls: "t-info", text: "[09:12:11] Edit crates/axon-mesh/src/headless/text.rs" },
        { cls: "t-ok", text: "[09:12:28] Bash: cargo test -p axon-mesh → 64 passed" },
        { cls: "t-ok", text: "[09:12:35] DONE: Report appended & lead notified" }
      ]
    }
  };

  const WF_DATA = {
    desktop: {
      zh: {
        title: "一个原生毛玻璃窗口，统管所有机器上的终端与 Agent",
        desc: "用 libghostty 直接 GPU 渲染，告别多窗口切换和 tmux 嵌套。键盘流对中文输入法完全免疫，单手就能飞快巡检所有任务。",
        items: [
          "跨主机 / 跨后端并排分屏（⌃⌥P 拉入，⌃⌥B 移出）",
          "⌥Space 在任意应用上方滑出临时终端",
          "Space 一键标已读，Tab 跳到下一个待确认或未读项",
          "⌘G 打开派单关系画板，实线看父子、虚线看跨机派单"
        ],
        scenes: [
          { id: "split", label: "⌃⌥P 跨机分屏" },
          { id: "graph", label: "⌘G 派单画板" },
          { id: "drop", label: "⌥Space 临时终端" }
        ]
      },
      en: {
        title: "One native glass window for every machine and agent",
        desc: "GPU-rendered with libghostty. No juggling ten terminal windows or nested tmux panes — keyboard shortcuts even work seamlessly with CJK IME active.",
        items: [
          "Side-by-side splits across hosts & backends (⌃⌥P / ⌃⌥B)",
          "Press ⌥Space anywhere for a drop-down scratchpad terminal",
          "Mark read with Space; jump to the next alert with Tab",
          "Open the glass dispatch graph (⌘G) to trace handoffs"
        ],
        scenes: [
          { id: "split", label: "⌃⌥P Cross-Host Split" },
          { id: "graph", label: "⌘G Dispatch Graph" },
          { id: "drop", label: "⌥Space Scratchpad" }
        ]
      }
    },
    mobile: {
      zh: {
        title: "吃饭、通勤、离席时，口袋里的 iPhone 就是随身指挥台",
        desc: "Agent 需要批准命令或跑完一轮任务，第一时间推送到锁屏与灵动岛。点一下批准，或者按住说话直接发下一条指令。",
        items: [
          "灵动岛 Live Activity 实时显示运行数与待审批状态",
          "远程一键允许 / 拒绝命令，无需掏出笔记本",
          "支持语音听写与 Gemini Live 实时语音对话",
          "双向发图片、查看代码 Diff 与完整终端镜像"
        ],
        scenes: [
          { id: "voice", label: "Gemini Live 语音" },
          { id: "diff", label: "移动端 Diff 审阅" }
        ]
      },
      en: {
        title: "Your iPhone becomes a pocket command deck whenever you step away",
        desc: "When an agent needs command approval or finishes a turn, alerts hit your Lock Screen and Dynamic Island immediately. Approve in one tap or speak the next instruction.",
        items: [
          "Dynamic Island Live Activity for live counts & alerts",
          "Approve or deny commands remotely without opening your Mac",
          "Voice dictation and Gemini Live real-time conversation",
          "Two-way images, code diffs, and full terminal mirror"
        ],
        scenes: [
          { id: "voice", label: "Gemini Live Voice" },
          { id: "diff", label: "Mobile Diff Review" }
        ]
      }
    },
    headless: {
      zh: {
        title: "并发跑后台子任务：直接调原版 CLI 的结构化 JSON 流",
        desc: "不需要第三方 OAuth wrapper，直接驱动原版 claude / codex / agy / pi。一轮一个进程，Axon 接管完成判定、Report 回写与多账号隔离。",
        items: [
          "支持 [worker_profiles.*] 多账号隔离，绝不串号",
          "收到结束事件精准收口，告别静默超时猜测",
          "daemon 重启自动认回运行中的轮次",
          "axon peek 查看干净步骤流水，追问自动 --resume"
        ],
        scenes: [
          { id: "pipe0", label: "1. 并发启动" },
          { id: "pipe1", label: "2. 提问 & --resume" },
          { id: "pipe2", label: "3. 全部收口" }
        ]
      },
      en: {
        title: "Run autonomous background tasks via official CLI JSON streams",
        desc: "No risky third-party OAuth wrappers. Axon drives unmodified claude / codex / agy / pi directly, owning completion tracking, Report writes, and multi-account isolation.",
        items: [
          "Per-node [worker_profiles.*] isolation with strict validation",
          "Deterministic turn completion — no screen-scraping guesses",
          "Survives daemon restarts without losing in-flight runs",
          "Clean step logs via axon peek and automatic --resume"
        ],
        scenes: [
          { id: "pipe0", label: "1. Parallel Spawn" },
          { id: "pipe1", label: "2. QUESTION & Resume" },
          { id: "pipe2", label: "3. All DONE" }
        ]
      }
    }
  };

  const CODE_SNIPPETS = {
    axon: {
      zh: `# 方式 A：从源码构建安装（macOS / Linux，需 Rust 1.88+）
git clone https://github.com/fingergohappy/axon.git
cd axon
cargo build --release --features quic -p axon-cli
install -m 755 target/release/axon ~/.local/bin/axon

# 安装系统服务并配置 Agent Hooks
axon service install
axon setup

# 更多 .rpm / .deb / musl 预编译包见：
# https://github.com/fingergohappy/axon/releases`,
      en: `# Option A: Build from source (macOS / Linux, Rust 1.88+)
git clone https://github.com/fingergohappy/axon.git
cd axon
cargo build --release --features quic -p axon-cli
install -m 755 target/release/axon ~/.local/bin/axon

# Install user service & agent hooks
axon service install
axon setup

# Prebuilt .rpm / .deb / musl binaries:
# https://github.com/fingergohappy/axon/releases`
    },
    mac: {
      zh: `# 1. 前往 GitHub Releases 下载对应架构 DMG（arm64 / x86_64）
#    https://github.com/fingergohappy/nekox-macos/releases

# 2. 将 Nekox.app 拖入 /Applications（应用程序）

# 3. 首次启动若提示 Gatekeeper 拦截（当前为 Ad-hoc 签名），执行：
xattr -dr com.apple.quarantine /Applications/Nekox.app

# 4. 启动后按 ⌘, 打开设置，自动连接本机 ~/.local/state/axon/axon.sock`,
      en: `# 1. Download the DMG for your Mac (arm64 / x86_64):
#    https://github.com/fingergohappy/nekox-macos/releases

# 2. Drag Nekox.app into /Applications

# 3. If Gatekeeper blocks first launch (ad-hoc signed build), run:
xattr -dr com.apple.quarantine /Applications/Nekox.app

# 4. Press ⌘, for Settings — connects automatically to axon.sock`
    },
    ios: {
      zh: `# 1. 在 iPhone 前往 App Store 下载 Nekox：
#    https://apps.apple.com/app/id6849102298

# 2. 确保 iPhone 与你的 Mac/Linux 处于同一局域网或 Tailscale 网络

# 3. 在终端生成一次性配对二维码（或在 Nekox macOS 设置里直接查看）：
axon pair

# 4. 打开 Nekox iOS 扫码导入，立即开始远程查看、审批与语音指挥`,
      en: `# 1. Install Nekox from the App Store:
#    https://apps.apple.com/app/id6849102298

# 2. Ensure your iPhone shares a LAN or Tailscale network with Axon

# 3. Print a pairing QR code (or view it inside Nekox macOS Settings):
axon pair

# 4. Scan inside Nekox iOS for instant approvals, voice & terminal`
    }
  };

  const prefersReducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  const STEP_MS = 3600;

  let lang = localStorage.getItem("nekox_site_lang") || "zh";
  let theme = localStorage.getItem("nekox_site_theme") || "dark";
  let activeAgent = "claude";
  let activeWf = "desktop";
  let wfSceneIdx = 0;
  let wfTimer = null;
  let activeCode = "axon";

  // Hero Story state
  let storyStep = 1; // initial state matches SSR HTML cleanly before autoplay advances
  let storyPlaying = !prefersReducedMotion;
  let storyTimer = null;
  let manualApproval = null; // null | "approved" | "denied"

  const $ = (sel) => document.querySelector(sel);
  const $$ = (sel) => Array.from(document.querySelectorAll(sel));

  function applyTheme(next) {
    theme = next;
    document.documentElement.setAttribute("data-theme", theme);
    localStorage.setItem("nekox_site_theme", theme);
  }

  function renderLines(container, lines, showCursor) {
    container.innerHTML = "";
    lines.forEach((line, idx) => {
      const div = document.createElement("div");
      div.className = `term-line ${line.cls || ""}`;
      div.textContent = line.text || "\u00a0";
      div.style.animationDelay = `${Math.min(idx * 45, 220)}ms`;
      if (showCursor && idx === lines.length - 1) {
        const cur = document.createElement("span");
        cur.className = "term-cursor";
        div.appendChild(cur);
      }
      container.appendChild(div);
    });
  }

  function updateStoryControls() {
    const toggle = $("#demoPlayToggle");
    toggle.classList.toggle("is-playing", storyPlaying);
    toggle.setAttribute("aria-label", storyPlaying ? (lang === "zh" ? "暂停演示" : "Pause demo") : (lang === "zh" ? "播放演示" : "Play demo"));
    $$(".step-pill").forEach((pill, idx) => {
      pill.classList.remove("active", "running");
      pill.style.setProperty("--step-duration", `${STEP_MS}ms`);
      if (idx === storyStep) {
        // force reflow so progress bar restarts cleanly
        void pill.offsetWidth;
        pill.classList.add("active");
        if (storyPlaying) pill.classList.add("running");
      }
    });
  }

  function renderHeroState() {
    const dict = I18N[lang];
    const rowDot = $("#claudeRowDot");
    const rowSub = $("#claudeRowSub");
    const rowBadge = $("#claudeRowBadge");
    const waitCnt = $("#mockWaitCnt");
    const runCnt = $("#mockRunCnt");
    const iphone = $("#iphoneFrame");
    const imgRun = $("#iosImgRun");
    const imgPending = $("#iosImgPending");
    const imgApproved = $("#iosImgApproved");
    const imgDone = $("#iosImgDone");
    const actions = $("#iosCardActions");
    const capDot = $("#iosCapDot");
    const capText = $("#iosCapText");
    const capWrap = $("#iosCardResult");
    const ripple = $("#approveRipple");
    const allowBtn = $("#approveBtn");

    iphone.classList.remove("pop-alert", "pop-ok");
    rowBadge.classList.remove("badge-run", "badge-done");
    ripple.classList.remove("active");
    allowBtn.classList.remove("is-tapped");
    [imgRun, imgPending, imgApproved, imgDone].forEach((im) => im.classList.remove("active"));

    // Terminal output
    const termTab = $("#mockTermTab");
    const termBackend = $("#mockTermBackend");
    const termScreen = $("#mockTermScreen");

    if (activeAgent === "claude") {
      termTab.textContent = "fedora:p-a1b2 · claude";
      termBackend.textContent = "libghostty · native";
      const collected = [];
      for (let i = 0; i <= storyStep; i++) {
        collected.push(...STORY_LINES[lang][i]);
      }
      renderLines(termScreen, collected, storyStep === 0 || storyStep === 2);
    } else {
      const item = TERM_DATA[activeAgent];
      termTab.textContent = item.tab;
      termBackend.textContent = item.backend;
      renderLines(termScreen, item[lang], activeAgent === "agy");
    }

    // Sidebar Claude row status
    if (manualApproval === "approved") {
      rowDot.style.background = "var(--accent)";
      rowSub.textContent = dict["mock.claude.sub.done"];
      rowBadge.textContent = dict["mock.state.done"];
      rowBadge.classList.add("badge-done");
      waitCnt.textContent = "0"; runCnt.textContent = "1";
    } else if (manualApproval === "denied") {
      rowDot.style.background = "var(--text-muted)";
      rowSub.textContent = dict["phone.cap.denied"];
      rowBadge.textContent = dict["mock.state.run"];
      rowBadge.classList.add("badge-run");
      waitCnt.textContent = "0"; runCnt.textContent = "1";
    } else if (storyStep === 0) {
      rowDot.style.background = "var(--blue)";
      rowSub.textContent = dict["mock.claude.sub.run"];
      rowBadge.textContent = dict["mock.state.run"];
      rowBadge.classList.add("badge-run");
      waitCnt.textContent = "0"; runCnt.textContent = "2";
    } else if (storyStep === 1) {
      rowDot.style.background = "var(--rose)";
      rowSub.textContent = dict["mock.claude.sub"];
      rowBadge.textContent = dict["mock.state.wait"];
      waitCnt.textContent = "1"; runCnt.textContent = "1";
    } else if (storyStep === 2) {
      rowDot.style.background = "var(--blue)";
      rowSub.textContent = dict["mock.claude.sub.run"];
      rowBadge.textContent = dict["mock.state.run"];
      rowBadge.classList.add("badge-run");
      waitCnt.textContent = "0"; runCnt.textContent = "2";
    } else {
      rowDot.style.background = "var(--accent)";
      rowSub.textContent = dict["mock.claude.sub.done"];
      rowBadge.textContent = dict["mock.state.done"];
      rowBadge.classList.add("badge-done");
      waitCnt.textContent = "0"; runCnt.textContent = "1";
    }

    // Real iOS screenshot switcher
    const effective = manualApproval
      ? manualApproval
      : storyStep === 0
        ? "running"
        : storyStep === 1
          ? "pending"
          : storyStep === 2
            ? "approved"
            : "done";

    // Clear any previously appended reset button
    const prevReset = capWrap.querySelector(".reset-link");
    if (prevReset) prevReset.remove();

    if (effective === "running") {
      imgRun.classList.add("active");
      actions.hidden = true;
      capDot.style.background = "#38bdf8";
      capText.textContent = dict["phone.cap.running"];
    } else if (effective === "pending") {
      imgPending.classList.add("active");
      iphone.classList.add("pop-alert");
      actions.hidden = false;
      capDot.style.background = "#fb923c";
      capText.textContent = dict["phone.cap.pending"];
    } else if (effective === "approved") {
      imgApproved.classList.add("active");
      iphone.classList.add("pop-ok");
      actions.hidden = true;
      capDot.style.background = "#22c55e";
      capText.textContent = dict["phone.cap.approved"];
      if (!manualApproval && storyStep === 2 && storyPlaying) {
        imgPending.classList.add("active");
        imgApproved.classList.remove("active");
        actions.hidden = false;
        allowBtn.classList.add("is-tapped");
        void ripple.offsetWidth;
        ripple.classList.add("active");
        setTimeout(() => {
          if (storyStep === 2 && manualApproval === null) {
            imgPending.classList.remove("active");
            imgApproved.classList.add("active");
            actions.hidden = true;
          }
        }, 560);
      }
    } else if (effective === "denied") {
      imgRun.classList.add("active");
      actions.hidden = true;
      capDot.style.background = "#94a3b8";
      capText.textContent = dict["phone.cap.denied"];
    } else {
      imgDone.classList.add("active");
      iphone.classList.add("pop-ok");
      actions.hidden = true;
      capDot.style.background = "#22c55e";
      capText.textContent = dict["phone.cap.done"];
    }

    if (manualApproval) {
      const resetBtn = document.createElement("button");
      resetBtn.type = "button";
      resetBtn.className = "reset-link";
      resetBtn.textContent = dict["phone.reset"];
      resetBtn.addEventListener("click", () => {
        manualApproval = null;
        storyStep = 0;
        storyPlaying = true;
        selectAgentRow("claude");
        renderHeroState();
        startStoryTimer();
      });
      capWrap.appendChild(resetBtn);
    }

    updateStoryControls();
  }

  function selectAgentRow(agentKey) {
    activeAgent = agentKey;
    $$(".agent-row").forEach((el) => {
      const match = el.getAttribute("data-agent") === agentKey;
      el.classList.toggle("active", match);
      el.setAttribute("aria-selected", String(match));
    });
  }

  function stopStoryTimer() {
    if (storyTimer) {
      clearInterval(storyTimer);
      storyTimer = null;
    }
  }

  function startStoryTimer() {
    stopStoryTimer();
    if (!storyPlaying) return;
    storyTimer = setInterval(() => {
      if (document.hidden) return;
      manualApproval = null;
      selectAgentRow("claude");
      storyStep = (storyStep + 1) % 4;
      renderHeroState();
    }, STEP_MS);
  }

  // Workflow Vignette Renderer
  function buildWfStageHTML(tab, sceneId) {
    if (tab === "desktop") {
      if (sceneId === "split") {
        return `<div class="mini-split scene-enter">
          <div class="mini-pane focused">
            <div class="mini-pane-head"><span>mac-mini · agy</span><span>local</span></div>
            <div class="mini-pane-body"><span style="color:#7dd3fc">● Edit SidebarView.swift</span>\n  + child folding (z/c)\n  + waiting badge alert\n<span style="color:#4ade80">✓ build succeeded (3.1s)</span></div>
          </div>
          <div class="mini-pane">
            <div class="mini-pane-head"><span>fedora-dev · claude</span><span>QUIC 8ms</span></div>
            <div class="mini-pane-body"><span style="color:#fda4af">? approval pending</span>\n  cargo test --workspace\n<span style="color:#4ade80">✓ 731 passed, 0 failed</span>\n<span class="term-cursor"></span></div>
          </div>
        </div>`;
      }
      if (sceneId === "graph") {
        return `<div class="mini-graph-wrap scene-enter">
          <svg class="mini-graph-svg" viewBox="0 0 460 185" role="img" aria-label="Dispatch graph animation">
            <path d="M 110 92 L 230 42" stroke="#38bdf8" stroke-width="2" fill="none" />
            <path d="M 110 92 L 230 142" stroke="#38bdf8" stroke-width="2" fill="none" />
            <path class="dash-beam" d="M 295 42 L 365 92" stroke="#22c55e" stroke-width="2.2" fill="none" />
            <path class="dash-beam" d="M 295 142 L 365 92" stroke="#fbbf24" stroke-width="2.2" fill="none" />
            <rect x="18" y="66" width="110" height="52" rx="10" fill="#111b31" stroke="#38bdf8" stroke-width="1.6"/>
            <text x="73" y="88" text-anchor="middle" fill="#f8fafc" font-family="JetBrains Mono, monospace" font-size="11" font-weight="700">Lead · mini</text>
            <text x="73" y="106" text-anchor="middle" fill="#7dd3fc" font-family="JetBrains Mono, monospace" font-size="9">claude (clt)</text>

            <rect x="200" y="16" width="124" height="50" rx="10" fill="#111b31" stroke="#22c55e" stroke-width="1.5"/>
            <text x="262" y="38" text-anchor="middle" fill="#f8fafc" font-family="JetBrains Mono, monospace" font-size="11" font-weight="700">w-8f2a</text>
            <text x="262" y="54" text-anchor="middle" fill="#4ade80" font-family="JetBrains Mono, monospace" font-size="9">DONE · review</text>

            <rect x="200" y="118" width="124" height="50" rx="10" fill="#111b31" stroke="#fbbf24" stroke-width="1.5" stroke-dasharray="4 3"/>
            <text x="262" y="140" text-anchor="middle" fill="#f8fafc" font-family="JetBrains Mono, monospace" font-size="11" font-weight="700">w-3b91</text>
            <text x="262" y="156" text-anchor="middle" fill="#fcd34d" font-family="JetBrains Mono, monospace" font-size="9">codex · tests</text>

            <rect x="352" y="66" width="96" height="52" rx="10" fill="#0d1a2e" stroke="#64748b" stroke-width="1.4"/>
            <text x="400" y="88" text-anchor="middle" fill="#f8fafc" font-family="JetBrains Mono, monospace" font-size="10" font-weight="700">channel.md</text>
            <text x="400" y="105" text-anchor="middle" fill="#94a3b8" font-family="JetBrains Mono, monospace" font-size="9">## Report</text>
          </svg>
        </div>`;
      }
      return `<div class="mini-desktop-bg scene-enter">
        <div class="mini-menubar"><span>Nekox · Browser · Xcode</span><span>⌥Space</span></div>
        <div class="mini-scratchpad">
          <div style="color:#4ade80;font-weight:700">$ axon peek w-8f2a</div>
          <div style="color:#cbd5e1">[09:12:11] Edit headless/text.rs</div>
          <div style="color:#7dd3fc">[09:12:28] cargo test → 64 passed</div>
          <div style="color:#4ade80">[09:12:35] DONE · Report synced<span class="term-cursor"></span></div>
        </div>
      </div>`;
    }

    if (tab === "mobile") {
      if (sceneId === "voice") {
        const bars = [0, 120, 260, 80, 340, 190, 420, 110, 300, 150, 240, 60]
          .map((d) => `<span style="animation-delay:${d}ms"></span>`).join("");
        const promptText = lang === "zh"
          ? "「帮我把 fedora 上的 tests 跑一遍，全绿的话直接 push 到 feature 分支」"
          : "“Run the test suite on fedora and push to the feature branch if everything passes.”";
        return `<div class="voice-card scene-enter">
          <div class="voice-wave-box">
            <span style="font-family:var(--font-mono);font-size:.76rem;color:#7dd3fc;font-weight:700">Gemini Live</span>
            <div class="voice-wave" aria-hidden="true">${bars}</div>
            <span style="font-family:var(--font-mono);font-size:.7rem;color:#94a3b8">Tailscale</span>
          </div>
          <div class="voice-bubble">${promptText}</div>
          <div style="font-family:var(--font-mono);font-size:.74rem;color:#4ade80">▸ ${lang === "zh" ? "已投递至 fedora-dev:p-6d77 · 正在执行 cargo test" : "Dispatched to fedora-dev:p-6d77 · running cargo test"}</div>
        </div>`;
      }
      return `<div class="diff-preview scene-enter">
        <div class="diff-head">crates/axon-mux/src/shim/terminal.rs  (+4 / -2)</div>
        <div class="diff-line diff-ctx">  pub(super) fn snapshot(&amp;self, stream_id: u32) -&gt; TermFrame {</div>
        <div class="diff-line diff-del">-     paint(&amp;mut raw_bytes, screen);</div>
        <div class="diff-line diff-add">+     replay_scrollback(&amp;mut raw_bytes, screen, 1_048_576);</div>
        <div class="diff-line diff-add">+     raw_bytes.extend_from_slice(b"\\x1b[3J");</div>
        <div class="diff-line diff-add">+     paint(&amp;mut raw_bytes, screen);</div>
        <div class="diff-line diff-ctx">  }</div>
      </div>`;
    }

    // headless pipeline 3 steps
    const phase = sceneId === "pipe0" ? 0 : sceneId === "pipe1" ? 1 : 2;
    const rows = [
      {
        name: "w-8f2a · claude (clt)",
        pct: phase === 0 ? 48 : phase === 1 ? 82 : 100,
        status: phase === 2 ? ["ws-done", "DONE"] : ["ws-run", "RUNNING"],
        bar: phase === 2 ? "wb-done" : "wb-run",
        step: phase === 0 ? "Read crates/axon-dispatch/src/dispatch.rs" : phase === 1 ? "Edit markdown.rs · Report dedupe" : "DONE · ## Report written"
      },
      {
        name: "w-3b91 · agy",
        pct: phase === 0 ? 35 : phase === 1 ? 58 : 100,
        status: phase === 1 ? ["ws-q", "QUESTION"] : phase === 2 ? ["ws-done", "DONE"] : ["ws-run", "RUNNING"],
        bar: phase === 1 ? "wb-q" : phase === 2 ? "wb-done" : "wb-run",
        step: phase === 0
          ? "Inspect terminal scrollback"
          : phase === 1
            ? (lang === "zh" ? "QUESTION: 历史上限取 1MB 还是 2MB？ → Lead 答复 --resume" : "QUESTION: 1MB or 2MB cap? → Lead answered --resume")
            : "DONE · Resumed & verified"
      },
      {
        name: "w-c40e · codex",
        pct: phase === 0 ? 60 : 100,
        status: phase === 0 ? ["ws-run", "RUNNING"] : ["ws-done", "DONE"],
        bar: phase === 0 ? "wb-run" : "wb-done",
        step: phase === 0 ? "cargo test -p axon-proto" : "DONE · 118 tests passed"
      }
    ];
    return `<div class="worker-lanes scene-enter">
      ${rows.map((r) => `<div class="worker-lane">
        <div class="worker-lane-top">
          <span style="color:#f8fafc;font-weight:700">${r.name}</span>
          <span class="worker-status ${r.status[0]}">${r.status[1]}</span>
        </div>
        <div class="worker-bar"><span class="${r.bar}" style="width:${r.pct}%"></span></div>
        <div class="worker-step">${r.step}</div>
      </div>`).join("")}
    </div>`;
  }

  function renderWorkflow() {
    const data = WF_DATA[activeWf][lang];
    $("#wfTitle").textContent = data.title;
    $("#wfDesc").textContent = data.desc;
    const list = $("#wfList");
    list.innerHTML = "";
    data.items.forEach((txt) => {
      const li = document.createElement("li");
      li.textContent = txt;
      list.appendChild(li);
    });

    if (wfSceneIdx >= data.scenes.length) wfSceneIdx = 0;
    const bar = $("#wfSceneBar");
    bar.innerHTML = "";
    data.scenes.forEach((sc, idx) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `wf-scene-pill${idx === wfSceneIdx ? " active" : ""}`;
      btn.textContent = sc.label;
      btn.addEventListener("click", () => {
        wfSceneIdx = idx;
        renderWfStageOnly();
        stopWfTimer();
      });
      bar.appendChild(btn);
    });
    renderWfStageOnly();
  }

  function renderWfStageOnly() {
    const data = WF_DATA[activeWf][lang];
    $$("#wfSceneBar .wf-scene-pill").forEach((el, idx) => {
      el.classList.toggle("active", idx === wfSceneIdx);
    });
    $("#wfStage").innerHTML = buildWfStageHTML(activeWf, data.scenes[wfSceneIdx].id);
  }

  function stopWfTimer() {
    if (wfTimer) {
      clearInterval(wfTimer);
      wfTimer = null;
    }
  }

  function startWfTimer() {
    stopWfTimer();
    if (prefersReducedMotion) return;
    wfTimer = setInterval(() => {
      if (document.hidden) return;
      const scenes = WF_DATA[activeWf][lang].scenes;
      wfSceneIdx = (wfSceneIdx + 1) % scenes.length;
      renderWfStageOnly();
    }, 4200);
  }

  function renderCode() {
    $("#codePanel").textContent = CODE_SNIPPETS[activeCode][lang];
  }

  function applyI18n() {
    const dict = I18N[lang];
    document.documentElement.lang = lang === "zh" ? "zh-Hans" : "en";
    document.title = lang === "zh"
      ? "Nekox — 从桌面到口袋的多机 Coding Agent 原生指挥台"
      : "Nekox — Native Multi-Machine Coding Agent Workbench for Mac & iPhone";

    $$("[data-i18n]").forEach((el) => {
      const key = el.getAttribute("data-i18n");
      if (dict[key] !== undefined) {
        if (key === "hero.sub") {
          el.innerHTML = dict[key];
        } else {
          el.textContent = dict[key];
        }
      }
    });

    $("#langToggle").textContent = lang === "zh" ? "EN" : "中文";
    renderHeroState();
    renderWorkflow();
    renderCode();
  }

  // Event bindings
  $("#themeToggle").addEventListener("click", () => {
    applyTheme(theme === "dark" ? "light" : "dark");
  });

  $("#langToggle").addEventListener("click", () => {
    lang = lang === "zh" ? "en" : "zh";
    localStorage.setItem("nekox_site_lang", lang);
    applyI18n();
  });

  const mobileBtn = $("#mobileMenuBtn");
  const mobileNav = $("#mobileNav");
  mobileBtn.addEventListener("click", () => {
    const expanded = mobileBtn.getAttribute("aria-expanded") === "true";
    mobileBtn.setAttribute("aria-expanded", String(!expanded));
    mobileNav.hidden = expanded;
  });
  $$("#mobileNav a").forEach((a) => {
    a.addEventListener("click", () => {
      mobileBtn.setAttribute("aria-expanded", "false");
      mobileNav.hidden = true;
    });
  });

  $$(".agent-row").forEach((btn) => {
    btn.addEventListener("click", () => {
      storyPlaying = false;
      stopStoryTimer();
      selectAgentRow(btn.getAttribute("data-agent"));
      renderHeroState();
    });
  });

  $("#approveBtn").addEventListener("click", () => {
    storyPlaying = false;
    stopStoryTimer();
    manualApproval = "approved";
    selectAgentRow("claude");
    storyStep = 3;
    renderHeroState();
  });

  $("#denyBtn").addEventListener("click", () => {
    storyPlaying = false;
    stopStoryTimer();
    manualApproval = "denied";
    renderHeroState();
  });

  $("#demoPlayToggle").addEventListener("click", () => {
    storyPlaying = !storyPlaying;
    if (storyPlaying) {
      manualApproval = null;
      selectAgentRow("claude");
      startStoryTimer();
    } else {
      stopStoryTimer();
    }
    updateStoryControls();
  });

  $$(".step-pill").forEach((pill) => {
    pill.addEventListener("click", () => {
      manualApproval = null;
      selectAgentRow("claude");
      storyStep = Number(pill.getAttribute("data-step"));
      renderHeroState();
      if (storyPlaying) startStoryTimer();
    });
  });

  $$(".wf-tab").forEach((btn) => {
    btn.addEventListener("click", () => {
      $$(".wf-tab").forEach((el) => {
        el.classList.remove("active");
        el.setAttribute("aria-selected", "false");
      });
      btn.classList.add("active");
      btn.setAttribute("aria-selected", "true");
      activeWf = btn.getAttribute("data-wf");
      wfSceneIdx = 0;
      renderWorkflow();
      startWfTimer();
    });
  });

  $$(".code-tab").forEach((btn) => {
    btn.addEventListener("click", () => {
      $$(".code-tab").forEach((el) => {
        el.classList.remove("active");
        el.setAttribute("aria-selected", "false");
      });
      btn.classList.add("active");
      btn.setAttribute("aria-selected", "true");
      activeCode = btn.getAttribute("data-code");
      renderCode();
    });
  });

  $("#copyCodeBtn").addEventListener("click", async () => {
    const text = CODE_SNIPPETS[activeCode][lang];
    const btn = $("#copyCodeBtn");
    try {
      await navigator.clipboard.writeText(text);
    } catch {
      const ta = document.createElement("textarea");
      ta.value = text;
      ta.style.position = "fixed";
      ta.style.opacity = "0";
      document.body.appendChild(ta);
      ta.select();
      document.execCommand("copy");
      ta.remove();
    }
    btn.textContent = I18N[lang]["qs.copied"];
    setTimeout(() => {
      btn.textContent = I18N[lang]["qs.copy"];
    }, 1500);
  });

  applyTheme(theme);
  applyI18n();
  startStoryTimer();
  startWfTimer();
})();
