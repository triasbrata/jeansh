import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/agent/wake_hooks.dart';
import 'package:sshbox/src/ui/tui.dart';

Future<Future<bool>> _open(
  WidgetTester tester, {
  required bool installed,
  Size size = const Size(1000, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  late BuildContext context;
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: Scaffold(
        body: Builder(
          builder: (ctx) {
            context = ctx;
            return const SizedBox();
          },
        ),
      ),
    ),
  );
  final answer = confirmWakeHooks(
    context,
    hostName: 'dev-box',
    installed: installed,
  );
  await tester.pumpAndSettle();
  return answer;
}

void main() {
  testWidgets('install question names Settings › Agents and workspace menu, '
      'omits alarm button, and keeps technical copy behind Details', (
    tester,
  ) async {
    final answer = await _open(tester, installed: false);

    expect(find.text('Wake sleeping agents'), findsOneWidget);
    expect(
      find.textContaining('~/.claude/settings.json on dev-box'),
      findsOneWidget,
    );
    expect(find.textContaining('settings.json.jeansh-bak'), findsOneWidget);
    expect(find.textContaining('Settings › Agents'), findsOneWidget);
    expect(find.textContaining('workspace menu'), findsOneWidget);
    expect(find.textContaining('alarm button'), findsNothing);
    expect(find.textContaining('top bar'), findsNothing);
    expect(find.textContaining('SendMessage'), findsNothing);

    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.textContaining('SendMessage'), findsOneWidget);
    expect(find.text('Hide details'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Hide details'));
    await tester.pumpAndSettle();
    expect(find.textContaining('SendMessage'), findsNothing);

    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(await answer, isFalse);
  });

  testWidgets('remove question names Settings › Agents and workspace menu, '
      'omits alarm button, and works on a phone viewport', (tester) async {
    final answer = await _open(
      tester,
      installed: true,
      size: const Size(360, 640),
    );

    expect(
      find.textContaining('~/.claude/settings.json on dev-box. Remove it?'),
      findsOneWidget,
    );
    expect(find.textContaining('Settings › Agents'), findsOneWidget);
    expect(find.textContaining('workspace menu'), findsOneWidget);
    expect(find.textContaining('alarm button'), findsNothing);

    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.textContaining('SendMessage'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(await answer, isTrue);
  });
}
