import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/termul/tui_chat.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_progress.dart';

void main() {
  Future<void> pumpHost(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: TermulTheme.of(TermulPalette.mocha),
        home: Scaffold(body: child),
      ),
    );
  }

  testWidgets('the user bubble is rounded', (tester) async {
    await pumpHost(tester, const TuiChatBubble(text: 'hello'));
    final box = tester.widget<Container>(
      find.ancestor(of: find.text('hello'), matching: find.byType(Container)),
    );
    expect(
      (box.decoration! as BoxDecoration).borderRadius,
      TuiChatBubble.radius,
    );
  });

  testWidgets('bubble shows delivery note', (tester) async {
    await pumpHost(
      tester,
      const TuiChatBubble(text: 'hello', delivery: TuiChatDelivery.sending),
    );
    expect(find.text('hello'), findsOneWidget);
    expect(find.text('Sending…'), findsOneWidget);
  });

  group('a tool row', () {
    Finder ground() => find.descendant(
      of: find.byType(TuiToolRow),
      matching: find.byWidgetPredicate(
        (w) => w is Material && w.color == TermulPalette.mocha.sunken,
      ),
    );

    testWidgets('is set into the page, rounded, with no edge or chevron', (
      tester,
    ) async {
      await pumpHost(tester, const TuiToolRow(name: 'Bash', summary: 'ls'));
      final row = tester.widget<Material>(ground());
      expect(row.borderRadius, TermulToolRows.radius);
      expect(row.shape, isNull);
      expect(
        find.descendant(
          of: find.byType(TuiToolRow),
          matching: find.byType(DecoratedBox),
        ),
        findsNothing,
      );
      expect(find.byType(Icon), findsOneWidget, reason: 'the tool\'s alone');
      expect(tester.getSize(ground()).height, TermulToolRows.height);
      expect(
        TermulPalette.mocha.sunken.computeLuminance(),
        lessThan(TermulPalette.mocha.bg.computeLuminance()),
      );
    });

    testWidgets('is taller and rounder on a phone', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpHost(tester, const TuiToolRow(name: 'Bash', summary: 'ls'));
      expect(
        tester.widget<Material>(ground()).borderRadius,
        TermulToolRows.phoneRadius,
      );
      expect(tester.getSize(ground()).height, TermulToolRows.phoneHeight);
    });

    for (final (tool, icon) in [
      ('Bash', Icons.terminal),
      ('BashOutput', Icons.terminal),
      ('Edit', Icons.edit_outlined),
      ('MultiEdit', Icons.edit_outlined),
      ('Write', Icons.edit_outlined),
      ('NotebookEdit', Icons.edit_outlined),
      ('Read', Icons.description_outlined),
      ('Grep', Icons.search),
      ('Glob', Icons.search),
      ('WebFetch', Icons.public),
      ('WebSearch', Icons.public),
      ('Agent', Icons.auto_awesome),
      ('Task', Icons.auto_awesome),
      ('TodoWrite', Icons.checklist),
      ('TaskUpdate', Icons.checklist),
      ('CronDelete', Icons.history),
      ('mcp__server__tool', Icons.extension_outlined),
      ('Unknown', Icons.build_outlined),
    ]) {
      testWidgets('of $tool has its icon', (tester) async {
        await pumpHost(tester, TuiToolRow(name: tool, summary: 'x'));
        expect(find.byIcon(icon), findsOneWidget);
      });
    }

    testWidgets('reads "Tool · summary", by its title when it has one', (
      tester,
    ) async {
      await pumpHost(
        tester,
        const TuiToolRow(
          name: 'mcp__server__tool',
          title: 'server · tool',
          summary: 'a.dart',
        ),
      );
      final title = tester.getRect(find.text('server · tool'));
      final dot = tester.getRect(find.text('·'));
      final summary = tester.getRect(find.text('a.dart'));
      expect(dot.left, greaterThan(title.right));
      expect(summary.left, greaterThan(dot.right));
    });

    testWidgets('with nothing to say about it has no dot', (tester) async {
      await pumpHost(tester, const TuiToolRow(name: 'Bash', summary: ''));
      expect(find.text('·'), findsNothing);
    });

    testWidgets('opens to its body and shuts, saying which', (tester) async {
      final said = <bool>[];
      await pumpHost(
        tester,
        TuiToolRow(
          name: 'Read',
          summary: 'a.dart',
          below: const [Text('under')],
          body: (_) => const Text('what came back'),
          onExpandedChanged: said.add,
        ),
      );
      expect(find.text('under'), findsOneWidget);
      expect(find.text('what came back'), findsNothing);

      expect(find.byIcon(Icons.keyboard_arrow_down), findsNothing);

      await tester.tap(find.text('Read'));
      await tester.pumpAndSettle();
      expect(find.text('what came back'), findsOneWidget);
      expect(find.byIcon(Icons.keyboard_arrow_down), findsOneWidget);

      await tester.tap(find.text('a.dart'));
      await tester.pumpAndSettle();
      expect(find.text('what came back'), findsNothing);
      expect(said, [true, false]);
    });

    testWidgets('opens from the keyboard and says it is open', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpHost(
        tester,
        TuiToolRow(
          name: 'Read',
          summary: 'a.dart',
          body: (_) => const Text('what came back'),
        ),
      );
      final line = find.descendant(
        of: find.byType(TuiToolRow),
        matching: find.byType(InkWell),
      );
      expect(
        tester.getSemantics(line),
        isSemantics(hasExpandedState: true, isExpanded: false),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('what came back'), findsOneWidget);
      expect(tester.getSemantics(line), isSemantics(isExpanded: true));
      semantics.dispose();
    });

    testWidgets('that runs shows a spinner in the icon\'s place', (
      tester,
    ) async {
      await pumpHost(
        tester,
        const TuiToolRow(
          name: 'Bash',
          summary: 'ls',
          status: TuiToolStatus.running,
        ),
      );
      expect(find.byType(TuiSpinner), findsOneWidget);
      expect(find.byIcon(Icons.terminal), findsNothing);
    });

    testWidgets('that failed is marked red', (tester) async {
      await pumpHost(
        tester,
        const Column(
          children: [
            TuiToolRow(name: 'Bash', summary: 'ls'),
            TuiToolRow(
              name: 'Read',
              summary: 'a',
              status: TuiToolStatus.failed,
            ),
          ],
        ),
      );
      Color? of(IconData icon) => tester.widget<Icon>(find.byIcon(icon)).color;
      expect(of(Icons.description_outlined), TermulPalette.mocha.red);
      expect(of(Icons.terminal), TermulPalette.mocha.dim);
    });

    testWidgets('that was skipped says why, quietly', (tester) async {
      await pumpHost(
        tester,
        const TuiToolRow(
          name: 'Bash',
          summary: 'Skipped',
          status: TuiToolStatus.skipped,
          skippedDetail: 'a message came first',
        ),
      );
      final words = tester.widget<Text>(
        find.byKey(const ValueKey('tool-skipped')),
      );
      expect(words.style!.fontStyle, FontStyle.italic);
      expect(find.byTooltip('a message came first'), findsOneWidget);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.terminal)).color,
        TermulPalette.mocha.dim,
      );
    });
  });

  testWidgets('session list sections and select', (tester) async {
    String? picked;
    await pumpHost(
      tester,
      SizedBox(
        width: 240,
        height: 400,
        child: TuiChatSessionList(
          sessions: const [
            TuiChatSession(
              id: 'p',
              title: 'pinned one',
              kind: TuiChatSessionKind.pinned,
            ),
            TuiChatSession(
              id: 'r',
              title: 'live one',
              kind: TuiChatSessionKind.running,
              selected: true,
            ),
            TuiChatSession(
              id: 'f',
              title: 'done one',
              kind: TuiChatSessionKind.finished,
            ),
          ],
          onSelect: (s) => picked = s.id,
        ),
      ),
    );

    expect(find.text('PINNED'), findsOneWidget);
    expect(find.text('RUNNING'), findsOneWidget);
    expect(find.text('FINISHED (1)'), findsOneWidget);
    await tester.tap(find.text('done one'));
    expect(picked, 'f');
  });

  testWidgets('answer renders text', (tester) async {
    await pumpHost(
      tester,
      const TuiChatAnswer(text: 'All set.', streaming: true),
    );
    expect(find.text('All set.'), findsOneWidget);
    expect(find.text('▍'), findsOneWidget);
  });
}
