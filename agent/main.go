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
	rest := args[1:]
	switch args[0] {
	case "version":
		return printJSON(map[string]any{"version": Version, "protocol": Protocol})
	case "start":
		return cmdStart(rest)
	case "_serve":
		return cmdServe(rest)
	case "attach":
		return cmdAttach(rest)
	case "list":
		return cmdList(rest)
	case "stop":
		return cmdStop(rest)
	case "ws":
		return cmdWS(rest)
	case "sleep":
		return cmdSleep(rest)
	case "import":
		return cmdImport(rest)
	case "search":
		return cmdSearch(rest)
	}
	return usage()
}

func usage() int {
	fmt.Fprintln(os.Stderr, `usage: jeansh-agent <command>
  version
  start  --ws W --tab T --cwd DIR [--name N] [--model M] [--permission-mode M] [--resume ID] [--idle DUR] [-- claude args]
  attach --ws W --tab T [--from SEQ] [--label L]
  list   [--ws W]
  stop   --ws W --tab T
  sleep  --ws W --tab T | --all-idle
  import list [--cwd P] | adopt --session S --ws W --tab T [--name N] [--stop] [--force]
  search [--ws W] [--limit N] [--] QUERY
  ws list | get ID | put ID [--if-updated TS] | delete ID`)
	return 2
}

// maxArgvLine bounds the argument line of -argv-stdin.
const maxArgvLine = 1 << 20

// argvFromStdin reads the arguments as the first line of stdin, a JSON array of
// strings, and leaves the rest of stdin for the command to read. A shell that
// does not run `sh` (cmd.exe, PowerShell: a Windows OpenSSH login) then needs
// no quoting at all, whatever the arguments hold: the one command line is
// the program's path and `-argv-stdin`.
func argvFromStdin() ([]string, error) {
	br := bufio.NewReaderSize(os.Stdin, 64<<10)
	line, err := br.ReadBytes('\n')
	if err != nil && (err != io.EOF || len(line) == 0) {
		return nil, fmt.Errorf("no argument line")
	}
	if len(line) > maxArgvLine {
		return nil, fmt.Errorf("argument line over 1 MiB")
	}
	var args []string
	if json.Unmarshal(line, &args) != nil {
		return nil, fmt.Errorf("the first line is not a JSON array of strings")
	}
	pr, pw, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	go func() {
		io.Copy(pw, br)
		pw.Close()
	}()
	os.Stdin = pr
	return args, nil
}
