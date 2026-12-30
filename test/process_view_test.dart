import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_background.dart';
import 'package:sshbox/src/agent/agent_processes.dart';
import 'package:sshbox/src/ui/agent/process_view.dart';
import 'package:sshbox/src/ui/tui.dart';

const _every = Duration(seconds: 1);

/// A running process whose output is [lines], in a view [height] tall.
class _Rig {
  _Rig(this.tester);
  final WidgetTester tester;
  List<String> lines = [];

  Future<void> show({double height = 200}) async {
    const process = AgentProcess(
      id: 'a',
      command: 'run a',
      status: BgStatus.running,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              height: height,
              child: ProcessOutput(
                process: process,
                processes: DockProcesses(
                  agent: 'main',
                  list: const [process],
                  read: (_) async => lines,
                  cached: (_) => lines,
                  onStop: (_) {},
                  onDismiss: (_) {},
                ),
                active: true,
                every: _every,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// The next read of the host, and the one frame that draws it.
  Future<void> prints(int count) async {
    lines = [for (var i = 1; i <= count; i++) 'line $i'];
    await tester.pump(_every);
  }

  ScrollPosition get at =>
      tester.state<ScrollableState>(find.byType(Scrollable).first).position;

  Rect get view => tester.getRect(find.byKey(const ValueKey('process-output')));
  Rect get command =>
      tester.getRect(find.byKey(const ValueKey('process-command')));
  Rect get output => tester.getRect(find.textContaining('line 1'));
}

/// Ends the tree, and the view's poll with it.
Future<void> _end(WidgetTester tester) => tester.pumpWidget(const SizedBox());

void main() {
  testWidgets('three lines start at the top, however tall the view is', (
    tester,
  ) async {
    final rig = _Rig(tester);
    for (final height in [120.0, 600.0, 200.0]) {
      await rig.show(height: height);
      await rig.prints(3);
      expect(rig.command.top - rig.view.top, 10);
      expect(rig.output.top - rig.command.bottom, 8);
      expect(rig.at.pixels, 0);
    }
    await _end(tester);
  });

  testWidgets('no output is said at the top too', (tester) async {
    final rig = _Rig(tester);
    await rig.show();
    final said = tester.getRect(find.textContaining('Nothing printed yet'));
    expect(rig.command.top - rig.view.top, 10);
    expect(said.top - rig.command.bottom, 8);
    await _end(tester);
  });

  testWidgets('output that grows past the view is followed from that frame '
      'on', (tester) async {
    final rig = _Rig(tester);
    await rig.show();
    await rig.prints(3);
    for (final count in [40, 60]) {
      await rig.prints(count);
      // The first frame with these lines is already at their end.
      expect(rig.at.maxScrollExtent, greaterThan(0));
      expect(rig.at.pixels, rig.at.maxScrollExtent);
      expect(rig.output.bottom, rig.view.bottom - 10);
    }
    await _end(tester);
  });

  testWidgets('output long from the start opens at its end', (tester) async {
    final rig = _Rig(tester)..lines = [for (var i = 1; i <= 80; i++) 'line $i'];
    await rig.show();
    expect(rig.at.pixels, rig.at.maxScrollExtent);
    expect(rig.at.pixels, greaterThan(0));
    await _end(tester);
  });

  testWidgets('scrolled up it stays where it is, on new lines and on a new '
      'size; back at the end it follows again', (tester) async {
    final rig = _Rig(tester);
    await rig.show();
    await rig.prints(60);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 200));
    await tester.pumpAndSettle();
    final held = rig.at.pixels;
    final top = rig.output.top;
    expect(held, lessThan(rig.at.maxScrollExtent));
    await rig.prints(90);
    expect(rig.at.pixels, held);
    expect(rig.output.top, top);
    for (final height in [500.0, 150.0, 200.0]) {
      await rig.show(height: height);
      expect(rig.at.pixels, held, reason: '$height tall');
    }
    rig.at.jumpTo(rig.at.maxScrollExtent);
    await tester.pump();
    await rig.prints(120);
    expect(rig.at.pixels, rig.at.maxScrollExtent);
    await _end(tester);
  });

  testWidgets('at the end it stays at the end on a new size', (tester) async {
    final rig = _Rig(tester);
    await rig.show();
    await rig.prints(60);
    for (final height in [500.0, 150.0, 200.0]) {
      await rig.show(height: height);
      expect(rig.at.pixels, rig.at.maxScrollExtent, reason: '$height tall');
    }
    await _end(tester);
  });
}
