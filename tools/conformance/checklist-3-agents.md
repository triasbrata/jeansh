# Pass 3 (#896): agents, composer, dictation, reload

Shoot as in pass 1, dark and light. "Demo agent" runs the real jeansh-agent
with `claude` a stand-in (agent/internal/fakeclaude/main.go lists its words).

| Page | Get there |
|---|---|
| D10 | Open "Demo agent", a workspace on `project`, an agent; send `ASK` |
| D10b | `QUESTION`; then `WRITE notes.txt one|two` for the panel's changed files |
| D10c | `SUB 60 look around`: peek, then its own tab; `BG 60 watch`: the dock |
| CVD, CVD2 | Composer: empty, `/` commands, `@` files |
| CVD3, CVD4 | Attach a picture; model, effort and permission chips; `HANG`: Stop and a queued message |
| CP, CP2 | ⌘T: the launcher |
| CVM | Microphone: the engine choice and the permission prompt only; send no audio |
| RR | `BG 600 watch`, then change claude's version on the host (below) |
| ADB, ADBr, ADBm | On an agent: `MCP jeansh-db list_connections {}`, then `MCP jeansh-db query {"connection":"Demo shop","statement":"select * from people"}` |

The reload for RR, seen as a countdown card:
`container exec jeansh-conf-agent sh -c 'echo "9.9.10 (fake)" >/home/demo/.fake-claude/version'`
