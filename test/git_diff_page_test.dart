import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/git/git_diff.dart';
import 'package:sshbox/src/ui/git_diff_page.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/shell_scope.dart';

/// Old line 11 replaced by three, between a line kept above and one below.
const _diff = '''
diff --git a/src/A.kt b/src/A.kt
index 1111111111111111111111111111111111111111..2222222222222222222222222222222222222222 100644
--- a/src/A.kt
+++ b/src/A.kt
@@ -10,3 +10,5 @@ class A {
 keep
-old line
+new one
+new two
+val running = null
 tail''';

/// The old file the diff was made against: thirty lines, the hunk at 10–12.
final _old = [
  for (var n = 1; n <= 30; n++)
    switch (n) {
      10 => 'keep',
      11 => 'old line',
      12 => 'tail',
      _ => 'line $n',
    },
].join('\n');

Finder _code(String text) => find.text(text, findRichText: true);

void main() {
  late List<String> blobsRead;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    blobsRead = [];
  });

  Future<void> pump(
    WidgetTester tester, {
    required double width,
    String diff = _diff,
    bool phone = false,
    double height = 1000,
  }) async {
    await tester.binding.setSurfaceSize(Size(width, height));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final page = GitDiffPage(
      diff: GitDiff(
        key: 'repo:src/A.kt',
        title: 'A.kt · diff',
        subtitle: 'src/A.kt · repo',
        read: () async => diff,
        blob: (id) async {
          blobsRead.add(id);
          return _old;
        },
      ),
    );
    await tester.pumpWidget(
      MaterialApp(home: phone ? ShellScope(beside: false, child: page) : page),
    );
    await tester.pumpAndSettle();
  }

  final long = 'val long = ${'x' * 120} needle';
  final longDiff = _diff.replaceFirst('+new two', '+$long');

  testWidgets('a long line wraps and the page does not scroll sideways', (
    tester,
  ) async {
    // Nowhere to break it but in the middle.
    final unbroken = 'y' * 200;
    await pump(
      tester,
      width: 390,
      height: 844,
      phone: true,
      diff: longDiff.replaceFirst('+val running = null', '+$unbroken'),
    );

    double height(String text) => tester.getSize(_code(text)).height;
    for (final line in [long, unbroken]) {
      expect(height(line), greaterThan(height('new one') * 2));
      expect(tester.getTopRight(_code(line)).dx, lessThanOrEqualTo(390));
    }
    // Both numbers stay at the left, the old side's empty on an added line.
    expect(find.text('10'), findsNWidgets(2));
    expect(tester.getTopRight(find.text('10').last).dx, lessThan(120));
    expect(
      tester
          .stateList<ScrollableState>(find.byType(Scrollable))
          .where(
            (s) => axisDirectionToAxis(s.axisDirection) == Axis.horizontal,
          ),
      isEmpty,
    );
    expect(find.textContaining('+3 −1  src/A.kt · repo'), findsOneWidget);
  });

  testWidgets('find scrolls to a wrapped row', (tester) async {
    // Lines that wrap to several rows each, and one taller than the page with
    // its match at the far end.
    final filler = [
      for (var n = 0; n < 60; n++) '+val a$n = "${'word ' * (n % 7 * 20)}"',
    ].join('\n');
    final tall = '+${'code ' * 600}needle';
    await pump(
      tester,
      width: 390,
      height: 844,
      phone: true,
      // The hunk's new side, 5 lines, grows by the lines put in it.
      diff: _diff
          .replaceFirst('+10,5', '+10,65')
          .replaceFirst('+new two', '$filler\n$tall'),
    );
    expect(_code(tall.substring(1)), findsNothing);

    await tester.tap(find.byTooltip('Find'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'needle');
    await tester.pumpAndSettle();

    expect(find.text('1/1'), findsOneWidget);
    final row = tester.renderObject<RenderParagraph>(_code(tall.substring(1)));
    expect(row.size.height, greaterThan(844));
    final at = tall.indexOf('needle') - 1;
    final match = row
        .getBoxesForSelection(
          TextSelection(baseOffset: at, extentOffset: at + 6),
        )
        .first
        .toRect();
    final top = row.localToGlobal(match.topLeft).dy;
    expect(top, greaterThan(tester.getBottomLeft(find.byType(TextField)).dy));
    expect(row.localToGlobal(match.bottomLeft).dy, lessThan(844));
  });

  testWidgets('a page not on a phone wraps too', (tester) async {
    await pump(tester, width: 400, diff: longDiff);

    expect(
      tester.getSize(_code(long)).height,
      greaterThan(tester.getSize(_code('new one')).height),
    );
    expect(find.text('src/A.kt · repo'), findsOneWidget);
  });

  testWidgets('wide, the old version sits beside the new, each with its own '
      'numbers, and a filler keeps what follows level', (tester) async {
    await pump(tester, width: 1400);

    // Kept lines are on both sides, with both numbers.
    expect(_code('keep'), findsNWidgets(2));
    expect(find.text('10'), findsNWidgets(2));
    expect(_code('tail'), findsNWidgets(2));
    // Old 12 beside new 14: the two lines the old side lacks are fillers.
    expect(find.text('14'), findsOneWidget);

    // The removed line on the left beside the first added one.
    expect(_code('old line'), findsOneWidget);
    expect(_code('new one'), findsOneWidget);
    expect(find.text('-'), findsOneWidget);
    expect(find.text('+'), findsNWidgets(3));
    expect(
      tester.getTopLeft(_code('old line')).dy,
      tester.getTopLeft(_code('new one')).dy,
    );
    expect(
      tester.getTopLeft(_code('old line')).dx,
      lessThan(tester.getTopLeft(_code('new one')).dx),
    );

    // Two fillers, beside the second and third added lines.
    final fillers = find.byKey(const ValueKey('diff-filler'));
    expect(fillers, findsNWidgets(2));
    // Its box takes in the row's padding, so the code starts just inside it.
    expect(
      tester.getTopLeft(_code('new two')).dy -
          tester.getTopLeft(fillers.first).dy,
      inInclusiveRange(0, 4),
    );
    // And the kept line after them is level on both sides again.
    final tails = _code('tail');
    expect(tester.getTopLeft(tails.first).dy, tester.getTopLeft(tails.last).dy);

    // The hunk's header as git printed it, and the file's own header.
    expect(find.text('@@ -10,3 +10,5 @@ class A {'), findsOneWidget);
    expect(find.text('src/A.kt'), findsOneWidget);
    expect(find.text('+3'), findsOneWidget);
    expect(find.text('−1'), findsOneWidget);
  });

  testWidgets('the file header shows counts and the designed actions', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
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
    await pump(tester, width: 1400);

    // The name, then what it adds and takes away, then its actions.
    double left(Finder f) => tester.getTopLeft(f).dx;
    final name = find.text('src/A.kt');
    expect(left(find.text('+3')), greaterThan(tester.getTopRight(name).dx));
    expect(left(find.text('−1')), greaterThan(left(find.text('+3'))));
    expect(left(find.byTooltip('Hide this file')), lessThan(left(name)));
    expect(
      left(find.byTooltip('Copy path')),
      greaterThan(left(find.text('−1'))),
    );
    expect(
      left(find.byTooltip('File actions')),
      greaterThan(left(find.byTooltip('Copy path'))),
    );

    await tester.tap(find.byTooltip('Copy path'));
    await tester.pumpAndSettle();
    expect(copied, 'src/A.kt');

    await tester.tap(find.byTooltip('File actions'));
    await tester.pumpAndSettle();
    expect(find.text("Copy this file's diff"), findsOneWidget);
    await tester.tapAt(Offset.zero);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Hide this file'));
    await tester.pumpAndSettle();
    expect(_code('old line'), findsNothing);
    expect(find.byTooltip('Show this file'), findsOneWidget);
  });

  testWidgets('a changed line wears the theme\'s wash, rounded on a desktop '
      'and edge to edge on a phone', (tester) async {
    BoxDecoration wash(String text) => tester
        .widgetList<Container>(
          find.ancestor(of: _code(text), matching: find.byType(Container)),
        )
        .map((box) => box.decoration)
        .whereType<BoxDecoration>()
        .first;

    for (final phone in [false, true]) {
      await tester.pumpWidget(const SizedBox());
      await pump(tester, width: phone ? 390 : 600, phone: phone);
      final p = TermulThemeData.of(tester.element(_code('keep'))).palette;
      expect(wash('old line').color, TermulDiff.removed(p));
      expect(wash('new one').color, TermulDiff.added(p));
      expect(wash('keep').color, isNull);
      expect(
        wash('new one').borderRadius,
        phone ? BorderRadius.zero : TermulDiff.radius,
      );
      // The sign in its colour, the number quiet like every other.
      expect(tester.widget<Text>(find.text('-')).style!.color, p.red);
      expect(tester.widget<Text>(find.text('14')).style!.color, p.dim);
      // A hunk's header is quiet words, with no band behind them.
      final hunk = find.text('@@ -10,3 +10,5 @@ class A {');
      expect(tester.widget<Text>(hunk).style!.color, TermulDiff.hunk(p));
      expect(
        tester
            .widgetList<Container>(
              find.ancestor(of: hunk, matching: find.byType(Container)),
            )
            .where((box) => box.color == p.selection),
        isEmpty,
      );
    }
  });

  testWidgets('the code is coloured by its language', (tester) async {
    await pump(tester, width: 1400);

    final line = tester.widget<RichText>(_code('val running = null'));
    final spans = <TextSpan>[];
    line.text.visitChildren((span) {
      if (span is TextSpan && span.text != null) spans.add(span);
      return true;
    });
    final keyword = spans.firstWhere((span) => span.text == 'val');
    final plain = spans.firstWhere((span) => span.text!.contains('running'));
    expect(keyword.style?.color, isNotNull);
    expect(keyword.style?.color, isNot(plain.style?.color));
  });

  testWidgets('narrow, it is one column with both numbers, and the switch is '
      'remembered for a narrow page alone', (tester) async {
    await pump(tester, width: 600);

    expect(_code('keep'), findsOneWidget);
    // Old and new numbers side by side in one row.
    expect(find.text('10'), findsNWidgets(2));
    expect(find.byKey(const ValueKey('diff-filler')), findsNothing);

    await tester.tap(find.byTooltip('Split view'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('diff-filler')), findsNWidgets(2));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('gitDiff.split.narrow'), isTrue);
    expect(prefs.getBool('gitDiff.split.wide'), isNull);

    // A new tab at the same width starts the way it was left.
    await tester.pumpWidget(const SizedBox());
    await pump(tester, width: 600);
    expect(find.byKey(const ValueKey('diff-filler')), findsNWidgets(2));
  });

  testWidgets('the lines around a hunk come from the old blob, a tap at a '
      'time', (tester) async {
    await pump(tester, width: 1400);
    expect(_code('line 9'), findsNothing);

    // Nine lines above the hunk: few enough to show in one tap.
    await tester.tap(find.byTooltip('Show 9 hidden lines'));
    await tester.pumpAndSettle();

    expect(blobsRead, ['1111111111111111111111111111111111111111']);
    // Kept lines, so on both sides, numbered the same above the hunk.
    expect(_code('line 1'), findsNWidgets(2));
    expect(_code('line 9'), findsNWidgets(2));

    // Below the hunk, the old file's length is known now: 18 more, in
    // steps of twenty, and numbered two further on the new side.
    await tester.tap(find.byTooltip('Show 18 hidden lines'));
    await tester.pumpAndSettle();
    expect(_code('line 13'), findsNWidgets(2));
    expect(find.text('15'), findsWidgets);
    expect(find.byTooltip('Show 18 hidden lines'), findsNothing);
    // Read once, for the whole file.
    expect(blobsRead, hasLength(1));
  });

  testWidgets('Find counts the matches and Copy diff copies what git printed', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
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
    await pump(tester, width: 1400);

    await tester.tap(find.byTooltip('Find'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'new');
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);
    await tester.tap(find.byTooltip('Next match'));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy diff'));
    await tester.pumpAndSettle();
    expect(copied, _diff);
  });

  testWidgets('a binary file says so rather than drawing nothing', (
    tester,
  ) async {
    await pump(
      tester,
      width: 1400,
      diff: '''
diff --git a/icon.png b/icon.png
index 9999999999999999999999999999999999999999..aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 100644
Binary files a/icon.png and b/icon.png differ''',
    );

    expect(find.text('icon.png'), findsOneWidget);
    expect(find.text('Binary file, not shown.'), findsOneWidget);
  });

  testWidgets('no changes at all says so', (tester) async {
    await pump(tester, width: 1400, diff: '');
    expect(find.text('No changes'), findsOneWidget);
  });
}
