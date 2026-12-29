/// Whether this machine is ready for agents: Claude Code, its sign-in and
/// tmux, each checked on its own.
///
/// Nothing a check prints is logged or kept: `claude auth status` names an
/// account.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../chat/claude_chat.dart';
import '../data/secret_store.dart';
import '../session/local_transport.dart';
import '../session/terminal_session.dart';
import '../session/tmux.dart';
import 'agent_login.dart';
import 'agent_program.dart';
import 'agent_sign_in.dart';

/// Where one check stands. For the sign-in, [found] is signed in and
/// [missing] signed out.
enum CheckState { checking, found, missing, installing, failed }

/// This machine, as the checks use it.
abstract interface class CheckRunner {
  /// What the shell line [command] prints, line by line. Cancelling ends it.
  Stream<String> run(String command);

  /// [command] on a terminal of its own, for the sign-in.
  Future<CommandChannel> openTerminal(String command);

  void dispose();
}

/// The same processes a Local shell starts beside itself.
class LocalCheckRunner implements CheckRunner {
  /// [tmux] is the binary Settings names for the Local shell, if it does.
  /// [transport] stands in for this machine in tests.
  LocalCheckRunner({this.tmux, this.transport});

  final String? tmux;
  final LocalTransport? transport;

  Future<TerminalSession>? _opened;

  Future<TerminalSession> get _session =>
      _opened ??= (transport ?? LocalTransport(tmux: tmux)).connect(
        host: localHost(),
        secrets: InMemorySecretStore(),
        columns: 80,
        rows: 24,
        shell: false,
      );

  @override
  Stream<String> run(String command) async* {
    yield* (await _session as CommandCapable).run(command);
  }

  @override
  Future<CommandChannel> openTerminal(String command) async =>
      (await _session as TerminalChannelCapable).openTerminal(
        command,
        columns: 1000,
      );

  @override
  void dispose() => unawaited(_opened?.then((session) => session.dispose()));
}

/// The first Claude Code with `claude auth`. An older one would take the words
/// for a prompt, so it is not asked.
const claudeAuthSince = (2, 1, 41);

/// What `claude auth status` says: signed in, signed out, or null when it
/// cannot be read. Its exit code and other fields differ by version.
bool? loggedInOf(String output) {
  final start = output.indexOf('{');
  final end = output.lastIndexOf('}');
  if (start < 0 || end < start) return null;
  try {
    final answer = jsonDecode(output.substring(start, end + 1));
    final loggedIn = answer is Map ? answer['loggedIn'] : null;
    return loggedIn is bool ? loggedIn : null;
  } on FormatException {
    return null;
  }
}

String _sh(String script) => 'sh -c ${TmuxSession.quoteArgument(script)}';

final authStatusCommand = _sh(
  '${ClaudeChat.findClaude}exec "\$c" auth status </dev/null 2>/dev/null',
);

final tmuxVersionCommand = _sh('${TmuxSession.findTmux}exec "\$t" -V');

final _packageManagerCommand = _sh(
  r'for p in apt-get dnf pacman zypper apk; do '
  r'command -v "$p" >/dev/null 2>&1 && { echo "$p"; break; }; done',
);

/// `claude auth login` for [AgentSignIn]: jeansh-agent's own `login` where the
/// helper is on this machine, else claude itself, ending with the same line.
final signInCommand = _sh(
  'a=$agentProgramToken; [ -x "\$a" ] && exec "\$a" login; '
  '${ClaudeChat.findClaude}"\$c" auth login; echo; '
  'if "\$c" auth status </dev/null 2>/dev/null '
  '| grep -q \'"loggedIn": *true\'; '
  'then echo \'{"jeansh_login":{"ok":true}}\'; '
  'else echo \'{"jeansh_login":{"ok":false,'
  '"reason":"claude auth login did not sign in."}}\'; fi',
);

class MachineCheckModel extends ChangeNotifier {
  MachineCheckModel({
    required this.runner,
    TargetPlatform? platform,
    this.limit = const Duration(seconds: 10),
    this.installLimit = const Duration(minutes: 10),
  }) : platform = platform ?? defaultTargetPlatform;

  /// This machine's own checks.
  MachineCheckModel.local({String? tmux})
    : this(runner: LocalCheckRunner(tmux: tmux));

  final CheckRunner runner;
  final TargetPlatform platform;

  /// How long one check is waited for, and the installer.
  final Duration limit, installLimit;

  bool get windows => platform == TargetPlatform.windows;

  CheckState get claude => _claude;
  CheckState _claude = CheckState.checking;

  /// Claude Code's version, once found.
  String? get claudeVersion => switch (_version) {
    (final major, final minor, final patch) => '$major.$minor.$patch',
    null => null,
  };
  (int, int, int)? _version;

  /// The installer ran and there is still no Claude Code.
  bool get installFailed => _installFailed;
  bool _installFailed = false;

  CheckState get auth => _auth;
  CheckState _auth = CheckState.checking;

  CheckState get tmux => _tmux;
  CheckState _tmux = CheckState.checking;

  String? get tmuxVersion => _tmuxVersion;
  String? _tmuxVersion;

  /// What installs tmux here, to copy.
  String get tmuxInstall => _tmuxInstall;
  late String _tmuxInstall = platform == TargetPlatform.macOS
      ? 'brew install tmux'
      : 'sudo apt install tmux';

  /// An install is running: the surface may want to wait for it.
  bool get installing => _claude == CheckState.installing;

  /// The sign-in says nothing while there is no Claude Code to sign in to.
  bool get showAuth =>
      _claude != CheckState.missing && _claude != CheckState.installing;

  /// tmux does not run on Windows.
  bool get showTmux => !windows;

  bool get checking =>
      _claude == CheckState.checking ||
      showAuth && _auth == CheckState.checking ||
      showTmux && _tmux == CheckState.checking;

  /// The sign-in run from here.
  final login = AgentSignIn();

  /// Which run of a check is the latest: only that one is listened to.
  int _claudeRun = 0, _authRun = 0, _tmuxRun = 0;
  final _stops = <void Function()>{};
  bool _disposed = false;

  /// Runs every check again. What is shown stays until the new answer.
  void refresh() {
    if (!installing) unawaited(_checkClaude());
    if (showTmux) unawaited(_checkTmux());
  }

  Future<void> install() async {
    if (installing) return;
    _claudeRun++;
    _authRun++;
    _claude = CheckState.installing;
    _installFailed = false;
    notifyListeners();
    final command = claudeInstallFor(windows: windows).command;
    // Left to end by itself where the surface closes over it.
    await _read('{ $command; } </dev/null', installLimit, stoppable: false);
    if (_disposed) return;
    await _checkClaude();
    if (_disposed || _claude != CheckState.missing) return;
    _installFailed = true;
    notifyListeners();
  }

  Future<void> signIn() => login.start(
    () => runner.openTerminal(signInCommand),
    onSignedIn: (_) {
      if (_disposed) return;
      _auth = CheckState.checking;
      notifyListeners();
      unawaited(_checkAuth());
    },
  );

  Future<void> _checkClaude() async {
    final run = ++_claudeRun;
    final out = await _read(ClaudeChat.versionCommand(), limit);
    if (_disposed || run != _claudeRun) return;
    final version = out == null ? null : ClaudeChat.parseVersion(out);
    if (version != null) {
      _claude = CheckState.found;
      _version = version;
      _installFailed = false;
      notifyListeners();
      return _checkAuth();
    }
    _authRun++;
    _version = null;
    if (out != null && startErrorIsClaudeMissing(out)) {
      _claude = CheckState.missing;
      _auth = CheckState.checking;
    } else {
      _claude = CheckState.failed;
      _auth = CheckState.failed;
    }
    notifyListeners();
  }

  Future<void> _checkAuth() async {
    final run = ++_authRun;
    final version = _version;
    bool? loggedIn;
    if (version != null && ClaudeChat.meetsMinimum(version, claudeAuthSince)) {
      final out = await _read(authStatusCommand, limit);
      if (_disposed || run != _authRun) return;
      loggedIn = out == null ? null : loggedInOf(out);
    }
    _auth = switch (loggedIn) {
      true => CheckState.found,
      false => CheckState.missing,
      null => CheckState.failed,
    };
    notifyListeners();
  }

  Future<void> _checkTmux() async {
    final run = ++_tmuxRun;
    final out = await _read(tmuxVersionCommand, limit);
    if (_disposed || run != _tmuxRun) return;
    final version = RegExp(r'^tmux (\S+)$')
        .firstMatch(out?.trim().split('\n').last ?? '')?[1];
    if (version != null) {
      _tmux = CheckState.found;
      _tmuxVersion = version;
    } else if (out != null && out.contains('tmux is not installed')) {
      if (platform == TargetPlatform.linux) {
        final manager = await _read(_packageManagerCommand, limit);
        if (_disposed || run != _tmuxRun) return;
        _tmuxInstall = switch (manager?.trim()) {
          'dnf' => 'sudo dnf install tmux',
          'pacman' => 'sudo pacman -S tmux',
          'zypper' => 'sudo zypper install tmux',
          'apk' => 'sudo apk add tmux',
          _ => 'sudo apt install tmux',
        };
      }
      _tmux = CheckState.missing;
    } else {
      _tmux = CheckState.failed;
    }
    notifyListeners();
  }

  /// All that [command] printed, or null when it could not be run or did not
  /// end within [limit], which ends it.
  Future<String?> _read(
    String command,
    Duration limit, {
    bool stoppable = true,
  }) {
    final done = Completer<String?>();
    final lines = <String>[];
    StreamSubscription<String>? sub;
    Timer? timer;
    late final void Function() stop;
    void end(String? out) {
      if (done.isCompleted) return;
      timer?.cancel();
      _stops.remove(stop);
      done.complete(out);
      unawaited(sub?.cancel());
    }

    stop = () => end(null);
    timer = Timer(limit, stop);
    if (stoppable) _stops.add(stop);
    sub = runner
        .run(command)
        .listen(
          lines.add,
          onError: (Object _) => end(null),
          onDone: () => end(lines.join('\n')),
        );
    return done.future;
  }

  @override
  void dispose() {
    _disposed = true;
    for (final stop in _stops.toList()) {
      stop();
    }
    login.cancel();
    login.dispose();
    runner.dispose();
    super.dispose();
  }
}
