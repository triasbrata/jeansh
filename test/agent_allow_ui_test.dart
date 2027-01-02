import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_chat.dart' show Retried, RuleSave;
import 'package:sshbox/src/agent/agent_permission_rules.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/ui/agent/permission_card.dart';
import 'package:sshbox/src/ui/chat_page.dart' show drawAgentEntry;
import 'package:sshbox/src/ui/tui.dart';

const _phone = Size(390, 844);
const _wide = Size(900, 900);

Future<void> _show(
  WidgetTester tester,
  Widget child, {
  Size size = _wide,
  TermulPalette palette = TermulPalette.paper,
  double textScale = 1,
}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(palette),
      builder: (context, page) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: page!,
      ),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
  await _rest(tester);
}

/// Past the time a card takes before anything may allow it.
Future<void> _rest(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(AskGate.settles);
  await tester.pump();
}

/// Opens a menu from [opener] and waits until a pick in it counts.
Future<void> _menu(WidgetTester tester, Finder opener) async {
  // A menu that just closed lay over the card.
  await _rest(tester);
  await tester.tap(opener);
  await tester.pumpAndSettle();
  await _rest(tester);
}

ChatPermissionRequest _request([String command = 'go test ./...']) =>
    ChatPermissionRequest(
      requestId: 'r1',
      tool: 'Bash',
      input: {'command': command},
    );

PermissionCard _card(
  ChatPermissionRequest r, {
  VoidCallback? onAllow,
  VoidCallback? onDeny,
  void Function(AllowScope)? onAllowScope,
  bool Function(String)? onTell,
}) => PermissionCard(
  request: r,
  project: 'svc',
  rules: const [PermissionRule('Bash', 'go test ./...')],
  onAllow: onAllow ?? () {},
  onDeny: onDeny ?? () {},
  onAllowScope: onAllowScope ?? (_) {},
  onTell: onTell ?? (_) => true,
);

ChatToolRun _run({
  bool denied = false,
  String result = 'The user denied this.',
}) => ChatToolRun(id: 'c1', name: 'Bash', input: {'command': 'go test ./...'})
  ..result = result
  ..failed = true
  ..denied = denied;

Finder get _arrow => find.byKey(const ValueKey('allow-menu-r1'));

void main() {
  group('the refused tool row', () {
    Widget row(ChatToolRun run, List<AllowScope> picked) => drawAgentEntry(
      run,
      onTapLink: (_, _, _) {},
      refused: (r) => RefusedRow(
        run: r,
        project: 'svc',
        rules: const [PermissionRule('Bash', 'go test ./...')],
        onRetry: picked.add,
      ),
    );

    testWidgets('says who refused it, and keeps the call and what Claude was '
        'told', (tester) async {
      for (final (result, title, why) in const [
        ('The user denied this.', 'Denied by you', 'Details'),
        ('Auto mode blocked it.', 'Blocked by Auto mode', 'Why?'),
        (
          'Permission to use Bash has been denied.',
          'Blocked by a permission rule',
          'Why?',
        ),
      ]) {
        await _show(tester, row(_run(denied: true, result: result), []));
        expect(find.text(title), findsOneWidget);
        expect(find.text('Bash: go test ./...'), findsOneWidget);
        expect(find.text(result), findsNothing);
        await tester.tap(find.text(why));
        await tester.pump();
        expect(find.text(result), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a click too soon reads as not ready', (tester) async {
      final picked = <AllowScope>[];
      await _show(tester, row(_run(denied: true), picked));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(body: row(_run(denied: true), picked)),
        ),
      );
      await tester.pump();
      List<bool> unready() => [
        for (final b in tester.widgetList<TuiButton>(find.byType(TuiButton)))
          if (b.label.startsWith('Allow')) b.unready,
      ];
      expect(unready(), [false, false]);
      await tester.tap(find.text('Allow once'));
      await tester.pump();
      expect(unready(), [true, true]);
      expect(picked, isEmpty);
      await _rest(tester);
      expect(unready(), [false, false]);
    });

    testWidgets('allows once and retries, or from now on with the rule it '
        'would add', (tester) async {
      final picked = <AllowScope>[];
      await _show(tester, row(_run(denied: true), picked));
      await tester.tap(find.text('Allow once'));
      expect(picked, [AllowScope.once]);

      for (final label in ['Always for this project', 'For this agent']) {
        await _menu(tester, find.text('Allow always…'));
        // The row's button alone: the menu does not offer it again.
        expect(find.text('Allow once'), findsOneWidget);
        expect(find.text('svc\nBash(go test ./...)'), findsOneWidget);
        expect(
          find.text('Until it stops\nBash(go test ./...)'),
          findsOneWidget,
        );
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      expect(picked, [AllowScope.once, AllowScope.project, AllowScope.session]);
    });

    testWidgets('allows nothing as it appears, and a long command approves '
        'immediately once settled without expanding', (tester) async {
      final picked = <AllowScope>[];
      final run =
          ChatToolRun(
              id: 'c1',
              name: 'Bash',
              input: {
                'command': List.generate(30, (i) => 'echo $i').join('\n'),
              },
            )
            ..result = 'no'
            ..denied = true;
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(body: SingleChildScrollView(child: row(run, picked))),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Allow once'));
      await tester.tap(find.text('Allow always…'));
      await tester.pumpAndSettle();
      expect(picked, isEmpty);
      expect(find.text('Always for this project'), findsNothing);
      await _rest(tester);
      // Cut, yet Allow once approves immediately without expanding.
      expect(find.text('Show all'), findsOneWidget);
      await tester.tap(find.text('Allow once'));
      await tester.pump();
      expect(find.text('Show all'), findsOneWidget);
      expect(picked, [AllowScope.once]);
    });

    testWidgets('closing the menu picks nothing', (tester) async {
      final picked = <AllowScope>[];
      await _show(tester, row(_run(denied: true), picked));
      await tester.tap(find.text('Allow always…'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(picked, isEmpty);
    });

    testWidgets('a call that merely failed is the plain tool row', (
      tester,
    ) async {
      await _show(tester, row(_run(), []));
      expect(find.byType(TuiDeniedRow), findsNothing);
      expect(find.text('Allow once'), findsNothing);
    });
  });

  group('a refused call allowed (#1259)', () {
    const narrow = PermissionRule('Bash', 'go test ./...');
    final long = List.generate(30, (i) => 'echo $i').join('\n');

    ChatToolRun refused([String command = 'go test ./...']) =>
        ChatToolRun(id: 'c1', name: 'Bash', input: {'command': command})
          ..result = 'Auto mode blocked it.'
          ..failed = true
          ..denied = true;

    for (final (screen, size) in const [('phone', _phone), ('wide', _wide)]) {
      for (final label in const ['Allow once', 'Allow always…']) {
        testWidgets('$screen: $label on a truncated call approves immediately '
            'without expanding', (tester) async {
          final picked = <AllowScope>[];
          await _show(
            tester,
            RefusedRow(
              run: refused(long),
              rules: const [narrow],
              onRetry: picked.add,
            ),
            size: size,
          );
          expect(find.text('Show all'), findsOneWidget);
          if (label == 'Allow once') {
            await tester.tap(find.text(label));
            await tester.pumpAndSettle();
            expect(picked, [AllowScope.once]);
            expect(find.text('Show all'), findsOneWidget);
          } else {
            await _menu(tester, find.text(label));
            expect(find.text('Show all'), findsOneWidget);
            await tester.tap(find.text('For this agent'));
            await tester.pumpAndSettle();
            expect(picked, [AllowScope.session]);
            expect(find.text('Show all'), findsOneWidget);
          }
        });
      }

      testWidgets('$screen: each pick is answered on the row, which then has '
          'nothing left to press', (tester) async {
        for (final (scope, said) in const [
          (AllowScope.once, 'Allowed once, trying again'),
          (AllowScope.session, 'Allowed for this agent, trying again'),
          (AllowScope.project, 'Always allowed in svc, trying again'),
        ]) {
          Retried? retried;
          await _show(
            tester,
            StatefulBuilder(
              builder: (_, setState) => RefusedRow(
                run: refused(),
                project: 'svc',
                rules: const [narrow],
                auto: true,
                retried: retried,
                onRetry: (s) => setState(
                  () => retried = Retried(
                    s,
                    rule: s == AllowScope.once ? RuleSave.none : RuleSave.kept,
                  ),
                ),
              ),
            ),
            size: size,
          );
          if (scope == AllowScope.once) {
            await tester.tap(find.text('Allow once'));
          } else {
            await _menu(tester, find.text('Allow always…'));
            await tester.tap(find.text(scope.label));
          }
          await tester.pumpAndSettle();
          expect(find.text(said), findsOneWidget);
          expect(find.text('Allow once'), findsNothing);
          expect(find.text('Allow always…'), findsNothing);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        }
      });
    }

    testWidgets('Auto mode: a rule it drops is not promised as always', (
      tester,
    ) async {
      const wide = PermissionRule('Bash', 'python3 -c:*');
      Future<void> row(PermissionRule rule, AllowScope scope, bool auto) =>
          _show(
            tester,
            RefusedRow(
              run: refused(),
              project: 'svc',
              rules: [rule],
              auto: auto,
              retried: Retried(scope),
              onRetry: (_) {},
            ),
          );
      const checked =
          'Allowed, trying again. Auto mode still checks this kind of call '
          'and may block it again.';
      for (final scope in const [AllowScope.session, AllowScope.project]) {
        await row(wide, scope, true);
        expect(find.text(checked), findsOneWidget);
      }
      await row(wide, AllowScope.project, false);
      expect(find.text('Always allowed in svc, trying again'), findsOneWidget);
      await row(wide, AllowScope.once, true);
      expect(find.text('Allowed once, trying again'), findsOneWidget);
    });

    test('the rules Auto mode drops, as Claude Code 2.1.358 did', () {
      bool checks(String tool, [String? content]) =>
          autoModeChecks(PermissionRule(tool, content));
      for (final dropped in const [
        null, 'python3:*', 'python3 *', 'python3*', 'python3 -c:*', //
        'bash -c:*', 'node -e:*', 'sudo ls:*', 'npm run:*', 'npx:*', 'ssh:*',
      ]) {
        expect(checks('Bash', dropped), isTrue, reason: '$dropped');
      }
      for (final kept in const [
        'python3 -c "print(1)"', 'python3 zz.py:*', 'python3 zz*', 'npm:*', //
        'npm run build:*', 'npx tsc:*', 'git:*', 'git push origin:*', 'go *:*',
        'uv run:*', 'curl:*',
      ]) {
        expect(checks('Bash', kept), isFalse, reason: kept);
      }
      expect(checks('Agent'), isTrue);
      expect(checks('Task'), isTrue);
      expect(checks('Edit', '//repo/.claude/settings.json'), isTrue);
      expect(checks('Edit', '//repo/a.txt'), isFalse);
      expect(checks('SendMessage'), isFalse);
      expect(checks('WebFetch', 'domain:example.com'), isFalse);
    });

    testWidgets('a rule that was not saved says why', (tester) async {
      await _show(
        tester,
        RefusedRow(
          run: refused(),
          rules: const [narrow],
          retried: Retried(AllowScope.project, rule: RuleSave.unsaved)
            ..why = 'it is a link',
          onRetry: (_) {},
        ),
      );
      expect(
        find.text(
          'Allowed, trying again. The rule was not saved: it is a link',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Always allowed'), findsNothing);
    });

    for (final (screen, size) in const [('phone', _phone), ('wide', _wide)]) {
      testWidgets(
        '$screen: a saved rule the agent was not told of has a button '
        'that tells it',
        (tester) async {
          final picked = <AllowScope>[];
          await _show(
            tester,
            RefusedRow(
              run: refused(),
              rules: const [narrow],
              retried: Retried(
                AllowScope.project,
                rule: RuleSave.kept,
                told: false,
              ),
              onRetry: picked.add,
            ),
            size: size,
          );
          expect(
            find.text(
              'The rule is saved. The agent was not told to try again.',
            ),
            findsOneWidget,
          );
          expect(find.text('Allow once'), findsNothing);
          await tester.tap(find.text('Tell the agent'));
          await tester.pump();
          expect(picked, [AllowScope.once]);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('while the rule is saved the row says so, and a rule the '
        'running Claude did not take is not said to hold', (tester) async {
      Future<void> row(RuleSave rule, {bool told = true}) => _show(
        tester,
        RefusedRow(
          run: refused(),
          project: 'svc',
          rules: const [narrow],
          retried: Retried(AllowScope.project, rule: rule, told: told),
          onRetry: (_) {},
        ),
      );
      await row(RuleSave.saving, told: false);
      expect(find.text('Saving the rule…'), findsOneWidget);
      for (final label in const [
        'Allow once',
        'Allow always…',
        'Tell the agent',
      ]) {
        expect(find.text(label), findsNothing);
      }
      await row(RuleSave.notLive);
      expect(
        find.text(
          'Allowed, trying again. The rule is saved, but the running Claude '
          'did not take it: it holds from its next start.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Always allowed'), findsNothing);
    });

    testWidgets('an unconfirmed rule says the running Claude did not confirm '
        'it, and offers Tell the agent when untold', (tester) async {
      final picked = <AllowScope>[];
      final untold = Retried(
        AllowScope.project,
        rule: RuleSave.notLive,
        told: false,
      )..why = 'the running Claude did not confirm it';
      await _show(
        tester,
        RefusedRow(
          run: refused(),
          project: 'svc',
          rules: const [narrow],
          retried: untold,
          onRetry: picked.add,
        ),
      );
      expect(
        find.text(
          'The rule is saved, but the running Claude did not confirm it. '
          'The agent was not told to try again.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Tell the agent'));
      await tester.pump();
      expect(picked, [AllowScope.once]);

      final told = Retried(
        AllowScope.project,
        rule: RuleSave.notLive,
        told: true,
      )..why = 'the running Claude did not confirm it';
      await _show(
        tester,
        RefusedRow(
          run: refused(),
          project: 'svc',
          rules: const [narrow],
          retried: told,
          onRetry: (_) {},
        ),
      );
      expect(
        find.text(
          'Allowed, trying again. The rule is saved, but the running Claude '
          'did not confirm it.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a pick that could not be sent says so', (tester) async {
      await _show(
        tester,
        RefusedRow(
          run: refused(),
          rules: const [narrow],
          onRetry: (_) => false,
        ),
      );
      await tester.tap(find.text('Allow once'));
      await tester.pump();
      expect(
        find.text('Not sent: the agent is not connected. Press again.'),
        findsOneWidget,
      );
    });

    testWidgets('once the same call went through, the row is quiet', (
      tester,
    ) async {
      await _show(
        tester,
        RefusedRow(
          run: refused(),
          rules: const [narrow],
          allowedLater: true,
          onRetry: (_) {},
        ),
        size: _phone,
      );
      expect(find.text('Blocked, then allowed'), findsOneWidget);
      expect(find.text('Blocked by Auto mode'), findsNothing);
      expect(find.byType(TuiButton), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a pick from a row the list let go of while its menu was open '
        'is still sent', (tester) async {
      final picked = <AllowScope>[];
      final there = ValueNotifier(true);
      addTearDown(there.dispose);
      await _show(
        tester,
        ValueListenableBuilder(
          valueListenable: there,
          builder: (_, shown, _) => shown
              ? RefusedRow(
                  run: refused(),
                  rules: const [narrow],
                  onRetry: picked.add,
                )
              : const SizedBox(),
        ),
      );
      await _menu(tester, find.text('Allow always…'));
      there.value = false;
      await tester.pump();
      await tester.tap(find.text('For this agent'));
      await tester.pumpAndSettle();
      expect(picked, [AllowScope.session]);
      expect(tester.takeException(), isNull);
    });
  });

  group('the permission card', () {
    testWidgets('waiting: the tool, the command, one split Allow, Deny and '
        'Tell Claude', (tester) async {
      var allowed = 0, denied = 0;
      final scopes = <AllowScope>[];
      await _show(
        tester,
        _card(
          _request(),
          onAllow: () => allowed++,
          onDeny: () => denied++,
          onAllowScope: scopes.add,
        ),
      );
      expect(find.text('Bash'), findsOneWidget);
      expect(find.text('Needs you'), findsOneWidget);
      expect(find.text('go test ./...'), findsOneWidget);
      expect(find.text('Tell Claude…'), findsOneWidget);
      expect(find.text('⏎ allow · esc deny'), findsNothing, reason: 'Android');
      // The arrow is part of Allow's button, not a button beside it.
      expect(
        find.descendant(of: find.byType(TuiSplitButton), matching: _arrow),
        findsOneWidget,
      );
      await tester.tap(find.text('Allow'));
      await tester.tap(find.text('Deny'));
      expect((allowed, denied, scopes.length), (1, 1, 0));

      await _menu(tester, _arrow);
      expect(find.text('Only this call'), findsOneWidget);
      expect(find.text('svc\nBash(go test ./...)'), findsOneWidget);
      await tester.tap(find.text('Always for this project'));
      await tester.pumpAndSettle();
      await _menu(tester, _arrow);
      await tester.tap(find.text('For this agent'));
      await tester.pumpAndSettle();
      await _menu(tester, _arrow);
      await tester.tap(find.text('Allow once'));
      await tester.pumpAndSettle();
      expect(scopes, [AllowScope.project, AllowScope.session, AllowScope.once]);
      expect(allowed, 1);
    });

    testWidgets('a menu left open while another device answered picks '
        'nothing', (tester) async {
      final r = _request();
      final scopes = <AllowScope>[];
      await _show(tester, _card(r, onAllowScope: scopes.add));
      await _menu(tester, _arrow);
      r.state = PermissionState.answeredElsewhere;
      await tester.tap(find.text('Always for this project'));
      await tester.pumpAndSettle();
      expect(scopes, isEmpty);
    });

    testWidgets('Tell Claude opens a field; its words go once sent, empty '
        'ones never, and Esc closes it', (tester) async {
      final told = <String>[];
      var denied = 0;
      await _show(
        tester,
        _card(
          _request(),
          onDeny: () => denied++,
          onTell: (w) {
            told.add(w);
            return true;
          },
        ),
      );
      expect(find.byType(TuiInput), findsNothing);
      await tester.tap(find.text('Tell Claude…'));
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
      expect(told, isEmpty);
      await tester.tap(find.byType(TextField));
      await tester.enterText(find.byType(TextField), '  use make test  ');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();
      expect(told, ['use make test']);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(TuiInput), findsNothing);
      expect(denied, 0);
    });

    testWidgets('without scopes or Tell, Allow is a plain button', (
      tester,
    ) async {
      await _show(
        tester,
        PermissionCard(request: _request(), onAllow: () {}, onDeny: () {}),
      );
      expect(find.byType(TuiSplitButton), findsNothing);
      expect(find.text('Allow'), findsOneWidget);
      expect(find.text('Tell Claude…'), findsNothing);
    });

    testWidgets('a call with no rule to add offers Allow once alone, on its '
        'card and on its refused row', (tester) async {
      await _show(
        tester,
        PermissionCard(
          request: _request('*'),
          onAllow: () {},
          onDeny: () {},
          onAllowScope: (_) {},
        ),
      );
      expect(find.text('Allow'), findsOneWidget);
      expect(_arrow, findsNothing);

      await _show(
        tester,
        RefusedRow(run: _run(denied: true), rules: const [], onRetry: (_) {}),
      );
      expect(find.text('Allow once'), findsOneWidget);
      expect(find.text('Allow always…'), findsNothing);
      expect(
        find.text(
          'This command cannot be allowed for good: a rule would allow more '
          'than it.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a long command says how much is hidden, and clicking Allow '
        'approves immediately without expanding', (tester) async {
      final command = [
        for (var i = 0; i < 60; i++) 'echo step $i',
        'rm -rf /srv',
      ].join('\n');
      var allowed = 0;
      final scopes = <AllowScope>[];
      await _show(
        tester,
        _card(
          _request(command),
          onAllow: () => allowed++,
          onAllowScope: scopes.add,
        ),
        size: _phone,
      );
      expect(tester.takeException(), isNull);
      final collapsedHeight = tester.getSize(find.byType(TuiAskCard)).height;
      expect(collapsedHeight, lessThan(400));
      expect(
        find.textContaining(RegExp(r'^… \d+ more lines$')),
        findsOneWidget,
      );
      expect(find.text('Show all'), findsOneWidget);
      expect(find.byType(Scrollbar), findsOneWidget);
      // All of it is there to be read, not a cut copy.
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).data,
        command,
      );

      await tester.tap(find.text('Allow'));
      await tester.pump();
      expect((allowed, scopes.length), (1, 0));
      expect(find.text('Show all'), findsOneWidget);
      expect(tester.getSize(find.byType(TuiAskCard)).height, collapsedHeight);

      // Show all expands the card without calling onAllow.
      await tester.tap(find.text('Show all'));
      await tester.pump();
      expect(allowed, 1);
      expect(find.text('Show all'), findsNothing);
      expect(tester.getSize(find.byType(TuiAskCard)).height, greaterThan(900));
    });

    testWidgets('a truncated Edit card: Allow approves immediately without '
        'expanding, Show all expands without approving, and Allow dropdown '
        'approves immediately without expanding', (tester) async {
      final oldLines = [for (var i = 0; i < 40; i++) 'old line $i'].join('\n');
      final newLines = [for (var i = 0; i < 40; i++) 'new line $i'].join('\n');
      ChatPermissionRequest editRequest() => ChatPermissionRequest(
        requestId: 'r1',
        tool: 'Edit',
        input: {
          'file_path': '/repo/lib/foo.dart',
          'old_string': oldLines,
          'new_string': newLines,
        },
      );
      const editRules = [PermissionRule('Edit', '//repo/lib/foo.dart')];

      // 1) Clicking Allow approves immediately without expanding.
      var allowed = 0;
      await _show(
        tester,
        PermissionCard(
          request: editRequest(),
          project: 'svc',
          rules: editRules,
          onAllow: () => allowed++,
          onDeny: () {},
          onAllowScope: (_) {},
        ),
        size: _wide,
      );
      expect(find.text('Show all'), findsOneWidget);
      expect(
        find.text('Read to the end to allow with ⏎ · esc deny'),
        findsNothing,
      );
      final collapsedHeight = tester.getSize(find.byType(TuiAskCard)).height;
      await tester.tap(find.text('Allow'));
      await tester.pump();
      expect(allowed, 1);
      expect(find.text('Show all'), findsOneWidget);
      expect(tester.getSize(find.byType(TuiAskCard)).height, collapsedHeight);

      // 2) Clicking Show all expands the card without calling onAllow.
      await tester.tap(find.text('Show all'));
      await tester.pump();
      expect(allowed, 1);
      expect(find.text('Show all'), findsNothing);
      expect(
        tester.getSize(find.byType(TuiAskCard)).height,
        greaterThan(collapsedHeight),
      );
      await tester.pumpWidget(const SizedBox());

      // 3) Picking from the Allow dropdown on a truncated Edit card approves
      // immediately without expanding.
      final scopes = <AllowScope>[];
      await _show(
        tester,
        PermissionCard(
          request: editRequest(),
          project: 'svc',
          rules: editRules,
          onAllow: () => allowed++,
          onDeny: () {},
          onAllowScope: scopes.add,
        ),
        size: _wide,
      );
      expect(find.text('Show all'), findsOneWidget);
      await _menu(tester, _arrow);
      expect(find.text('Show all'), findsOneWidget);
      await tester.tap(find.text('Allow once'));
      await tester.pumpAndSettle();
      expect(scopes, [AllowScope.once]);
      expect(find.text('Show all'), findsOneWidget);

      await _menu(tester, _arrow);
      await tester.tap(find.text('Always for this project'));
      await tester.pumpAndSettle();
      expect(scopes, [AllowScope.once, AllowScope.project]);
      expect(find.text('Show all'), findsOneWidget);
      expect(allowed, 1);
    });

    testWidgets('a long command scrolled to its end has been read', (
      tester,
    ) async {
      var allowed = 0;
      final command = List.generate(40, (i) => 'echo $i').join('\n');
      await _show(tester, _card(_request(command), onAllow: () => allowed++));
      final scroll = tester
          .widget<Scrollbar>(find.byType(Scrollbar))
          .controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await _rest(tester);
      expect(find.text('Show all'), findsNothing);
      await tester.tap(find.text('Allow'));
      expect(allowed, 1);
    });

    testWidgets('a click that comes with the card does nothing, but on Deny', (
      tester,
    ) async {
      var allowed = 0, denied = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: Scaffold(
            body: _card(
              _request(),
              onAllow: () => allowed++,
              onDeny: () => denied++,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Allow'));
      await tester.tap(_arrow);
      await tester.tap(find.text('Deny'));
      await tester.pumpAndSettle();
      expect((allowed, denied), (0, 1));
      expect(find.text('Always for this project'), findsNothing);
      await _rest(tester);
      await tester.tap(find.text('Allow'));
      expect(allowed, 1);
    });

    testWidgets('a menu row tapped as the menu opens picks nothing', (
      tester,
    ) async {
      final scopes = <AllowScope>[];
      await _show(
        tester,
        _card(_request(), onAllowScope: scopes.add),
        size: _phone,
      );
      await tester.tap(_arrow);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Always for this project'));
      await tester.pumpAndSettle();
      expect(scopes, isEmpty);
    });

    testWidgets('every rule a pick would add is in the menu, whole, one a '
        'line, and on the answered row', (tester) async {
      final rules = [
        PermissionRule('Bash', 'echo ${'long ' * 30}end'),
        const PermissionRule('Bash', 'rm:*'),
      ];
      final shown = rules.map((r) => r.text).join('\n');
      for (final size in [_phone, _wide]) {
        await _show(
          tester,
          PermissionCard(
            request: _request(),
            project: 'svc',
            rules: rules,
            onAllow: () {},
            onDeny: () {},
            onAllowScope: (_) {},
          ),
          size: size,
        );
        await _menu(tester, _arrow);
        final text = tester.widget<Text>(find.text(shown));
        expect((text.maxLines, text.overflow), (null, null));
        expect(find.text('svc · 2 rules'), findsOneWidget);
        expect(find.text('Until it stops · 2 rules'), findsOneWidget);
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
      }
      await _show(
        tester,
        _card(
          _request()
            ..state = PermissionState.allowed
            ..scope = AllowScope.project
            ..rules = [for (final r in rules) r.text],
        ),
      );
      expect(tester.widget<Text>(find.text(shown)).maxLines, isNull);
    });

    testWidgets('a few short rules stay in their entries, which say how many', (
      tester,
    ) async {
      await _show(
        tester,
        PermissionCard(
          request: _request(),
          project: 'svc',
          rules: const [
            PermissionRule('Bash', 'ls:*'),
            PermissionRule('Bash', 'rm:*'),
          ],
          onAllow: () {},
          onDeny: () {},
          onAllowScope: (_) {},
        ),
      );
      await _menu(tester, _arrow);
      const rules = 'Bash(ls:*)\nBash(rm:*)';
      expect(find.text('svc · 2 rules\n$rules'), findsOneWidget);
      expect(find.text('Until it stops · 2 rules\n$rules'), findsOneWidget);
      expect(find.text('Rules these add'), findsNothing);
    });

    for (final (where, size) in [
      // Short enough that the list does not fit.
      ('a computer', const Size(900, 600)),
      ('a phone', _phone),
    ]) {
      testWidgets('a long list of rules on $where stands over the entries that '
          'add it, which are reached only past all of it', (tester) async {
        final rules = [
          for (var i = 0; i < 25; i++)
            PermissionRule('Bash', 'some-long-command number-$i --flag:*'),
        ];
        final shown = rules.map((r) => r.text).join('\n');
        final picked = <AllowScope>[];
        await _show(
          tester,
          PermissionCard(
            request: _request(),
            project: 'svc',
            rules: rules,
            onAllow: () {},
            onDeny: () {},
            onAllowScope: picked.add,
          ),
          size: size,
        );
        await _menu(tester, _arrow);
        final list = find.text(shown);
        final entry = find.text('Always for this project');
        expect(find.text('Allow once').hitTestable(), findsOneWidget);
        // Not there to be picked while the list runs off the menu.
        expect(entry.hitTestable(), findsNothing);
        await tester.scrollUntilVisible(
          find.text('Until it stops · 25 rules'),
          200,
          scrollable: find
              .ancestor(
                of: find.text('Allow once'),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(find.text('svc · 25 rules'), findsOneWidget);
        expect(
          tester.getTopLeft(entry).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(list).dy),
        );
        await tester.tap(entry);
        await tester.pumpAndSettle();
        expect(picked, [AllowScope.project]);
      });
    }

    testWidgets('one rule too long for its entry is listed too', (
      tester,
    ) async {
      final rule = PermissionRule('Bash', 'echo ${'long ' * 40}end');
      await _show(
        tester,
        RefusedRow(
          run: _run(denied: true),
          project: 'svc',
          rules: [rule],
          onRetry: (_) {},
        ),
      );
      await _menu(tester, find.text('Allow always…'));
      expect(find.text(rule.text), findsOneWidget);
      expect(find.text('svc · 1 rule'), findsOneWidget);
      expect(find.text('Until it stops · 1 rule'), findsOneWidget);
    });

    for (final (where, size) in [('a computer', _wide), ('a phone', _phone)]) {
      testWidgets('on $where, a file\'s rule is said to cover later changes or '
          'reads of the file, under both entries; a command\'s is not', (
        tester,
      ) async {
        for (final (tool, input, note) in const [
          (
            'Edit',
            {'file_path': '/p/a.dart'},
            'Also allows later changes of this file.',
          ),
          (
            'Read',
            {'file_path': '/p/a.dart'},
            'Also allows later reads of this file.',
          ),
          ('Bash', {'command': 'go test ./...'}, null),
        ]) {
          await _show(
            tester,
            RefusedRow(
              run: ChatToolRun(id: 'c1', name: tool, input: input)
                ..result = 'no'
                ..denied = true,
              project: 'svc',
              rules: [narrowestRule(tool, input)!],
              onRetry: (_) {},
            ),
            size: size,
          );
          await _menu(tester, find.text('Allow always…'));
          final said = find.textContaining('Also allows later');
          if (note == null) {
            expect(said, findsNothing);
          } else {
            expect(find.text(note), findsOneWidget);
            expect(said, findsOneWidget);
            expect(
              tester.getTopLeft(said).dy,
              greaterThan(
                tester.getBottomLeft(find.textContaining('Until it stops')).dy,
              ),
            );
          }
          // Shut, and the next case starts afresh.
          await tester.tap(find.text('For this agent'));
          await tester.pumpAndSettle();
          await tester.pumpWidget(const SizedBox());
        }
      });
    }

    testWidgets('what runs is what the card shows: an MCP tool\'s input with '
        'its description second, a plan\'s text', (tester) async {
      await _show(
        tester,
        _card(
          ChatPermissionRequest(
            requestId: 'r1',
            tool: 'mcp__db__query',
            input: {'description': 'List users', 'sql': 'drop table users'},
          ),
        ),
      );
      expect(find.text('db · query'), findsOneWidget);
      expect(find.text('sql: drop table users'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('List users')).dy,
        greaterThan(tester.getTopLeft(find.text('sql: drop table users')).dy),
      );

      await _show(
        tester,
        _card(
          ChatPermissionRequest(
            requestId: 'r1',
            tool: 'ExitPlanMode',
            input: {'plan': '1. Delete the cache\n2. Restart'},
          ),
        ),
      );
      expect(find.text('1. Delete the cache\n2. Restart'), findsOneWidget);
    });

    testWidgets('a command outside the sandbox is said so, waiting and '
        'refused; its other settings are shown', (tester) async {
      const input = {
        'command': 'make',
        'timeout': 5000,
        'dangerouslyDisableSandbox': true,
      };
      const warning = 'Runs outside the sandbox (dangerouslyDisableSandbox)';
      await _show(
        tester,
        _card(
          ChatPermissionRequest(requestId: 'r1', tool: 'Bash', input: input),
        ),
      );
      expect(
        tester.widget<Text>(find.text(warning)).style!.color,
        TermulPalette.paper.yellow,
      );
      expect(find.text('make'), findsOneWidget);
      expect(find.text('timeout: 5000'), findsOneWidget);

      await _show(
        tester,
        RefusedRow(
          run: ChatToolRun(id: 'c1', name: 'Bash', input: input)
            ..result = 'no'
            ..denied = true,
          rules: const [],
          onRetry: (_) {},
        ),
      );
      expect(find.text(warning), findsOneWidget);
      expect(find.text('Bash: make\ntimeout: 5000'), findsOneWidget);
    });

    testWidgets('characters that draw as nothing or reorder a line are '
        'written out, everywhere on the card', (tester) async {
      const hidden = 'a\u200Bb\u202Ec\u0007d\r';
      const shown = r'a\u{200B}b\u{202E}c\u{7}d\u{D}';
      await _show(
        tester,
        PermissionCard(
          request: ChatPermissionRequest(
            requestId: 'r1',
            tool: 'mcp__s__$hidden',
            input: {'description': hidden, 'arg': hidden},
          ),
          project: hidden,
          rules: const [PermissionRule('Bash', hidden)],
          onAllow: () {},
          onDeny: () {},
          onAllowScope: (_) {},
        ),
      );
      expect(find.text('s · $shown'), findsOneWidget);
      expect(find.text('arg: $shown'), findsOneWidget);
      // The description's own end is trimmed.
      expect(find.text(r'a\u{200B}b\u{202E}c\u{7}d'), findsOneWidget);
      await _menu(tester, _arrow);
      expect(find.text('$shown\nBash($shown)'), findsOneWidget);
      expect(find.text('Until it stops\nBash($shown)'), findsOneWidget);
    });

    testWidgets('on a phone: full width, 44 high buttons, the menu a sheet, '
        'no key hint', (tester) async {
      await _show(tester, _card(_request()), size: _phone);
      expect(tester.getSize(find.byType(TuiAskCard)).width, _phone.width);
      final split = tester.getSize(find.byType(TuiSplitButton));
      final deny = tester.getSize(find.widgetWithText(TuiButton, 'Deny'));
      expect(split.height, 44);
      expect(deny.height, 44);
      expect(split.width, closeTo(deny.width, 1));
      await tester.tap(_arrow);
      await tester.pumpAndSettle();
      expect(find.byType(TuiSheetOption), findsNWidgets(3));
      expect(find.text('svc\nBash(go test ./...)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a desktop card shows the keys at its right', (tester) async {
      await _show(tester, _card(_request()));
      final hint = find.text('⏎ allow · esc deny');
      expect(hint, findsOneWidget);
      expect(
        tester.getTopLeft(hint).dx,
        greaterThan(tester.getTopRight(find.text('Tell Claude…')).dx),
      );
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('every state, dark and light, phone and wide, large text', (
      tester,
    ) async {
      final states = <ChatPermissionRequest Function(), List<String>>{
        _request: ['Needs you', 'Allow', 'Deny'],
        () => _request()..state = PermissionState.allowed: [
          'Allowed once',
          'Bash(go test ./...)',
        ],
        () => _request()
          ..state = PermissionState.allowed
          ..scope = AllowScope.project
          ..rules = const ['Bash(go test:*)']: [
          'Always allowed in svc',
          'Bash(go test:*)',
        ],
        () => _request()
          ..state = PermissionState.allowed
          ..scope = AllowScope.session
          ..rules = const ['Bash(go test:*)']: [
          'Allowed for this agent',
        ],
        () => _request()..state = PermissionState.denied: ['Denied by you'],
        () => _request()
          ..state = PermissionState.answeredElsewhere
          ..answeredBy = 'tablet': [
          'Answered on tablet',
        ],
        () => _request()..state = PermissionState.withdrawn: [
          'No longer needed',
        ],
      };
      for (final palette in [TermulPalette.paper, TermulPalette.paperDark]) {
        for (final size in [_phone, _wide]) {
          for (final scale in [1.0, 2.0]) {
            for (final MapEntry(key: make, value: words) in states.entries) {
              final r = make();
              await _show(
                tester,
                _card(r),
                size: size,
                palette: palette,
                textScale: scale,
              );
              for (final word in words) {
                expect(find.text(word), findsOneWidget, reason: word);
              }
              expect(
                find.text('Allow'),
                r.pending ? findsOneWidget : findsNothing,
              );
              expect(tester.takeException(), isNull, reason: words.first);
              await tester.pumpWidget(const SizedBox());
            }
          }
        }
      }
    });
  });

  // Both widgets hand a press to the same gate.
  for (final (name, label, beside) in const [
    ('the card', 'Allow', 'Deny'),
    ('the refused row', 'Allow once', 'Denied by you'),
  ]) {
    group('a press on $name', () {
      final android = TargetPlatformVariant.only(TargetPlatform.android);

      /// [name], as far down a phone's screen as [top] says.
      Future<(ValueNotifier<double>, List<Object>)> show(
        WidgetTester tester, {
        bool rest = true,
      }) async {
        tester.view
          ..physicalSize = _phone
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final top = ValueNotifier<double>(44);
        addTearDown(top.dispose);
        final allowed = <Object>[];
        final subject = name == 'the card'
            ? _card(_request(), onAllow: () => allowed.add(true))
            : RefusedRow(
                run: _run(denied: true),
                rules: const [],
                onRetry: allowed.add,
              );
        await tester.pumpWidget(
          MaterialApp(
            theme: jeanshTheme(TermulPalette.paper),
            home: Scaffold(
              body: ValueListenableBuilder(
                valueListenable: top,
                builder: (_, at, child) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(height: at),
                    child!,
                  ],
                ),
                child: subject,
              ),
            ),
          ),
        );
        // No mouse, whatever an earlier test left behind.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        await mouse.removePointer();
        if (rest) await _rest(tester);
        return (top, allowed);
      }

      /// A frame every 50 ms, so that the gate looks as it does in the app.
      Future<void> pass(WidgetTester tester, int ms) async {
        for (var i = 0; i < ms; i += 50) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      /// Allow comes under a point it was not at, 30 ms ago; that point.
      Future<Offset> moveUnder(
        WidgetTester tester,
        ValueNotifier<double> top,
      ) async {
        final was = tester.getCenter(find.text(label));
        top.value = 0;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        final at = was - const Offset(0, 44);
        expect(tester.getCenter(find.text(label)), at);
        return at;
      }

      testWidgets('that missed starts the wait over', (tester) async {
        final (top, allowed) = await show(tester);
        final at = await moveUnder(tester, top);
        await tester.tapAt(at);
        await pass(tester, 300);
        await tester.tapAt(at);
        await tester.pump();
        expect(allowed, isEmpty);
        await pass(tester, 600);
        await tester.tapAt(at);
        expect(allowed, hasLength(1));
      }, variant: android);

      for (final other in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
        testWidgets('that missed stays missed while a ${other.name} presses '
            'beside it', (tester) async {
          final (top, allowed) = await show(tester);
          final at = await moveUnder(tester, top);
          final finger = await tester.startGesture(at);
          final second = await tester.createGesture(kind: other);
          await second.down(tester.getCenter(find.text(beside)));
          await finger.up();
          expect(allowed, isEmpty);
          await second.cancel();
          if (other == PointerDeviceKind.mouse) await second.removePointer();
          await tester.pumpWidget(const SizedBox());
        }, variant: android);
      }

      testWidgets('that missed and was dragged off is not held against a '
          'screen reader', (tester) async {
        final semantics = tester.ensureSemantics();
        final (top, allowed) = await show(tester);
        final at = await moveUnder(tester, top);
        final finger = await tester.startGesture(at);
        await finger.moveBy(const Offset(0, 300));
        await finger.up();
        await pass(tester, 600);
        tester.semantics.tap(find.semantics.byLabel(label));
        await tester.pump();
        expect(allowed, hasLength(1));
        semantics.dispose();
      }, variant: android);

      for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
        for (final held in const [600, 1200]) {
          testWidgets('held $held ms by ${kind.name} from the moment it '
              'appears does not allow', (tester) async {
            final (_, allowed) = await show(tester, rest: false);
            await tester.pump(const Duration(milliseconds: 16));
            final press = await tester.startGesture(
              tester.getCenter(find.text(label)),
              kind: kind,
            );
            await pass(tester, held);
            await press.up();
            expect(allowed, isEmpty);
            await pass(tester, 600);
            await tester.tap(find.text(label), kind: kind);
            expect(allowed, hasLength(1));
            await tester.pumpWidget(const SizedBox());
          }, variant: android);
        }
      }

      for (final kind in [
        PointerDeviceKind.touch,
        PointerDeviceKind.stylus,
        PointerDeviceKind.mouse,
      ]) {
        testWidgets('by ${kind.name} on one that has stood still allows at '
            'once: a tap, a long press, a shaky one and one it moves under', (
          tester,
        ) async {
          final (top, allowed) = await show(tester);
          Future<void> press(Future<void> Function(TestGesture) held) async {
            final gesture = await tester.startGesture(
              tester.getCenter(find.text(label)),
              kind: kind,
            );
            await held(gesture);
            await gesture.up();
          }

          await press((_) => tester.pump(const Duration(milliseconds: 20)));
          expect(allowed, hasLength(1), reason: 'a tap');
          await press((_) => pass(tester, 1200));
          expect(allowed, hasLength(2), reason: 'a long press');
          await press((g) => g.moveBy(const Offset(0, 12)));
          expect(allowed, hasLength(3), reason: 'a drag of 12 px');
          await press((_) {
            top.value = 36;
            return tester.pump(const Duration(milliseconds: 20));
          });
          expect(allowed, hasLength(4), reason: 'it moved under the press');
          await tester.pumpWidget(const SizedBox());
        }, variant: android);
      }
    });
  }

  group('Antigravity (agy) permission card allow scopes', () {
    testWidgets('shows Allow dropdown (Allow once / Always for this project / '
        'For this agent) from permission_suggestions and sends chosen scope', (
      tester,
    ) async {
      final picked = <AllowScope>[];
      final suggestions = allowSuggestions([
        {
          'type': 'addRules',
          'behavior': 'allow',
          'rules': [
            {'toolName': 'Bash', 'ruleContent': 'git:*'},
          ],
        },
      ]);
      final req = ChatPermissionRequest(
        requestId: 'acp-perm-1',
        tool: 'Bash',
        input: {'command': 'git status'},
        suggestions: suggestions,
      );
      final rules = rulesOf(
        req.suggestions,
        narrowestRule(req.tool, req.input),
      );
      expect(rules, [const PermissionRule('Bash', 'git:*')]);

      await _show(
        tester,
        PermissionCard(
          request: req,
          project: 'wren',
          backend: 'agy',
          rules: rules,
          onAllow: () => picked.add(AllowScope.once),
          onDeny: () {},
          onAllowScope: picked.add,
          onTell: (_) => true,
        ),
      );

      final arrow = find.byKey(const ValueKey('allow-menu-acp-perm-1'));
      expect(arrow, findsOneWidget);

      for (final (label, expected) in const [
        ('Allow once', AllowScope.once),
        ('For this agent', AllowScope.session),
        ('Always for this project', AllowScope.project),
      ]) {
        await _menu(tester, arrow);
        expect(find.text('Allow once'), findsOneWidget);
        expect(find.text('For this agent'), findsOneWidget);
        expect(find.text('Always for this project'), findsOneWidget);
        expect(find.text('wren\nBash(git:*)'), findsOneWidget);
        expect(find.text('Until it stops\nBash(git:*)'), findsOneWidget);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(picked.last, expected);
      }
      expect(picked, [AllowScope.once, AllowScope.session, AllowScope.project]);
    });
  });
}
