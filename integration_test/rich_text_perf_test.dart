// Diagnostic only, never merged: where the raster time of a key goes in
// Rich text on a 200 KB file (#683).
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sshbox/src/ui/file_editor_page.dart';
import 'package:sshbox/src/ui/markdown_rich_editor.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';

import '../test/fake_file_browser.dart';

String _doc(int sections) => [
  for (var i = 0; i < sections; i++)
    '## Section $i\n'
        '\n'
        'Some **bold** text, _italic_, `code` and a '
        '[link](https://example.com/$i) in a paragraph long enough to wrap '
        'onto a second line on most screens.\n'
        '\n'
        '- one\n'
        '- [ ] two\n'
        '${i % 5 == 0 ? '\n```sh\necho $i\n```\n' : ''}'
        '${i % 7 == 0 ? '\n| a | b |\n|---|---|\n| $i | x |\n' : ''}',
].join('\n');

int _sections200k() {
  var sections = 1;
  while (_doc(sections).length < 200 * 1024) {
    sections++;
  }
  return sections;
}

String _f(num us) => (us / 1000).toStringAsFixed(1);

/// Self time by event name, per thread of interest.
void _print(String title, List<Map<String, dynamic>> events) {
  final threads = <Object, String>{};
  final marks = <(int, int, bool, Map<String, dynamic>)>[];
  var seq = 0;
  for (final e in events) {
    final ph = e['ph'];
    if (ph == 'M' && e['name'] == 'thread_name') {
      threads[e['tid'] as Object] = (e['args'] as Map)['name'] as String;
      continue;
    }
    final ts = e['ts'];
    if (ts is! int) continue;
    if (ph == 'B') marks.add((ts, seq++, true, e));
    if (ph == 'E') marks.add((ts, seq++, false, e));
    if (ph == 'X' && e['dur'] is int) {
      marks.add((ts, seq++, true, e));
      marks.add((ts + (e['dur'] as int), seq++, false, e));
    }
  }
  marks.sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
  final stacks = <Object, List<(String, int, List<int>)>>{};
  final self = <Object, Map<String, (int, int, int)>>{};
  for (final (ts, _, begin, e) in marks) {
    final tid = e['tid'] as Object;
    final stack = stacks[tid] ??= [];
    if (begin) {
      stack.add((e['name'] as String, ts, [0]));
      continue;
    }
    if (stack.isEmpty) continue;
    final (name, start, child) = stack.removeLast();
    final dur = ts - start;
    if (stack.isNotEmpty) stack.last.$3[0] += dur;
    final m = self[tid] ??= {};
    final (s, t, n) = m[name] ?? (0, 0, 0);
    m[name] = (s + dur - child[0], t + dur, n + 1);
  }
  for (final MapEntry(key: tid, value: m) in self.entries) {
    final total = m.values.fold(0, (a, v) => a + v.$1);
    if (total < 20000) continue;
    final top = m.entries.toList()..sort((a, b) => b.value.$1 - a.value.$1);
    debugPrint(
      'diag: $title thread ${threads[tid] ?? tid}, self ${_f(total)} ms total',
    );
    for (final e in top.take(18)) {
      debugPrint(
        'diag:   ${_f(e.value.$1)} ms self, ${_f(e.value.$2)} ms incl, '
        'x${e.value.$3} ${e.key}',
      );
    }
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  /// Scrolls what is on screen by a pixel 12 times and prints the raster.
  Future<void> repaint(WidgetTester tester, String name, Widget home) async {
    final browser = FakeFileBrowser()
      ..contents['/home/me/big.md'] = _doc(60)
      ..contents['/home/me/big.txt'] = _doc(60);
    await tester.pumpWidget(
      MaterialApp(
        theme: TermulTheme.of(TermulPalette.paper),
        home: home is FileEditorPage
            ? FileEditorPage(browser: browser, path: home.path)
            : home,
      ),
    );
    await tester.pumpAndSettle();
    final scrolls = find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      skipOffstage: true,
    );
    final position = scrolls.evaluate().isEmpty
        ? null
        : tester.state<ScrollableState>(scrolls.last).position;
    final at = position?.pixels ?? 0;

    final timings = <ui.FrameTiming>[];
    void heard(List<ui.FrameTiming> t) => timings.addAll(t);
    SchedulerBinding.instance.addTimingsCallback(heard);
    for (var i = 0; i < 12; i++) {
      if (position != null && position.maxScrollExtent > 0) {
        position.jumpTo(at + (i.isEven ? 1 : 0));
      } else {
        binding.renderViews.first.markNeedsPaint();
        SchedulerBinding.instance.scheduleFrame();
      }
      await tester.pump();
    }
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(seconds: 3));
    SchedulerBinding.instance.removeTimingsCallback(heard);
    final raster = [for (final t in timings) t.rasterDuration.inMicroseconds]
      ..sort();
    final size = tester.view.physicalSize;
    debugPrint(
      'diag: $name (${size.width.round()}x${size.height.round()}): '
      '${raster.length} frames, raster p50 '
      '${raster.isEmpty ? '-' : _f(raster[raster.length ~/ 2])} ms, '
      'scrolls ${position?.maxScrollExtent.round()}',
    );
  }

  FileEditorPage page(String path) =>
      FileEditorPage(browser: FakeFileBrowser(), path: path);

  final cases = <String, Widget Function()>{
    'a bare page with one word': () =>
        const Scaffold(body: Center(child: Text('word'))),
    'a list of 500 text rows': () => Scaffold(
      body: ListView(
        children: [for (var i = 0; i < 500; i++) Text('row $i of the list')],
      ),
    ),
    'the Rich text editor alone, 500 lines': () {
      final text = _doc(60);
      return Scaffold(
        body: MarkdownRichEditor(
          text: text,
          onChanged: (t, {required coalesce}) {},
          blockBuilder: (context, md) => Text(md),
          onOpenLink: (_) {},
          onRefused: (_) {},
          askLink: (_) async => null,
        ),
      );
    },
    'the file page, Source, 500 lines of txt': () => page('/home/me/big.txt'),
    'the file page, Rich text, 500 lines': () => page('/home/me/big.md'),
  };

  for (final MapEntry(key: name, value: home) in cases.entries) {
    testWidgets('diag: $name', (tester) async {
      await repaint(tester, name, home());
    });
  }
}
