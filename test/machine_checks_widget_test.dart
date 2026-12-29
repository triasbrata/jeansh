import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/machine_checks.dart';
import 'package:sshbox/src/telemetry/app_log.dart';
import 'package:sshbox/src/ui/setup/machine_checks.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'support/fake_check_runner.dart';

Future<MachineCheckModel> _show(
  WidgetTester tester,
  FakeCheckRunner runner,
) async {
  final model = MachineCheckModel(
    runner: runner,
    platform: TargetPlatform.macOS,
  );
  addTearDown(model.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: Scaffold(
        body: SizedBox(
          // Wider than the wizard's column: the test font's letters are squares.
          width: 560,
          child: SingleChildScrollView(child: MachineChecks(model: model)),
        ),
      ),
    ),
  );
  await tester.pump();
  return model;
}

/// Frames without `pumpAndSettle`, which a running spinner never lets end.
Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// Neither the screen nor the log says whose account it is.
void _noAccount() {
  expect(find.textContaining('example.com'), findsNothing);
  expect(find.textContaining('Example Org'), findsNothing);
  expect(appLog.current, isNot(contains('example.com')));
  expect(appLog.current, isNot(contains('Example Org')));
}

void main() {
  testWidgets('install asks first, shows the command, and checks again', (
    tester,
  ) async {
    final runner = FakeCheckRunner(claude: FakeCheckRunner.noClaude);
    await _show(tester, runner);

    expect(find.text('Claude Code: Not installed'), findsOneWidget);
    expect(find.textContaining('sign'), findsNothing);
    expect(find.text('tmux 3.5a'), findsOneWidget);

    await tester.tap(find.text('Install'));
    await _frames(tester);
    expect(
      find.text('curl -fsSL https://claude.ai/install.sh | bash'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await _frames(tester);
    expect(runner.installed, isEmpty);

    await tester.tap(find.text('Install'));
    await _frames(tester);
    await tester.tap(find.text('Install').last);
    await _frames(tester);
    expect(find.text('Installing Claude Code…'), findsOneWidget);
    expect(runner.installed, hasLength(1));

    runner.claude = '2.1.352 (Claude Code)';
    runner.installer.complete();
    await _frames(tester);
    expect(find.text('Claude Code 2.1.352'), findsOneWidget);
    expect(find.text('Signed in to Claude'), findsOneWidget);
    _noAccount();
  });

  testWidgets('sign in runs the sign-in flow, then checks again', (
    tester,
  ) async {
    final runner = FakeCheckRunner(auth: FakeCheckRunner.signedOut);
    await _show(tester, runner);
    expect(find.text('Not signed in to Claude'), findsOneWidget);

    await tester.tap(find.text('Sign in'));
    await _frames(tester);
    expect(runner.signInRun, signInCommand);
    expect(find.text('Code from the browser'), findsOneWidget);

    runner.say('Visit https://claude.ai/oauth/example to sign in\r\n');
    await _frames(tester);
    expect(find.byKey(const ValueKey('sign-in-url')), findsOneWidget);

    runner.auth = FakeCheckRunner.signedIn;
    runner.say('\r\n{"jeansh_login":{"ok":true}}\r\n');
    await _frames(tester);
    expect(find.text('Signed in to Claude'), findsOneWidget);
    expect(find.text('Sign in'), findsNothing);
    expect(runner.terminalClosed, isTrue);
    _noAccount();
  });

  testWidgets('a sign-in that fails says why and can be tried again', (
    tester,
  ) async {
    final runner = FakeCheckRunner(auth: FakeCheckRunner.signedOut);
    await _show(tester, runner);
    await tester.tap(find.text('Sign in'));
    await _frames(tester);
    runner.say('\r\n{"jeansh_login":{"ok":false,"reason":"No browser."}}\r\n');
    await _frames(tester);

    expect(find.text('No browser.'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
  });

  testWidgets('an unreadable answer is never "signed out"', (tester) async {
    await _show(tester, FakeCheckRunner(auth: 'oops'));
    expect(find.text('Could not check sign-in'), findsOneWidget);
    expect(find.text('Sign in'), findsNothing);
    expect(find.text('Not signed in to Claude'), findsNothing);
  });

  testWidgets('copy command puts it on the clipboard', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _show(tester, FakeCheckRunner(tmux: FakeCheckRunner.noTmux));
    expect(
      find.text('tmux not installed: terminals end when Wren closes'),
      findsOneWidget,
    );

    await tester.tap(find.text('Copy command'));
    await _frames(tester);
    expect(copied, 'brew install tmux');
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('the window taking focus again runs the checks again', (
    tester,
  ) async {
    final runner = FakeCheckRunner(tmux: FakeCheckRunner.noTmux);
    await _show(tester, runner);
    expect(find.text('FOUND ON THIS MAC'), findsOneWidget);
    expect(runner.count('claude'), 1);

    runner.tmux = 'tmux 3.5a';
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(runner.count('tmux'), 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _frames(tester);

    expect(runner.count('claude'), 2);
    expect(runner.count('auth'), 2);
    expect(find.text('tmux 3.5a'), findsOneWidget);
  });

  testWidgets('says it is checking until the checks answer', (tester) async {
    await _show(tester, FakeCheckRunner(auth: null, tmux: null));
    expect(find.text('CHECKING THIS MAC…'), findsOneWidget);
    expect(find.text('Claude Code 2.1.352'), findsOneWidget);
    expect(find.text('Checking sign-in…'), findsOneWidget);
    expect(find.text('Looking for tmux…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a given model outlives the widget, which stops listening', (
    tester,
  ) async {
    final runner = FakeCheckRunner();
    final model = await _show(tester, runner);
    await tester.pumpWidget(const SizedBox());
    // A given model is its owner's: still usable, and no longer asked by focus.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(runner.count('claude'), 1);
    expect(runner.disposed, isFalse);
    model.refresh();
    await tester.pump();
    expect(runner.count('claude'), 2);
  });
}
