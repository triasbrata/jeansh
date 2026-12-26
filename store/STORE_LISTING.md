# Wren: Play Store listing (en-US)

The app was called Jeansh until December 2026. This claims only what Wren
2.0 ships, and the owner approves the text before it is published. The full
description opens And–But–Therefore, then lists the features. Agents are
named as AI agents, not by product, and the one agent supported today is
said once, in the subscription section. `.github/workflows/store-listing.yml`
sends the three texts below to Google Play.

## App name (max 30 characters)

Wren: AI Agent & SSH Terminal

## Short description (max 80 characters)

Your AI agents on your servers, your own subscription, answered from your phone

## Full description (max 4000 characters)

You already pay for an AI subscription, and your code already lives on your own machines. Your laptop, a dev box or a VPS does the real work while an AI agent reads, edits and tests.

But the agent stops the moment it needs you. A permission prompt waits on a screen you walked away from, a phone keyboard has no Esc or Ctrl, and a dropped signal takes the session with it.

Therefore Wren puts your AI agents and your terminal in your pocket, on the subscription you already have. Follow your agents from your phone or tablet, answer their questions in a tap, and when you need to look yourself, open a real SSH terminal, the files and the server's ports in the same app.

Bring your own subscription
• No Wren plan for agents, no API key, no extra bill: agents run on the AI plan you already pay for (today: Claude Pro or Max)
• They run on your own servers, next to your code: your phone reaches them over SSH, with no Wren server in between

AI agents
• Chat with AI agents running on any server you can SSH into
• Answer their permission prompts from your phone: allow or deny
• See at a glance which agents are working, waiting for you, or finished
• A chat message that doesn't get through is kept on your phone and retried, never sent twice

Terminal
• Tabs for every session, several per host; long-press a tab to duplicate a session
• Native tmux split panes, switched on per host. Wren finds tmux outside the default PATH too, as Homebrew installs it on a Mac
• A key bar with Ctrl, Alt, Esc, Tab and the arrows: reorder it, remove keys or add your own in Settings
• The magic key: a floating Enter key that opens two rings of keys under your thumb (arrows, Esc, Tab, Ctrl+C and more), and tucks into the edge of the screen when you throw it there
• Ctrl+tap a path to open it, or a link to open it in a web tab beside the shell
• Light, dark or system mode, with Dracula, Nord, Gruvbox, Solarized, Catppuccin, Tokyo Night and One Dark themes for the app and the terminal
• Terminal fonts: Cascadia Mono, Cascadia Code, CaskaydiaCove Nerd Font, JetBrains Mono and Fira Code, at the size you like

Files
• A file tree for each server, starting from a folder you choose
• Open a folder in the terminal, or have the terminal follow the folders you tap
• A code editor with line numbers, syntax colours, find and replace, go to line, drafts that survive a restart, and sudo open and save
• Upload files from your phone into any folder on the server, and download files to your phone from the file tree or from a file open in a tab

Notifications
• Your servers can notify your phone, for example when a long build ends, with a short shell script that uses curl and openssl
• While a session is open, a notification comes straight down its SSH connection and passes through no other server
• With no session open, it goes through the Wren relay and Firebase Cloud Messaging, signed with a key of each host's own

Connections
• Sign in with a password or a private key (OpenSSH or PEM, read from a file), with a passphrase
• Jump hosts, like ssh -J
• Port forwarding on its own screen: tablet to server (ssh -L) or server to tablet (ssh -R), with ready-made ports for PostgreSQL, MySQL, Redis and more
• Tailscale SSH: its sign-in page opens beside your session

Security
• A new host key is trusted only after you've seen its fingerprint, and a changed one is shown old beside new
• Known hosts lists every fingerprint you trust, and can forget any of them
• Passwords, private keys and passphrases are encrypted with the Android Keystore, and none of the app's data goes into Google backups or device transfers
• No account and no ads. Scrubbed crash reports and a daily install count are both turned off by one switch in Settings

Wren is a client: bring your own servers.
