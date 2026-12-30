import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_pty/flutter_pty.dart';

import '../data/secret_store.dart';
import '../files/file_browser.dart';
import '../agent/agent_cli.dart' show agentQuote;
import '../agent/agent_program.dart' show agentProgramToken, parseWindowsShell;
import '../files/local_file_browser.dart';
import '../files/sftp_file_browser.dart' show SftpFileBrowser;
import '../models/host_profile.dart';
import '../telemetry/app_log.dart';
import 'local_process.dart' show macCoalitions, macEnvironment;
import 'terminal_session.dart';
import 'open_command.dart';
import 'tmux.dart';

/// The host a local shell runs on: this machine. Saved nowhere — it is made
/// fresh each time and never reaches [HostRepository], so it cannot be edited,
/// deleted or duplicated like a real host.
///
/// The id is fixed so [SessionManager.resume] finds the shell already open on
/// it, the way it does for a saved host.
HostProfile localHost() => HostProfile(
  id: localHostId,
  label: 'Local shell',
  host: 'localhost',
  username: _userName(),
);

const localHostId = 'local';

/// What a shell of this machine's own is, where a saved host has
/// `user@host:port`: nothing is logged in to over SSH.
String localShellDetail(HostProfile host) {
  final platform = defaultTargetPlatform;
  if (wslDistroOf(host.id) != null) {
    return ['WSL', if (host.useTmux) 'tmux'].join(' · ');
  }
  final shell = platform == TargetPlatform.windows
      ? 'PowerShell'
      : Platform.environment['SHELL']?.split('/').last ?? 'shell';
  return ['This machine', shell, if (host.useTmux) 'tmux'].join(' · ');
}

/// This machine as an Agent mode host (issue #516): the same id as
/// [localHost], so what it counts and resumes is this machine's, but named for
/// the window and the install question, with no tmux or pane record for its
/// anchor shell — the agents' terminals ask tmux themselves.
HostProfile localAgentHost() => localHost().copyWith(
  label: 'This machine',
  agentMode: true,
  useTmux: false,
  recordPanes: false,
);

/// A WSL distro on this Windows machine, as a host of its own: each distro
/// counts and resumes its own shells, as a saved host does. Saved nowhere,
/// like [localHost].
HostProfile wslHost(String distro) => HostProfile(
  id: '$_wslPrefix$distro',
  label: distro,
  host: 'localhost',
  username: _userName(),
);

const _wslPrefix = 'wsl:';

/// The distro a [wslHost] id names, and null for any other host's.
String? wslDistroOf(String hostId) =>
    hostId.startsWith(_wslPrefix) ? hostId.substring(_wslPrefix.length) : null;

/// Whether [hostId] is one of this machine's own shells, [localHost] or a
/// [wslHost], rather than a saved host.
bool isLocalHostId(String hostId) =>
    hostId == localHostId || wslDistroOf(hostId) != null;

/// Opens nothing, and says why: a tab of this machine's own shells brought
/// back where there can be none — a Local shell on a phone, a WSL one off
/// Windows — rather than one that vanishes.
class RefusedTransport implements SessionTransport {
  const RefusedTransport(this.reason);

  final String reason;

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async => throw SshSessionException(reason);
}

/// `USER` on a Mac or Linux, `USERNAME` on Windows.
String _userName() =>
    Platform.environment['USER'] ?? Platform.environment['USERNAME'] ?? 'local';

/// Windows' own wsl.exe, by its full path: a bare name is looked for in the
/// app's folder and the working directory before System32 is reached.
String wslExecutable([Map<String, String>? env]) =>
    '${(env ?? Platform.environment)['SystemRoot'] ?? r'C:\Windows'}'
    r'\System32\wsl.exe';

/// The WSL distros installed on this machine, by name, as
/// `wsl.exe --list --quiet` gives them — and none at all anywhere but Windows,
/// where nothing is run. [windows] and [run] are for tests.
///
/// Empty too when there is no WSL to ask, or no distro in it: wsl.exe then
/// prints how to install one and exits with an error, and a card for a shell
/// that would die at once is worse than no card.
Future<List<String>> wslDistros({
  bool? windows,
  Future<ProcessResult> Function(String executable, List<String> arguments)?
  run,
}) async {
  if (!(windows ?? Platform.isWindows)) return const [];
  try {
    final result = await (run ?? _runForBytes)(wslExecutable(), const [
      '--list',
      '--quiet',
    ]);
    if (result.exitCode != 0) return const [];
    return parseWslDistros(result.stdout as List<int>);
  } on ProcessException {
    // No wsl.exe: Windows without the WSL feature at all.
    return const [];
  }
}

Future<ProcessResult> _runForBytes(String executable, List<String> arguments) =>
    Process.run(
      executable,
      arguments,
      stdoutEncoding: null,
      stderrEncoding: null,
    );

/// The distro names in what `wsl.exe --list --quiet` printed.
///
/// wsl.exe writes UTF-16LE, with or without a byte order mark, unless
/// `WSL_UTF8=1` makes it UTF-8: UTF-8 text never holds a NUL, and UTF-16 of a
/// distro name is half NULs, so the NULs tell the two apart.
///
/// Only what can be a distro name is kept — letters, digits, `.`, `-` and
/// `_`, which is all WSL allows in one — so a line of an install message is
/// never taken for a distro. Docker Desktop's and Rancher Desktop's own
/// distros are left out, as Windows Terminal leaves them out: they are the
/// engines behind those apps, with no shell for a person.
List<String> parseWslDistros(List<int> bytes) {
  final text = bytes.contains(0)
      ? String.fromCharCodes([
          for (var i = 0; i + 1 < bytes.length; i += 2)
            bytes[i] | bytes[i + 1] << 8,
        ])
      : utf8.decode(bytes, allowMalformed: true);
  return [
    for (final line in LineSplitter.split(text.replaceAll('\uFEFF', '')))
      if (_distroName.hasMatch(line.trim()) &&
          !line.trim().startsWith('docker-desktop') &&
          !line.trim().startsWith('rancher-desktop'))
        line.trim(),
  ];
}

final _distroName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');

/// Git for Windows' `bash.exe`, which Claude Code needs on Windows anyway
/// and which gives this machine the `sh` the agent's scripts are written in:
/// Claude Code's own `CLAUDE_CODE_GIT_BASH_PATH` first, then where Git's
/// installer puts it. Null when there is none. [exists] is for tests.
String? windowsGitBash(
  Map<String, String> env, {
  bool Function(String)? exists,
}) {
  final has = exists ?? (String p) => File(p).existsSync();
  final own = env['CLAUDE_CODE_GIT_BASH_PATH'];
  if (own != null && own.isNotEmpty && has(own)) return own;
  for (final base in [
    env['ProgramFiles'],
    env['ProgramW6432'],
    env['ProgramFiles(x86)'],
    if (env['LOCALAPPDATA'] != null) '${env['LOCALAPPDATA']}\\Programs',
  ]) {
    if (base == null || base.isEmpty) continue;
    for (final tail in [r'\Git\bin\bash.exe', r'\Git\usr\bin\bash.exe']) {
      if (has('$base$tail')) return '$base$tail';
    }
  }
  return null;
}

/// `WSLENV` naming [names] too, so Windows hands them into WSL: a WSL shell
/// sees only the Windows variables that list names. What was there already
/// stays, with its flags.
@visibleForTesting
String wslEnv(String? current, Iterable<String> names) {
  final kept = [
    for (final entry in (current ?? '').split(':'))
      if (entry.isNotEmpty) entry,
  ];
  final named = {for (final entry in kept) entry.split('/').first};
  return [
    ...kept,
    for (final name in names)
      if (named.add(name)) name,
  ].join(':');
}

/// Starts this Mac's tmux server as a launchd job of its own when none runs
/// (#1042). A server the app forks stays in the app's coalition, so macOS
/// counts it as Jeansh's background activity, and closing that ends every
/// session with it. A server already running, the user's own or ours, is left
/// as it is, and clients attach to it as before.
///
/// The job runs once: not at login (its plist is in no LaunchAgents folder),
/// never restarted (no `KeepAlive`), and taken off launchd again as soon as
/// the server is up, which it outlives. Where launchd will not have it, the
/// command starts the server itself, as before, and the app log says so.
///
/// As its own job the server answers for itself to macOS privacy (TCC): the
/// app's grants no longer cover what runs inside it.
class LaunchdTmuxServer {
  LaunchdTmuxServer({
    this.launchctl = '/bin/launchctl',
    this.serverWait = const Duration(seconds: 5),
  });

  /// The app's one, so that tabs connecting together start one server.
  static final shared = LaunchdTmuxServer();

  final String launchctl;

  /// How long the server is waited for once launchd has the job.
  final Duration serverWait;

  Future<void>? _starting;

  /// A server up before the command that is about to run, in [environment],
  /// which the server and so every pane gets. Never throws.
  Future<void> ensure(Map<String, String> environment) =>
      _starting ??= _start(environment).whenComplete(() => _starting = null);

  Future<void> _start(Map<String, String> environment) async {
    Future<ProcessResult> run(String program, List<String> arguments) =>
        Process.run(
          program,
          arguments,
          workingDirectory: environment['HOME'],
          environment: environment,
          includeParentEnvironment: false,
        ).timeout(const Duration(seconds: 10));
    try {
      final probe = await run('/bin/sh', ['-c', TmuxSession.serverMissing]);
      final lines = LineSplitter.split(probe.stdout as String).toList();
      // A server runs, or there is no tmux, which the command itself says.
      if (probe.exitCode != 0 || lines.length < 2) return;
      final [tmux, uid] = lines.sublist(lines.length - 2);
      final job = await LaunchdJob.load(
        launchctl: launchctl,
        uid: uid,
        kind: 'tmux-server',
        environment: environment,
        jobEnvironment: environment,
        arguments: (_) => TmuxSession.serverStart(tmux),
      );
      try {
        final waited = Stopwatch()..start();
        while ((await run(tmux, ['list-sessions'])).stdout == '') {
          if (waited.elapsed > serverWait) throw 'no server came up';
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      } finally {
        await job.remove();
      }
      appLog.add('tmux: server started as a launchd job of its own');
    } on Object catch (error) {
      appLog.warn(
        'tmux: no launchd job for the server ($error); it starts inside the '
        'app, and ends when macOS ends the app\'s background activity',
      );
    }
  }
}

/// A job of this user's that launchd runs once, so that what it starts is in a
/// coalition of its own rather than the app's: macOS ends an app's background
/// activity by coalition, and a child stays in its parent's (#1042, #1048).
///
/// Not at login (its plist is in no LaunchAgents folder), never restarted (no
/// `KeepAlive`), and [remove] takes it off launchd again, which what detached
/// from it outlives.
class LaunchdJob {
  LaunchdJob._(this._launchctl, this._target, this._dir, this._environment);

  final String _launchctl, _target;
  final Directory _dir;
  final Map<String, String> _environment;

  /// Loads the job, its name saying [kind]. [arguments] is given the job's own
  /// folder, 0700 and gone with the job. [jobEnvironment] is written into the
  /// plist; `launchctl` itself runs in [environment]. Throws where launchd
  /// will not have it, with nothing left loaded.
  static Future<LaunchdJob> load({
    required String launchctl,
    required String uid,
    required String kind,
    required Map<String, String> environment,
    required FutureOr<List<String>> Function(Directory dir) arguments,
    Map<String, String> jobEnvironment = const {},
  }) async {
    // 0700 before anything goes in.
    final dir = _UnixLocalSession._private(
      Directory.systemTemp.createTempSync('jeansh-$kind-'),
      '700',
    );
    final label = 'dev.triasbrata.sshbox.$kind.${SftpFileBrowser.randomName()}';
    final job = LaunchdJob._(launchctl, 'gui/$uid/$label', dir, environment);
    // Taken off launchd however this fails, a bootstrap that hung included.
    try {
      final plist = File(
        '${dir.path}/$label.plist',
      )..writeAsStringSync(_plist(label, await arguments(dir), jobEnvironment));
      final loaded = await job._run(['bootstrap', 'gui/$uid', plist.path]);
      if (loaded.exitCode != 0) {
        throw 'launchctl bootstrap exited ${loaded.exitCode}: '
            '${(loaded.stderr as String).trim()}';
      }
    } on Object {
      await job.remove();
      rethrow;
    }
    return job;
  }

  Future<void> remove() async {
    try {
      await _run(['bootout', _target]);
    } finally {
      if (_dir.existsSync()) _dir.deleteSync(recursive: true);
    }
  }

  Future<ProcessResult> _run(List<String> arguments) => Process.run(
    _launchctl,
    arguments,
    workingDirectory: _environment['HOME'],
    environment: _environment,
    includeParentEnvironment: false,
  ).timeout(const Duration(seconds: 10));

  static String _plist(
    String label,
    List<String> arguments,
    Map<String, String> environment,
  ) {
    String string(String value) {
      final escaped = value
          .replaceAll('&', '&amp;')
          .replaceAll('<', '&lt;')
          .replaceAll('>', '&gt;');
      return '<string>$escaped</string>';
    }

    String key(String name) =>
        '<key>${name.replaceAll('&', '&amp;').replaceAll('<', '&lt;')}</key>';
    final home = environment['HOME'];
    return [
      '<?xml version="1.0" encoding="UTF-8"?>',
      '<plist version="1.0"><dict>',
      '${key('Label')}${string(label)}',
      '${key('ProgramArguments')}<array>',
      ...arguments.map(string),
      '</array>',
      '${key('EnvironmentVariables')}<dict>',
      for (final MapEntry(key: name, :value) in environment.entries)
        '${key(name)}${string(value)}',
      '</dict>',
      if (home != null) '${key('WorkingDirectory')}${string(home)}',
      '${key('RunAtLoad')}<true/>',
      // As an app is scheduled: what runs in a shell is not background work.
      '${key('ProcessType')}${string('Interactive')}',
      '</dict></plist>',
      '',
    ].join('\n');
  }
}

/// Starts this Mac's jeansh-agent relays from a [LaunchdJob] (#1048). A relay
/// started as the app's child is in the app's coalition, so closing Jeansh's
/// background process ends an agent in the middle of a turn. The job runs the
/// helper's own command, which detaches the relay as it always has, inside a
/// running tmux server or on its own; either way the job is then taken off
/// launchd and the relay stays. A server the app forked itself, as a Jeansh
/// from before #1042 did, is still the app's background activity, so beside
/// one the helper is told to start the relay on its own.
///
/// The command and its environment reach the job through a pipe with a name,
/// and its answer comes back through another: a token in the app's environment
/// is never in a plist, on a disk or on a command line.
class LaunchdRelay {
  LaunchdRelay({
    this.launchctl = '/bin/launchctl',
    this.jobWait = const Duration(seconds: 5),
    this.endsWithApp = _inAppCoalition,
  });

  /// The app's one.
  static final shared = LaunchdRelay();

  final String launchctl;

  /// How long the job is waited for to take its command.
  final Duration jobWait;

  /// Whether macOS would end the tmux server of this pid with the app.
  final bool Function(int server) endsWithApp;

  /// How macOS names the app's own launchd job (a preview build's too),
  /// before numbers that are new at every launch. What the app forks has that
  /// name in its environment; launchd gives what a job of the app's starts
  /// another (`0`).
  static const appJobPrefix = 'application.dev.triasbrata.sshbox.';

  static bool _inAppCoalition(int server) {
    final mine = macCoalitions(pid), theirs = macCoalitions(server);
    final environment = macEnvironment(server);
    // Where the kernel will not say, the server is not trusted with a relay.
    if (mine == null || theirs == null || environment == null) return true;
    // A server an earlier run of the app left behind has a coalition of that
    // run's, not this one's: only its job's name says it is the app's.
    return mine.$1 == theirs.$1 ||
        (environment['XPC_SERVICE_NAME'] ?? '').startsWith(appJobPrefix);
  }

  /// Prints the pid of the tmux server the helper would start a relay in, and
  /// nothing where none runs: the tmux it finds (`findTmux` in
  /// agent/launch.go), whose `list-sessions` never starts a server.
  static const _serverPid =
      r't=$(command -v tmux) || for p in /opt/homebrew/bin/tmux '
      r'/usr/local/bin/tmux /usr/bin/tmux; do '
      r'[ -x "$p" ] && { t=$p; break; }; done; '
      r'[ -n "$t" ] && "$t" list-sessions -F "#{pid}" 2>/dev/null';

  /// Whether the helper must be kept out of the tmux server that runs.
  Future<bool> _keptOutOfTmux(Map<String, String> environment) async {
    try {
      final asked = await Process.run(
        '/bin/sh',
        ['-c', _serverPid],
        environment: environment,
        includeParentEnvironment: false,
      ).timeout(const Duration(seconds: 5));
      final server = int.tryParse(
        (asked.stdout as String).split('\n').first.trim(),
      );
      return server != null && endsWithApp(server);
    } on Object catch (error) {
      appLog.warn('agent: could not ask about the tmux server: $error');
      return true;
    }
  }

  /// Told to a `list` or an `attach` the app runs as its own child: a relay
  /// too old to reload, which those replace (see agent/replace.go), is left
  /// for the next `start`, which replaces it from a job.
  static const keepRelayEnv = 'JEANSH_AGENT_KEEP_OLD_RELAY';

  /// Whether [command] can start a relay that is to outlive it.
  static bool startsRelay(String command) =>
      command.startsWith('$agentProgramToken start ') ||
      command.startsWith('$agentProgramToken import adopt ');

  /// Whether [command] would replace an old relay on its way, see
  /// [keepRelayEnv].
  static bool mayReplaceRelay(String command) =>
      command.startsWith('$agentProgramToken list') ||
      command.startsWith('$agentProgramToken attach ');

  /// What the job runs, its folder as `$1`: the answer goes to `out`, what
  /// to run is read from `in`.
  static const _jobScript =
      r'exec >"$1/out"; s=$(/bin/cat "$1/in") && eval "$s"';

  /// [command] run by a job of its own in [environment], as a process that
  /// prints what it prints. Null where launchd will not have it, so that the
  /// caller runs it as before; never once the job has taken the command.
  Future<Process?> run(String command, Map<String, String> environment) async {
    Process? output, input;
    LaunchdJob? job;
    try {
      final direct = await _keptOutOfTmux(environment);
      // `--via` wins over the variable, so both say the same.
      final script = direct
          ? _script(
              command.replaceFirst(
                ' --via ${agentQuote('tmux')}',
                ' --via ${agentQuote('direct')}',
              ),
              {...environment, 'JEANSH_AGENT_VIA': 'direct'},
            )
          : _script(command, environment);
      final uid = await Process.run('/usr/bin/id', ['-u']);
      job = await LaunchdJob.load(
        launchctl: launchctl,
        uid: (uid.stdout as String).trim(),
        kind: 'relay-start',
        environment: environment,
        arguments: (dir) async {
          final (into, from) = ('${dir.path}/in', '${dir.path}/out');
          final made = await Process.run('/usr/bin/mkfifo', [
            '-m',
            '600',
            into,
            from,
          ]);
          if (made.exitCode != 0) throw 'mkfifo exited ${made.exitCode}';
          // Both wait in open() for the job's end of the pipe.
          output = await Process.start('/bin/cat', [from]);
          input = await Process.start('/bin/sh', [
            '-c',
            r'exec /bin/cat >"$1"',
            'sh',
            into,
          ]);
          // The writer says nothing; read, so that its pipes are let go.
          unawaited(input!.stdout.drain<void>());
          unawaited(input!.stderr.drain<void>());
          input!.stdin.write(script);
          input!.stdin.close().ignore();
          return ['/bin/sh', '-c', _jobScript, 'sh', dir.path];
        },
      );
      await input!.exitCode.timeout(jobWait);
    } on Object catch (error) {
      // The job goes before its writer, so it never runs half a command.
      await job?.remove().catchError((Object _) {});
      input?.kill();
      output?.kill();
      unawaited(output?.stdout.drain<void>());
      unawaited(output?.stderr.drain<void>());
      appLog.warn(
        'agent: no launchd job for the relay ($error); it starts inside the '
        'app, and ends when macOS ends the app\'s background activity',
      );
      return null;
    }
    unawaited(
      output!.exitCode
          .then((_) => job!.remove())
          .catchError((Object error) => appLog.warn('agent: job left: $error')),
    );
    return output;
  }

  /// The `sh` the job runs: [environment] in place of launchd's, then
  /// [command] in the login home, in the shell's place so that no shell of
  /// ours stays between launchd and the helper.
  static String _script(String command, Map<String, String> environment) => [
    'unset XPC_SERVICE_NAME XPC_FLAGS OSLogRateLimit',
    for (final MapEntry(:key, :value) in environment.entries)
      // A name no shell takes, or one bash will not let be set, would end it.
      if (_shellName.hasMatch(key) && !_readOnly.contains(key))
        'export $key=${agentQuote(value)}',
    r'cd "$HOME"',
    'exec $command',
  ].join('\n');

  static final _shellName = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
  static const _readOnly = {
    'UID',
    'EUID',
    'PPID',
    'BASHOPTS',
    'SHELLOPTS',
    'BASH_VERSINFO',
  };
}

/// A shell on this machine, for the desktop builds — the one thing a phone
/// cannot have: iOS forbids `fork`/`exec` outright, and Android's W^X rules
/// stop an app executing anything from its own data directory.
///
/// On a Mac or Linux it is the user's login shell. On Windows it is
/// PowerShell, or with [wslDistro] a WSL distro's own shell, started in its
/// Linux home.
///
/// It is a [SessionTransport] like the SSH one, so every tab, terminal and
/// keystroke path above it is unchanged. What it does not implement is as
/// important as what it does: no [ForwardCapable], so the tailnet forwarding
/// switches itself off for it rather than failing at a use, and no
/// [FileBrowseCapable] in PowerShell, whose Windows paths the tree cannot
/// hold. [CommandCapable] it does have, which is what the git tab runs
/// through, [ChannelCapable], which is what tmux's control mode and the chat's
/// Claude run through — see [connect]'s `shell` — [TerminalChannelCapable],
/// which `claude attach` wants, [FileBrowseCapable] on a Mac, Linux or in a
/// WSL distro, which the files drawer reads through, and [FileUploadCapable],
/// which is what a pasted picture, the upload button and a share go through.
class LocalTransport implements SessionTransport {
  /// [windows] and [environment] stand in for [Platform.isWindows] and
  /// [Platform.environment], for tests, [distros] for [wslDistros],
  /// [startProcess] for [Process.start] and [tmp] for a WSL distro's `/tmp`.
  /// [tmuxServer] and [relays] are by default this Mac's own, and none where
  /// [environment] stands in for the machine.
  LocalTransport({
    this.shell,
    this.wslDistro,
    this.tmux,
    this.startPty = Pty.start,
    this.startProcess = Process.start,
    this.tmp = '/tmp',
    bool? windows,
    Map<String, String>? environment,
    Future<List<String>> Function()? distros,
    LaunchdTmuxServer? tmuxServer,
    LaunchdRelay? relays,
  }) : _windows = windows ?? Platform.isWindows,
       _env = environment ?? Platform.environment,
       _distros = distros ?? wslDistros,
       tmuxServer =
           tmuxServer ??
           (environment == null && windows != true && Platform.isMacOS
               ? LaunchdTmuxServer.shared
               : null),
       relays =
           relays ??
           (environment == null && windows != true && Platform.isMacOS
               ? LaunchdRelay.shared
               : null);

  /// What ends each tmux control client now running on this machine.
  static final _controlClients = <void Function()>{};

  /// Ends them, as the app goes: one whose app has gone does not end by
  /// itself, and holds its server at `kill-server` (#1156). Its session stays.
  static void endControlClients() {
    for (final end in _controlClients.toList()) {
      end();
    }
    _controlClients.clear();
  }

  /// [command] as [open] hands it to this machine's `sh`. A control client's
  /// is `exec`ed: a `sh` that stays in front of one, as Linux's `dash` does
  /// for any command, takes the signal meant for the client, and is its
  /// parent once the app has gone, so that nothing ends it (#1156).
  @visibleForTesting
  static String asRun(String command) =>
      TmuxSession.isControlClient(command) && command.startsWith('sh -c ')
      ? 'exec $command'
      : command;

  /// What starts the tmux server before a command that would fork one inside
  /// the app: a Mac only.
  @visibleForTesting
  final LaunchdTmuxServer? tmuxServer;

  /// What starts a jeansh-agent relay outside the app: a Mac only.
  @visibleForTesting
  final LaunchdRelay? relays;

  /// The program a session runs, defaulting to the user's login shell and
  /// falling back to `/bin/bash`, which macOS still ships; PowerShell on
  /// Windows.
  final String? shell;

  /// The WSL distro to open instead, on Windows: see [wslDistros].
  final String? wslDistro;

  /// The tmux binary to run rather than the one `TmuxSession` would find,
  /// handed to every command as `SSHBOX_TMUX`. Null finds it.
  final String? tmux;

  final bool _windows;
  final Map<String, String> _env;
  final Future<List<String>> Function() _distros;

  /// How a pty is started, so a test can hand over one of its own: the real
  /// one loads a native library this app only has on a desktop.
  final Pty Function(
    String executable, {
    List<String> arguments,
    String? workingDirectory,
    Map<String, String>? environment,
    int rows,
    int columns,
    bool ackRead,
  })
  startPty;

  /// How the `sh` an upload pipes a file into is started.
  final Future<Process> Function(String executable, List<String> arguments)
  startProcess;

  /// Where an upload lands in a Mac's, a Linux machine's or a WSL distro's
  /// own filesystem.
  final String tmp;

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async {
    // [beforeShell] is the SSH one's chance to ask the host for a notify port
    // and hand the relay key over. Nothing here needs either: the app and the
    // shell are the same machine, so it is not called, and its variables are
    // never in this shell's environment.
    final distro = wslDistro;
    // A tab brought back from an earlier run can name a distro removed since,
    // which wsl.exe would answer with an error in a shell that dies at once.
    if (_windows && distro != null && !(await _distros()).contains(distro)) {
      throw SshSessionException(
        'WSL has no distro called $distro on this machine any more.',
      );
    }
    // No shell: a session for tmux, whose panes come over [_LocalSession.open]
    // and which is up for as long as it is not disposed, as a connection is.
    // The secret `jeansh` signs with is in a file the app writes, never in
    // this environment: see `writeOpenSecret`.
    const extra = <String, String>{};
    if (!shell) return _session(null, extra);
    // This terminal shows an OSC 8 hyperlink and a Ctrl+tap opens it, which
    // Claude Code, and every program built on `supports-hyperlinks`, learns
    // from this: without it they write a link as `LABEL (URL)`. Set here
    // outright, the pty being ours — over SSH it cannot be, sshd refusing a
    // name `AcceptEnv` does not list (see `LiveSession.connect`).
    environment = {'FORCE_HYPERLINK': '1', ...environment};
    // `jeansh <file>` where the app owns the shell's environment: see
    // [_withOpenCommand].
    environment = _withOpenCommand(environment);
    final String program;
    final List<String> arguments;
    final String? home;
    Map<String, String>? env = environment.isEmpty ? null : environment;
    if (!_windows) {
      program = this.shell ?? _env['SHELL'] ?? '/bin/bash';
      // A login shell, so it reads the profile that sets PATH — without it a
      // shell started by a windowed app has the bare launchd PATH and cannot
      // find brew, fvm or anything else the user installed.
      arguments = const ['-l'];
      home = _env['HOME'];
    } else {
      // The whole of the app's environment, where flutter_pty would hand on
      // only PATH, HOME and a few more by their Unix names — and a Windows
      // program without SystemRoot cannot so much as open a socket.
      env = {..._env, ...environment};
      home = _env['USERPROFILE'];
      if (distro != null) {
        program = wslExecutable(_env);
        // Each its own argument, never spliced into a command: `--cd ~` so the
        // shell starts in the Linux home rather than in whatever Windows
        // folder the app was started from, seen as /mnt/c/….
        arguments = ['-d', distro, '--cd', '~'];
        // TERM, which flutter_pty sets, reaches a WSL shell only by name in
        // WSLENV; so does anything the app itself sets.
        env['TERM'] = 'xterm-256color';
        env['WSLENV'] = wslEnv(_env['WSLENV'], ['TERM', ...environment.keys]);
      } else {
        program =
            this.shell ??
            '${_env['SystemRoot'] ?? r'C:\Windows'}'
                r'\System32\WindowsPowerShell\v1.0\powershell.exe';
        arguments = const ['-NoLogo'];
      }
    }
    try {
      final pty = startPty(
        program,
        arguments: arguments,
        workingDirectory: home,
        environment: env,
        rows: rows,
        columns: columns,
      );
      return _session(pty, extra);
    } catch (error) {
      throw SshSessionException('Cannot start $program: $error');
    }
  }

  /// [environment] with `jeansh` on PATH, on a Mac or Linux: the script is
  /// written to `~/.local/state/jeansh/bin`, Jeansh's own folder, and that
  /// folder put first on PATH. A login shell whose profile resets PATH
  /// outright will not find it. WSL and PowerShell are left as they are —
  /// the script would have to be inside the distro.
  Map<String, String> _withOpenCommand(Map<String, String> environment) {
    final dir = _openBin();
    if (dir == null) return environment;
    final path = _env['PATH'];
    return {
      ...environment,
      'PATH': path == null || path.isEmpty ? dir : '$dir:$path',
    };
  }

  /// Where [installOpenCommand] put the script, or null where it is not
  /// installed: Windows, no HOME, or a folder that cannot be written.
  String? _openBin() {
    final home = _env['HOME'];
    if (_windows || home == null) return null;
    try {
      final dir = '$home/.local/state/jeansh/bin';
      installOpenCommand(dir);
      return dir;
    } on FileSystemException {
      return null;
    }
  }

  /// A session over [pty], or with none one for tmux, taking a pasted
  /// picture either way — tmux's panes are pasted into as the shell is: on a
  /// Mac or Linux kept on this machine, on Windows put where the distro or
  /// PowerShell can open it, see [_upload].
  _LocalSession _session(Pty? pty, Map<String, String> extra) {
    Future<Process> process(String c) => _process(c, extra);
    Future<Pty> terminal(String c, int cols, int rows) =>
        _terminal(c, cols, rows, extra);
    final distro = wslDistro;
    if (!_windows) {
      return _UnixLocalSession(pty, process, terminal, _env['HOME']);
    }
    if (distro == null) {
      return _WindowsLocalSession(pty, process, terminal, _upload);
    }
    return _WslLocalSession(pty, process, terminal, _upload, distro);
  }

  /// Has [tmuxServer] put a server up where [command] would start one.
  Future<void> _ready(String command, Map<String, String> extra) async {
    if (TmuxSession.startsServer(command)) {
      await tmuxServer?.ensure(_commandEnv(extra));
    }
  }

  /// [command] on a pty of its own beside the shell, as [_commandLine] runs
  /// it and in [_process]'s environment: what `claude attach` runs in.
  Future<Pty> _terminal(
    String command,
    int columns,
    int rows,
    Map<String, String> extra,
  ) async {
    await _ready(command, extra);
    // A Windows tab of Agent mode's terminal: a shell of its own, no tmux.
    final shell = _windows && wslDistro == null
        ? parseWindowsShell(command)
        : null;
    if (shell != null) {
      final bash = shell.kind == 'gitbash' ? windowsGitBash(_env) : null;
      if (shell.kind == 'gitbash' && bash == null) {
        throw const SshSessionException(
          'Git for Windows is not installed, so there is no Git Bash.',
        );
      }
      return startPty(
        bash ??
            '${_env['SystemRoot'] ?? r'C:\Windows'}'
                r'\System32\WindowsPowerShell\v1.0\powershell.exe',
        arguments: bash == null ? const ['-NoLogo'] : const ['--login', '-i'],
        workingDirectory: Directory(shell.folder).existsSync()
            ? shell.folder
            : _env['USERPROFILE'],
        environment: {..._commandEnv(extra), 'FORCE_HYPERLINK': '1'},
        rows: rows,
        columns: columns,
      );
    }
    final bash = _commandLine(command) == null ? _windowsBash() : null;
    final line = bash ?? _commandLine(command);
    if (line == null) {
      throw const SshSessionException(
        'This needs a Unix shell. On Windows, open a WSL shell from Home.',
      );
    }
    return startPty(
      line.first,
      arguments: line.sublist(1),
      workingDirectory: _windows ? null : _env['HOME'],
      environment: _commandEnv({
        ...extra,
        if (bash != null) 'JEANSH_CMD': command,
      }),
      rows: rows,
      columns: columns,
    );
  }

  /// The app's environment, but for where tmux says it is running inside one
  /// of the user's own sessions, and plus the tmux binary Settings gives.
  Map<String, String> _commandEnv([Map<String, String> extra = const {}]) {
    final tmux = this.tmux;
    return {
      for (final MapEntry(:key, :value) in _env.entries)
        if (key != 'TMUX' && key != 'TMUX_PANE') key: value,
      'SSHBOX_TMUX': ?tmux,
      ...extra,
    };
  }

  /// Starts [command] beside the shell, as [_commandLine] runs it.
  ///
  /// In the login home, as an SSH exec channel starts: a windowed app's own
  /// folder is `/` on a Mac, and a tmux session made there would open its
  /// panes in it. The app's environment, but for where tmux says it is
  /// running inside one of the user's own sessions, which would point this
  /// tmux at whichever server the app was started from, and plus the tmux
  /// binary Settings gives, for `TmuxSession`'s finder to take first.
  Future<Process> _process(String command, Map<String, String> extra) async {
    await _ready(command, extra);
    final relays = this.relays;
    if (relays != null && LaunchdRelay.startsRelay(command)) {
      final job = await relays.run(command, _commandEnv(extra));
      if (job != null) return job;
    }
    final bash = _commandLine(command) == null ? _windowsBash() : null;
    final line = bash ?? _commandLine(command);
    if (line == null) {
      throw const SshSessionException(
        'This needs a Unix shell. On Windows, open a WSL shell from Home.',
      );
    }
    return Process.start(
      line.first,
      line.sublist(1),
      workingDirectory: _windows ? _env['USERPROFILE'] : _env['HOME'],
      environment: _commandEnv({
        ...extra,
        if (bash != null) 'JEANSH_CMD': command,
        if (relays != null && LaunchdRelay.mayReplaceRelay(command))
          LaunchdRelay.keepRelayEnv: '1',
      }),
      includeParentEnvironment: false,
    );
  }

  /// On Windows outside WSL, Git for Windows' bash running `$JEANSH_CMD`:
  /// the command goes in the environment, not on bash's command line, which
  /// MSYS parses again and loses a backslash of (`D:\\a` reached `ws put` as
  /// `D:\a`, which is not JSON). Null elsewhere, or with no Git there.
  List<String>? _windowsBash() {
    if (!_windows || wslDistro != null) return null;
    final bash = windowsGitBash(_env);
    return bash == null ? null : [bash, '-c', r'eval "$JEANSH_CMD"'];
  }

  /// What runs [command] beside the shell — see [_LocalSession.run] — as the
  /// program first and its arguments after; null where no `sh` can be had.
  List<String>? _commandLine(String command) {
    final distro = wslDistro;
    if (!_windows) return ['/bin/sh', '-c', command];
    if (distro == null) return null;
    return [
      wslExecutable(_env),
      '-d',
      distro,
      '--cd',
      '~',
      '--exec',
      'sh',
      '-c',
      command,
    ];
  }

  /// On Windows, a file put where the program in this shell can open it, and
  /// the path to type for it there — the local half of what SFTP does for a
  /// host. A Mac or Linux shell keeps its own, see [_UnixLocalSession].
  ///
  /// The file is already on this machine, but in a directory of the app's
  /// own that the next paste empties, and a WSL distro may not see Windows'
  /// drives at all (`automount` off) or see them under another root, so the
  /// path typed is never the one it arrived at:
  ///
  /// - a WSL distro gets it in its own `/tmp`, the bytes piped into `sh`
  ///   running there through wsl.exe, as [_commandLine]'s commands run, so the
  ///   path typed is the one that `sh` printed back, a Linux path, and never
  ///   a `C:\` one a program in WSL could not open;
  /// - PowerShell gets it in the user's own `%TEMP%`, a Windows path, which
  ///   is what a program run there, Claude Code included, reads.
  ///
  /// Named by [uploadName], as SFTP names an upload, so nothing a shell reads
  /// can reach the prompt.
  Future<String> _upload(
    String localPath,
    String fileName,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  ) async {
    final name = uploadName(fileName);
    final fallback = '${SftpFileBrowser.randomName()}-$name';
    final line = _commandLine(uploadScript);
    if (line == null) {
      return _copyToTemp(localPath, name, fallback, onProgress, cancel);
    }
    final process = await startProcess(line.first, [
      ...line.sublist(1),
      'sh',
      tmp,
      name,
      fallback,
    ]);
    unawaited(process.stderr.drain<void>());
    final printed = process.stdout.transform(utf8.decoder).join();
    // A cancel stops the sending and nothing else. Killing wsl.exe need not
    // reach the `sh` it started in the distro, nor does killing an `sh` reach
    // the `cat` it is waiting on, so a kill could leave the script going on
    // after the cleanup below. With its input closed it ends by itself.
    var cancelled = false;
    unawaited(cancel?.then((_) => cancelled = true));
    final source = File(localPath);
    final total = source.lengthSync();
    var sent = 0;
    try {
      await for (final chunk in source.openRead()) {
        if (cancelled) break;
        process.stdin.add(chunk);
        await process.stdin.flush();
        sent += chunk.length;
        onProgress?.call(sent, total);
      }
      await process.stdin.close();
    } on Object {
      // The shell went away mid-file; its exit code says so below.
      process.kill();
    }
    final path = await printed;
    final code = await process.exitCode;
    if (cancelled) {
      // The script has exited, so nothing can write the half file after it
      // goes — both names ours, and the first removable only if it is ours.
      final rm = _commandLine('rm -f $tmp/$name $tmp/$fallback')!;
      await (await startProcess(rm.first, rm.sublist(1))).exitCode;
      throw FileBrowserException.cancelled;
    }
    if (code != 0 || path.isEmpty) {
      final where = wslDistro == null ? tmp : '$tmp in $wslDistro';
      throw SshSessionException('Could not put $name in $where.');
    }
    return path;
  }

  /// The upload's script: `<dir>/<name>` made new and ours — an earlier one
  /// of ours under the name replaced, as SFTP replaces it — or the fallback
  /// when the name is someone else's, `set -C` creating it exclusively, which
  /// neither follows a planted link nor opens a file already there; 0600, as
  /// SFTP's are. It prints the path it wrote. `$1` is the directory, `$2` the
  /// name and `$3` the fallback, none holding anything but letters, digits,
  /// `.`, `-`, `_` and `/`, so they need no quoting on the way through
  /// wsl.exe's command line.
  @visibleForTesting
  static const uploadScript =
      r'umask 077; t=$1/$2; rm -f $t 2>/dev/null; '
      r'if ! (set -C; : >$t) 2>/dev/null; then '
      r't=$1/$3; (set -C; : >$t) || exit 1; fi; '
      r'cat >$t || { rm -f $t; exit 1; }; printf %s $t';

  /// PowerShell's half: `%TEMP%` is the user's own, shared with no other
  /// login, so a plain exclusive copy does, and the path goes in double
  /// quotes when it has a space in it — `C:\Users\Trias Gagah\…` — as a
  /// path dragged into Windows Terminal arrives.
  Future<String> _copyToTemp(
    String localPath,
    String name,
    String fallback,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  ) async {
    final temp =
        _env['TEMP'] ??
        _env['TMP'] ??
        '${_env['USERPROFILE']}\\AppData\\Local\\Temp';
    final separator = Platform.pathSeparator;
    var target = File('$temp$separator$name');
    try {
      if (target.existsSync()) target.deleteSync();
      target.createSync(exclusive: true);
    } on FileSystemException {
      target = File('$temp$separator$fallback')..createSync(exclusive: true);
    }
    var cancelled = false;
    unawaited(cancel?.then((_) => cancelled = true));
    final source = File(localPath);
    final total = source.lengthSync();
    final sink = target.openWrite();
    var sent = 0;
    try {
      await for (final chunk in source.openRead()) {
        if (cancelled) break;
        sink.add(chunk);
        sent += chunk.length;
        onProgress?.call(sent, total);
      }
    } finally {
      await sink.close();
    }
    if (cancelled) {
      target.deleteSync();
      throw FileBrowserException.cancelled;
    }
    return typedWindowsPath(target.path);
  }
}

/// [path] as it is typed at a PowerShell prompt: in double quotes when a
/// space would otherwise split it.
@visibleForTesting
String typedWindowsPath(String path) => path.contains(' ') ? '"$path"' : path;

/// A local shell, or with no [_pty] the session a tmux tab holds, which has
/// no terminal of its own: its panes come through [open].
class _LocalSession
    implements
        TerminalSession,
        CommandCapable,
        ChannelCapable,
        TerminalChannelCapable,
        LocalProcessCapable {
  _LocalSession(this._pty, this._process, this._terminal) {
    final pty = _pty;
    if (pty == null) return;
    // Chunked rather than a decode per event: a character the shell writes in
    // two reads arrives split across them, and this holds the first half until
    // the rest comes. Malformed bytes are let through as the replacement
    // character — a terminal shows what it is sent.
    _subscription = pty.output
        .cast<List<int>>()
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(_output.add);
    unawaited(_watchExit(pty));
  }

  final Pty? _pty;

  @override
  int? get shellPid => _disposed ? null : _pty?.pid;

  final Future<Process> Function(String command) _process;
  final Future<Pty> Function(String command, int columns, int rows) _terminal;
  final _output = StreamController<String>.broadcast();
  final _status = ValueNotifier(SessionStatus.connected);
  StreamSubscription<String>? _subscription;
  String? _failure;
  bool _disposed = false;

  /// What [open] started and has not seen end, ended with the session as a
  /// connection's channels end with it.
  final _channels = <void Function()>{};

  Future<void> _watchExit(Pty pty) async {
    final code = await pty.exitCode;
    if (_disposed) return;
    // `exit` is how a shell is meant to end, so only a code says something
    // went wrong — and even then the closed tab is the message, as it is for
    // a dropped connection.
    if (code != 0) _failure = 'The shell exited with code $code.';
    _status.value = SessionStatus.closed;
  }

  @override
  Stream<String> get output => _output.stream;

  @override
  ValueListenable<SessionStatus> get status => _status;

  @override
  String? get failure => _failure;

  @override
  void send(String data) {
    if (_disposed) return;
    _pty?.write(const Utf8Encoder().convert(data));
  }

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {
    if (_disposed) return;
    // The pty takes rows first, the terminal gives columns first.
    _pty?.resize(rows, columns);
  }

  /// A command beside the shell, as the SSH transport runs one — a process of
  /// its own rather than anything typed into the pty, so what the git tab asks
  /// for never lands in the user's command line.
  ///
  /// `sh -c` because the callers write shell: pipes, redirections and `$HOME`
  /// are theirs to use — inside the distro, for a WSL shell. [pty] is
  /// ignored: a local process needs no terminal to be hung up, it is killed
  /// outright when the stream is cancelled.
  ///
  /// PowerShell has no `sh` beside it, so there git and Claude say to open a
  /// WSL shell rather than failing on a program that is not there.
  @override
  Stream<String> run(String command, {bool pty = false}) async* {
    if (_disposed) {
      throw const SshSessionException('This shell has ended.');
    }
    final process = await _process(command);
    // Read and dropped, as an SSH channel carries stdout alone: a pipe left
    // full would stop the command.
    unawaited(process.stderr.drain<void>());
    try {
      yield* process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter());
    } finally {
      process.kill();
    }
  }

  /// A command beside the shell that is talked to as well as listened to, in
  /// raw bytes both ways and with no pty: what tmux's control mode runs
  /// through, as an SSH exec channel carries it.
  ///
  /// Closing it closes its stdin, which ends a tmux client however many
  /// shells stand in front of it, as sshd closing a channel does, and kills
  /// the process too.
  ///
  /// Its output is read to its end even once the caller has let go of it. A
  /// tmux control client does not end while what tmux has for it cannot be
  /// written, and one left so holds its server at `kill-server`, which then
  /// turns every new client away: `server exited unexpectedly`.
  @override
  Future<CommandChannel> open(String command) async {
    if (_disposed) {
      throw const SshSessionException('This shell has ended.');
    }
    final process = await _process(LocalTransport.asRun(command));
    // Disposed while it started: nothing would end it.
    if (_disposed) {
      process.kill();
      throw const SshSessionException('This shell has ended.');
    }
    // A write after the command has gone fails here rather than anywhere.
    unawaited(process.stdin.done.catchError((Object _) {}));
    unawaited(process.stderr.drain<void>());
    final output = StreamController<Uint8List>();
    final reading = process.stdout.listen(
      (data) => output.add(Uint8List.fromList(data)),
      onError: output.addError,
      onDone: output.close,
    );
    // As the app goes: what the client says from here is dropped, so that the
    // tab does not take it for its session ending, and saves itself as closed.
    void leave() {
      reading
        ..onData((_) {})
        ..onDone(null)
        ..onError((Object _) {});
      if (reading.isPaused) reading.resume();
      process.kill();
    }

    if (TmuxSession.isControlClient(command)) {
      LocalTransport._controlClients.add(leave);
    }
    var closed = false;
    void close() {
      if (closed) return;
      closed = true;
      _channels.remove(close);
      LocalTransport._controlClients.remove(leave);
      process.stdin.close().ignore();
      process.kill();
    }

    _channels.add(close);
    unawaited(
      process.exitCode.then((_) {
        _channels.remove(close);
        LocalTransport._controlClients.remove(leave);
      }),
    );
    // Cancelled, it reads on and drops what comes: cancelling [reading]
    // would shut the pipe.
    output
      ..onPause = reading.pause
      ..onResume = reading.resume
      ..onCancel = () {
        if (reading.isPaused) reading.resume();
      };
    return (
      output: output.stream,
      write: (Uint8List data) {
        if (!closed) process.stdin.add(data);
      },
      close: close,
    );
  }

  /// A command beside the shell with a terminal of its own, as an SSH exec
  /// channel with a pty: what `claude attach` will not run without. Closing
  /// it kills it, as hanging up a pty does.
  @override
  Future<CommandChannel> openTerminal(
    String command, {
    int columns = 120,
    int rows = 40,
  }) async {
    if (_disposed) {
      throw const SshSessionException('This shell has ended.');
    }
    final pty = await _terminal(command, columns, rows);
    if (_disposed) {
      pty.kill();
      throw const SshSessionException('This shell has ended.');
    }
    var closed = false;
    void close() {
      if (closed) return;
      closed = true;
      _channels.remove(close);
      try {
        pty.kill();
      } catch (_) {
        // Already gone.
      }
    }

    _channels.add(close);
    unawaited(pty.exitCode.then((_) => _channels.remove(close)));
    final channel = (
      output: pty.output,
      write: (Uint8List data) {
        if (!closed) pty.write(data);
      },
      close: close,
    );
    registerTerminalResize(channel, (columns, rows) {
      if (!closed) pty.resize(rows, columns);
    });
    return channel;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _subscription?.cancel();
    try {
      _pty?.kill();
    } catch (_) {
      // Already gone: the shell exited on its own.
    }
    for (final close in _channels.toList()) {
      close();
    }
    await _output.close();
    _status.value = SessionStatus.closed;
    _status.dispose();
  }
}

/// A WSL distro's shell or PowerShell, which can be handed a file as well:
/// into the distro's own `/tmp` through `sh` running there, or into the
/// user's `%TEMP%` — see [LocalTransport._upload].
class _WindowsLocalSession extends _LocalSession implements FileUploadCapable {
  _WindowsLocalSession(
    super._pty,
    super._process,
    super._terminal,
    this._upload,
  );

  final Future<String> Function(
    String localPath,
    String fileName,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  )
  _upload;

  @override
  Future<String> uploadToTmp({
    required String localPath,
    required String fileName,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  }) {
    if (_disposed) throw const SshSessionException('This shell has ended.');
    return _upload(localPath, fileName, onProgress, cancel);
  }
}

/// A WSL distro's shell, whose files the drawer reads through Windows' own
/// share of the distro, `\\wsl.localhost\<distro>`: plain file access, the
/// distro's own permissions and owner applying. Search and sudo run inside
/// the distro, as its commands do.
class _WslLocalSession extends _WindowsLocalSession
    implements FileBrowseCapable {
  _WslLocalSession(
    super._pty,
    super._process,
    super._terminal,
    super._upload,
    this._distro,
  );

  final String _distro;

  @override
  FileBrowser openFileBrowser() => LocalFileBrowser(
    process: _process,
    native: (path) => LocalFileBrowser.wslPath(_distro, path),
    home: () async {
      final lines = await run(r'printf "%s\n" "$HOME"').toList();
      return lines.isEmpty ? '/' : lines.last;
    },
    windows: true,
  );
}

/// A local shell on a Mac or Linux, which can be handed a file as well: a
/// picture pasted at its prompt is kept where the shell can read it and its
/// path typed, as one pasted into a host's shell is uploaded to its `/tmp`.
///
/// Windows has its own, [_WindowsLocalSession], a Windows path meaning
/// nothing inside a distro.
class _UnixLocalSession extends _LocalSession
    implements FileUploadCapable, FileBrowseCapable {
  _UnixLocalSession(super._pty, super._process, super._terminal, this._home);

  final String? _home;

  /// This machine's own files, rooted at the login home.
  @override
  FileBrowser openFileBrowser() =>
      LocalFileBrowser(process: _process, home: () async => _home ?? '/');

  /// Where the files go: a folder made new under a name nobody had, and 0700
  /// before anything goes in, so nobody else can reach into it or plant a
  /// link there — under `$TMPDIR`, which a Mac keeps per user already, or
  /// `/tmp` on Linux, which is shared but cannot then be entered. Made at the
  /// first paste, and gone with the tab.
  Directory? _dir;

  /// The upload's own rules, on this machine: the name scrubbed by
  /// [uploadName], the file made exclusively and 0600 before a byte of it
  /// goes in, and an earlier one under the name left alone — its path may
  /// still be at the prompt — for a name nobody can guess.
  @override
  Future<String> uploadToTmp({
    required String localPath,
    required String fileName,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  }) async {
    if (_disposed) throw const SshSessionException('This shell has ended.');
    var dir = _dir;
    // Made again when something swept it away: a Mac clears out of `$TMPDIR`
    // what has gone unused for three days, and a tab can stay open longer.
    if (dir == null || !dir.existsSync()) {
      dir = _dir = _private(
        Directory.systemTemp.createTempSync('jeansh-'),
        '700',
      );
    }
    final name = uploadName(fileName);
    var file = File('${dir.path}/$name');
    try {
      file.createSync(exclusive: true);
    } on FileSystemException {
      file = File('${dir.path}/${SftpFileBrowser.randomName()}-$name')
        ..createSync(exclusive: true);
    }
    try {
      _private(file, '600');
      final source = File(localPath);
      final total = await source.length();
      var sent = 0;
      var stopped = false;
      unawaited(cancel?.then((_) => stopped = true));
      await source
          .openRead()
          .takeWhile((_) => !stopped)
          .map((chunk) {
            onProgress?.call(sent += chunk.length, total);
            return chunk;
          })
          .pipe(file.openWrite());
      if (stopped) throw FileBrowserException.cancelled;
    } catch (_) {
      await file.delete().catchError((Object _) => file);
      rethrow;
    }
    return file.path;
  }

  /// [entry], made just now, closed to everyone else: Dart makes a folder
  /// 0755 and a file 0644, and has no chmod of its own. Synchronous, as the
  /// updater's is, a spawn of a few milliseconds.
  static T _private<T extends FileSystemEntity>(T entry, String mode) {
    if (Process.runSync('chmod', [mode, entry.path]).exitCode != 0) {
      entry.deleteSync();
      throw SshSessionException('Could not make ${entry.path} private.');
    }
    return entry;
  }

  @override
  Future<void> dispose() async {
    await super.dispose();
    try {
      await _dir?.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  }
}
