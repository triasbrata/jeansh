<p align="center">
  <img src="store/graphics/feature-graphic-1024x500.png" alt="Wren" width="720">
</p>

<h1 align="center">Wren</h1>

<p align="center"><i>Formerly Jeansh: same app, new name.</i></p>

<p align="center">
  <b>A light, native workspace for building software with AI.</b><br>
  Let your agents work on your own machines, steer them from your desk or your phone, and keep the terminal, files, Git and databases one tab away.
</p>

<p align="center">
  <a href="https://jeansh.brata.cloud">Website</a> ·
  <a href="https://jeansh.brata.cloud/#beta">Join the beta</a> ·
  <a href="https://jeansh.brata.cloud/releases">Releases</a> ·
  <a href="https://discord.gg/dHs5mbYnXm">Discord</a> ·
  <a href="docs/DEVELOPMENT.md">Developer guide</a>
</p>

<p align="center">
  <a href="https://github.com/triasbrata/wren/actions/workflows/ci.yml?query=branch%3Amain"><img alt="Coverage" src="https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2Ftriasbrata%2Fwren%2Fbadges%2Fcoverage.json"></a>
</p>

---

## Why Wren

The way we build software has changed. More and more of the code is written by
AI agents like Claude Code: you describe what you want, the agent works on a
server for minutes at a time, stops to ask for permission, changes files and
hands the result back for you to review.

But most of our tools were made for the old way of working. An IDE expects you
to sit at one desk and type every line yourself, and it is heavy to run. A
terminal only shows text, so an agent in a tmux pane has to be watched. Step
away for a moment and the agent sits waiting on a permission prompt, or
finishes without you knowing. Checking its changes, a log or a database means
opening yet another app.

So Wren is built around the agent. It is a light native app for macOS,
Windows, Linux and Android. Your agents and workspaces live on your own host
and follow you from device to device. You can answer a prompt from your phone,
get a ping when a turn ends, and review what changed. The terminal, files, Git
and databases sit right beside the conversation, so one small, fast app covers
the whole loop.

<p align="center">
  <img src="store/sc/01-terminal-keybar.png" alt="A terminal with the key bar: Esc, Tab, Ctrl, Alt, arrows, ^C, Home, End" width="49%">
  <img src="store/sc/02-file-tree.png" alt="The server's files in a drawer beside the shell" width="49%">
</p>

## What it does

### 🤖 Work alongside your agents
- **Agent mode.** Workspaces, projects and Claude Code agents are kept on the
  host, so several devices can attach to the same conversation. A permission
  card shows on every device, and one Allow answers them all. Idle agents
  sleep and wake when a message arrives, and Ctrl+P searches every
  conversation.
- **Chat mode.** Follow an agent running in a tmux pane or in the background as
  a chat: its tasks, sub-agents, questions, pictures and how much context it
  has used. Messages queue and retry, so none are lost on a bad connection.
- **Review what changed.** Files the agent edited, the Git diff and a terminal
  per project sit beside the conversation.
- **Know when it is done.** Every shell Wren opens can send a push
  notification to your phone. Tap it to land back on that host.

### ⚡ Native, light, and the same everywhere
- **One app on every screen.** macOS, Windows and Linux on the desk, Android
  in your pocket, built natively with Flutter rather than wrapped in a browser.
- **Desktop the way you expect.** Multiple windows, split panes, tab tags,
  ⌘/Ctrl shortcuts and right-click menus.
- **A phone that can really drive a terminal.** A key bar with Esc, Tab, Ctrl,
  Alt, the arrows and ^C, a floating Enter key that opens a ring of keys, and
  Ctrl+tap to open a URL or a path.
- **Lose the signal, keep your work.** tmux is built in, so you come back to
  the same panes, scrollback and running programs.

### 🧰 Everything around the agent
- **Files.** A file tree, an editor with syntax highlighting, search across a
  folder, upload, download and download-as-zip.
- **Markdown and Mermaid.** READMEs and plans open rendered, diagrams
  included, and can be edited live.
- **Git.** See changes, stage files, and switch branch or worktree.
- **Databases.** Browse MySQL, MariaDB, SQLite, MongoDB and Redis over the same
  connection, with a safe mode that guards writes.
- **Web previews.** Forward a dev server to your tailnet and open it, or an HTML
  file, in a browser tab beside the shell.

### 🔐 Safe by default
- **Tailscale SSH**, so there are no keys on the phone to lose.
- **Host keys pinned on first use**, with the old and new keys shown side by
  side if one ever changes.
- **Key generation, 2FA and keyboard-interactive logins.**
- **App lock** with biometrics and screen protection, and secrets kept in the
  platform keystore.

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
