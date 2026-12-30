// #1156: our own tests ended the tmux server of whoever ran them, since `TMUX`
// wins over `TMUX_TMPDIR`. A test that runs tmux does it through
// support/test_tmux.dart, and this file goes red for a call beside it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/test_tmux.dart';

const _helper = 'test/support/test_tmux.dart';
const _guard = 'test/tmux_guard_test.dart';

/// `kill-server` lines a CI host's own shell runs, each behind `onCI`.
const _onCiOnly = {'integration_test/desktop_smoke_test.dart': 2};

/// A process that is tmux itself.
final _started = RegExp(
  r'''(Process\s*\.\s*(run|runSync|start)|exec\.Command(Context)?)\s*\(\s*(ctx\s*,\s*)?(['"]([^'"]*/)?tmux['"]|realTmux\b)''',
);

/// A shell command that runs tmux, or an environment made to point one
/// somewhere: allowed only beside the helper's import.
final _reaches = RegExp(
  r'''\btmux (-[A-Za-z]|new|kill|attach|ls\b|list-|has-|send-|display|show|set|capture|split)|['"]TMUX_TMPDIR['"]\s*:''',
);

final _processes = RegExp(r'Process\s*\.\s*(run|runSync|start)\b');

/// The app's own look for left clients (#1156): a test names it its server, or
/// stands in for the run.
final _looks = RegExp(
  r'\b(endLeftoverTmuxClients(Command)?|testTmuxEnvironment)\b',
);

/// The app started, which looks as it starts, and the binding that tells a
/// test from the app.
final _startsApp = RegExp(r'\b(app\.main|startApp)\(');
final _testBinding = RegExp(
  r'\btestWidgets\(|TestWidgetsFlutterBinding\.ensureInitialized\(',
);

/// What in [source], the file at [path], runs tmux beside the helper.
List<String> besideTheHelper(String path, String source) {
  final code = source
      .split('\n')
      .where((line) => !line.trimLeft().startsWith('//'))
      .join('\n');
  final kills = 'kill-server'.allMatches(code).length;
  final helped = code.contains("support/test_tmux.dart';");
  return [
    if (_started.hasMatch(code)) '$path starts tmux itself',
    if (kills != (_onCiOnly[path] ?? 0)) '$path says kill-server $kills times',
    if (_processes.hasMatch(code) && _reaches.hasMatch(code) && !helped)
      '$path runs tmux without support/test_tmux.dart',
    if (_looks.hasMatch(code) && !helped)
      '$path looks for left clients without support/test_tmux.dart',
    if (code.contains('JeanshBinding.ensureInitialized'))
      '$path makes the app\'s own binding, so that a test is taken for it',
    if (_startsApp.hasMatch(code) && !_testBinding.hasMatch(code))
      '$path starts the app with no test binding made first',
  ];
}

void main() {
  test('no test runs tmux beside the helper', () {
    final sources = [
      for (final folder in ['test', 'integration_test', 'agent'])
        for (final file in Directory(folder).listSync(recursive: true))
          if (file is File &&
              (folder == 'agent'
                  ? file.path.endsWith('_test.go')
                  : file.path.endsWith('.dart')))
            file,
    ];
    expect(sources.length, greaterThan(100));
    expect([
      for (final file in sources)
        if (file.path.replaceAll(r'\', '/') case final path
            when path != _helper && path != _guard)
          ...besideTheHelper(path, file.readAsStringSync()),
    ], isEmpty);
  });

  test('the guard sees each way of going past the helper', () {
    for (final source in [
      "Process.run('tmux', ['ls']);",
      "Process.runSync(\n  '/usr/bin/tmux',\n  const [],\n);",
      'Process.start(realTmux!, args);',
      'exec.Command("tmux", "ls").Run()',
      "await tmux.run(['kill-server']);",
      "Process.run('sh', ['-c', 'tmux new-session -d']);",
      "Process.run('sh', ['-c', c], environment: {'TMUX_TMPDIR': d});",
      'await endLeftoverTmuxClients(environment: env);',
      "Process.run('sh', ['-c', endLeftoverTmuxClientsCommand]);",
      'testTmuxEnvironment = Platform.environment;',
      'JeanshBinding.ensureInitialized(ctrlOpensLinks: () => false);',
      "test('x', () async => app.main());",
      "test('x', () => startApp());",
    ]) {
      expect(besideTheHelper('test/x.dart', source), isNotEmpty, reason: source);
    }
    expect(
      besideTheHelper(
        'test/x.dart',
        "import 'support/test_tmux.dart';\n"
            "// Process.run('tmux', ['kill-server'])\n"
            "Process.run('sh', ['-c', 'tmux new-session -d']);\n",
      ),
      isEmpty,
    );
  });

  group('the helper', skip: realTmux == null ? 'no tmux here' : null, () {
    Directory folder() {
      final dir = Directory.systemTemp.createTempSync('gd');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      return dir;
    }

    /// Another server, standing for the one of whoever runs the tests.
    Future<TestTmux> another() async {
      final server = TestTmux(folder());
      addTearDown(server.killServer);
      final made = await server.run(['new-session', '-d', '-s', 'theirs']);
      expect(made.exitCode, 0, reason: '${made.stderr}');
      return server;
    }

    Future<String> sessions(TestTmux server) =>
        server.out(['list-sessions', '-F', '#{session_name}']);

    test('leaves the server TMUX names alone', () async {
      final theirs = await another();
      final own = TestTmux(
        folder(),
        env: {'TMUX': '${theirs.socketPath},1,0', 'TMUX_PANE': '%0'},
      );
      expect(own.env.keys, isNot(anyOf(contains('TMUX'), contains('TMUX_PANE'))));
      // As the app and a test's shell reach it: by the environment alone.
      await own.shell('tmux new-session -d -s mine');
      expect(await sessions(own), 'mine');
      await own.killServer();
      expect(await sessions(theirs), 'theirs');
    });

    test('runs no kill-server on a socket outside its folder', () async {
      final theirs = await another();
      final own = TestTmux(folder());
      // Its socket folder now leads to the other server's.
      final sockets = File(own.socketPath).parent..deleteSync();
      Link(sockets.path).createSync(File(theirs.socketPath).parent.path);
      expect(own.killServer, throwsStateError);
      expect(await sessions(theirs), 'theirs');
    });

    test('runs no kill-server once its folder has gone', () {
      final dir = folder();
      final own = TestTmux(dir);
      dir.deleteSync(recursive: true);
      expect(own.killServer, throwsA(isA<FileSystemException>()));
    });
  });
}
