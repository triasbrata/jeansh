import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/machine_checks.dart';
import 'package:sshbox/src/session/local_transport.dart';

import 'support/fake_check_runner.dart';

Future<MachineCheckModel> _checked(
  WidgetTester tester,
  FakeCheckRunner runner, {
  TargetPlatform platform = TargetPlatform.macOS,
}) async {
  final model = MachineCheckModel(runner: runner, platform: platform)
    ..refresh();
  addTearDown(model.dispose);
  await tester.pump();
  return model;
}

void main() {
  group('the checks', () {
    testWidgets('all there', (tester) async {
      final runner = FakeCheckRunner();
      final model = await _checked(tester, runner);

      expect(model.claude, CheckState.found);
      expect(model.claudeVersion, '2.1.352');
      expect(model.auth, CheckState.found);
      expect(model.tmux, CheckState.found);
      expect(model.tmuxVersion, '3.5a');
      expect(model.checking, isFalse);
    });

    testWidgets('signed out', (tester) async {
      final model = await _checked(
        tester,
        FakeCheckRunner(auth: FakeCheckRunner.signedOut),
      );
      expect(model.auth, CheckState.missing);
    });

    testWidgets('no Claude Code: no sign-in to check', (tester) async {
      final runner = FakeCheckRunner(claude: FakeCheckRunner.noClaude);
      final model = await _checked(tester, runner);

      expect(model.claude, CheckState.missing);
      expect(model.showAuth, isFalse);
      expect(runner.count('auth'), 0);
    });

    testWidgets('unreadable output is "could not check"', (tester) async {
      for (final auth in [
        '',
        'error: unknown command',
        '{"loggedIn": "no"}',
        '{"email": "someone@example.com"}',
        '{broken',
      ]) {
        final model = await _checked(tester, FakeCheckRunner(auth: auth));
        expect(model.auth, CheckState.failed, reason: auth);
      }
      final model = await _checked(
        tester,
        FakeCheckRunner(claude: 'node: not found', tmux: 'Segmentation fault'),
      );
      expect(model.claude, CheckState.failed);
      expect(model.auth, CheckState.failed);
      expect(model.tmux, CheckState.failed);
    });

    testWidgets('a Claude Code with no `auth status` is not asked', (
      tester,
    ) async {
      final runner = FakeCheckRunner(claude: '2.1.40 (Claude Code)');
      final model = await _checked(tester, runner);

      expect(model.claude, CheckState.found);
      expect(model.auth, CheckState.failed);
      expect(runner.count('auth'), 0);

      final newer = FakeCheckRunner(claude: '2.1.41 (Claude Code)');
      expect((await _checked(tester, newer)).auth, CheckState.found);
    });

    testWidgets('each check ends on its own after 10 seconds', (tester) async {
      final runner = FakeCheckRunner(tmux: null, auth: null);
      final model = await _checked(tester, runner);
      expect(model.claude, CheckState.found);

      await tester.pump(const Duration(seconds: 9));
      expect(model.auth, CheckState.checking);
      expect(model.tmux, CheckState.checking);
      await tester.pump(const Duration(seconds: 1));
      expect(model.auth, CheckState.failed);
      expect(model.tmux, CheckState.failed);
      expect(runner.cancelled, unorderedEquals(['auth', 'tmux']));

      final hung = await _checked(
        tester,
        FakeCheckRunner(claude: null, tmux: 'tmux 3.5a'),
      );
      // Nothing waits for Claude's.
      expect(hung.tmux, CheckState.found);
      await tester.pump(const Duration(seconds: 10));
      expect(hung.claude, CheckState.failed);
      expect(hung.auth, CheckState.failed);
    });

    testWidgets('tmux missing names the platform\'s own command', (
      tester,
    ) async {
      final mac = await _checked(
        tester,
        FakeCheckRunner(tmux: FakeCheckRunner.noTmux),
      );
      expect(mac.tmux, CheckState.missing);
      expect(mac.tmuxInstall, 'brew install tmux');

      for (final (manager, command) in [
        ('apt-get', 'sudo apt install tmux'),
        ('dnf', 'sudo dnf install tmux'),
        ('pacman', 'sudo pacman -S tmux'),
        ('zypper', 'sudo zypper install tmux'),
        ('apk', 'sudo apk add tmux'),
      ]) {
        final linux = await _checked(
          tester,
          FakeCheckRunner(tmux: FakeCheckRunner.noTmux, manager: manager),
          platform: TargetPlatform.linux,
        );
        expect(linux.tmuxInstall, command);
      }
    });

    testWidgets('no tmux row on Windows', (tester) async {
      final runner = FakeCheckRunner();
      final model = await _checked(
        tester,
        runner,
        platform: TargetPlatform.windows,
      );
      expect(model.showTmux, isFalse);
      expect(model.checking, isFalse);
      expect(runner.count('tmux'), 0);
    });

    testWidgets('install says so until the check after it', (tester) async {
      final runner = FakeCheckRunner(claude: FakeCheckRunner.noClaude);
      final model = await _checked(tester, runner);

      model.install();
      await tester.pump();
      expect(model.installing, isTrue);
      expect(model.showAuth, isFalse);
      expect(
        runner.installed.single,
        '{ curl -fsSL https://claude.ai/install.sh | bash; } </dev/null',
      );
      // Focus coming back does not take "Installing" away.
      model.refresh();
      await tester.pump();
      expect(model.installing, isTrue);
      expect(runner.count('claude'), 1);
      // Nor does the time limit of a check.
      await tester.pump(const Duration(minutes: 1));
      expect(model.installing, isTrue);

      runner.claude = '2.1.352 (Claude Code)';
      runner.installer.complete();
      await tester.pump();
      expect(model.claude, CheckState.found);
      expect(model.auth, CheckState.found);
      expect(model.installFailed, isFalse);
    });

    testWidgets('an install that installs nothing says so', (tester) async {
      final runner = FakeCheckRunner(claude: FakeCheckRunner.noClaude);
      final model = await _checked(tester, runner);

      model.install();
      runner.installer.complete();
      await tester.pump();
      expect(model.claude, CheckState.missing);
      expect(model.installFailed, isTrue);
      model.refresh();
      await tester.pump();
      expect(model.installFailed, isTrue);
    });

    testWidgets('a disposed model ends its checks, not its installer', (
      tester,
    ) async {
      final runner = FakeCheckRunner(claude: FakeCheckRunner.noClaude);
      final model = MachineCheckModel(
        runner: runner,
        platform: TargetPlatform.macOS,
      );
      model.install();
      runner.tmux = null;
      model.refresh();
      await tester.pump();
      model.dispose();
      await tester.pump();
      expect(runner.cancelled, ['tmux']);
      expect(runner.disposed, isTrue);
      runner.installer.complete();
      await tester.pump(const Duration(minutes: 10));
    });
  });

  // The commands, run by a real sh over stand-ins: quoting read right and run
  // wrong has happened here before. No real claude is ever reached: the
  // stand-in is first on PATH, which each sign-in checks before it starts.
  group('the commands on a real sh', () {
    late Directory home;
    late Map<String, String> env;

    void script(String path, String body) {
      File('${home.path}/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\n$body\n');
      expect(
        Process.runSync('chmod', ['755', '${home.path}/$path']).exitCode,
        0,
      );
    }

    void standInClaude({required bool loggedIn}) => script(
      'bin/claude',
      'case "\$1 \$2" in '
          '"--version ") echo "2.1.352 (Claude Code)";; '
          '"auth status") printf \'{\\n  "loggedIn": $loggedIn\\n}\\n\'; '
          'exit ${loggedIn ? 0 : 1};; '
          '"auth login") echo "stand-in login";; esac',
    );

    setUp(() {
      home = Directory.systemTemp.createTempSync('checks home ');
      env = {
        'HOME': home.path,
        'SHELL': '/bin/sh',
        'PATH': '${home.path}/bin:/usr/bin:/bin',
      };
      standInClaude(loggedIn: false);
      script('bin/tmux', 'echo "tmux 9.9z"');
    });
    tearDown(() => home.deleteSync(recursive: true));

    Future<String> signIn() async {
      final which = await Process.run(
        '/bin/sh',
        ['-c', 'command -v claude'],
        environment: env,
        includeParentEnvironment: false,
      );
      expect('${which.stdout}'.trim(), '${home.path}/bin/claude');
      final ran = await Process.run(
        '/bin/sh',
        ['-c', signInCommand],
        environment: env,
        includeParentEnvironment: false,
      );
      return ran.stdout as String;
    }

    test('the three checks', () async {
      final model = MachineCheckModel(
        runner: LocalCheckRunner(
          transport: LocalTransport(windows: false, environment: env),
        ),
        platform: TargetPlatform.macOS,
      );
      addTearDown(model.dispose);
      model.refresh();
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (model.checking && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(model.claudeVersion, '2.1.352');
      expect(model.auth, CheckState.missing);
      expect(model.tmuxVersion, '9.9z');
    });

    test('the sign-in ends with how it went', () async {
      expect(
        await signIn(),
        'stand-in login\n\n'
        '{"jeansh_login":{"ok":false,'
        '"reason":"claude auth login did not sign in."}}\n',
      );
      standInClaude(loggedIn: true);
      expect(await signIn(), endsWith('\n{"jeansh_login":{"ok":true}}\n'));
    });

    test("jeansh-agent's login is run where the helper is there", () async {
      script('.local/share/jeansh/jeansh-agent', 'echo "agent \$1"');
      expect(await signIn(), 'agent login\n');
    });
  }, skip: Platform.isWindows);
}
