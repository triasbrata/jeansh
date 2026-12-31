import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/telemetry/app_log.dart';
import 'package:sshbox/src/ui/termul/tui_row_close.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

import 'support/pointer.dart';

Future<void> _pump(
  WidgetTester tester,
  Widget row, {
  double scale = 1,
  bool still = false,
  bool reader = false,
}) => tester.pumpWidget(
  MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(
        textScaler: TextScaler.linear(scale),
        disableAnimations: still,
        accessibleNavigation: reader,
      ),
      child: Material(
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 236, child: row),
        ),
      ),
    ),
  ),
);

double _left(WidgetTester tester, Finder finder) =>
    tester.getTopLeft(finder).dx;

const _long = 'a very long name that no sidebar row has the room to show';

/// A tab's row, its ✕ counting the clicks in [closed].
SidebarRow _tab(
  String label, {
  List<String>? closed,
  List<String>? opened,
  Widget? subtitle,
  Widget? trailing,
  bool selected = false,
}) => SidebarRow(
  label: label,
  icon: Icons.terminal,
  selected: selected,
  subtitle: subtitle,
  trailing: trailing,
  onTap: () => opened?.add(label),
  close: SidebarAction.close(
    tooltip: 'Close $label',
    logName: 'Close tab',
    onPressed: () => closed?.add(label),
  ),
);

final _cross = find.byIcon(Icons.close);

/// Where each fade of the rows ends, in global terms; null where none shows.
List<double?> _fades(WidgetTester tester) => [
  for (final fade in tester.renderObjectList<RenderTuiFadeOut>(
    find.byType(TuiFadeOut),
  ))
    if (fade.fadeEnd case final end?)
      fade.localToGlobal(Offset.zero).dx + end
    else
      null,
];

void main() {
  testWidgets('a label of several lines wraps that far, keeps its weight when '
      'picked, and stands under its heading', (tester) async {
    Text name() =>
        tester.widget<Text>(find.textContaining(_long, findRichText: true));
    await _pump(tester, const SidebarRow(label: '$_long $_long', lines: 2));
    expect(name().maxLines, 2);
    final atRest = tester.getSize(find.byType(SidebarRow)).height;
    expect(atRest, greaterThan(SidebarRow.minHeight));
    await _pump(
      tester,
      const SidebarRow(label: '$_long $_long', lines: 2, selected: true),
    );
    expect(name().style!.fontWeight, FontWeight.w400);
    expect(tester.getSize(find.byType(SidebarRow)).height, atRest);
    // One line is still bold when picked.
    await _pump(tester, const SidebarRow(label: _long, selected: true));
    expect(name().maxLines, 1);
    expect(name().style!.fontWeight, FontWeight.w600);
    await _pump(
      tester,
      const SidebarRow(label: _long, lines: 2, heading: 'api'),
    );
    expect(
      tester.getTopLeft(find.text('api')).dy,
      lessThan(
        tester.getTopLeft(find.textContaining(_long, findRichText: true)).dy,
      ),
    );
  });

  testWidgets('marks are drawn where they say, however they were given', (
    tester,
  ) async {
    await _pump(
      tester,
      const SidebarRow(
        label: 'export the export',
        // Out of order, over each other, and one past the end.
        marks: [(11, 17), (0, 3), (2, 6), (15, 99)],
      ),
    );
    final drawn = tester.widget<Text>(
      find.textContaining('export', findRichText: true),
    );
    final spans = <(String, bool)>[];
    drawn.textSpan!.visitChildren((span) {
      if (span is TextSpan && span.text != null) {
        spans.add((span.text!, span.style != null));
      }
      return true;
    });
    expect(spans, [('export', true), (' the ', false), ('export', true)]);
  });

  testWidgets('a file sits a step in from the folder icon above it', (
    tester,
  ) async {
    await _pump(
      tester,
      const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SidebarRow(
            label: 'internal',
            chevron: SidebarChevron.open,
            icon: Icons.folder_outlined,
          ),
          SidebarRow(
            label: 'limiter.go',
            depth: 1,
            chevron: SidebarChevron.blank,
            icon: Icons.insert_drive_file_outlined,
            mark: 'M',
          ),
        ],
      ),
    );

    final folder = _left(tester, find.byIcon(Icons.folder_outlined));
    final file = _left(tester, find.byIcon(Icons.insert_drive_file_outlined));
    expect(file - folder, SidebarRow.indent + 8);
    // The mark hugs the right edge.
    expect(tester.getTopRight(find.text('M')).dx, 236 - 8);
    expect(find.byIcon(Icons.keyboard_arrow_down), findsOneWidget);
  });

  testWidgets('loading puts a spinner where the chevron was, and only there', (
    tester,
  ) async {
    await _pump(
      tester,
      const SidebarRow(
        label: 'cmd',
        chevron: SidebarChevron.loading,
        icon: Icons.folder_outlined,
      ),
    );

    expect(find.byType(SidebarSpinner), findsOneWidget);
    expect(find.byIcon(Icons.keyboard_arrow_right), findsNothing);
    expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('the spinner stands still where animations are off', (
    tester,
  ) async {
    await _pump(tester, const SidebarSpinner(), still: true);

    // Settles: nothing keeps asking for frames.
    await tester.pumpAndSettle();
    expect(find.byType(SidebarSpinner), findsOneWidget);
  });

  testWidgets('a long name is cut, a large text size grows the row', (
    tester,
  ) async {
    await _pump(
      tester,
      const SidebarRow(
        label: 'gateway-middleware-with-a-very-long-name.go',
        chevron: SidebarChevron.closed,
        detail: ':40',
        badge: '2',
        subtitle: Text('(l *Limiter) rateLimit'),
      ),
      scale: 2,
    );

    expect(tester.takeException(), isNull);
    expect(find.text(':40'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.byIcon(Icons.keyboard_arrow_right), findsOneWidget);
    expect(
      tester.getSize(find.byType(SidebarRow)).height,
      greaterThan(SidebarRow.minHeight),
    );
  });

  testWidgets('a tap runs it and logs only the fixed word', (tester) async {
    var taps = 0;
    await _pump(
      tester,
      SidebarRow(
        label: 'secret-name.txt',
        logName: 'Open file',
        selected: true,
        onTap: () => taps++,
      ),
    );

    await tester.tap(find.text('secret-name.txt'));

    expect(taps, 1);
    expect(appLog.current, contains('tap Open file'));
    expect(appLog.current, isNot(contains('secret-name')));
  });

  testWidgets('a tap on the trailing control is not a tap on the row', (
    tester,
  ) async {
    var opened = 0;
    var closed = 0;
    await _pump(
      tester,
      SidebarRow(
        label: 'psql',
        mark: 'M',
        onTap: () => opened++,
        trailing: InkResponse(
          onTap: () => closed++,
          child: const Icon(Icons.close, size: 14, semanticLabel: 'Close'),
        ),
      ),
    );

    // At the right end, after the mark, without making the row taller.
    expect(tester.getTopRight(find.byIcon(Icons.close)).dx, 236 - 8);
    expect(
      tester.getTopRight(find.text('M')).dx,
      lessThan(_left(tester, find.byIcon(Icons.close))),
    );
    expect(
      tester.getSize(find.byType(SidebarRow)).height,
      SidebarRow.minHeight,
    );

    await tester.tap(find.byIcon(Icons.close));
    expect((opened, closed), (0, 1));

    await tester.tap(find.text('psql'));
    expect((opened, closed), (1, 1));
    // A screen reader reaches it as a control of its own.
    expect(find.bySemanticsLabel('Close'), findsOneWidget);
  });

  group("a tab row's ✕", () {
    final desktop = TargetPlatformVariant.only(TargetPlatform.linux);

    testWidgets('is not there at rest, comes under the pointer, picked or not, '
        'and goes with it', (tester) async {
      for (final selected in [false, true]) {
        await _pump(tester, _tab('one', selected: selected));
        await tester.pumpAndSettle();
        expect(_cross, findsNothing, reason: 'selected $selected');
        final mouse = await mouseAt(tester, const Offset(500, 500));
        await mouse.moveTo(tester.getCenter(find.text('one')));
        await tester.pumpAndSettle();
        expect(_cross, findsOneWidget, reason: 'selected $selected');
        await mouse.moveTo(const Offset(500, 500));
        await tester.pumpAndSettle();
        expect(_cross, findsNothing, reason: 'selected $selected');
        await mouse.removePointer();
      }
    }, variant: desktop);

    testWidgets('comes with the keyboard on the row, and takes Enter', (
      tester,
    ) async {
      final closed = <String>[];
      await _pump(tester, _tab('one', closed: closed));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(_cross, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(closed, ['one']);
    }, variant: desktop);

    testWidgets('is there for a screen reader, which cannot point', (
      tester,
    ) async {
      await _pump(tester, _tab('one'), reader: true);
      expect(find.bySemanticsLabel('Close one'), findsOneWidget);
    }, variant: desktop);

    testWidgets('stays in sight for a finger, the name fading short of it', (
      tester,
    ) async {
      final closed = <String>[];
      await _pump(tester, _tab(_long, closed: closed));
      expect(_cross, findsOneWidget);
      expect(_fades(tester), [236 - 41]);
      await tester.tap(_cross);
      expect(closed, [_long]);
    });

    testWidgets('closes its own tab alone, and is no tap on the row', (
      tester,
    ) async {
      final closed = <String>[], opened = <String>[];
      await _pump(
        tester,
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _tab('one', closed: closed, opened: opened),
            _tab('two', closed: closed, opened: opened),
          ],
        ),
      );
      final mouse = await mouseAt(tester, tester.getCenter(find.text('two')));
      await tester.pumpAndSettle();
      await tester.tap(_cross);
      expect(closed, ['two']);
      expect(opened, isEmpty);
      await mouse.moveTo(const Offset(500, 500));
      await tester.pumpAndSettle();
      // Where the ✕ would be, hidden, the row is what takes the click.
      await tester.tapAt(
        Offset(236 - 19, tester.getCenter(find.text('one')).dy),
      );
      expect(closed, ['two']);
      expect(opened, ['one']);
    }, variant: desktop);

    testWidgets('is 22 square, 8 from the edge, with a ground of its own only '
        'where the pointer is on it', (tester) async {
      await _pump(tester, _tab('one'));
      final height = tester.getSize(find.byType(SidebarRow)).height;
      final mouse = await mouseAt(tester, tester.getCenter(find.text('one')));
      await tester.pumpAndSettle();
      final button = tester.getRect(find.byType(TuiRowClose));
      expect(button.size, const Size(22, 22));
      expect(button.right, 236 - 8);
      expect(button.center.dy, height / 2);
      expect(tester.getSize(find.byType(SidebarRow)).height, height);

      final ground = Colors.black.withValues(alpha: .10);
      final within = find.byType(TuiRowClose);
      expect(fills(tester, within, ground), 0);
      await mouse.moveTo(button.center);
      await tester.pumpAndSettle();
      expect(fills(tester, within, ground), 1);
    }, variant: desktop);

    testWidgets('never cuts the name with …: it fades, the pointer moving the '
        'fade off the ✕ and no letter of it', (tester) async {
      await _pump(tester, _tab(_long, subtitle: const Text(_long)));
      await tester.pumpAndSettle();
      final name = find.text(_long).first;
      final at = tester.getRect(name);
      expect(tester.widget<Text>(name).overflow, TextOverflow.clip);
      // The second line with it, 14 from the row's edge.
      expect(_fades(tester), [236 - 14, 236 - 14]);
      await mouseAt(tester, at.center);
      await tester.pumpAndSettle();
      expect(_fades(tester), [236 - 41, 236 - 41]);
      expect(tester.getRect(name), at);
    }, variant: desktop);

    testWidgets('leaves a name that fits as it is, pointed at or not', (
      tester,
    ) async {
      await _pump(tester, _tab('one', subtitle: const Text('two')));
      expect(_fades(tester), [null, null]);
      await mouseAt(tester, tester.getCenter(find.text('one')));
      await tester.pumpAndSettle();
      expect(_fades(tester), [null, null]);
    }, variant: desktop);

    testWidgets('keeps its room beside what always shows, which stays put', (
      tester,
    ) async {
      final again = <int>[];
      await _pump(
        tester,
        _tab(
          _long,
          trailing: SidebarAction(
            icon: Icons.refresh,
            tooltip: 'Reconnect',
            logName: 'Reconnect tab',
            onPressed: () => again.add(1),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final reconnect = find.byIcon(Icons.refresh);
      final at = tester.getRect(reconnect);
      final fade = _fades(tester).single!;
      expect(fade, lessThan(at.left));
      await mouseAt(tester, tester.getCenter(find.text(_long)));
      await tester.pumpAndSettle();
      expect(tester.getRect(reconnect), at);
      expect(_fades(tester), [fade]);
      expect(tester.getRect(_cross).left, greaterThan(at.right));
      expect(tester.getRect(find.byType(TuiRowClose)).right, 236 - 8);
    }, variant: desktop);

    testWidgets('fades in and out, and not at all with animations off', (
      tester,
    ) async {
      for (final still in [false, true]) {
        await _pump(tester, _tab('one'), still: still);
        final mouse = await mouseAt(tester, tester.getCenter(find.text('one')));
        await tester.pump(const Duration(milliseconds: 60));
        double opacity() => tester
            .widget<FadeTransition>(
              find
                  .ancestor(of: _cross, matching: find.byType(FadeTransition))
                  .first,
            )
            .opacity
            .value;
        expect(opacity(), still ? 1.0 : lessThan(1.0), reason: 'still $still');
        await tester.pumpAndSettle();
        expect(opacity(), 1.0);
        await mouse.moveTo(const Offset(500, 500));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          _cross,
          still ? findsNothing : findsOneWidget,
          reason: 'still $still',
        );
        await tester.pumpAndSettle();
        expect(_cross, findsNothing);
        await mouse.removePointer();
      }
    }, variant: desktop);
  });
}
