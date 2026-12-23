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

  Future<void> run(
    WidgetTester tester,
    String name,
    String doc, {
    bool cull = false,
    bool trace = false,
  }) async {
    tester.platformDispatcher.semanticsEnabledTestValue = false;
    addTearDown(tester.platformDispatcher.clearSemanticsEnabledTestValue);
    diagCull = cull;
    final browser = FakeFileBrowser()..contents['/home/me/big.md'] = doc;
    await tester.pumpWidget(
      MaterialApp(
        theme: TermulTheme.of(TermulPalette.paper),
        home: FileEditorPage(browser: browser, path: '/home/me/big.md'),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.descendant(
      of: find.byType(MarkdownRichEditor),
      matching: find.byType(EditableText),
    );
    await tester.showKeyboard(field);
    final widget = tester.widget<EditableText>(field);
    final c = widget.controller;
    final caret = c.text.indexOf('screens.', c.text.length ~/ 2) + 8;
    c.selection = TextSelection.collapsed(offset: caret);
    await tester.pumpAndSettle();

    final types = <String, int>{};
    void walk(Layer layer) {
      types.update('${layer.runtimeType}', (v) => v + 1, ifAbsent: () => 1);
      if (layer is ContainerLayer) {
        for (var l = layer.firstChild; l != null; l = l.nextSibling) {
          walk(l);
        }
      }
    }

    // ignore: invalid_use_of_protected_member
    walk(binding.renderViews.first.layer!);
    debugPrint(
      'diag: $name: window ${tester.view.physicalSize}, scrolled to '
      '${widget.scrollController!.offset.round()}, layers $types',
    );

    Future<void> measure(String what, Future<void> Function(int i) step) async {
      final timings = <ui.FrameTiming>[];
      void heard(List<ui.FrameTiming> t) => timings.addAll(t);
      SchedulerBinding.instance.addTimingsCallback(heard);
      final total = <int>[];
      for (var i = 0; i < 12; i++) {
        final sw = Stopwatch()..start();
        await step(i);
        await tester.pump();
        total.add(sw.elapsedMicroseconds);
      }
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(seconds: 3));
      SchedulerBinding.instance.removeTimingsCallback(heard);
      String p50(Iterable<int> xs) {
        final s = xs.toList()..sort();
        return s.isEmpty ? '-' : _f(s[s.length ~/ 2]);
      }

      debugPrint(
        'diag: $name, $what: step p50 ${p50(total)} ms; ${timings.length} '
        'frames: build p50 ${p50(timings.map((t) => t.buildDuration.inMicroseconds))}, '
        'raster p50 ${p50(timings.map((t) => t.rasterDuration.inMicroseconds))} ms',
      );
    }

    Future<void> type(int i) async {
      final v = c.value;
      final p = v.selection.baseOffset;
      c.value = TextEditingValue(
        text: v.text.replaceRange(p, p, 'x'),
        selection: TextSelection.collapsed(offset: p + 1),
      );
    }

    await measure('typing', type);
    final at = widget.scrollController!.offset;
    await measure('scrolling 1 px, no edit', (i) async {
      widget.scrollController!.jumpTo(at + (i.isEven ? 1 : 0));
    });
    await measure('caret moving in the line, no edit', (i) async {
      c.selection = TextSelection.collapsed(offset: caret - (i.isEven ? 1 : 0));
    });
    if (trace) {
      final timeline = await binding.traceTimeline(() async {
        for (var i = 0; i < 3; i++) {
          await type(i);
          await tester.pump();
        }
        await Future<void>.delayed(const Duration(seconds: 5));
      });
      _print('$name, 3 keys', [for (final e in timeline.traceEvents!) e.json!]);
    }
  }

  testWidgets('diag: 500 lines', (tester) async {
    await run(tester, '500 lines', _doc(60), trace: true);
  }, semanticsEnabled: false);
  testWidgets('diag: 200 KB', (tester) async {
    await run(tester, '200 KB', _doc(_sections200k()), trace: true);
  }, semanticsEnabled: false);
  testWidgets('diag: 200 KB, off-screen sections not painted', (tester) async {
    await run(
      tester,
      '200 KB culled',
      _doc(_sections200k()),
      cull: true,
      trace: true,
    );
  }, semanticsEnabled: false);
}
