# Profiling a dev build

See over time where jeansh-agent spends CPU, memory and waits, on this Mac only.
A [Pyroscope](https://github.com/grafana/pyroscope) here takes the profiles and
draws them. Nothing is sent anywhere else, and no released build has any of it.

It takes two programs: jeansh-agent, all the time, and the app's Dart code, a
minute at a time.

## Start and stop the server

```sh
tools/pyroscope/up.sh      # http://127.0.0.1:4040
tools/pyroscope/down.sh
```

`up.sh` downloads the official macOS release (checksum pinned), starts it with
every port on 127.0.0.1 and usage reporting off, and stops it again if it
listens anywhere else. It is not a system service: a restart of the Mac ends it.

| Variable | Default | Meaning |
|---|---|---|
| `WREN_PYROSCOPE_PORT` | `4040` | web page and ingest; the next three ports are used too |
| `WREN_PYROSCOPE_DIR` | `~/Library/Application Support/wren-pyroscope` | binary, profiles, log |
| `WREN_PYROSCOPE_KEEP` | `72h` | how long profiles are kept, read at start |

Anyone who can sign in to this Mac can read the profiles: the port has no
password.

## Profile jeansh-agent

Two things must both be true: the helper was built with `-tags pyroscope`, and
it runs with `JEANSH_AGENT_PYROSCOPE=http://127.0.0.1:4040`. Any other address
is refused (`localhost` too).

### Build

Stamp the version the installed helper says (`version`, plus `-` and `pre` when
there is one), or the app replaces yours with the release at the next connect:

```sh
~/.local/share/jeansh/jeansh-agent version
cd agent
go build -tags pyroscope -trimpath -ldflags "-s -w -X main.Version=X.Y.Z" \
  -o /tmp/jeansh-agent-profiling .
```

### Run

To try it without touching the helper you work with, give it a home of its own
and run its commands by hand (`agent/README.md`).

To profile your own agents, keep the released helper aside and put yours in its
place:

```sh
cd ~/.local/share/jeansh
cp jeansh-agent jeansh-agent.release
mv /tmp/jeansh-agent-profiling jeansh-agent
```

Then give the variable to whatever starts the agents, and start or restart the
agent in the app (one that already runs keeps the helper it has):

- agents reached over SSH: `export JEANSH_AGENT_PYROSCOPE=…` in `~/.zshenv`;
- "This machine": `launchctl setenv JEANSH_AGENT_PYROSCOPE http://127.0.0.1:4040`,
  then quit and open the app (this way has not been tried yet).

Back to the release: `mv jeansh-agent.release jeansh-agent`, take the variable
away (`launchctl unsetenv JEANSH_AGENT_PYROSCOPE`), restart the agents.

### What arrives

Every 10 seconds, from the commands that stay running: `kind` = `relay`,
`attach`, `index`, `db-bridge`, `mcp-db`, `taskfollow`. The only labels are
`kind` and `version`: no host, workspace or folder.

| Profile type | What a wide bar means |
|---|---|
| `process_cpu` | CPU time (sampled 100 times a second; an idle relay has almost none) |
| `memory` `alloc_space`, `alloc_objects` | allocated in the range: work for the garbage collector |
| `memory` `inuse_space`, `inuse_objects` | held at each push |
| `goroutines` | goroutines alive at each push |
| `mutex` `delay`, `contentions` | waiting for a lock another goroutine holds |
| `block` `delay`, `contentions` | any blocking, waits on channels and `select` too |

`inuse_*` and `goroutines` are pictures taken every 10 s, and a time range adds
them up: compare their shapes, not their totals. `block` is mostly idle waiting,
which is normal. Look at `mutex` for a lock that is in the way.

## Profile the app's Dart code

A profile build can send the last minute of its UI isolate. Not all the time:
the Dart VM stops that isolate while it hands its samples over, so a minute is
taken when you ask, or by itself once something was slow and you are away.

### Build and start

The build has the same bundle id as the installed Wren, so give a copy its own:
it then has hosts, settings and keychain entries of its own.

```sh
flutter build macos --profile \
  --dart-define=MACOS_KEYCHAIN_SERVICE=dev.triasbrata.sshbox.profile \
  --dart-define=WREN_PERF=true \
  --dart-define=WREN_PYROSCOPE=http://127.0.0.1:4040
A="$PWD/build/Wren Profile.app"; rm -rf "$A"
ditto build/macos/Build/Products/Profile/Wren.app "$A"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier dev.triasbrata.sshbox.profile' \
  -c 'Set :CFBundleName Wren Profile' "$A/Contents/Info.plist"
codesign --force --sign - --entitlements macos/Runner/DebugProfile.entitlements "$A"

tools/pyroscope/up.sh
open -n --env FLUTTER_ENGINE_SWITCHES=2 \
  --env FLUTTER_ENGINE_SWITCH_1=enable-dart-profiling \
  --env FLUTTER_ENGINE_SWITCH_2=dart-flags=--profile_period=4000 "$A"
```

All of these are needed: the profile build, the two `--dart-define`s, and the
three `--env`s at every start (a double click starts it with the profiler off,
and a save then answers "Not saved"). The engine only looks for
`enable-dart-profiling`: writing `=false` after it still turns it on.
`--profile_period=4000` samples 250 times a second, so that the VM's buffer
holds the whole minute. Terminals the app opens inherit the three variables.

A profile build also has the Dart VM service on, on 127.0.0.1 behind a token it
makes at each start. It lets a program that knows the token run code in the
app: this is why no released build is a profile build.

### Save a minute

- **By hand:** ⌘⌥S, or "Save the last minute" under the performance overlay.
  The app stops for about half a second and then says whether it was saved.
  With no Pyroscope running it says so and does not stop.
- **By itself:** after a frame over 50 ms, or 20 frames within a minute that
  each took more than two of the screen's frame times, once nothing was typed
  or clicked and no such frame was drawn for 3 seconds. A blinking caret or a
  terminal that prints does not put it off, so it may stop such a picture for
  the half second. At most once in 5 minutes. If the app is not left at rest
  soon enough, the slow moment drops out of the VM's minute and nothing is
  taken.

The overlay's log gets a `profile` line for each, and the frames that met the
stop are in neither its counts nor its `slow` lines.

### What arrives

Service `wren`, profile type `process_cpu`, with the labels `version`, `screen`
(the kind of screen, as in the log) and `asked` (`hand` or `slow`). No host,
file or session name is a label, and source paths start at their package or at
`lib/`, without your home folder. Each save is one profile, placed where its
minute began.

It holds what ran on the UI isolate: the app's and Flutter's Dart functions,
and the native code on the same thread. It does not hold the raster thread
(Metal, see below) or other isolates: the SSH connections run on their own.

## Read a flame graph

Pick the service `jeansh-agent` or `wren`, a profile type and a time range. Each bar is a
function; the bar under it is one it called. **Width is the share** of the time,
bytes or count. Left to right means nothing: it is not a timeline.

- `total` counts a function with everything it called, `self` only its own.
  Sort the table by `self` to find where the work is really done.
- Click a bar to zoom into it. Search marks a name wherever it appears.
- The graph above the flame graph is the timeline: pick the slow moment there.

## Compare two times

The web page has no compare view: two browser tabs with two ranges do for a
look. For numbers, take `profilecli` from the same
[release](https://github.com/grafana/pyroscope/releases) as the server
(`profilecli_<version>_darwin_arm64.tar.gz`), save the two ranges and let Go
subtract them:

```sh
q='--query={service_name="jeansh-agent",kind="relay"}'
t=--profile-type=process_cpu:cpu:nanoseconds:cpu:nanoseconds
profilecli query profile "$q" $t --from=now-2h --to=now-1h --output=pprof=before.pb.gz
profilecli query profile "$q" $t --from=now-1h --to=now    --output=pprof=after.pb.gz
go tool pprof -top -diff_base=before.pb.gz after.pb.gz
```

`go tool pprof -http=127.0.0.1:0 -diff_base=before.pb.gz after.pb.gz` draws it:
red grew, green shrank. A file that is there already is not overwritten.

## The native part: Metal, Impeller, Swift

Neither the agent's profiles nor the Dart ones see it. With the app's process id
(`pgrep -x Wren`):

```sh
sample <pid> 10 -file /tmp/wren.sample.txt     # call stacks of every thread
xcrun xctrace record --template 'Time Profiler'      --attach <pid> --time-limit 30s --output /tmp/cpu.trace
xcrun xctrace record --template 'Metal System Trace' --attach <pid> --time-limit 30s --output /tmp/gpu.trace
open /tmp/cpu.trace                            # in Instruments
footprint <pid>                                # memory, by kind
```

## What profiling costs

The app's Dart side, measured with a small stand-in app (Flutter 3.47.2, M1,
about 0.6 of a core busy), not with Wren:

- Profiler on: 0 to 4% more CPU, some tens of MB more memory.
- A save: the UI isolate stops for about half a second (0.4 to 0.55 s), and the
  app kept about 60 MB more memory after the first one (one run).

jeansh-agent, on an M1, with a relay of its own and `agent/internal/fakeclaude` as claude:

- Released helper: no difference in size on macOS and Linux, 2.5 KB on Windows.
  A `-tags pyroscope` build is about 0.4 MB (4%) bigger.
- 8000 messages through one relay, five runs each: 4.0 s of CPU with the
  released helper, 4.3 s profiling (medians). Runs of the same thing differed by
  more than that (3.2 to 5.4 s). The pusher was 0.4% of the sampled CPU.
- An idle relay over 5 minutes: 0.6 s of CPU released, 1.1 s profiling (0.2% and
  0.4% of one core).
- Memory: 5 to 9 MB more resident while pushing.
