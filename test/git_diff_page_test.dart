import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/picture_cache.dart' show hostPictures;
import 'package:sshbox/src/git/git_diff.dart';
import 'package:sshbox/src/git/git_repo.dart' show GitException;
import 'package:sshbox/src/ui/file_editor_page.dart' show PictureView;
import 'package:sshbox/src/ui/git_diff_page.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/shell_scope.dart';

import 'support/picture_samples.dart';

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
    expect(find.byType(TuiFindBar), findsOneWidget);
    expect(find.byType(IconButton), findsNothing);
    expect(
      tester.getSize(find.byType(TuiFindBar)).height,
      TuiFindBar.rowHeight + TuiFindBar.border,
    );
    await tester.enterText(find.byType(TextField), 'new');
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);
    await tester.tap(find.byTooltip('Next match'));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
    await tester.tap(find.byTooltip('Previous match'));
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy diff'));
    await tester.pumpAndSettle();
    expect(copied, _diff);
  });

  testWidgets('diff bar uses TuiIconButton, Cmd+F opens TuiFindBar, Esc closes '
      'it', (tester) async {
    await pump(tester, width: 1400);

    // Every action button in the app bar uses TuiIconButton, never Material
    // IconButton.
    expect(find.byType(IconButton), findsNothing);
    expect(find.byType(TuiIconButton), findsWidgets);
    expect(find.byType(TuiFindBar), findsNothing);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();

    final bar = tester.widget<TuiFindBar>(find.byType(TuiFindBar));
    expect(bar.readOnly, isTrue);
    expect(bar.findFocusNode!.hasPrimaryFocus, isTrue);
    expect(
      tester.getSize(find.byType(TuiFindBar)).height,
      TuiFindBar.rowHeight + TuiFindBar.border,
    );

    await tester.enterText(find.byType(TextField), 'does-not-exist');
    await tester.pumpAndSettle();
    expect(find.text('No results'), findsOneWidget);
    expect(tester.widget<TuiFindBar>(find.byType(TuiFindBar)).noMatch, isTrue);

    await tester.enterText(find.byType(TextField), 'new');
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);

    await tester.tap(find.byTooltip('Previous match'));
    await tester.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(TuiFindBar), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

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

  group('pictures', () {
    final old = '1' * 40;
    final now = '2' * 40;
    final none = '0' * 40;
    String binary(String path, String from, String to, {String head = ''}) =>
        'diff --git a/$path b/$path\n${head}index $from..$to\n'
        'Binary files a/$path and b/$path differ';

    Future<List<String>> show(
      WidgetTester tester,
      String diff, {
      double width = 1400,
      Map<String, List<int>>? versions,
      bool repo = true,
    }) async {
      final read = <String>[];
      await tester.binding.setSurfaceSize(Size(width, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: GitDiffPage(
            diff: GitDiff(
              key: 'repo:pic',
              title: 'pic · diff',
              subtitle: 'repo',
              read: () async => diff,
              picture: repo
                  ? (id, path) async {
                      read.add('$id $path');
                      return Uint8List.fromList(
                        (versions ?? {old: redPng, now: greenPng})[id]!,
                      );
                    }
                  : null,
            ),
          ),
        ),
      );
      // The sizes are read by the engine, outside the test's clock.
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      return read;
    }

    final before = find.byKey(const ValueKey('picture-before'));
    final after = find.byKey(const ValueKey('picture-after'));

    testWidgets('a changed one shows before and after, each with its size, '
        'and a press opens it', (tester) async {
      final read = await show(tester, binary('art/logo.png', old, now));

      expect(read, ['$old art/logo.png', '$now art/logo.png']);
      expect(find.text('Binary file, not shown.'), findsNothing);
      expect(find.text('60 × 40 pixels · ${redPng.length} B'), findsOneWidget);
      expect(
        find.text('80 × 48 pixels · ${greenPng.length} B'),
        findsOneWidget,
      );
      expect(tester.getTopLeft(after).dy, tester.getTopLeft(before).dy);
      expect(
        tester.getTopLeft(after).dx,
        greaterThan(tester.getTopRight(before).dx),
      );

      await tester.tap(after);
      await tester.pumpAndSettle();
      expect(find.byType(PictureView), findsOneWidget);
      expect(find.text('logo.png · After'), findsOneWidget);
    });

    testWidgets('where it is narrow they are under each other', (tester) async {
      await show(tester, binary('logo.png', old, now), width: 390);

      expect(tester.getTopLeft(after).dx, tester.getTopLeft(before).dx);
      expect(
        tester.getTopLeft(after).dy,
        greaterThan(tester.getBottomLeft(before).dy),
      );
    });

    testWidgets('a new one shows only the after, a deleted one only the '
        'before', (tester) async {
      await show(
        tester,
        binary('logo.png', none, now, head: 'new file mode 100644\n'),
      );
      expect(before, findsNothing);
      expect(after, findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await show(
        tester,
        binary('logo.png', old, none, head: 'deleted file mode 100644\n'),
      );
      expect(before, findsOneWidget);
      expect(after, findsNothing);
    });

    testWidgets('past the pixel cap, or no picture at all, is said and not '
        'drawn', (tester) async {
      /// 68 bytes of PNG that say they are 30000 × 30000.
      final huge = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAdTAAAHUwCAYAAABmJ/i6AAAAC0lEQVR4nGNgQAUAABAA'
        'ATm9j2UAAAAASUVORK5CYII=',
      );
      await show(
        tester,
        binary('logo.png', old, now),
        versions: {old: huge, now: utf8.encode('not a picture')},
      );

      expect(find.byType(Image), findsNothing);
      expect(find.text('This picture is too large to show.'), findsOneWidget);
      expect(
        find.text('Wren cannot show this kind of picture.'),
        findsOneWidget,
      );
    });

    testWidgets('an SVG shows the two above its lines', (tester) async {
      const red =
          '<svg xmlns="http://www.w3.org/2000/svg" width="10" '
          'height="10"><rect width="10" height="10" fill="red"/></svg>';
      final blue = red.replaceFirst('red', 'blue');
      await show(
        tester,
        'diff --git a/a.svg b/a.svg\nindex $old..$now 100644\n'
        '--- a/a.svg\n+++ b/a.svg\n@@ -1 +1 @@\n-$red\n+$blue',
        versions: {old: utf8.encode(red), now: utf8.encode(blue)},
      );

      expect(before, findsOneWidget);
      expect(after, findsOneWidget);
      expect(find.textContaining('10 × 10 pixels'), findsNWidgets(2));
      expect(_code(red), findsOneWidget);
      expect(
        tester.getTopLeft(_code(red)).dy,
        greaterThan(tester.getBottomLeft(before).dy),
      );
    });

    /// Lets reads and the engine go on, outside the test's clock.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    testWidgets('a hundred are read a few at a time, one scrolled past not at '
        'all, and go with the page', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final asked = <String>[];
      final waiting = <Completer<Uint8List>>[];
      final diff = [for (var i = 0; i < 100; i++) binary('p$i.png', old, now)]
          .join('\n');
      // Every file's versions are its own.
      String own(int i, String id) =>
          id.replaceRange(0, 3, '$i'.padLeft(3, 'a'));
      var i = -1;
      final many = diff.replaceAllMapped(
        RegExp('^index $old..$now\$', multiLine: true),
        (_) => 'index ${own(++i, old)}..${own(i, now)}',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: GitDiffPage(
            diff: GitDiff(
              key: 'repo:many',
              title: 'many · diff',
              subtitle: 'repo',
              read: () async => many,
              picture: (id, path) {
                asked.add(path);
                waiting.add(Completer());
                return waiting.last.future;
              },
            ),
          ),
        ),
      );
      await settle(tester);
      expect(waiting.where((c) => !c.isCompleted), hasLength(3));

      // Far down the diff while those three are still on their way.
      final list = tester.state<ScrollableState>(find.byType(Scrollable).first);
      for (var step = 0; step < 40; step++) {
        list.position.jumpTo(
          math.min(list.position.pixels + 1000, list.position.maxScrollExtent),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(asked, hasLength(3));

      for (var n = 0; n < waiting.length; n++) {
        waiting[n].complete(Uint8List.fromList(redPng));
        await settle(tester);
        expect(waiting.where((c) => !c.isCompleted).length, lessThan(4));
      }
      // The three under way, and what is on screen at the end.
      expect(asked.length, lessThan(20));
      expect(asked.last, 'p99.png');
      expect(find.byType(Image), findsWidgets);
      expect(hostPictures.bytes, greaterThan(0));

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(hostPictures.bytes, 0);
    });

    testWidgets('a read the host refused is tried again at a press', (
      tester,
    ) async {
      var refuse = true;
      await tester.binding.setSurfaceSize(const Size(1400, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: GitDiffPage(
            diff: GitDiff(
              key: 'repo:refused',
              title: 'refused · diff',
              subtitle: 'repo',
              read: () async => binary('logo.png', old, now),
              picture: (id, path) async => refuse
                  ? throw const GitException('The connection was lost.')
                  : Uint8List.fromList(redPng),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(
        find.text('The connection was lost.\nPress to try again.'),
        findsNWidgets(2),
      );

      refuse = false;
      await tester.tap(after);
      await settle(tester);
      expect(find.textContaining('60 × 40 pixels'), findsOneWidget);
      expect(find.textContaining('Press to try again.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a card is named for a screen reader', (tester) async {
      await show(tester, binary('logo.png', old, now));

      final node = tester.getSemantics(after);
      expect(node, isSemantics(isButton: true, isImage: true));
      expect(node.label, startsWith('After picture'));
    });

    testWidgets('a binary file has no lines counted', (tester) async {
      await show(tester, binary('logo.png', old, now));

      expect(find.byType(TuiChangeBar), findsNothing);
      expect(find.text('+0'), findsNothing);
      expect(find.textContaining('+0 −0'), findsNothing);
    });

    testWidgets('a merge or a conflict says it has no preview', (tester) async {
      final read = await show(
        tester,
        'diff --cc logo.png\nindex $old,$now..$none\n'
        'Binary files differ',
      );

      expect(
        find.text('No preview of a picture in a merge or a conflict.'),
        findsOneWidget,
      );
      expect(read, isEmpty);
    });

    testWidgets('a Git LFS pointer is named for what it is', (tester) async {
      final pointer = utf8.encode(
        'version https://git-lfs.github.com/spec/v1\n'
        'oid sha256:4d7a\nsize 12\n',
      );
      await show(
        tester,
        binary('logo.png', old, now),
        versions: {old: pointer, now: pointer},
      );

      expect(
        find.text('This is a Git LFS pointer, not the picture itself.'),
        findsNWidgets(2),
      );
    });

    testWidgets('with no repository to ask it stays a binary file', (
      tester,
    ) async {
      await show(tester, binary('logo.png', old, now), repo: false);

      expect(find.text('Binary file, not shown.'), findsOneWidget);
      expect(before, findsNothing);
    });
  });
}
