# jeansh-agent

A small static Go program (no CGo; its one large dependency is the search index's SQLite, licences in
`THIRD_PARTY_NOTICES.md`) that the app uploads to a host
(`~/.local/share/jeansh/jeansh-agent`) and drives over SSH exec channels. It keeps
each agent's `claude -p --input-format stream-json --output-format stream-json
--verbose --permission-prompt-tool stdio` process alive independent of the app,
lets several devices attach, replays what they missed, and stores workspaces.

Build: `tools/build_agent.sh` (linux and darwin, amd64 and arm64, `CGO_ENABLED=0`).
Test: `cd agent && go test ./...` (a fake claude is built from `internal/fakeclaude`);
`JEANSH_AGENT_REAL=1 go test -run TestRealClaude .` runs once against the real claude.

Every command prints JSON on stdout; errors are `{"error":"…"}` with a non-zero exit.

| command | |
|---|---|
| `version` | `{"version","protocol","features"}` (`version` is the release's X.Y.Z stamped by build_agent.sh, `dev` when unstamped; a release candidate `X.Y.Z-rc.N` answers `version` X.Y.Z and `pre` `rc.N`, so that an app from before 2.0 does not take it for no helper); the app uploads a newer build when this differs. `features` names what an app may use: `history` (the verbs below), `tail` (`attach --tail`), `limit` (going on after a usage limit) and `bring` (`import adopt` safe to take a running session over with, and what `import list` answers for it) |
| `start --ws W --tab T --cwd DIR [--name N] [--model M] [--permission-mode M] [--resume ID] [--idle DUR] [-- claude args]` | detaches a daemon, prints `{"session_id","agent"}`, exits 0, with `was_running` true where the agent was there before this call. Already running: same output, nothing started (if that agent is still setting up, `start` waits up to 5 s for its meta before failing). New tab: `--session-id <uuid v4> --name N`; resume: `--resume ID` |
| `attach --ws W --tab T [--from SEQ] [--label L] [--tail BYTES]` | bridges stdin/stdout to the agent (what the app's exec channel runs); stdin closing ends the attach, the agent carries on |
| `list [--ws W]` | `{"agents":[{ws,tab,session,pid,claude_pid,alive,state,cwd,name,started,exited,exit_code}]}`; `state` is `running`, `sleeping` or `exited`. A running one with scheduled jobs also gives `next_run`, unix ms of the soonest |
| `stop --ws W --tab T [--reload] [--if-idle]` | closes claude's stdin, then TERM after 5 s, KILL after 8 s; `--reload` keeps the jobs running and writes down what else it stops, for the next `start --resume` to start again; `--if-idle` asks the relay first, which refuses (exit 3, `"code":"agent_busy"`) a turn, an ask, a waiting message, background tasks, jobs or a schedule, and takes the stop in the same step (a relay too old to ask is stopped as without it) |
| `limit [--default on\|off]` | the host's "continue when the usage limit resets", on by default: `{"on":true}` |
| `sleep --ws W --tab T` / `sleep --all-idle` | sleep now: `{"ok":true,"state":"sleeping"}`, or exit 3 with `{"ok":false,"error":"a permission ask is pending"\|"a turn is in progress"}`; `--all-idle` prints `{"results":[{ws,tab,ok,error}]}` for every running agent |
| `import list [--cwd P] [--folder P]... [--ws W --tab T --peer NAME]` | `claude agents --json --all` grouped by cwd: `{"groups":[{"cwd","sessions":[{id,sessionId,name,startedAt,state,status,live,busy}]}],"home"}` (`home` is the user's home folder; `real` maps each `--folder` and each session's folder that is there to its real path, symlinks followed; with `--peer`, `peer` is the sessions the agent W/T is proven to have exchanged messages with under that name: the message's `msg_id` in their own transcript, or the reply socket of one still running under that name (one with no name needs the `msg_id` too). A sub-agent's name proves none. A fork holds its original's `msg_id`s, so one proven only by copied ones is left out, its original listed or not, told by lines stamped before its first one or by `forkedFrom`; `peerCopies` true where that cannot be told), newest first; a session claude lists twice is one row, the one that says most; `live` = any status (`claude` says one only while the process lives; `waiting` too) or state blocked/working. Also the conversations of closed agents, which `claude` no longer lists: what `ws put` took off a workspace and has a transcript, kept (the newest 200) in `closed.json` beside the workspaces; `import adopt` takes those too |
| `import adopt --session S --ws W --tab T [--name N] [--stop] [--force]` | finished/stopped session: `start --resume` in its cwd. Alive (any of its rows): refused with exit 4 and `{"error","code":"session_live","state","status","needs":["--stop"[,"--force"]],"pending_ask_lost"}`; `--stop` runs `claude stop <id>` for each live row, waits until all are gone, then resumes; a working session also needs `--force`. A session running in a terminal (no id) is always refused. Nothing is ever stopped without the flags. Refused too, with nothing stopped: a session another agent's relay already runs, a `--ws`/`--tab` that runs or sleeps on another session (one that runs this one is joined, `was_running` true; one that only sleeps on it is looked at as above first), and one whose folder is gone. An agent of a workspace whose file is gone, started over 2 minutes ago, is stopped for the one asked for, only once nothing else refuses (its own `claude`, listed like one in a terminal, is told apart by its process id); refused with exit 3 and `agent_busy` while it works, and left alone when its relay does not say whether it does. A younger one is refused with the word to try again, as is one of a workspace imported into in the last 2 minutes (other than `--ws`): its file is written only after the last agent. One adopt runs at a time |
| `import status --session S` | `{"found","live","busy","id","state","status","cwd"}`: whether the session is still alive (`claude` refuses to resume one that runs in the background, "running in the background (id)", unless `--fork-session`; pass it to `start` after `--`). `found:false` for a session `claude agents` does not know |
| `transcript --session S [--max BYTES]` | the conversation of a session read from Claude's own transcript (`<config>/projects/*/<session>.jsonl`): the `user` and `assistant` lines only, not a sidechain's, the last `--max` bytes (default 2 MiB, a cut first line and any line over 512 KiB dropped, except that pictures are first taken out of it as for an echo, see Pictures); nothing for a session with no transcript. What a tab shows of what was said before the relay's own log began (an imported session) |
| `history open --session S [--tail N=50]` | the last N messages of a conversation, from an index of the transcript (see History index) |
| `history page --session S --before ID\|--after ID [--limit N=50]` | the N messages before or after the message ID |
| `history jump --session S --id ID [--around N=25]` | the message ID and N on either side |
| `history prompts --session S [--limit N=100]` | `{"prompts":[{"uuid","text"}]}`: what was typed, oldest first, the newest N |
| `history changes --session S` | `{"truncated"}`, then the transcript lines holding only the successful Write, Edit, MultiEdit, NotebookEdit, Read, NotebookRead, Agent and Task calls (at most 1 MiB, the newest kept) |
| `picture --ref R` | a picture a message carried, as `{"data": base64}`. Pictures: where a message is too big to echo (over 256 KiB) or to print from a transcript (over 512 KiB), each image block's `data` is left empty with `omitted: true` and a `ref`, the SHA-256 of its bytes. An image block in a tool's result (a picture read, a screenshot) is always sent that way, in the event stream, pages, `transcript` and `subagent` alike, and its line's `tool_use_result` / `toolUseResult` copy is left out. They are kept in `<state>/pictures` (0600, on this host only, never logged), at most 200 MiB with the oldest removed first |
| `ws list` / `ws get ID` / `ws put ID [--if-updated TS\|new]` / `ws delete ID` | workspaces; exit 3 = conflict, 4 = not found, 2 = bad input. `ws list` also gives `prefs` |
| `ws pref ID default\|archive\|restore PROJECT` | what every device shows alike, printed as `{"prefs":{…}}`: `default` also makes the workspace the default one; exit 4 = no such workspace |

Ids (`ws`, `tab`, workspace id) match `[a-z0-9-]{1,64}`.

## Files

State is under `~/.local/state/jeansh/agents/<ws>/<tab>/` (0700): `sock` (unix,
0600), `log` and `log.1` (event log), `pid` (`daemon claude`), `meta.json`,
`lock` (the daemon's flock: held = running), `claude.err`, `agent.err`, and once something
was allowed for the agent `rules.json` and `claude-settings.json` (both 0600).
Workspaces: `~/.local/share/jeansh/workspaces/<id>.json` (0600, dir 0700), written
atomically (tmp + rename) under a lock. Schema v2: `{v:2,id,name,projects:[{id,name,path,tabs:[{id,name,session,model,permission?}],colour?}],updated,by}`.
A project `path` is any absolute or `~`-relative folder (no shared parent needed); project ids
are `[a-z0-9-]{1,64}` and unique, tab ids are unique across the whole workspace. `auto_name` (optional, true) marks a name the app generated, to be replaced once by a title from the agent's first prompt. `permission` (optional) is one of `default`, `acceptEdits`, `plan`, `auto`, `bypassPermissions`,
the tab's `--permission-mode`; anything else is refused. A project's `colour` (optional) is the app's
own object, at most 256 bytes, kept and given back unread; a `put` whose project has none keeps the
stored one, since an app from before colours writes none back. Agent state
stays at `<ws>/<tab>`. `ws put` accepts v2 and the older v1 (`folder` + `tabs`); `ws get` and
`ws list` always return v2, turning a v1 file into one project whose id and name come from
the folder's basename (id lowercased, other characters become `-`, `project` if nothing is
left). Reading never rewrites a v1 file; the next `put` stores v2.
The host stamps `updated` on every `put`; `--if-updated TS` refuses (exit 3,
`{"error":"conflict","updated":<stored>}`) unless the stored `updated` equals TS
(`new` = must not exist yet), so the app reloads.

Defaults and archived projects are in `~/.local/share/jeansh/prefs.json`, beside the folder and
not in it, so the workspace schema is unchanged and an older agent never reads it:
`{default_workspace, default:{ws:project}, archived:{ws:[project]}}`. `ws delete` drops the
workspace's entries.

## Databases (`jeansh-db`)

Claude uses the databases the user saved in the Wren app (#548): credentials and
statements stay with the app, which runs them on its own connection.

- Every agent's claude gets the MCP server `jeansh-db` (`--mcp-config <agent>/mcp.json`,
  `--allowedTools mcp__jeansh-db`, so claude shows no card of its own), run as
  `mcp-db --ws W --tab T`. Tools: `list_connections`, `schema(connection, [table])`,
  `query(connection, statement)`. `JEANSH_AGENT_DB=off` leaves it out.
- The app keeps one `db-bridge --label L` exec channel per window: JSON lines both
  ways. Its first line is `{"t":"hello","v":1,"device":ID,"connections":[{fp,name,engine,env,read_only}],"never":[fp]}`;
  the answer is `{"t":"welcome","v":1,"host_grants_path":DIR}`. It listens on a private
  socket in `~/.local/share/jeansh/db/bridges` that `mcp-db` processes dial; with none,
  the tools answer `Wren is not connected`. Then: `connections`, `active`, and replies by
  `id` to `check`, `run`, `ask`, `pick` and `setup`.
- **A write runs only after a tap, once.** Anything the device does not call a read is a
  write and is asked on every device; the first answer wins, that one alone gets `go`,
  the others `answered`, and when it has ended `{"t":"outcome","id":I,"allowed":bool}`,
  with `ms` (from the Allow to the result), `affected` (rows changed, when the result
  says) and `error` (why it failed, or that the device went before its result). A denial's
  follows `answered` at once. A read runs on the device used last that has the fingerprint,
  unless the device asks for a tap (`checked.ask`, `needs_ask`).
- **What may be used** is in `~/.local/share/jeansh/db/<ws>.json`, by fingerprint, with no
  secret: the workspace's and each agent's (`db grants|grant|revoke --ws W [--tab T]`).
  A device that does not remember its own user allowing one says `confirm` and is asked
  again, on that device only: the file alone grants nothing. Grants go with their agent
  (`ws put`) and workspace (`ws delete`).
- Results are cut to 200 rows, 2000 characters a value and 40 000 in all (past about
  50 000, Claude Code saves a tool result to a file instead of reading it). Masking is the
  app's, before it sends.
- The cards are also in the agent's log, so every device that attaches sees them and
  `list` counts them in `asking`: `{"relay":"db_ask","request_id":"db-ID","kind":"write"|"read"|"pick"|"setup",…}`
  and `{"relay":"answered","request_id":"db-ID","by":DEVICE}` (or `"cancelled":true`).

Measured on Claude Code 2.1.357: a tool call that took 11 minutes was still answered, so a
card may wait for the user; `mcp-db` sends progress meanwhile.

## Search

`search [--ws W] [--limit N=50] [--] QUERY...` searches the conversations of every
tab that has a `session` in the workspace files on this host (any schema, sleeping
and stopped agents included). Output is JSON lines, newest first, then a last line
`{"done":true,"scanned":N,"indexed":N,"truncated":bool}` (`scanned` = transcripts
searched; `indexed` = those the index answered for, wholly or in part;
`truncated` = more hits existed than `--limit`).

Hit: `{ws, ws_name, project, project_name, tab, tab_name, session, model, path,
uuid, role, time, snippet, match}`. `role` is `user`, `assistant` or `meta`; `uuid`
is the transcript message uuid (empty for `meta`); `time` is the message's
timestamp; `path` is the project folder. `snippet` is about 160 characters around
the first word, whitespace collapsed; `match` is `[[start,end],...]` (end exclusive)
for every query word inside the snippet, in UTF-16 code units, which is what Dart
strings index by.

Rules: every word of the query must occur in the same message, each at the
**beginning** of a word, in any order, without regard to case or Latin accents
("cafe" finds `Café`). The later parts of a camelCase name, a snake_case name and a
path count as beginnings ("pane" finds `TerminalPaneView` and `terminal_pane.dart`);
the middle of a word does not ("ane" finds neither). Scripts written without
spaces (Chinese, Japanese, Thai, Lao, Khmer, Burmese) are found from any
character. A word that begins with no
letter or digit (`/srv`, `->`) is found anywhere. Only what was said counts: a
user's own text and an assistant's `text` blocks. Tool calls and results, thinking,
meta lines, sub-agent (sidechain) lines, compact summaries, and what Claude Code or
the app wrote as a user's or an assistant's text (tags such as
`<task-notification>`, another session's message, a failed request) are skipped. A
`meta` hit means every word begins something in the workspace, project or agent
name, the model or the folder; its snippet is `workspace › project › agent`. A tab
whose transcript is missing is skipped (it still gets its `meta` hit). Transcripts
are found in `${CLAUDE_CONFIG_DIR:-~/.claude}/projects/<folder encoded>/<session>.jsonl`,
else by session id in any project folder; they are only ever read.

### The search index

`~/.local/state/jeansh/search/words.db` (0600 in a 0700 folder, on this host only,
never synced or logged; "Remove from server" deletes it) is an SQLite FTS5 index
(`modernc.org/sqlite`, no CGo) that keeps no text of its own, only words and where
each message is in its transcript. A message's id begins with its time, so a
common word is read newest first and only as far as the hits shown; a word of
several parts (`a/b`, `1.2.3`) is asked as one phrase. When 1,024 candidates have
not given the hits, the rest are read file by file, in order, so a query whose
words are everywhere and yet match nothing (`the/the`) costs a few seconds at
most, not one jump between files for each. It is made by `_index`, a process of its own
that a search starts when it finds the index behind, and that a relay starts at the
end of a turn once the index exists. One runs at a time, at low priority, in steps
of about 4 MB of transcript, reading only what is new; it stops while the disk has
less than 1 GB left. No search and no relay waits for it: what the index does not
have yet, a search reads from the transcripts, so the answer is the same without
one. A transcript cut, replaced or deleted leaves the index at the next run, its
words cleared from the files (the index is written anew with `secure_delete`, which
asks for as much free disk as the index takes beside that 1 GB; with less, it is
deleted whole). A clean-up that was stopped stays marked, and the next search
starts it again. An entry is dropped only when its transcript is gone, or every
workspace file was read and none names it; one under another `CLAUDE_CONFIG_DIR`
stays. An index that is damaged or of another version is deleted and made again;
one that cannot be deleted then (Windows, while a search reads it) goes at a later
run. With `--ws`, transcripts of up to 64 MB in all are read and not asked of the
index, which holds every workspace.

On made-up transcripts (2,000 conversations, 2 GB, Apple M1 under load): reading
them takes 0.5 to 11 s a query; the index answers in 0.1 to 0.4 s, `a/b`
included, takes 6 to 8% of that data's size (15% of data that is mostly talk) and
2 to 3 minutes to make.
`JEANSH_AGENT_BENCH=<MB> go test -run TestSearchBenchmark -v` measures a search.

## History index

`history` reads a session's transcript a page at a time through an index in
`~/.local/state/jeansh/index/<session>.idx` (0600, on this host only;
"Remove from server" deletes it, and orphaned entries are pruned when a
conversation is gone): for
each `user` and `assistant` message (no sidechain or meta line) its place and
length in the transcript, role, time and uuid, after a header naming the file
it was made of, how much of it is covered, a hash of the last 4 KiB covered
and a `generation`. It is brought up to date from where it stopped each time
it is asked, and built again, with a new generation, when it does not match
the file (shorter, rewritten, another file) or cannot be read. The relay
brings it up to date after each turn.

Output is JSON lines: a header `{"at","n","total","more_before","more_after",
"generation","first","last"}` (`at` = the first line's number among all the
messages, from 0; line i is `at`+i; `first`/`last` are uuids), then the
transcript lines, oldest first. What was said while a turn ran, which Claude
Code keeps as an attachment, is a `user` line too. A page holds at most 512 KiB: results in the
lines are cut down as `transcript` does, and a page stops short rather than
grow past that. A tool result's call is kept in the same page with it, up to
500 messages back. An unknown ID prints `{"error":"not found"}` and exits 1. A
`generation` other than the one the client has means its numbers say nothing
now.

## Attach protocol

Output lines are envelopes `{"seq":n,"ev":…}`. `ev` is either an event Claude
printed, or a relay event `{"relay":"<kind>",…,"ts"}`. `seq` is the agent's own
counter, kept across daemon restarts; relay events for one client only (banner,
gap, live, rejected, dropped_answer, dropped) carry `seq` 0.

1. `attached` (protocol, session_id, label, first_seq, last_seq), then
2. `gap` (requested, first_seq) if history from `--from` no longer exists, then
3. the replay (seq ≥ `--from`, default 0 = everything kept), then
4. `live` (upto), then live events.

With `--tail BYTES`, when nothing has been read (`--from 0`), the log is
longer than BYTES and the session's history index is there (one that is not
is made first, for at most 3 seconds; a relay that stops or reloads meanwhile
sends the tail at once), `attached` has
`"tail": true`, no `gap` is sent, and the replay holds only the log's last
BYTES, after one `state` banner saying what still holds of the part left out:
`working`, `not_signed_in`, `bg_refused`, `sleep`, `model` (the last Claude
named, left out after a pick of `default` until it names one), `settings` (changed
since Claude last said), `open` (asks waiting and messages said mid-turn not
yet read, in the log's order), `bg` and `calls` (background tasks and the
Agent calls behind them), `usage`, and the `started`, `init`, `status`,
`rate` and `context` events last seen. It also has `rows`: what that part
showed that the transcript does not hold (permission and database cards with
how each ended, the ends of background tasks, the relay's notes), each `{"ts","ev"}`
with the events that make it, at most 512 KiB with the oldest left out and a
card's strings cut at 16 KiB; the app puts each where it happened once the
conversation around it is loaded. The conversation of that part is read
with `history`. Where the index cannot be had in that time (no transcript, an
error, or it takes longer) the whole log is replayed, and the index is still
built beside it for next time.

Relay events in the log: `started` (pid, session_id, resumed — clients clear
pending asks), `user` (by, message: what a device sent, so the others see it),
`answered` (request_id, by; `cancelled:true` when Claude cancelled it),
`session_changed` (expected, actual: init reported another session id; meta is
updated), `stopping`, `exited` (code, signal, and claude's last words as `stderr` and, for a session that runs in the background elsewhere, `reason: "running_in_background"`), `raw` (a non-JSON line of stdout).
Neither `stderr` nor `raw` carries a line, or a piece of a line, of the control protocol.

Input lines are Claude stream-json input, each checked to be one JSON object. The relay
takes the types `user`, `control_request`, `control_response`, `jeansh_restart`,
`jeansh_restore_cancel` and `jeansh_limit` (below, "The plan's usage limit"); any
other gets `rejected` and never reaches Claude.
Permissions: every control request from Claude goes to all clients; the first
`control_response` for a `request_id` goes to Claude and is announced with
`answered`; later ones are dropped (that client gets `dropped_answer`). Nothing is
ever auto-allowed. The relay writes Claude the answer from what it read, with every field
kept, and refuses a second spelling of one of its keys (`Response`, `UpdatedPermissions`);
`updatedInput` is passed on as it is.

An Allow may carry `updatedPermissions` in its `response` ("Allow for this agent",
"Always in this project"): Claude adds those rules, and the relay passes them on only
when every update is `{"type":"addRules","behavior":"allow","destination":"session"|"localSettings",
"rules":[{"toolName":…,"ruleContent":…}]}` (at most 8 updates and 8 rules each, no control
characters). A mode change, a folder, a deny or ask rule or another destination gets
`rejected` with the `request_id`, and the ask stays open for another answer.

Claude holds a `session` rule in its process alone, so the relay keeps those an Allow really
gave it and hands them over at every start: a wake, a reload, a new mode, a newer Claude Code,
`start --resume`. The rule kept to is: never a wider rule after a wake than the live process
held. So:

- Kept only from a `success` answer to a `can_use_tool` that Claude takes (`updatedInput` an
  object, `toolUseID` a text or left out). A `ruleContent` of `null` refuses the whole answer.
- Never a content of `*`: live it allows nothing, read again from text (`Bash(*)`) it is the
  whole tool. A tool's name begins with a letter.
- `rules.json` holds the session and the folder Claude ran in; another of either gives none,
  and so does a file that cannot be read whole.
- The folder is taken as Claude starts, links followed (not as the answer arrives, when a link
  may have moved under it), so a project reached through a link that was pointed elsewhere
  starts with no rules. A folder that cannot be followed gives none and keeps none. That is
  every folder reached through a Windows junction, which Go does not follow. Not seen: a
  drive letter (`subst`, a mapped share) or a mount that now holds something else.
- At most 100 rules and 6 KiB of their text (some go on the command line), for what is kept
  and for what is read; past that the newest are not kept, and Claude asks again.
- `stop` forgets them, `claude-settings.json` too, before it ends the relay (so a stop cut
  short does too) and after; `stop --reload` keeps them.

They go in the `permissions.allow` of the agent's own `claude-settings.json` (with the hooks),
except a path from the project's root (`/src/**`), which only `--allowedTools` reads as the
session rule did. One of those with a space or a comma after a `)` would be cut apart there,
into wider rules: it is not handed over, and Claude asks again. Deny rules and the permission
mode stand over them as before (measured on Claude Code 2.1.358).

Changing Claude live. A device may send these control requests, and only these
(anything else, or a value that is not plain, gets `rejected`): `set_permission_mode`
(`mode` is `default`, `acceptEdits`, `plan`, `auto` or `bypassPermissions`), `set_model`
(`model`, an alias or id), `apply_flag_settings` with exactly `{"effortLevel": …}`
(`low` … `max`, or null) or exactly `{"ultracode": true|false}`. `initialize` and `get_settings`
are not forwarded: the first names the account and the second carries the host's whole Claude
settings (env, hooks, permissions). A `request_id` starting `jeansh-relay-` is refused, those
being the relay's own, and so is a line with a second spelling of `type` (`Type`). The relay
writes Claude the request itself, from the values it checked. Claude's `control_response` and
the `system`/`status` event it prints reach every device, and when it answers `success` the relay keeps the value in meta (the next start or wake
passes `--permission-mode`, `--model`, `--effort`, and turns Ultracode on again) and logs
`{"relay":"settings_changed","by":label,"permission_mode"|"model"|"effort"|"ultracode":value}`. Claude takes `bypassPermissions`
live only in a process started with it, so for that (or any mode) a device sends the
relay's own line `{"type":"jeansh_restart","permission_mode":M}`: the relay stores the mode,
logs `settings_changed`, closes Claude as a sleep does and starts it again with
`--resume` (`restarted`, then `started` with `resumed:true`). It is refused, with
`rejected` and the reason, while a turn runs or an ask is pending. A sleeping agent just
takes the mode for its next start.
While an agent is `waking`, both `set_permission_mode` and `jeansh_restart` are taken:
the relay stores the mode, logs `settings_changed`, and the Claude coming up runs with it
(if its arguments were already built it is closed and started again, `restarted`, before
it is given any message). Once a queued message has been handed to it, a new mode is
refused like any other during a turn.

Rules picked for a refused call. A device may send `{"type":"control_request","request_id":R,
"request":{"subtype":"jeansh_allow_rules","updatedPermissions":[…]}}`, shaped and vetted as an
Allow's `updatedPermissions`; Claude never sees this request. Stricter than an Allow, it takes
only a rule for one command (`Bash`, no `*`) or one file (`Edit` or `Read` with a whole path, no
`*`, `?` or `[`, not a folder): a tool alone or a pattern refuses the whole line. It adds the rules
at the pick, since Auto mode may never ask again. `session` ones are kept as above.
`localSettings` ones are written into the project's `.claude/settings.local.json`, where Claude
keeps it: the main git checkout's root (not when that is the home folder), else the agent's
folder. Relays write it one at a time and read it again just before replacing it, so what else
wrote meanwhile is kept; a file that is not one JSON object with each key once, or a link, is
left alone. A file the relay creates in a git repository is named in the person's global ignore
file, as Claude Code does; git is given 5 s. A running Claude is also given the rules with
`apply_flag_settings` (`permissions.allow`), so they hold at once; a sleeping one gets them as
it starts.

The answer: `rules_kept` `{"request_id":R,"by":label,"destination":"session"|"localSettings",
"project":folder,"rules":[texts]}` to every device, logged, once the rule is saved and the running
Claude has taken it (or there is none); with `"live":false` and a `reason` when the running
Claude did not take it. A rule that was not saved is `rejected` with the reason, to the sender
alone; so is the request by a relay from before this (measured on Claude Code 2.1.358).

A model, effort or Ultracode picked while the agent sleeps, or wakes and has not been handed
a queued message, is kept: the relay stores it in meta, logs `settings_changed` and a
`claude_applied` with what is now to be expected, and wakes nothing. The next Claude is given
it before any message. Effort and Ultracode go with its start and are then asked for; the
model is asked with `set_model` only, `--model` carrying the one Claude last had, since
`--model` takes any name and only `set_model` says no. When Claude refuses, the relay logs
`rejected` with `The model was not changed: …`, then `settings_changed` back to what it had,
and answers the message all the same; an Ultracode it accepts and does not put in effect is
said with `rejected` too. Two picks before the wake: the last counts. A relay from before
this rejects `set_model` and `apply_flag_settings` while sleeping or waking. A `set_permission_mode`
to a sleeping agent is rejected.

The last model, effort and Ultracode picked also stand over a stop and a start that resumes
the same session, whatever `--model` that start names.

What Claude offers and applies. The relay asks each Claude it starts itself, before anything
else is written to it: `initialize`, then `apply_flag_settings` where Ultracode was on, then
`get_settings`; and `get_settings` again after a `set_model` or `apply_flag_settings` that
answered success, since success says nothing about what is in effect. Those answers never reach
the log or a device (nor does any other `control_response` carrying `account`, `effective` or
`sources`). Devices get only:

- `{"relay":"claude_models","models":[{"value","resolvedModel","displayName","effortLevels"}]}`:
  the CLI's own list, `default` row included; `effortLevels` is empty for a model that takes no
  effort. Not sent by a Claude Code that lists none.
- `{"relay":"claude_applied","model","effort","recommended","ultracode","ultracode_available",
  "request_id"}`: `recommended` is the effort that model used with no level picked, left out
  when it was never seen so; `ultracode_available` false (also from an older Claude Code) means
  no control for it should be offered; `request_id` is the device's change being read back.

Both are sent again, `seq` 0, after `live` to every attach, a tail's too, and kept in
`claude_info.json` for a sleeping agent. Another effort level turns Ultracode off (measured on
2.1.358), and meta follows. A relay from before this sends neither and rejects `ultracode`.

Stop. A device may also send `{"type":"control_request","request_id":R,"request":{"subtype":"interrupt"}}`,
which ends the turn that is running, as Esc does in Claude Code's terminal. When the turn's
`result` is no success the relay logs `{"relay":"interrupted","by":label}` for every device,
withdrawing any ask still open (`answered`, `cancelled`). A turn that had finished first says
nothing. Claude is never killed for a Stop: with no end within 5 s
(`JEANSH_AGENT_INTERRUPT_WAIT`), or an error answer, every device gets
`interrupt_failed` with `request_id` and `reason`, and another Stop asks again. With no turn
running the sender alone gets `interrupt_idle`. A relay from before Stop answers `rejected`
with the `request_id`, which a current relay never does for a Stop. Measured on 2.1.357: a
Stop ends the foreground command and the background sub-agents; background shells, jobs,
scheduled jobs and wakeups go on; a message sent during the turn runs next.

Send now. The same request with `"send_now":true` and the queued message's
`"message_uuid":U` asks Claude to have the running turn give way to what waits, as the
terminal's ctrl+x ctrl+s does (2.1.358, capability `interrupt_send_now_v1` on
`system`/`init`). The queue keeps its order, so what was queued ahead of `U` runs before
it, and background sub-agents go on. Claude may move the running command to the
background instead of ending the turn; only when its answer says it stopped the turn (or
says nothing, being from before Send now, which makes it a plain Stop) does the relay wait
for the turn's end and log `interrupted`. A relay that passes the two fields says
`"send_now":true` in `attached`; an older one drops them, making a Send now a Stop.

Take back. `{"subtype":"cancel_async_message","message_uuid":U}` asks Claude to drop a
queued message. It is passed on as asked, and Claude's answer reaches every device and the
log: `cancelled` true means the message was still queued and never runs (a
`command_lifecycle` of `cancelled` comes first), so its row goes everywhere; false means
Claude has it already. With claude not running the sender alone gets `rejected`. A relay
that passes it says `"take_back":true` in `attached`, and Claude needs the capability
`msg_lifecycle_v1`.

Background work (#574). Claude prints `system` events for what it runs in the background
(`task_started`, `task_progress`, `task_updated`, `task_notification`, and
`background_tasks_changed` with the whole list of what still runs); a sub-agent's own
events carry `parent_tool_use_id`. They are logged like any event. The relay keeps the last
`background_tasks_changed` list (cleared when claude exits or starts), and a client that
attaches is told it once after `live`, as `{"seq":0,"ev":{"relay":"background","tasks":[…]}}`,
unless the list is empty, so a replay that began after a task did still knows it runs. A
shell command in that list normally runs as a **job** (below) and outlives claude; the rest
do not. A
device may stop one task with the control request `stop_task` and a `task_id` (letters,
digits, `_`, `-`, at most 64; anything else gets `rejected`); Claude answers `success` (measured on 2.1.353 even for
a task id it does not have), and an error answer would change nothing either. An agent with a task running
that closing claude would kill (a sub-agent, Monitor, a shell command that is not a job) is
not idle (`sleep` says "background tasks are running"). A turn
Claude starts by itself, when a task ends (`system`/`init` … `result` with `origin.kind`
`task-notification`, no user message before it), counts as a turn from its first `init` or
top-level `assistant` event until its `result`, so it is not slept in the middle either.

Every client has a bounded queue (16384 lines / 16 MiB; a lone bigger line is still accepted). One that does not read is
sent `dropped` and disconnected — it never delays Claude or the others — and
reattaches with `--from <last seq + 1>`.

## Reading background work from the host (#574)

Three read-only commands, each named by ids and never by a path. `tasktail --session S
--task T [--lines N] [--max BYTES]` prints the end of a background task's output (20 lines,
16 KiB by default; at most 200 and 256 KiB; a line cut at 2000 bytes): the file is looked
up as `<root>/claude-<uid>/<project>/<S>/tasks/<T>.output` under `CLAUDE_CODE_TMPDIR`,
`/tmp` and the temp folder, and must be a regular file, no link, in this user's
`claude-<uid>` folder, its resolved path still under the root; otherwise nothing is printed.
`subagents --session S` lists the session's sub-agents, a line each, `<file> TAB <meta json,
4 KB> TAB <tool calls in the last 2 MB> TAB <size> TAB <last timestamp>` (what Chat mode's
listing prints, so one parser reads both; at most 200, links skipped), and `subagent
--session S --file agent-ID [--max BYTES]` prints the user and assistant lines of that
sub-agent's transcript (tail, a cut or 512 KiB-plus line dropped). A link in the way of the
session's folder, its `subagents` folder or a file makes them print nothing.

## Log window

The log is two segments of at most 16 MiB (`JEANSH_AGENT_LOG_MAX` bytes
overrides): when `log` is full it becomes `log.1` and the older `log.1` is deleted,
so a replay reaches back 16–32 MiB. Past that a client gets `gap` with the
first seq still held and must re-read the Claude transcript
(`~/.claude/projects/…/<session>.jsonl`) for what came before.

## Lifetime

The relay outlives its claude: when claude exits, `exited` is logged and attached
clients keep their connection and the replay; with nobody attached for 30 s
(`JEANSH_AGENT_LINGER`) the daemon exits. `start --resume ID` brings the agent
back (a lingering relay is replaced); the internal `startChild` is the one place
that (re)starts the child with `--resume <session>` in meta's cwd. A daemon killed
hard makes claude exit on EOF; the next `start --resume` recovers.

## A newer helper on disk

A relay outlives the helper it was started from. It records its own version in meta
(`helper_version`), and when the file it came from holds a newer one (`version` of that
file, its `pre` with it: `X.Y.Z-rc.1` is before `-rc.2`, which is before `X.Y.Z`) it execs it over itself at a safe moment: claude asleep, or idle for 2 s
(`JEANSH_AGENT_RELOAD_EVERY`) with no turn, ask, background task, scheduled job or
deferred restart. The pid, the lock and the listening socket are handed over and meta is
read back, so settings stay; an asleep agent stays asleep, an awake one is closed and
comes back with `--resume`. Attached clients get `{"relay":"reloading"}` and the channel
closes; attaching again with `--from` goes on from there, after `{"relay":"reloaded",
"version":…}`. An older or unnumbered (`dev`) file is left alone. Windows has no exec in
place: a relay there changes only by `stop` and `start`.

A relay from before this cannot reload itself. `list` marks it `needs_reload`, and a
command it does not know fails with `{"error","code":"helper_too_old"}` (a relay that
knows reloads answers an unknown command with `unknown_command`, which the command turns
into the same code; an older one took the command for a device attaching).

## A saved sign-in (`~/.config/jeansh/claude.env`)

A macOS host reached over SSH cannot read Claude Code's sign-in from its locked
login Keychain; `claude setup-token` makes a long-lived token instead. The relay
reads an optional `~/.config/jeansh/claude.env` at every start of claude and
passes the claude it starts `CLAUDE_CODE_OAUTH_TOKEN` from it, and nothing else:
the file must be a regular file (not a link) owned by the user and mode exactly
600, other keys and odd values are ignored, and the value is never logged or put
in meta. The app writes it for the person (see the sign-in card) over an exec
channel with umask 077.

## Signing in (`login`)

`jeansh-agent login` runs `claude auth login` for the app's sign-in card. What
claude prints goes to stdout as it is. What the person types comes in on stdin:
behind a pty claude reads it itself, otherwise it is passed on. Nothing typed is
read, logged or kept. Closing the channel (stdin's end, or SIGHUP behind a pty)
stops it, as do ten minutes (`JEANSH_AGENT_LOGIN_LIMIT`).

When claude exits 0, `claude auth status` is asked. The last line on stdout is
`{"jeansh_login":{"ok":true,"token_removed":B}}`, or `{"ok":false,"reason":R}`
with `"still_signed_out":true` where the status still says signed out (a Mac
whose Keychain an SSH session cannot reach). On success the saved
`~/.config/jeansh/claude.env` is removed, since its token would be used instead
of the new sign-in, and a stamp is written to `signin` in the state folder.

Each relay compares that stamp with the one it started claude under. When they
differ it closes claude and starts it again (`--resume`, or new for one nobody
has spoken to) as soon as that loses nothing: at once when idle, else after the
turn. A message that arrives first waits for the new claude. A sleeping agent is
not woken; its next start reads the sign-in anyway.

## Jobs: commands that outlive claude

On macOS and Linux the relay starts claude with `CLAUDE_CODE_SHELL_PREFIX` naming a script
in the data folder (`claude-shell.sh`), so each Bash call comes to `jeansh-agent _sh`. A
Bash call, told from a hook, a status line or an MCP server by the shape of its line, runs
under a detached supervisor, with stdout and stderr still claude's own task output file
(`<tmp>/claude-<uid>/<project>/<session>/tasks/<id>.output`). Everything else, and anything
that goes wrong before the command has started, runs as it would without the prefix.
Monitor is not a job: its output is a socket. Claude Code decides permission on the command
as the model wrote it, before the prefix. A `CLAUDE_CODE_SHELL_PREFIX` of the user's own
still wraps the command; one set in a `settings.json` `env` wins over the relay's, and then
there are no jobs. `JEANSH_AGENT_JOBS=off` turns all of this off. A command that takes
claude with it (a `TaskStop`, a timeout, an interrupt) is stopped 3 s after its shim goes
(`JEANSH_AGENT_JOB_GRACE`); one whose claude goes too is kept.

A job's folder is `jeansh-jobs/<id>/` beside `tasks/` (`meta`, `lock`, `rc`, `stopped`,
`stop`, `keep`): the one place a sandboxed command may also write, and the sandbox is never
widened. So what is there is read as data only, a pid found in it is never signalled, and a
stop is a file the supervisor looks for. The relay keeps its own index in the agent's folder
(`jobs.json`), which a sandboxed command cannot write.

- **Sleep.** A running job does not hold the agent awake. A restart for a new permission
  mode still waits for it.
- **The end.** When the claude that started a job is alive it says so itself. When it is not
  (asleep, restarted, crashed), the relay sends one user message, logged with `by`
  `jeansh`, which wakes a sleeping agent: `[jeansh] job ID finished, exit N, log PATH`, or
  `… was stopped by the user, exit N, …`, or `… ended without a result, …`. Each line ends
  with ` (an automatic event from jeansh-agent, not a message or an answer from the user)`,
  as does a held wakeup's `[jeansh] the wakeup you scheduled is due.`; older helpers sent
  them without it. A held wakeup's own prompt goes on the lines under that wakeup line,
  except one starting with `/` (a `/loop`'s), which goes as it is, claude expanding a
  command only at the start. These messages are not the user's: not prompts, not search
  hits. Nothing
  the command wrote is in them. An agent whose claude has exited is told at the next `start`.
- **Resume.** A `SessionStart` (`resume`) hook in the agent's `--settings` file (`hook
  session-start`) tells claude which jobs still run and that claude's "stopped" notice for
  them is wrong. It is context only: nothing is shown and no turn starts.
- **Devices.** `{"relay":"jobs","jobs":[{id, command, state, pid, exit, by, log, started}]}`
  when the list or a state changes, and as a banner on attach; `state` is `running`,
  `finished`, `stopped`, `lost`, or `unwrapped` (claude lists the task and no job appeared
  within 5 s: the prefix did not apply, so it ends with claude as before). `list` gives
  `jobs`, the number running. `jobs list|stop|tail --ws W --tab T [--id ID] [--lines N]`
  work from any login on the host.
- **Close.** `stop` stops the agent's jobs. A relay that is killed or restarted does not.

**Wakeups.** A pending `ScheduleWakeup` dies with claude's process. When claude exits with
one pending, the relay keeps it (`wakeup.json`) and sends its prompt as a user message when
it is due, unless the new claude has scheduled its own. It does not by itself let an agent
with a wakeup pending go to sleep.

**The plan's usage limit** (`limit.go`). When a turn ends because the limit is reached, the
relay keeps it (`limit.json`, apart from a held wakeup) and, once the limit has reset and
a random part of a minute has passed (`JEANSH_AGENT_LIMIT_DELAY`), sends claude `[jeansh]
the usage limit has reset. Go on where you stopped.` with the same suffix as above, logged
with `by` `jeansh`. A device's `now` sends `[jeansh] continue after the usage limit. Go on
where you stopped.` instead, which the app does not call "by itself". A sleeping agent is
woken first and given the line once it runs. Not a prompt, not a search hit (without the
suffix either line is the user's own). It never goes into a running turn or past an unanswered question,
and changes no permission mode, model or account. It is not sent after a turn that finished
well or for a sub-agent's own refusal; a reset more than 24 hours away, or none given, waits
for the user; after three tries in a row with no finished turn it stops.

A message that gets an answer, a Stop, and `stop` (closing the agent) drop it. So do, while
the line is due or claude is waking for it, a Stop (also one pressed just before the refusal
arrived) and the user's own message, which goes in its place. A machine that slept past the
reset, and a relay that takes up an overdue `limit.json`, wait a new random part first. More
than 24 hours after the reset nothing goes unasked, whether the relay was started again or
the machine slept that long.

To turn it off: `jeansh-agent limit --default off` for the host, or for one agent the input
line below. In `~/.config/jeansh/agent.json` the key is `continue_after_limit`: no file, no
key, `true` or `"on"` are on; anything else is off (`false`, `"off"`, another type), and so
is a file that cannot be read or parsed.

- `{"type":"jeansh_limit","action":"off"|"on"|"now"}` from a device: `off` for this agent;
  `on` for this agent, which also says "continue when it resets" for a reset further off or
  one that passed while off; `now` sends the line at once, waking a sleeping agent first,
  and is `rejected` while claude is waking or a turn runs.
- `{"relay":"limit","state":"waiting","at":…,"reset":…,"window":"five_hour"}` (`at` and
  `reset` unix ms) while it will go on by itself (`at` can move, and lies in the past while
  claude wakes); `{"relay":"limit","state":"held",
  "why":"off"|"passed"|"far"|"no_reset"|"tries","reset":…}` while it will not (`passed`: it
  reset while off, or over 24 hours ago); and
  `{"relay":"limit","state":"none","why":"continued"|"answered"|"stopped"|"session"}` when
  nothing is cut off any more (`answered`: also the user's own message getting there first).
  Logged on change, and a banner on attach. A relay that stops with a wait open logs a
  `none` with no `why`; one that takes the wait up says it again.
- `attached` says `"limit":true`; a helper or relay without it promises nothing. `list`
  gives `limit` (`waiting`, or the `why` of `held`) and `limit_at`.

**Claude Code updates.** Every 15 minutes (`JEANSH_AGENT_VERSION_CHECK`) a running agent
compares `claude --version` with the one it started. A different one is said once as
`{"relay":"claude_update","running":…,"installed":…}` and as `claude_installed` in `list`.
The relay then closes claude and starts it again with `--resume` once that loses
nothing that cannot be started again: a conversation to resume, no turn, ask, queued
message or pending restart, no sub-agent running, and 10 s of quiet
(`JEANSH_AGENT_CLAUDE_SETTLE`). The idle clock is not reset by it, so the sleep setting
holds as before. Each version is tried once. A sleeping agent is not woken: its next
message starts the new claude. Whenever the claude started is not the one the agent ran
last, the relay logs `{"relay":"claude_reloaded","version":…,"from":…}`, which the app shows
as "Reloaded for Claude Code X". Works on Windows too.

**What a reload stops is started again** (`restore.go`): monitors, background shells with
no job, and scheduled jobs (jobs run on, and the relay holds wakeups). Before claude is
closed, for a new version or by `stop --reload` followed by `start --resume`, they are
written to `restore.json`. Once the new claude is idle the relay logs
`{"relay":"restore","id":…,"phase":"counting","left_ms":10000,"items":[…]}`; a device can
send `{"type":"jeansh_restore_cancel","item":"r2"}`, or with no item for all, and the first
word counts. Then claude is sent one user message asking for the same tool calls
(`phase: asking`, with the text in `asked`), and each item ends `restarted`, `failed`,
`not_restarted`, `skipped` or `cant` (`phase: done`). The relay runs and allows nothing
itself: claude's permission rules meet each call. A message a device sends during the
count goes first, and the count starts over. A plain `stop` restores nothing.

**Windows** has no jobs: the prefix is not set, and background tasks end with claude.

## Sleep and wake

An agent is idle when its last turn finished (a `result` was seen), no ask is
pending, no background task runs but jobs (above), no scheduled job is alive (see below) and
nothing was sent or printed for the idle time, counted from the later of the last
activity and the moment the last of those let go. Then claude's stdin is
closed (TERM after 5 s, KILL after 8 s) and, once the process is gone, the relay
logs `{"relay":"sleeping"}`. The relay, socket, log and clients stay; `list` says
`sleeping`. Only a *user* message wakes it (a `control_response` does not): the
relay logs `waking`, runs the same `startChild` with `--resume <session>` in meta's
cwd (`started` with `resumed:true`) and hands over the queued messages once and
in order, also when the message arrived while claude was still going down. A
failed wake logs `wake_failed` (with `lost_messages`) and the state becomes
`exited`. A sleeping relay with no client for 24 h (`JEANSH_AGENT_SLEEP_LINGER`)
exits, unless it still owes claude a job's end, a wakeup or going on after a usage limit; `start` without `--resume` then
resumes the session from meta.

### Sleeping is the user's to set, never to force (#578)

How long an agent may sit idle is a setting, not a command. `idle --default V`
sets the host's (`~/.config/jeansh/agent.json`), `idle --ws W --tab T --set V` one
agent's (kept in its meta as `idle_override`; `default` follows the host again), `V`
being `5m`, `1h`, any duration from 100 ms to 168 h, or `never` (= `0`, never
sleeps). The agent's own wins, then the host's, then `JEANSH_AGENT_IDLE`, then 15
minutes. `idle` alone prints the host's (`default_secs`, `default_set`). A running
relay re-reads them within a second and says `{"relay":"settings_changed","idle_set":…,
"idle_secs":…}` when an agent's changes: no restart. (`start --idle` still sets an
agent's own, for tests.) The `sleep` command and the relay's `sleep` hello are refused
unless the relay and the command run with `JEANSH_AGENT_TEST_SLEEP=1`.

A running agent whose relay is older than the setting cannot take `--set`. The
choice is kept beside its meta (an older relay rewrites meta without it) and the
answer is `{"code":"helper_too_old","saved":true}`, exit 1: it holds from the
agent's next relay on, after any stop and start. `list` shows it as `idle_set`
already; until then the old relay sleeps by the idle time it was started with.

Such a relay cannot take a newer helper by itself. Once it is asleep with
nothing in the background, the next `list`, `attach` or `start` puts the current
helper's relay in its place, asleep, on the same conversation and settings (not
on Windows). An awake or working relay is left alone. A `list` or
`attach` run with `JEANSH_AGENT_KEEP_OLD_RELAY` set leaves it for the next `start`:
the app on a Mac sets it for this machine, where a relay started from its own child
would end with the app's background activity (it runs `start` as a launchd job).

`list` gives each agent `idle_secs` (0 = never), `idle_set` (its own, if any), and for
a running one `bg` (background tasks), `cron` (scheduled jobs), `sleep_at` (unix ms it
will sleep, absent while something holds it or it never does), `next_run` (unix ms its
soonest scheduled job runs, absent when none says) and `restart_pending`.
For a running one it also gives `turn` (true while a turn runs, false between turns)
and `asking` (permission asks nobody has answered, absent when none). An agent
started by an older jeansh-agent has no `turn`: it is not known whether it works.

Scheduled jobs (CronCreate, `/loop`, ScheduleWakeup) are session-only in claude, so
closing it to sleep would end them. Claude prints no event for them (measured on
2.1.353), so the relay reads the calls and their answers: `Scheduled recurring job ID`,
`Scheduled one-shot task ID … Next run: Dec 22 12:21am`, `Next wakeup scheduled for
00:22:00 (in 113s)`, `Cancelled job ID`, and CronList's one line a job, which replaces what
it knew. A recurring job lasts until cancelled (or 30 days), a one-shot one until its time
plus `JEANSH_AGENT_CRON_GRACE` (90 s). The turn a job starts is a turn like any other.

**What the schedule tab reads.** The relay keeps, for each job, its `id`, `kind` (`cron`
or `wakeup`), `recurring`, `pattern` (the cron expression, from the call), `human` (claude's
words for it, "Every minute"), `prompt`, `created`, `next` (unix ms: a recurring job's from
the expression, to the second; a one-shot's from claude's answer, to the minute) and its
`runs`. Claude lists no jobs to anyone outside (`list_scheduled_tasks` and the like answer
`unsupported_request` over the control protocol) and a fire's one stream event,
`system/command_lifecycle` (`started` with `wakeup_source`, then `completed`), names neither
job nor prompt. So when a fire completes the relay reads its prompt from the transcript, the
newest user line with `isMeta`, and gives the run (`at`, `seq`: the log's seq of the
`started` event, which is where the turn begins; `uuid`: that transcript line) to the job
with that prompt, the one due first if several have it; a fire it cannot match is kept
in `unmatched_runs`. A run also says how its turn went, from the `result` event between
`started` and `completed`: `result` (its answer, one line, at most 200 characters) and
`failed` (an error, or a fire that was cancelled). A one-shot job that has run, a cancelled one and one that expired go to
the history (`past`, the last 30, state `fired`, `cancelled`, `expired` or `ended`).
Cancelling is claude's to do (`CronDelete`), so a device asks the agent in a message.

The whole picture is `{"relay":"schedules","jobs":[…],"past":[…],"unmatched_runs":[…]}`, a
logged relay event whenever it changes, and a banner (seq 0) to a device that attaches.
`schedules --ws W --tab T` prints the same JSON from `schedules.json`, which the relay
writes in the agent's folder and an agent started again reads back (its jobs end with the
process; the history stays).

**Peers.** Who an agent talks with is read from its session's transcript, where claude keeps
both directions: a user line with `origin` `{"kind":"peer","from":ADDRESS,"name":NAME,
"body":TEXT}` is a message another session sent it; an assistant `SendMessage` call whose
answer was no error and did not say `success: false` (with or without `is_error`) is one it sent (a broadcast to `*` is not a session and is left out).
A session is one row: a received message goes by `name` (by `from` where an older claude
writes no name) and previews `body` (else its text without claude's wrapper), and a send
to an address seen with a name in that transcript counts under the name. An address never
seen with one reads `Unnamed session`, a row each; it is never shown raw.
`peers --ws W --tab T [--limit N]`
prints `{"peers":[{name, direction (in|out|both), last_at (unix ms), count (both ways),
last_preview (200 characters, plain text), uuid (the newest message's transcript line),
ws, tab}]}` (`ws` and `tab` only where exactly one agent of this host was started under that
name, or exactly one of those sharing it is running),
newest first, at most 50, names compared without case. The relay says the same as
`{"relay":"peers","peers":[…]}` when it changes (it rereads the transcript tail, at most twice
a second and never holding its lock, when a turn begins and when one ends; a peer's message is
written to the transcript when it is taken) and sends it as a banner to a device that attaches.
A message claude holds or refuses (`crossSessionInbound`) is never in the transcript, so is never
listed. One that arrives while a turn runs is kept as a `queued_command` attachment with
that origin, and counts like a user line.

`peermessages --ws W --tab T [--of UUID] [--name N]` prints
`{"messages":[{direction (in|out), at (unix ms), text (whole, its lines kept), show}],"more"}`,
oldest first, for the one session that the line `--of` is a message with (else the one called
`--name`). It reads the whole transcript, so it is for one session when its view opens, never
with the list. `show` is the line the conversation shows the message at: a sent one's own, and
for a received one, which the conversation does not draw, the first thing drawn after it (else
the last before). At most the newest 500 and about 1 MiB of text; `more` says older ones were
left out.

**taskfollow.** `taskfollow --session S --task T [--ws W --tab A] [--lines N | --from BYTE]
[--quiet D]` streams a background task's output file as `tasktail` finds it (by ids alone,
the same checks): the last N lines (default 20; `--from` starts at a byte instead), then each
complete line as it is written (a long line cut at 2000 characters; a half line waits for its
end). With `--ws` and `--tab` it ends when the agent's relay no longer lists the task
(`hello` cmd `taskrunning`), after reading the file to its end; a task claude has not
listed yet is given 3 s. Without them it ends when the file has been quiet for `--quiet`
(never by default) or its reader is gone. A task with no file ends at once, printing nothing.

A restart for a new permission mode (`jeansh_restart`) while background tasks or
scheduled jobs hold the agent is not refused: the relay logs `{"relay":"restart_deferred",
"permission_mode":M,"waiting_for":…,"tasks":N,"scheduled":N}` (a device that attaches
later gets it as a banner), keeps `restart_pending` in meta and applies it by itself as
soon as nothing holds the agent (`restarted`, `started`). A turn in progress or a pending
ask still refuses it.

## Waking a sleeping agent for another session's message (#569)

Claude Code sends a message by looking the receiver up in
`~/.claude/sessions` and writing to the socket its entry names. A sleeping
agent has no process and no entry, so the sender is told "No agent named X is
reachable". Nothing is registered for it and no message passes through the
relay; instead a hook on the **sender** wakes the agent first:

- `hook presend` is a PreToolUse hook on `SendMessage`. It reads
  `tool_input.to` (a name, or `name [ref]`, the ref cut), looks for a sleeping
  or waking agent of this host with that name, tab id or `ws/tab`, sends its
  relay `hello` with `cmd: "wake"` (the relay wakes as it does for a user
  message, `--resume`), and waits until a `sessions/*.json` entry of the
  agent's session answers a connection on its `messagingSocketPath` (10 s,
  `JEANSH_AGENT_HOOK_WAIT`). It always exits 0, so a send is never blocked;
  a failed wake prints a `systemMessage` ("could not wake X: …") and a line in
  the agent's `diag.log`. Anything that is not a sleeping agent returns at
  once.
- `hook listagents` is a PostToolUse hook on `ListAgents`: it adds the sleeping
  agents to the answer as `additionalContext`, since they are not listed.
- Agents started by the relay get both through `--settings
  <data>/claude-hooks.json`. For a person's own sessions,
  `hook install | uninstall | status [--file F]` merges the two entries into
  `${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json`: every other key is kept, the
  old file is kept as `settings.json.jeansh-bak`, a file that is not a JSON
  object is left alone with an error, and `uninstall` removes only these
  entries. The app asks before the first install on a host.

Measured on Claude Code 2.1.352: PreToolUse fires for SendMessage, a hook may
take longer than 10 s without the send failing, wake plus ready takes about a
second. Messages between sessions of different permission modes can still be
held by Claude Code for the receiver's approval.

## Where the relay starts (macOS and the Keychain)

macOS keeps Claude Code's sign-in in the login Keychain, which follows the
security session. A relay started from an SSH login (detached, ppid 1) cannot
read it: its claude says "Not logged in" where the same claude in the user's own
tmux is signed in. So `start` runs `_serve` as a session of the running tmux
server (`tmux new-session -d -s jeansh-relay-<ws>-<tab>`) when `--via` /
`JEANSH_AGENT_VIA` says `tmux`, or, by default (`auto`), on macOS when a tmux
server is up. With no server, on other systems, or with `--via direct`, the relay
is started as before. Only `JEANSH_*`, `CLAUDE_CONFIG_DIR`, `PATH` and `HOME` are
passed on, never a secret.

## The environment agent child processes get

On top of HOME, USER, LOGNAME, TMPDIR, the locale and PATH from the login shell
(`$SHELL -lc`), the relay runs `$SHELL -lic` once, as an interactive login
shell, and gives child processes (Claude, ACP/agy, and HTTP `run_command`)
both its `PATH` (merged ahead of the login and inherited `PATH`, deduplicated,
with `$HOME/.local/bin` included when it exists on disk) and every non-session
variable that shell exports and the relay's own environment lacks: what a
terminal of the user's has after `~/.zshrc` and the profile, such as CLI tools
in `~/.local/bin`, tokens, or a config folder. The relay's own values win for
non-PATH variables, explicit Wren overrides (such as `claude-api:<id>`
credentials) win over everything, and nothing of one terminal session (`PWD`,
`SHLVL`, `TMUX`, `SSH_*`, `TERM_*`, ...) is taken. Values are never logged;
`diag.log` has the names as `interactive_login_env_added=A,B`.
`JEANSH_AGENT_LOGIN_ENV=off` skips the interactive probe; Windows has none.
