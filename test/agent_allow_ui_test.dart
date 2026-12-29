import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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

    testWidgets('allows once and retries, or from now on with the rule it '
        'would add', (tester) async {
      final picked = <AllowScope>[];
      await _show(tester, row(_run(denied: true), picked));
      await tester.tap(find.text('Allow once & retry'));
      expect(picked, [AllowScope.once]);

      for (final label in ['Always for this project', 'For this agent']) {
        await tester.tap(find.text('Allow always…'));
        await tester.pumpAndSettle();
        expect(find.text('Allow once'), findsNothing);
        expect(find.text('svc · Bash(go test ./...)'), findsOneWidget);
        expect(
          find.text('Until it stops · Bash(go test ./...)'),
          findsOneWidget,
        );
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      expect(picked, [AllowScope.once, AllowScope.project, AllowScope.session]);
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
      expect(find.text('Allow once & retry'), findsNothing);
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

      await tester.tap(_arrow);
      await tester.pumpAndSettle();
      expect(find.text('Only this call'), findsOneWidget);
      expect(find.text('svc · Bash(go test ./...)'), findsOneWidget);
      await tester.tap(find.text('Always for this project'));
      await tester.pumpAndSettle();
      await tester.tap(_arrow);
      await tester.pumpAndSettle();
      await tester.tap(find.text('For this agent'));
      await tester.pumpAndSettle();
      await tester.tap(_arrow);
      await tester.pumpAndSettle();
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
      await tester.tap(_arrow);
      await tester.pumpAndSettle();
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

    testWidgets('a long command of many lines scrolls inside the card', (
      tester,
    ) async {
      final command = List.filled(60, 'echo ${'long ' * 40}').join('\n');
      await _show(tester, _card(_request(command)), size: _phone);
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(TuiAskCard)).height, lessThan(360));
      expect(find.text('Allow').hitTestable(), findsOneWidget);
    });

    testWidgets('more input than the command is behind Details', (
      tester,
    ) async {
      final r = ChatPermissionRequest(
        requestId: 'r1',
        tool: 'Edit',
        input: {'file_path': '/srv/a.rs', 'new_string': 'fn go() {}'},
      );
      await _show(tester, _card(r));
      expect(find.textContaining('fn go() {}'), findsNothing);
      await tester.tap(find.text('Details'));
      await tester.pump();
      expect(find.textContaining('fn go() {}'), findsOneWidget);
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
      expect(find.text('svc · Bash(go test ./...)'), findsOneWidget);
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
          ..rules = 'Bash(go test:*)': [
          'Always allowed in svc',
          'Bash(go test:*)',
        ],
        () => _request()
          ..state = PermissionState.allowed
          ..scope = AllowScope.session
          ..rules = 'Bash(go test:*)': [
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
}
