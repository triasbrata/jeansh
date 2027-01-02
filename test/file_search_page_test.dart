import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/ui/file_search_page.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

class _FakeSearcher extends FileSearchCapable {
  _FakeSearcher(this.onSearch);

  final Stream<SearchHit> Function(String root, String query) onSearch;
  final List<(String, String)> calls = [];

  @override
  Stream<SearchHit> search({required String root, required String query}) {
    calls.add((root, query));
    return onSearch(root, query);
  }
}

void main() {
  testWidgets('uses TuiSearchBox, TuiIconButton, and SidebarRow for hits', (
    tester,
  ) async {
    const hit1 = SearchHit(
      path: '/repo/lib/main.dart',
      line: 12,
      preview: 'void main() => runApp(const App());',
    );
    const hit2 = SearchHit(
      path: '/other/outside.dart',
      line: 4,
      preview: 'final greeting = "hello";',
    );
    final searcher = _FakeSearcher(
      (root, query) => Stream.fromIterable([hit1, hit2]),
    );
    SearchHit? popped;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              popped = await Navigator.of(context).push<SearchHit>(
                MaterialPageRoute(
                  builder: (_) => FileSearchPage(
                    searcher: searcher,
                    root: '/repo',
                  ),
                ),
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.byType(TuiSearchBox), findsOneWidget);
    expect(find.byType(IconButton), findsNothing);
    expect(find.byType(ListTile), findsNothing);
    expect(find.byType(TuiIconButton), findsOneWidget);
    expect(find.text('Type what to look for, then search.'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'main');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(searcher.calls, [('/repo', 'main')]);
    expect(find.text('2 matches in /repo'), findsOneWidget);
    expect(find.byType(ListTile), findsNothing);
    expect(find.byType(SidebarRow), findsNWidgets(2));
    expect(find.text('lib/main.dart', findRichText: true), findsOneWidget);
    expect(find.text(':12'), findsOneWidget);
    expect(find.text('void main() => runApp(const App());'), findsOneWidget);
    expect(
      find.text('/other/outside.dart', findRichText: true),
      findsOneWidget,
    );
    expect(find.text(':4'), findsOneWidget);

    await tester.tap(find.byType(SidebarRow).first);
    await tester.pumpAndSettle();
    expect(popped, same(hit1));
  });

  testWidgets('stop cancels running search and clear empties query', (
    tester,
  ) async {
    var cancelled = false;
    final controller = StreamController<SearchHit>(
      onCancel: () {
        cancelled = true;
      },
    );
    addTearDown(() async {
      if (!controller.isClosed) await controller.close();
    });
    final searcher = _FakeSearcher((root, query) => controller.stream);

    await tester.pumpWidget(
      MaterialApp(
        home: FileSearchPage(
          searcher: searcher,
          root: '/repo',
          initialQuery: 'needle',
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('Search'));
    await tester.pump();
    expect(find.byTooltip('Stop'), findsOneWidget);
    expect(find.text('Searching /repo'), findsOneWidget);

    await tester.tap(find.byTooltip('Stop'));
    await tester.pumpAndSettle();
    expect(cancelled, isTrue);
    expect(find.byTooltip('Search'), findsOneWidget);

    await tester.tap(find.byTooltip('Clear'));
    await tester.pump();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '');
  });

  testWidgets('shows error and empty-result messages', (tester) async {
    var fail = true;
    final searcher = _FakeSearcher((root, query) {
      if (fail) {
        return Stream.error(const FileBrowserException('Host offline'));
      }
      return const Stream.empty();
    });

    await tester.pumpWidget(
      MaterialApp(
        home: FileSearchPage(searcher: searcher, root: '/repo'),
      ),
    );

    await tester.enterText(find.byType(TextField), 'boom');
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    expect(find.text('Host offline'), findsOneWidget);

    fail = false;
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing under here contains "missing".'), findsOneWidget);
  });
}
