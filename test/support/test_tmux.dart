/// The one way a test runs tmux (#1156), widget, live and integration tests
/// alike. `test/tmux_guard_test.dart` goes red for a call beside it.
///
/// `TMUX` wins over `TMUX_TMPDIR`, and a test run from a tmux pane carries it:
/// a `kill-server` handed the parent's environment ended the server of whoever
/// ran the tests. So no environment here has `TMUX`, nothing inherits the
/// parent's, and a server is ended only where its socket is the test's own.
library;

import 'dart:io';

/// The tmux installed on this machine, or null.
final String? realTmux = () {
  if (Platform.isWindows) return null;
  final found = Process.runSync('sh', ['-c', 'command -v tmux']).stdout;
  final path = '$found'.trim();
  return path.isEmpty ? null : path;
}();

final String _uid = '${Process.runSync('id', ['-u']).stdout}'.trim();

/// Where a test's shell looks for programs, Homebrew's among them.
const testPath = '/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin';

/// A tmux server of one test's own.
class TestTmux {
  /// The server whose socket is in [dir]. [socket] is its own name, and a
  /// `tmux` that only reaches it is first on [env]'s PATH and in
  /// `SSHBOX_TMUX`. Null is tmux's `default` in [dir], with no such `tmux`:
  /// only for a test of the app's code that names that socket itself.
  ///
  /// [env] is added to the environment and [path] is its PATH; `HOME` is
  /// [dir] unless [env] says otherwise.
  TestTmux(
    Directory dir, {
    this.socket = 'jt',
    String path = testPath,
    Map<String, String> env = const {},
  }) : folder = dir.resolveSymbolicLinksSync() {
    if (Platform.isWindows) return;
    // As tmux makes it under TMUX_TMPDIR, and only for its user.
    final sockets = File(socketPath).parent..createSync();
    Process.runSync('chmod', ['700', sockets.path]);
    String? wrapper;
    final real = realTmux;
    if (socket != null && real != null) {
      wrapper = '${(Directory('$folder/tmux-bin')..createSync()).path}/tmux';
      File(
        wrapper,
      ).writeAsStringSync("#!/bin/sh\nexec '$real' -S '$socketPath' \"\$@\"\n");
      Process.runSync('chmod', ['700', wrapper]);
    }
    this.env = {
      'HOME': folder,
      'SHELL': '/bin/sh',
      ...env,
      'PATH': wrapper == null ? path : '$folder/tmux-bin:$path',
      'TMUX_TMPDIR': folder,
      'SSHBOX_TMUX': ?wrapper,
    }..removeWhere((key, _) => key == 'TMUX' || key == 'TMUX_PANE');
  }

  /// The test's folder, links resolved.
  final String folder;
  final String? socket;

  /// What the app and the test's shells run under: the whole environment.
  Map<String, String> env = const {};

  /// Where the server listens, for tmux by itself as for [run].
  String get socketPath => '$folder/tmux-$_uid/${socket ?? 'default'}';

  /// Runs tmux against this server, and no other.
  Future<ProcessResult> run(List<String> args) {
    _own(args);
    return Process.run(
      realTmux!,
      ['-S', socketPath, ...args],
      environment: env,
      includeParentEnvironment: false,
    );
  }

  ProcessResult runSync(List<String> args) {
    _own(args);
    return Process.runSync(
      realTmux!,
      ['-S', socketPath, ...args],
      environment: env,
      includeParentEnvironment: false,
    );
  }

  /// What [args] print.
  Future<String> out(List<String> args) async =>
      '${(await run(args)).stdout}'.trim();

  /// A tmux that stays. Its command line is left as the app writes it, so the
  /// environment alone says which server.
  Future<Process> start(List<String> args) => Process.start(
    'tmux',
    args,
    environment: env,
    includeParentEnvironment: false,
  );

  /// [command] in a shell that finds this server and no other.
  Future<ProcessResult> shell(String command, {String? workingDirectory}) =>
      Process.run(
        '/bin/sh',
        ['-c', command],
        environment: env,
        includeParentEnvironment: false,
        workingDirectory: workingDirectory,
      );

  Future<void> killServer() async {
    if (realTmux != null) await run(['kill-server']);
  }

  /// `kill-server` is run only where the socket really is inside [folder]:
  /// thrown where it is not, or where the folder has gone.
  void _own(List<String> args) {
    if (!args.contains('kill-server')) return;
    final sockets = File(socketPath).parent.resolveSymbolicLinksSync();
    if (!sockets.startsWith('$folder/')) {
      throw StateError('$sockets is not in $folder: kill-server is not run');
    }
  }
}

// --------------------------------------------------------------------------
// Integration tests: the app under test is this process, and its server is the
// run's own, which `tools/e2e_desktop.sh` gives through `TMUX_TMPDIR`, or a CI
// runner's.

bool get onCI => Platform.environment['CI'] == 'true';

/// This process's environment without the server it was started from.
Map<String, String> get runTmuxEnv {
  final env = {...Platform.environment}
    ..remove('TMUX')
    ..remove('TMUX_PANE');
  if (!onCI && (env['TMUX_TMPDIR'] ?? '').isEmpty) {
    throw StateError(
      'no tmux server of this run: run through tools/e2e_desktop.sh',
    );
  }
  return env;
}

/// Runs tmux against the run's own server.
Future<ProcessResult> runTmux(
  List<String> args, {
  Map<String, String> env = const {},
  String? workingDirectory,
}) => Process.run(
  'tmux',
  args,
  environment: {...runTmuxEnv, ...env},
  includeParentEnvironment: false,
  workingDirectory: workingDirectory,
);

ProcessResult runTmuxSync(List<String> args) => Process.runSync(
  'tmux',
  args,
  environment: runTmuxEnv,
  includeParentEnvironment: false,
);

/// Ends the run's server: on CI alone, where it is nobody's.
Future<void> endRunTmux() async {
  if (onCI) await runTmux(['kill-server']);
}
