import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/tui.dart';

void main() {
  late BuildContext context;
  final navigator = GlobalKey<NavigatorState>();

  /// A screen in [mode] showing [under], wrapped the way the app wraps its
  /// own.
  Future<void> pumpApp(
    WidgetTester tester, {
    ThemeMode mode = ThemeMode.light,
    Widget under = const SizedBox(),
  }) => tester.pumpWidget(
    MaterialApp(
      navigatorKey: navigator,
      themeMode: mode,
      theme: ThemeData(brightness: Brightness.light),
      darkTheme: ThemeData(brightness: Brightness.dark),
      builder: (context, child) => ToastLayer(child: child!),
      home: Builder(
        builder: (built) {
          context = built;
          return under;
        },
      ),
    ),
  );

  /// Lets the toasts just asked for slide all the way in: a frame for the
  /// package's overlay, one to start the slide, and the slide.
  Future<void> slideIn(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  /// The toast saying [message].
  Finder card(String message) => find.ancestor(
    of: find.text(message),
    matching: find.byType(TuiToastCard),
  );

  /// What the toast saying [message] is drawn on.
  Material surface(WidgetTester tester, String message) =>
      tester.widget<Material>(
        find
            .ancestor(of: find.text(message), matching: find.byType(Material))
            .first,
      );

  TuiToastType? typeOf(WidgetTester tester, String message) =>
      tester.widget<TuiToastCard>(card(message)).type;

  testWidgets('a toast sits at the top as info, and goes by itself after a '
      'second', (tester) async {
    await pumpApp(tester);
    showToast(context, 'hello');
    await slideIn(tester);

    expect(typeOf(tester, 'hello'), TuiToastType.info);
    expect(tester.getCenter(find.text('hello')).dy, lessThan(100));

    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('hello'), findsOneWidget);
    // At a second it goes, and slides away. Not settled: that would wait out
    // any countdown, however long.
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(find.text('hello'), findsNothing);
  });

  testWidgets('a second toast stacks, and the same one twice does not', (
    tester,
  ) async {
    await pumpApp(tester);
    showToast(context, 'first');
    showToast(context, 'second', type: TuiToastType.warning);
    showToast(context, 'second', type: TuiToastType.warning);
    await slideIn(tester);

    expect(find.text('first'), findsOneWidget);
    expect(find.text('second'), findsOneWidget);
    expect(typeOf(tester, 'second'), TuiToastType.warning);
    expect(
      tester
          .getRect(find.text('first'))
          .overlaps(tester.getRect(find.text('second'))),
      isFalse,
    );

    await tester.pumpAndSettle();
    expect(find.text('first'), findsNothing);
    expect(find.text('second'), findsNothing);
  });

  testWidgets('one with a button is never dropped as a double: each has its '
      'own to press', (tester) async {
    await pumpApp(tester);
    final pressed = <int>[];
    for (final i in [1, 2]) {
      showToast(
        context,
        'Closed main',
        duration: const Duration(seconds: 6),
        action: (label: 'Undo', onPressed: () => pressed.add(i)),
      );
    }
    await slideIn(tester);
    expect(find.text('Closed main'), findsNWidgets(2));
    await tester.tap(find.text('Undo').first);
    await slideIn(tester);
    await tester.tap(find.text('Undo'));
    await slideIn(tester);
    expect(pressed, [2, 1]);
  });

  testWidgets('an error stays five seconds', (tester) async {
    await pumpApp(tester);
    showToast(context, 'broken', type: TuiToastType.error);
    await slideIn(tester);

    // Four seconds in, still up.
    await tester.pump(const Duration(milliseconds: 3400));
    expect(find.text('broken'), findsOneWidget);
    // At five it goes.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(find.text('broken'), findsNothing);
  });

  testWidgets("the navigator's own context will do, for a message from no "
      'page', (tester) async {
    await pumpApp(tester);
    showToast(navigator.currentContext!, 'hello');
    await slideIn(tester);

    expect(typeOf(tester, 'hello'), TuiToastType.info);
    await tester.pumpAndSettle();
  });

  for (final (mode, light) in [
    (ThemeMode.light, true),
    (ThemeMode.dark, false),
  ]) {
    testWidgets("in a ${mode.name} theme a toast is ${mode.name} too: termul's "
        'panel and ink', (tester) async {
      await pumpApp(tester, mode: mode);
      showToast(context, 'hello');
      await slideIn(tester);

      final p = TermulThemeData.of(context).palette;
      final ground = surface(tester, 'hello').color!;
      expect(ground, p.panel);
      expect(ground.computeLuminance(), light ? greaterThan(.5) : lessThan(.5));
      expect(tester.widget<Text>(find.text('hello')).style?.color, p.text);
      await tester.pumpAndSettle();
    });
  }

  testWidgets('what a toast is about shows only as its icon, and no word '
      'says it', (tester) async {
    await pumpApp(tester);
    final p = TermulThemeData.of(context).palette;

    for (final (type, icon, ink, message) in [
      (TuiToastType.info, Icons.info_outline, p.blue, 'Port 3000 closed'),
      (TuiToastType.success, Icons.check_circle_outline, p.green, 'Saved a'),
      (TuiToastType.warning, Icons.warning_amber_rounded, p.yellow, 'busy'),
      (TuiToastType.error, Icons.error_outline, p.red, 'Not found: /x'),
    ]) {
      showToast(context, message, type: type);
      await slideIn(tester);

      final drawn = find.descendant(
        of: card(message),
        matching: find.byIcon(icon),
      );
      expect(drawn, findsOneWidget, reason: '$type');
      expect(tester.widget<Icon>(drawn).color, ink, reason: '$type');
      // Nothing but the message is said in words: no "Info", no "Error".
      expect(
        find.descendant(
          of: card(message),
          matching: find.textContaining(
            RegExp('info|success|warning|error', caseSensitive: false),
          ),
        ),
        findsNothing,
        reason: '$type',
      );
      await tester.pumpAndSettle();
    }
  });

  testWidgets('an error has no red in it but its icon', (tester) async {
    await pumpApp(tester);
    const message = 'Upload failed: gone';
    showToast(
      context,
      message,
      type: TuiToastType.error,
      action: (label: 'Retry', onPressed: () {}),
    );
    await slideIn(tester);

    Iterable<W> all<W extends Widget>() => tester.widgetList<W>(
      find.descendant(of: card(message), matching: find.byType(W)),
    );
    final colors = [
      for (final material in all<Material>()) material.color,
      for (final text in all<Text>()) text.style?.color,
      for (final box in all<ColoredBox>()) box.color,
    ].nonNulls.toList();

    expect(colors, isNotEmpty);
    // Red: well more of it than of green or blue, the way the package's own
    // error toast is.
    expect(colors.where((c) => c.r - math.max(c.g, c.b) > .2), isEmpty);
    await tester.pumpAndSettle();
  });

  testWidgets("a toast is the design's 380 wide, and up to four fifths of the "
      'window where a long one wraps', (tester) async {
    await pumpApp(tester);
    const short = 'Saved';
    final long = 'Upload failed:${' the host closed the connection' * 8}';
    showToast(context, short);
    showToast(context, long, type: TuiToastType.error);
    await slideIn(tester);

    final most = MediaQuery.sizeOf(context).width * .8;
    double width(String message) => tester
        .getSize(
          find
              .ancestor(of: find.text(message), matching: find.byType(Material))
              .first,
        )
        .width;
    expect(width(long), moreOrLessEquals(most, epsilon: .5));
    expect(width(short), moreOrLessEquals(380, epsilon: .5));
    // Wrapped rather than cut: lines of it, and all of them there.
    expect(
      tester.getSize(find.text(long)).height,
      greaterThan(tester.getSize(find.text(short)).height * 3),
    );
    expect(
      tester.renderObject<RenderParagraph>(find.text(long)).didExceedMaxLines,
      isFalse,
    );
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a touch beside a toast, or between two, goes through to what '
      'is under them; one on a toast does not', (tester) async {
    var tabTaps = 0;
    final through = <Offset>[];
    await pumpApp(
      tester,
      under: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (details) => through.add(details.globalPosition),
            ),
          ),
          // A tab, say: beside the column the toasts stack in.
          Positioned(
            left: 8,
            top: 16,
            width: 64,
            height: 48,
            child: TextButton(
              onPressed: () => tabTaps++,
              child: const Text('Tab'),
            ),
          ),
        ],
      ),
    );
    showToast(context, 'Copied');
    var acted = false;
    showToast(
      context,
      'Saved notes.txt',
      action: (label: 'Open', onPressed: () => acted = true),
    );
    await slideIn(tester);

    Rect drawnOn(String message) => tester.getRect(
      find
          .ancestor(of: find.text(message), matching: find.byType(Material))
          .first,
    );
    final [upper, lower] = [drawnOn('Copied'), drawnOn('Saved notes.txt')]
      ..sort((a, b) => a.top.compareTo(b.top));
    final tab = tester.getCenter(find.text('Tab'));
    final between = Offset(upper.center.dx, (upper.bottom + lower.top) / 2);
    // On neither card.
    for (final point in [tab, between]) {
      expect(upper.contains(point) || lower.contains(point), isFalse);
    }

    await tester.tap(find.text('Tab'));
    expect(tabTaps, 1);
    await tester.tapAt(between);
    expect(through, [between]);

    // On a toast with a button, the toast has it.
    final withButton = drawnOn('Saved notes.txt').center;
    await tester.tapAt(withButton);
    expect(through, [between]);
    // With nothing to press on it, what is under it has it.
    final passive = drawnOn('Copied').center;
    await tester.tapAt(passive);
    expect(through, [between, passive]);
    expect(tabTaps, 1);
    expect(acted, isFalse);
    await tester.pumpAndSettle();
  });

  testWidgets('a "Copied" toast takes no pointer: a click reaches the button '
      'under it, a drag starts there, and resting on it does not keep it', (
    tester,
  ) async {
    var taps = 0;
    var dragged = Offset.zero;
    await pumpApp(
      tester,
      under: Stack(
        children: [
          // Right where the toast comes, as a page's Back button or a
          // terminal's first lines are.
          Positioned(
            left: 100,
            right: 100,
            top: 0,
            height: 120,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
              onPanUpdate: (details) => dragged += details.delta,
            ),
          ),
        ],
      ),
    );
    showToast(context, 'Copied', type: TuiToastType.success);
    await slideIn(tester);
    final on = tester.getCenter(find.text('Copied'));
    expect(find.text('×'), findsNothing);

    await tester.tapAt(on);
    expect(taps, 1);
    await tester.dragFrom(on, const Offset(120, 0));
    expect(dragged.dx, greaterThan(50));
    // Neither sent it away.
    await tester.pump();
    expect(find.text('Copied'), findsOneWidget);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: on);
    addTearDown(mouse.removePointer);
    await tester.pump(const Duration(milliseconds: 1000));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(find.text('Copied'), findsNothing);
  });

  for (final type in [TuiToastType.error, TuiToastType.warning]) {
    testWidgets('a toast of type ${type.name} with no button keeps its ×: it '
        'takes the pointer, waits while it rests there, and closes', (
      tester,
    ) async {
      var under = 0;
      await pumpApp(
        tester,
        under: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => under++,
          child: const SizedBox.expand(),
        ),
      );
      showToast(context, 'Upload failed: gone', type: type);
      await slideIn(tester);

      final on = tester.getCenter(find.text('Upload failed: gone'));
      await tester.tapAt(on);
      expect(under, 0);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: on);
      await tester.pump();
      await tester.pump(const Duration(seconds: 8));
      expect(find.text('Upload failed: gone'), findsOneWidget);
      await mouse.removePointer();

      // Long before it would go by itself again.
      await tester.tap(find.text('×'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump();
      expect(find.text('Upload failed: gone'), findsNothing);
      expect(under, 0);
    });
  }

  testWidgets('a toast with a button waits while the pointer rests on it', (
    tester,
  ) async {
    await pumpApp(tester);
    showToast(context, 'Gone', action: (label: 'Undo', onPressed: () {}));
    await slideIn(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(find.text('Gone')));
    addTearDown(mouse.removePointer);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Gone'), findsOneWidget);
    await mouse.moveTo(const Offset(5, 590));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(find.text('Gone'), findsNothing);
  });

  testWidgets("a toast's own button still takes a tap, and a swipe still "
      'sends it away', (tester) async {
    await pumpApp(tester);
    var retried = false;
    showToast(
      context,
      'Upload failed: gone',
      type: TuiToastType.error,
      action: (label: 'Retry', onPressed: () => retried = true),
    );
    await slideIn(tester);

    await tester.tap(find.text('Retry'));
    // termul fires it once the toast has gone, a frame on.
    await tester.pump();
    expect(retried, isTrue);
    // Long before its five seconds were up.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Upload failed: gone'), findsNothing);

    // Up for a minute, so only the swipe can have sent it.
    showToast(
      context,
      'Saved notes.txt',
      duration: const Duration(minutes: 1),
      action: (label: 'Open', onPressed: () {}),
    );
    await slideIn(tester);
    await tester.fling(card('Saved notes.txt'), const Offset(600, 0), 2000);
    // Its slide off and its fold away: a second or so, not its minute.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(TuiToastCard), findsNothing);
  });
}
