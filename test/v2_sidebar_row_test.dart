import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/telemetry/app_log.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

Future<void> _pump(
  WidgetTester tester,
  Widget row, {
  double scale = 1,
  bool still = false,
}) => tester.pumpWidget(
  MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(
        textScaler: TextScaler.linear(scale),
        disableAnimations: still,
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

void main() {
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
}
