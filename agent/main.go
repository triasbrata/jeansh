// jeansh-agent keeps Claude Code agents alive on a host, independent of the
// app that started them. See README.md in this folder for the protocol.
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"os"
)

// Version is the program's version; Protocol is bumped whenever the
// attach/envelope format changes in a way an older app cannot read.
const Protocol = 1

// features names what a newer helper can do that an app has to ask about
// first: `history` (its verbs), `tail` (attach --tail) and `bring` (`import
// adopt` safe to take a running session over with, and what `import list`
// says for it) and `limit` (going on by itself after a usage limit).
var features = []string{"history", "tail", "bring", "limit", "backends", "switch_backend", "providers", "daemon_grpc"}

// Version is stamped by tools/build_agent.sh with the release's X.Y.Z
// (-ldflags -X main.Version=…), so an app of that release finds the same
// number here. A build with none says "dev", which the app does not read as a
// version at all, so such a build is replaced by the release's on the next
// connect rather than ever looking up to date.
var Version = "dev"

func main() {
	os.Exit(run(os.Args[1:]))
}

func run(args []string) int {
	if len(args) == 1 && args[0] == "-argv-stdin" {
		a, err := argvFromStdin()
		if err != nil {
			return fail(2, "-argv-stdin: %v", err)
		}
		args = a
	}
	if len(args) == 0 {
		return usage()
	}
	forceDaemon := false
	for len(args) > 0 && (args[0] == "--daemon" || args[0] == "-daemon") {
		forceDaemon = true
		args = args[1:]
	}
	if len(args) == 0 {
		return usage()
	}
	rest := args[1:]
	// Nothing in a released helper (profile_off.go).
	defer profileStart(args[0])()
	switch args[0] {
	case "version":
		return printJSON(versionAnswer())
	case "backends":
		return cmdBackends(rest)
	case "providers":
		return cmdProviders(rest)
	case "start":
		if code, handled := tryDaemonStart(rest, forceDaemon); handled {
			return code
		}
		return cmdStart(rest)
	case "_serve":
		return cmdServe(rest)
	case "attach":
		if code, handled := tryDaemonAttach(rest, forceDaemon); handled {
			return code
		}
		return cmdAttach(rest)
	case "list":
		if code, handled := tryDaemonList(rest, forceDaemon); handled {
			return code
		}
		return cmdList(rest)
	case "stop":
		if code, handled := tryDaemonStop(rest, forceDaemon); handled {
			return code
		}
		return cmdStop(rest)
	case "ws":
		if code, handled := tryDaemonWS(rest, forceDaemon); handled {
			return code
		}
		return cmdWS(rest)
	case "sleep":
		return cmdSleep(rest)
	case "idle":
		return cmdIdle(rest)
	case "limit":
		return cmdLimit(rest)
	case "handover":
		return cmdHandover(rest)
	case "import":
		return cmdImport(rest)
	case "search":
		return cmdSearch(rest)
	case "_index":
		return cmdIndex(rest)
	case "transcript":
		return cmdTranscript(rest)
	case "prompts":
		return cmdPrompts(rest)
	case "history":
		return cmdHistory(rest)
	case "picture":
		return cmdPicture(rest)
	case "tasktail":
		return cmdTaskTail(rest)
	case "taskfollow":
		return cmdTaskFollow(rest)
	case "schedules":
		return cmdSchedules(rest)
	case "peers":
		return cmdPeers(rest)
	case "peermessages":
		return cmdPeerMessages(rest)
	case "subagents":
		return cmdSubAgents(rest)
	case "subagent":
		return cmdSubAgent(rest)
	case "gitprobe":
		return cmdGitProbe(rest)
	case "gitdiff":
		return cmdGitDiff(rest)
	case "exclude":
		return cmdExclude(rest)
	case "files":
		return cmdFiles(rest)
	case "gitlist":
		return cmdGitList(rest)
	case "hook":
		return cmdHook(rest)
	case "login":
		return cmdLogin(rest)
	case "db":
		return cmdDB(rest)
	case "db-bridge":
		return cmdDBBridge(rest)
	case "bridge":
		return cmdBridge(rest)
	case "daemon":
		return cmdDaemon(rest)
	case "mcp-db":
		return cmdMCPDB(rest)
	case "mcp-history":
		return cmdMCPHistory(rest)
	case "mcp-bus":
		return cmdMCPBus(rest)
	case "jobs":
		return cmdJobs(rest)
	case "_sh":
		return cmdShim(rest)
	case "_job":
		return cmdJobStart(rest)
	case "_jobrun":
		return cmdJobRun(rest)
	}
	return usage()
}

func usage() int {
	fmt.Fprintln(os.Stderr, `usage: jeansh-agent <command>
  version
  backends
  providers list | set | remove --id ID
  start  --ws W --tab T --cwd DIR [--name N] [--model M] [--permission-mode M] [--backend B | --provider P] [--resume ID] [--idle DUR] [-- claude args]
  attach --ws W --tab T [--from SEQ] [--label L] [--tail BYTES]
  list   [--ws W]
  stop   --ws W --tab T
  idle   --default V | --ws W --tab T [--set V]   (V: 5m, 1h, never; default for an agent follows the host)
  limit  [--default on|off]                        (go on by itself when the usage limit resets)
  handover --ws W --tab T [--to B] [--cwd DIR] [--session S] [--reason R] [--max-diff N] [--max-tokens N] [--max-job-lines N] [--no-freeze] [--no-persist] [--format json|markdown|envelope]
  import list [--cwd P] [--folder P]... [--ws W --tab T --peer NAME] | status --session S | adopt --session S --ws W --tab T [--name N] [--stop] [--force]
  transcript --session S [--max BYTES]
  history open --session S [--tail N] | page --session S --before ID|--after ID [--limit N]
          jump --session S --id ID [--around N] | prompts|changes --session S
  tasktail --session S --task T [--lines N] [--max BYTES]
  taskfollow --session S --task T [--ws W --tab T] [--lines N | --from BYTE] [--quiet D]
  schedules --ws W --tab T
  peers --ws W --tab T [--limit N]
  peermessages --ws W --tab T [--of UUID] [--name N]
  subagents --session S | subagent --session S --file agent-ID [--max BYTES]
  search [--ws W] [--limit N] [--] QUERY
  gitprobe --cwd DIR | gitdiff --cwd DIR --file F | gitlist --cwd DIR --dir D
  files --cwd DIR [--max N] | exclude --cwd DIR --pattern P
  ws list | get ID | put ID [--if-updated TS] | delete ID
  jobs list|stop|tail --ws W --tab T [--id ID] [--lines N]
  db grants|grant|revoke --ws W [--tab T] [--fp F] | db-bridge --label L | mcp-db --ws W --tab T
  bridge [--sock PATH] (pipe stdin/stdout to the local daemon Unix socket)
  daemon [install|uninstall|status|restart|stop] [--sock PATH] (run or manage the persistent host daemon)
  mcp-history --ws W --tab T
  mcp-bus --ws W --tab T [--token TOK] [--bus-sock PATH]
  hook presend | listagents | session-start (Claude Code hooks) | install | uninstall | status [--file F]
  login [--backend claude|agy] (claude auth login or agy login --no-browser on this host, its words on stdout, what is typed on stdin)`)
	return 2
}

// maxArgvLine bounds the argument line of -argv-stdin.
const maxArgvLine = 4 << 20

// argvFromStdin reads the arguments as the first line of stdin: a JSON array
// of strings, or an object {"argv":[…],"stdin":"…"} whose stdin is what the
// command reads and is then at its end (an exec channel cannot say
// end-of-input, so a command that reads to the end gets it here). With the
// array form the rest of stdin is the command's own, live: what `attach`
// needs. A shell that is not sh (cmd.exe, PowerShell: a Windows OpenSSH
// login) then needs no quoting at all, whatever the arguments hold: the one
// command line is the program's path and `-argv-stdin`.
func argvFromStdin() ([]string, error) {
	br := bufio.NewReaderSize(os.Stdin, 64<<10)
	line, err := br.ReadBytes('\n')
	if err != nil && (err != io.EOF || len(line) == 0) {
		return nil, fmt.Errorf("no argument line")
	}
	if len(line) > maxArgvLine {
		return nil, fmt.Errorf("argument line over 4 MiB")
	}
	var args []string
	var embedded *string
	var obj struct {
		Argv  []string `json:"argv"`
		Stdin *string  `json:"stdin"`
	}
	switch {
	case json.Unmarshal(line, &args) == nil:
	case json.Unmarshal(line, &obj) == nil && obj.Argv != nil:
		args, embedded = obj.Argv, obj.Stdin
	default:
		return nil, fmt.Errorf("the first line is not a JSON array of strings")
	}
	pr, pw, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	go func() {
		if embedded != nil {
			io.WriteString(pw, *embedded)
		} else {
			io.Copy(pw, br)
		}
		pw.Close()
	}()
	os.Stdin = pr
	return args, nil
}
