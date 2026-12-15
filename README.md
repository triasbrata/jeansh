<p align="center">
  <img src="store/graphics/feature-graphic-1024x500.png" alt="Jeansh — terminal buddy in your pocket" width="720">
</p>

<h1 align="center">Jeansh</h1>

<p align="center">
  <b>Start it at your desk. Check it from your pocket.</b><br>
  SSH for your phone, tablet and desktop: the keys your keyboard forgot, tmux panes that survive a dropped signal, and a ping when your build is done.
</p>

<p align="center">
  <a href="https://jeansh.brata.cloud">Website</a> ·
  <a href="https://jeansh.brata.cloud/#beta">Join the beta</a> ·
  <a href="https://jeansh.brata.cloud/releases">Releases</a> ·
  <a href="https://discord.gg/dHs5mbYnXm">Discord</a> ·
  <a href="docs/DEVELOPMENT.md">Developer guide</a>
</p>

<p align="center">
  <a href="https://github.com/triasbrata/jeansh/actions/workflows/ci.yml?query=branch%3Amain"><img alt="Coverage" src="https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2Ftriasbrata%2Fjeansh%2Fbadges%2Fcoverage.json"></a>
</p>

---

## Why Jeansh

**Your work lives on servers, AND it no longer waits for you at your desk.**
Builds take minutes, deploys take longer, and coding agents like Claude Code
keep working in a tmux pane long after you have stood up. You want to check on
them from the sofa, the train or a queue at the shop.

**BUT a phone is a poor terminal.** Its keyboard has no Esc, no Ctrl and no
arrow keys. A weak signal kills your session along with everything running in
it. You cannot tell when the job has finished unless you keep looking, and
reading a log or fixing one line in a config means switching to yet another app.

**THEREFORE Jeansh brings your desk to your pocket.** The missing keys sit on a
bar above the keyboard. Your tmux panes are still there when the signal comes
back. Your phone buzzes the moment a build ends. Files, Git, databases and your
agents' chats open in tabs beside the shell, and the same app runs on macOS,
Windows and Linux when you get back to your desk.

<p align="center">
  <img src="store/sc/01-terminal-keybar.png" alt="A terminal with the key bar: Esc, Tab, Ctrl, Alt, arrows, ^C, Home, End" width="49%">
  <img src="store/sc/02-file-tree.png" alt="The server's files in a drawer beside the shell" width="49%">
</p>

## What it does

### ⌨️ The keys your keyboard forgot
- **Key bar.** Esc, Tab, Ctrl, Alt, the arrows, ^C, ^D, ^Z, Home, End and
  PgUp/PgDn, one tap each, right above the keyboard.
- **Magic key.** A floating Enter key for when the keyboard is down. Hold it
  and a ring of arrows, Esc, Tab, ^C and ^D opens under your thumb.
- **Ctrl+tap.** Arm Ctrl and tap a URL or a path in the output: it opens in a
  tab beside the shell.
- **Every desktop shortcut you expect.** ⌘/Ctrl+S saves, ⌘/Ctrl+, opens
  Settings, and right-click menus work like iTerm2's.

### 🔁 Lose the signal, keep your work
- **tmux, built in.** Each tab can be a tmux session driven through control
  mode, with panes you tap into. Long-press to split, and no Ctrl-b to remember.
- **Resume where you left off.** When the connection drops, you come back to
  the same panes, scrollback and running programs.
- **Tabs, tags and windows.** Several sessions per host, split views, coloured
  tab tags, and on desktop as many windows as you like.

### 🔔 Know the moment it is done
- **Push notifications from your server.** Every shell Jeansh opens knows which
  device it came from. Add one `curl` to the end of a slow build and your phone
  rings. Tap the notification to land back on that host.

### 🔐 Get in safely
- **Tailscale SSH.** Nothing is stored on the phone to lose: tailscaled decides
  who gets in, and its sign-in opens in a tab beside the shell.
- **Host keys pinned on first use.** If a server's key changes, you see the old
  and new keys side by side before you log in.
- **Keys and 2FA.** Generate a key and install it on a server in one step, with
  support for keyboard-interactive and OTP logins.
- **App lock.** Biometrics, screen protection and secrets kept in the
  platform keystore.

### 🧰 Everything around the shell
- **Files.** A VS Code–style file tree, an editor with syntax highlighting,
  search across a folder, upload, download and download-as-zip.
- **Markdown and Mermaid.** READMEs open rendered, Mermaid diagrams included,
  and you can edit them live.
- **Git.** See changes, stage files, and switch branch or worktree.
- **Databases.** Browse MySQL, MariaDB, SQLite, MongoDB and Redis over the same
  connection, with a safe mode that guards writes.
- **Port forwarding.** Forward a dev server to your tailnet, then open it in an
  in-app browser tab.

### 🤖 Built for coding agents
- **Chat mode for Claude Code.** Read and answer an agent running on your host
  from a chat view, with its tasks, sub-agents, questions, pictures and context
  usage.
- **Agent mode (ADE).** Workspaces and agents live on the host, so several
  devices can attach to the same conversation and permission prompts reach
  whichever one you are holding.

<p align="center">
  <img src="store/sc/05-database-editor-brands.png" alt="The database browser" width="49%">
  <img src="store/sc/07-settings-themes.png" alt="Themes in Settings" width="49%">
</p>

## Get it

| Platform | How |
| --- | --- |
| **Android** | Google Play closed testing: [join the beta](https://jeansh.brata.cloud/#beta) |
| **macOS, Windows, Linux** | Downloads on the [website](https://jeansh.brata.cloud) and the [Releases](https://jeansh.brata.cloud/releases) page |
| **iOS** | Build it yourself from this repository (see the [developer guide](docs/DEVELOPMENT.md)) |

Desktop builds check for updates themselves. Questions and bug reports are
welcome on [Discord](https://discord.gg/dHs5mbYnXm), or through the 🐞 button
in the app.

## Build it yourself

```sh
flutter pub get
flutter run            # on a connected device, or -d macos / linux / windows
```

The [developer guide](docs/DEVELOPMENT.md) covers the architecture, the
security decisions, signing, releasing and everything else under the hood.

## License

Source-available, not open source: see [LICENSE](LICENSE). The official
builds, on Google Play, are paid for. Build it yourself from this repository
and you may use your build for free, but you may not give it, or the source,
to anyone else. Pull requests are welcome from collaborators, and whatever is
contributed may ship in the paid builds.
