import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_permission_rules.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/agent/allow_scope_menu.dart';
import 'package:sshbox/src/ui/chat_page.dart' show drawAgentEntry;
import 'package:sshbox/src/ui/tui.dart';

Future<void> _show(WidgetTester tester, Widget child) async {
  tester.view
    ..physicalSize = const Size(900, 900)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

ChatToolRun _run({bool denied = false}) =>
    ChatToolRun(id: 'c1', name: 'Bash', input: {'command': 'go test ./...'})
      ..result = 'The user denied this.'
      ..failed = true
      ..denied = denied;

/// A label as drawn: termul's buttons and menus draw it upper-cased.
Finder _t(String text) => find.byWidgetPredicate(
  (w) =>
      w is Text &&
      (w.data ?? w.textSpan?.toPlainText())?.toLowerCase() ==
          text.toLowerCase(),
);

void main() {
  group('the refused tool row', () {
    Widget row(ChatToolRun run, List<AllowScope> picked) => drawAgentEntry(
      run,
      onTapLink: (_, _, _) {},
      refused: (r) => AllowRetryButton(
        rules: const [PermissionRule('Bash', 'go test ./...')],
        onPick: picked.add,
      ),
    );

    testWidgets('has Allow and retry, which opens Once, This agent and '
        'Always in this project and the rule they would add', (tester) async {
      final picked = <AllowScope>[];
      await _show(tester, row(_run(denied: true), picked));
      expect(_t('Allow and retry'), findsOneWidget);
      await tester.tap(_t('Allow and retry'));
      await tester.pumpAndSettle();
      expect(_t('Once'), findsOneWidget);
      expect(_t('This agent'), findsOneWidget);
      expect(_t('Always in this project'), findsOneWidget);
      expect(_t('Adds Bash(go test ./...)'), findsOneWidget);
      await tester.tap(_t('This agent'));
      await tester.pumpAndSettle();
      expect(picked, [AllowScope.session]);
      expect(_t('Once'), findsNothing, reason: 'the menu closed');
    });

    testWidgets('each scope is handed back as picked', (tester) async {
      final picked = <AllowScope>[];
      await _show(tester, row(_run(denied: true), picked));
      for (final label in ['Once', 'Always in this project']) {
        await tester.tap(_t('Allow and retry'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      expect(picked, [AllowScope.once, AllowScope.project]);
    });

    testWidgets('closing the menu picks nothing', (tester) async {
      final picked = <AllowScope>[];
      await _show(tester, row(_run(denied: true), picked));
      await tester.tap(_t('Allow and retry'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(picked, isEmpty);
    });

    testWidgets('a call that merely failed has no button', (tester) async {
      await _show(tester, row(_run(), []));
      expect(_t('Allow and retry'), findsNothing);
    });
  });

  group('the permission card', () {
    ChatPermissionRequest request() => ChatPermissionRequest(
      requestId: 'r1',
      tool: 'Bash',
      input: {'command': 'go test ./...'},
    );

    testWidgets('Allow stays once; its menu offers This agent and Always in '
        'this project with the rule', (tester) async {
      final scopes = <AllowScope>[];
      var allowed = 0;
      await _show(
        tester,
        PermissionCard(
          request: request(),
          rules: const [PermissionRule('Bash', 'go test ./...')],
          onAllow: () => allowed++,
          onAllowScope: scopes.add,
          onDeny: () {},
        ),
      );
      await tester.tap(_t('Allow'));
      expect(allowed, 1);
      expect(scopes, isEmpty);

      await tester.tap(find.byKey(const ValueKey('allow-menu-r1')));
      await tester.pumpAndSettle();
      expect(_t('Once'), findsNothing);
      expect(_t('Adds Bash(go test ./...)'), findsOneWidget);
      await tester.tap(_t('Always in this project'));
      await tester.pumpAndSettle();
      expect(scopes, [AllowScope.project]);
      expect(allowed, 1);

      await tester.tap(find.byKey(const ValueKey('allow-menu-r1')));
      await tester.pumpAndSettle();
      await tester.tap(_t('This agent'));
      await tester.pumpAndSettle();
      expect(scopes, [AllowScope.project, AllowScope.session]);
    });

    testWidgets('an answered card says the scope it was allowed with', (
      tester,
    ) async {
      final r = request()
        ..state = PermissionState.allowed
        ..scopeNote = 'This agent';
      await _show(
        tester,
        PermissionCard(request: r, onAllow: () {}, onDeny: () {}),
      );
      expect(_t('Allowed · This agent'), findsOneWidget);
      expect(_t('Allow'), findsNothing);
    });

    testWidgets('without a scope handler the card is as it was', (tester) async {
      await _show(
        tester,
        PermissionCard(request: request(), onAllow: () {}, onDeny: () {}),
      );
      expect(find.byKey(const ValueKey('allow-menu-r1')), findsNothing);
      expect(_t('Allow'), findsOneWidget);
      expect(_t('Deny'), findsOneWidget);
    });
  });
}
