import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/ui/agent/agent_dialogs.dart';
import 'package:sshbox/src/ui/tui.dart';

const _project = AgentProject(id: 'p', name: 'svc', path: '/srv/svc');

Future<NewAgent?> _ask(
  WidgetTester tester,
  Future<void> Function() fill, {
  List<String> taken = const [],
}) async {
  NewAgent? made;
  tester.view
    ..physicalSize = const Size(900, 900)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => made = await askNewAgent(
              context,
              projects: const [_project],
              takenNames: taken,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  await fill();
  await tester.pumpAndSettle();
  return made;
}

void main() {
  testWidgets('the new-agent dialog offers the five modes of the composer\'s '
      'chip, in its order, and Auto is saved as auto', (tester) async {
    final made = await _ask(tester, () async {
      await tester.enterText(find.byType(TextField).first, 'robot');
      for (final label in [
        'Manual',
        'Accept edits',
        'Plan',
        'Auto',
        'Bypass',
      ]) {
        expect(find.text(label.toUpperCase()), findsOneWidget, reason: label);
      }
      // Ordered as the chip is, reading left to right and line by line.
      num at(String label) {
        final p = tester.getTopLeft(find.text(label.toUpperCase()));
        return (p.dy / 20).round() * 10000 + p.dx;
      }

      const order = ['Manual', 'Accept edits', 'Plan', 'Auto', 'Bypass'];
      for (var i = 1; i < order.length; i++) {
        expect(
          at(order[i - 1]) < at(order[i]),
          isTrue,
          reason: '${order[i]} ${at(order[i - 1])} ${at(order[i])}',
        );
      }
      await tester.tap(find.text('AUTO'));
      await tester.pump();
      await tester.tap(find.text('ADD AGENT'));
    });
    expect(made!.permission, 'auto');
    expect(made.name, 'robot');
  });

  testWidgets('the name may stay empty: the hint is the next free Agent N, and '
      'the agent is added with no name', (tester) async {
    final made = await _ask(tester, () async {
      // The generated name is the hint, skipping what is taken.
      expect(find.text('Agent 3'), findsOneWidget);
      expect(find.text('Give it a name.'), findsNothing);
      await tester.tap(find.text('ADD AGENT'));
    }, taken: ['main', 'Agent 1', 'agent 2', 'Agent 4']);
    expect(made, isNotNull);
    expect(made!.name, '');
  });

  testWidgets('a typed name is the name', (tester) async {
    final made = await _ask(tester, () async {
      await tester.enterText(find.byType(TextField).first, '  docs  ');
      await tester.tap(find.text('ADD AGENT'));
    });
    expect(made!.name, 'docs');
  });

  test('the choices are the composer\'s modes, by flag', () {
    expect(agentPermissionChoices.map((c) => c.$1), [
      'default',
      'acceptEdits',
      'plan',
      'auto',
      'bypassPermissions',
    ]);
    expect(agentPermissionChoices.map((c) => c.$2), [
      'Manual',
      'Accept edits',
      'Plan',
      'Auto',
      'Bypass',
    ]);
  });
}
