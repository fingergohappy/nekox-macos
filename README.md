<div align="center">
  <img src="Resources/AppIconMaster.png" width="96" alt="Nekox icon" />
  <h1>Nekox</h1>
  <p><strong>Vibe, everywhere.</strong></p>
  <p><strong>Native macOS multi-host terminal &amp; coding-agent workbench powered by libghostty and Axon</strong></p>

  <p>
    <a href="https://github.com/fingergohappy/nekox-macos/releases"><img src="https://img.shields.io/github/v/release/fingergohappy/nekox-macos?include_prereleases&style=flat-square" alt="Release" /></a>
    <a href="https://github.com/fingergohappy/axon"><img src="https://img.shields.io/badge/backend-Axon%20(MIT)-22c55e?style=flat-square" alt="Axon Backend" /></a>
    <a href="https://apps.apple.com/app/id6849102298"><img src="https://img.shields.io/badge/iOS-App%20Store-0d96f6?style=flat-square&logo=apple" alt="iOS App Store" /></a>
    <img src="https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple" alt="macOS 14+" />
    <img src="https://img.shields.io/badge/arch-arm64%20%7C%20x86__64-2f81f7?style=flat-square" alt="arm64 | x86_64" />
    <img src="https://img.shields.io/badge/Swift-6.0-f05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6.0" />
  </p>

  <p><strong>English</strong> | <a href="README.zh-CN.md">简体中文</a> · <a href="https://fingergohappy.github.io/nekox-macos/en/">Website</a> · <a href="https://github.com/fingergohappy/axon">Axon Repo</a> · <a href="https://apps.apple.com/app/id6849102298">iOS App Store</a></p>
</div>

---

Nekox is a native macOS workbench for managing multiple coding agents (Claude Code, Codex, AGY, Pi, etc.) and terminals across local and remote machines in one frosted-glass window.

> Looking for the earlier standalone Kitty + tmux TUI version? See [`fingergohappy/nekox`](https://github.com/fingergohappy/nekox).

## Features

- **GPU-Accelerated Terminal & Flexible Splits**: Built on `libghostty` with native tabs, horizontal/vertical splits (`⌃⌥V` / `⌃⌥S`), zoom (`⌃⌥Z`), and client-side docked splits (`⌃⌥P` / `⌃⌥B`) across hosts and backends.
- **Dual-Stack Multi-Host Engine**: Seamlessly manages both **[Axon](https://github.com/fingergohappy/axon)** native PTY panes (with real-time WebSocket state sync) and traditional **`tmux -C`** control-mode panes over SSH/Mosh.
- **3-Tab Triage & Click-to-Jump Notifications**:
  - Permanent sidebar tabs: **`All` (pinned agents and the tree) | `To Do` (waiting, then unread, with a red dot while one waits) | `Working`**.
  - `To Do` has only what is yours to look at. What an agent opened stays below that agent in `All`. An agent that works again before you read it is on both tabs.
  - One that stops stays on `Working` for 15 more seconds, so that a short pause doesn't move the list.
  - Press **`Space`** on any agent row in the sidebar to mark it read without stealing focus (and collapse/expand on host/session rows). On `To Do` the cursor goes on to the next row.
  - Menu bar status popover + in-app frosted banner + macOS system notifications that jump straight back to the target pane (including docked split panes).
- **Child-Agent Folding & Dispatch Graph Canvas (`⌘G` / `d`)**:
  - The panes of a split window share a box with a split icon. No pane of the window you work in sends a notification.
  - Pictures an agent sends with `axon send <picture>` open at the top right. Click one to enlarge it, once more for its real size (or pinch, `+` / `-`), or the button to fold them.
  - Spawned child agents (`parentPaneKey != nil`) are listed, indented, below the agent that opened them (`z` folds them), suppressing routine completion noise while **always surfacing `waiting` confirmation prompts** into the row of that agent, menu bar, and notifications.
  - `⌘G` draws who opened whom as trees from left to right, with the task of each agent on its card. `h` / `j` / `k` / `l` move, `Enter` opens. Closed agents are left out until you click their number.
  - Headless agents (`axon` workers) are listed there too, with a dashed icon. `Enter` shows their steps, `j` / `k` scroll, `Esc` closes.
  - Persistent peer windows are never hidden.
  - Interactive frosted-glass graph overlay renders solid edges for spawned children and dashed edges for cross-pane dispatches, with keyboard navigation (`h/j/k/l`), jump (`↵`), and pull-into-split (`v`).
- **Pictures Pasted to Remote Agents**: `⌘V` (in agent panes `⌃V` too) or a drop stores the picture of your clipboard on the host of the pane and types its path there, so an agent on another machine can open it. Copied files go to remote panes the same way.
- **Markdown Window for Every Host**:
  - `⌘O`, `⌘`-click on a path in the terminal, or `axon send <file.md>` from an agent opens a document: tables, highlighted code, Mermaid and LaTeX, in the colors of the theme. It follows changes of the file.
  - `i` edits it with Vim keys, and `:w` saves it on its own host.
  - `c` writes a note on a paragraph or a selection, and `⌘↵` sends all notes to the agent that wrote the document.
  - **Settings → General → Markdown** opens documents with a command of yours instead, such as `markpad {host}:{path}`. `{host}` is the name of the machine in Axon and `{path}` the absolute path; without `{host}` the command only gets files of this Mac. No shell is involved. `⌘↵` in the list of `⌘O` still opens the window of Nekox, and `o` there opens the document with the command.
- **Cluster Search, History & Persistence**:
  - **`⇧⌘F`**: Axon cross-node global search across screens, conversations, and metadata.
  - **`⇧⌘H`**: Session history search and one-click resume.
  - **`⇧⌘P` / `P`**: Toggle opt-in agent persistence so key conversations auto-restore after reboot.
- **IME-Immune Full-Keyboard Workflow**: Physical `keyCode` matching for sidebar Vim navigation and non-text overlays so Chinese/Japanese/Korean input methods never block single-key shortcuts.
- **Themes & Companion Pairing**:
  - 12 curated theme presets + ~485 built-in Ghostty themes synced across terminal, sidebar, and Settings, with independent Light/Dark pairing and configurable terminal focus glow.
  - Characters: the black cat, or [a skin of your own](docs/skins.md), sits by the window for a new agent and, if you like, in the corner of the terminal.
  - Built-in QR code pairing for **[Nekox for iOS](https://apps.apple.com/app/id6849102298)** on the App Store.

## Download & Install

### 1. Install Nekox for macOS

Download the matching build from [**GitHub Releases**](https://github.com/fingergohappy/nekox-macos/releases):

| Mac Architecture | Package |
| --- | --- |
| Apple Silicon (M1 / M2 / M3 / M4, `arm64`) | `Nekox-<version>-macos-arm64.dmg` |
| Intel (`x86_64`) | `Nekox-<version>-macos-x86_64.dmg` |
| Verification | `SHA256SUMS.txt` |

Open the `.dmg` and drag **Nekox.app** into **Applications**.

Nekox asks GitHub once a day whether there is a new version of itself or of Axon, and shows an icon at the bottom of the sidebar if there is. It loads and installs nothing until you click. Settings → Updates has a switch for the daily check, and updates Nekox and the Axon of every machine. A build of your own does not update itself.

### 2. Install & Start Axon (Recommended Backend)

[**Axon**](https://github.com/fingergohappy/axon) (MIT, Rust) is the decentralized peer-to-peer daemon and per-pane `axon-shim` PTY host that powers multi-host sync, agent state detection, cross-node search/history, headless workers, and iOS connectivity. Nekox automatically connects to `~/.local/state/axon/axon.sock`. *(Traditional SSH `tmux -C` hosts also work without Axon.)*

#### Quick Install (macOS & Linux)

```bash
curl -fsSL https://fingergohappy.github.io/nekox-macos/axon.sh | sh
```

[The script](./site/axon.sh) downloads the latest release, checks it against `SHA256SUMS.txt`, installs it to `~/.local/bin/axon` and starts the service. Update it later in the settings of Nekox, or with `axon update`.

#### Option A: Prebuilt Binaries

Download the matching archive or package from [**Axon GitHub Releases**](https://github.com/fingergohappy/axon/releases) (and verify with `SHA256SUMS.txt`):

```bash
# macOS (Apple Silicon example; use x86_64-apple-darwin for Intel)
tar -xzf axon-<version>-aarch64-apple-darwin.tar.gz
install -m 755 axon-<version>-aarch64-apple-darwin/axon ~/.local/bin/axon

# Fedora (.rpm)
sudo dnf install ./axon-<version>-1.fc*.<arch>.rpm

# Debian / Ubuntu / Raspberry Pi OS (.deb, static musl)
sudo apt install ./axon_<version>_<arch>.deb
```

#### Option B: Build from Source (Rust 1.88+)

```bash
git clone https://github.com/fingergohappy/axon.git
cd axon

# macOS: builds, signs with a stable identifier, installs to ~/.local/bin/axon, and restarts the service
./scripts/install-macos.sh

# Or build manually on macOS / Linux
cargo build --release --features quic -p axon-cli
install -m 755 target/release/axon ~/.local/bin/axon
```

#### Start the Service & Verify

```bash
axon service install    # launchd on macOS / systemd --user on Linux (auto-installs agent hooks)
axon service status
axon peers              # inspect connected mesh nodes
```

- If you run `axon daemon` manually without `axon service install`, run `axon setup` once to install agent hooks (`claude`, `codex`, `agy`, `pi`).
- For **multiple machines**, install `axon` on each Linux / macOS / WSL2 host on your LAN or Tailscale network. See the [**Axon README**](https://github.com/fingergohappy/axon) for peer discovery, TLS/WSS, and QUIC setup.

#### Install the skills

Axon installs its skills together with the hooks. Version 0.2.1 and older do not; copy them to the skill directory of your agents, for Claude Code:

```bash
git clone https://github.com/fingergohappy/axon.git
mkdir -p ~/.claude/skills
cp -R axon/skills/* ~/.claude/skills/
```

- `lane-lead`: talks to you, splits the work and opens one agent per task.
- `agent-crew`: opens several agents to work in parallel or to review the same change.
- `axon-dispatch`: sends a task to an agent that is already open, on any machine, and reports back.

### 3. Pair Nekox for iOS (Optional)

1. Install [**Nekox for iOS**](https://apps.apple.com/app/id6849102298) from the App Store.
2. Make sure your iPhone shares a LAN or Tailscale network with your Axon node.
3. Run `axon pair` (or view the QR code in Nekox macOS **Settings (`⌘,`) → Phone**) and scan it in the iOS app.

- The phone stays quiet while you use the computer. A request is pushed to it after 20 seconds without an answer. Push goes through Apple's servers, with a title and a preview of up to 160 characters.
- Voice uses Gemini Live from Google with your own API key, which you enter in the app. What you say and the conversations it looks up go from the phone straight to Google. Nothing is sent unless you open it.

## Build from Source

Requirements:
- macOS 14.0+
- Xcode (with Swift 6 toolchain)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

```bash
git clone https://github.com/fingergohappy/nekox-macos.git
cd nekox-macos

# Run unit tests
make test

# Build Release and install to /Applications/Nekox.app
make install

# Package a DMG manually
./scripts/package_dmg.sh /Applications/Nekox.app dist/Nekox-local.dmg "Nekox"
```

## Configuration

Edit `~/.config/nekox/config.toml` or open **Settings (`⌘,`)**. A token left empty comes from `AXON_TOKEN`, or for the default socket from the config of Axon on this Mac:

```toml
poll_interval_ms = 1500
show_bare_shells = true
follow_debounce_ms = 450
theme = "github-light"
language = "en"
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

## Key Shortcuts

### Global (works in any focus zone)

| Shortcut | Action |
| --- | --- |
| `⌘J` / `⌘K` | Next / previous window in the sidebar, from the terminal too |
| `⌃Tab` | Back to the agent you had open before this one; press again to return. Does nothing while you type in an overlay. Programs in the terminal don't get this key; you can change it in Settings |
| `⌘F` | Quick jump fuzzy palette. `⌘↵` puts the ID of the selected agent (`host:p-…`) into the terminal in front and `⌘Y` copies it, both without going there. The same in `⇧⌘F`. `⇥` goes through All / To Do / Working |
| `⇧⌘F` | Axon cross-node global search, with the text around the selected result beside the list; `⌃D` / `⌃U` scroll it |
| `⇧⌘H` | Session history search & resume |
| `⌘G` | Agent Dispatch Graph overlay |
| `⇧⌘J` | To Do |
| `⌘O` | Open a Markdown document from the directory of the current pane |
| `⌘T` | New terminal tab (creates/reuses local Axon `default` session, falls back to local shell) |
| `⌘W` | Close viewer tab on remote tabs (single or multi-split, keeps remote panes & processes alive); close focused pane/shell on local tabs; undock focused pane on mixed composite tabs |
| `⌘E` / `⌥H` | Focus sidebar |
| `⌥L` | Focus terminal |
| `⌘B` / `⌥\` | Toggle Zen mode (collapse/expand sidebar) |
| `⌃⌥V` / `⌃⌥S` | Split horizontally / vertically |
| `⌃⌥H/J/K/L` | Move focus across splits |
| `⌃⌥P` / `⌃⌥B` | Pull pane into split / move a split to a new or existing window (docked panes just undock) |
| `⌃⌥Z` | Zoom / unzoom focused split pane |
| `⌘U` / `⌘D` | Page up / down in the terminal (full-screen programs such as Claude Code and Codex get PageUp / PageDown) |
| `⌥Space` | Quick terminal on the host of the agent in view, one per host. Drops down from the top of the screen, as wide as the terminal area, from any app |
| `⌥⇧Space` | Voice, from any app: press to start or end a conversation, hold to talk. Switch it on in the settings; needs a Gemini key in Axon |
| `⌥⌘Y` | Copy mode for Axon panes: `hjkl` `w` `b` `e` move, `v` `V` `⌃V` select, `/` search, `y` copy, `q` leave |
| `⌃⌥E` | Pick a URL, path, word or line from any terminal, the quick terminal too: type to filter, `⇥` / `⇧⇥` next / previous category, `↵` copy, `⌘↵` insert into the terminal |
| `⌘Y` | Copy current pane ID |
| `j` / `k` · `d` / `u` · `gg` / `G` · `]]` / `[[` | In the document window: next / previous paragraph · half a page down / up · start / end · next / previous heading. The bar beside the text shows the current paragraph, and `i` edits the document from there |
| `⌘/` | In the document window: switch between reading and editing |
| `c` · `n` / `N` · `⌘↵` | In the document window: write a note on the selected text, or on the current paragraph · next / previous note · send them all to the agent that wrote the document. With a note selected, `e` edits and `x` deletes it, and `⌘Z` brings it back; `a` changes the agent, `b` hides the list |
| `⇧⌘P` | Toggle agent persistence |
| `⇧⌘S` | Put the current agent to sleep, or wake it |
| `⌘,` | Open Settings |

### Sidebar Navigation

| Key | Action |
| --- | --- |
| `j` / `k` · `↑` / `↓` | Move cursor & debounced preview |
| `↵` / `l` / `→` | Open tab & focus terminal |
| `t` | Open in background tab |
| `Space` | Mark agent read (or toggle collapse on host/session row) |
| `z` / `h` / `←` · `Z` | Collapse/expand node · toggle all |
| `Tab` | Go to the terminal of the next waiting/unread agent |
| `d` | Open Dispatch Graph scoped to selected agent |
| `p` / `P` | Pin / toggle persistence |
| `z` / `c` | Show / hide the child agents below the selected agent |
| `y` | Copy pane ID |
| `r` / `R` | Rename display name / window name |
| `n` / `N` | New window / new session |
| `a` / `b` / `w` | Tabs: All / To Do / Working |
| `s` | Show or hide plain shells |
| `f` / `o` | Next host / Group by host or list by status (waiting longest first, then unread, working and idle, the last opened first) |
| `T` / `?` | Theme picker / Shortcuts cheat sheet |

## Releases

Releases are built on a Mac with Xcode 26, not on GitHub. The script builds the DMGs for Apple Silicon and Intel and publishes them with `SHA256SUMS.txt` and a signed list for each of them, `appcast-*.xml`, where Nekox looks for updates. For the signatures it needs the tools of [Sparkle](https://github.com/sparkle-project/Sparkle/releases) and the key in the keychain. Without them nothing is published:

```bash
git tag -a v0.2.0 -m "Nekox v0.2.0"
git push origin v0.2.0
SPARKLE_BIN=<folder of Sparkle>/bin ./scripts/release.sh --publish v0.2.0
```

The download buttons of the site fetch the version in `RELEASE` of `site/build.py`. Change it after a release, run `python3 site/build.py` and commit. `site/publish.sh` puts the committed site on GitHub Pages.

## Acknowledgements

- [Ghostty](https://github.com/ghostty-org/ghostty): its libghostty runs every terminal in Nekox (MIT, Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors).
- [libghostty-spm](https://github.com/Lakr233/libghostty-spm): libghostty as a Swift package (MIT).
- [iTerm2-Color-Schemes](https://github.com/mbadolato/iTerm2-Color-Schemes): the 485 terminal themes (MIT).

## License

Licensed under the [MIT License](./LICENSE). Parts made by others keep their own licenses: `Resources/Fonts`, `site/assets/fonts`, `Resources/DocumentViewer/vendor` and `.agents/skills`. The logos in `Resources/Providers` belong to their owners.
