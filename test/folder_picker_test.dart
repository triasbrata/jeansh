import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/ui/chat_page.dart';
import 'package:sshbox/src/ui/terminal_schemes.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'fake_file_browser.dart';

RemoteEntry _dir(String parent, String name) => RemoteEntry(
  name: name,
  path: parent == '/' ? '/$name' : '$parent/$name',
  kind: RemoteEntryKind.directory,
);

/// A filesystem with a root, as a Mac's is: dot-folders at "/" and the rest.
class _Browser extends FakeFileBrowser {
  _Browser(this.tree);
  final Map<String, List<RemoteEntry>> tree;
  final listed = <String>[];
  String home = '/Users/me';

  @override
  Future<String> resolveHome() async => home;

  @override
  Future<List<RemoteEntry>> list(String path) async {
    listed.add(path);
    final entries = tree[path];
    if (entries == null) {
      throw const FileBrowserException('no such folder');
    }
    return entries;
  }
}

/// Its first listing waits for [gate].
class _GatedBrowser extends _Browser {
  _GatedBrowser(super.tree, this.gate);
  final Future<void> gate;

  @override
  Future<List<RemoteEntry>> list(String path) async {
    await gate;
    return super.list(path);
  }
}

_Browser _mac() => _Browser({
  '/': [
    _dir('/', '.nofollow'),
    _dir('/', '.resolve'),
    _dir('/', '.vol'),
    _dir('/', 'Applications'),
    _dir('/', 'Users'),
  ],
  '/Users': [_dir('/Users', 'me')],
  '/Users/me': [_dir('/Users/me', 'dev'), _dir('/Users/me', '.cache')],
  '/Users/me/dev': [_dir('/Users/me/dev', 'app')],
  '/Users/me/dev/app': [],
});

Future<void> _open(
  WidgetTester tester, {
  required String start,
  required FileBrowser browser,
  List<String> recent = const [],
  String? home,
}) async {
  tester.view
    ..physicalSize = const Size(900, 700)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(terminalSchemes.first.palette(Brightness.dark)),
      home: Scaffold(
        body: FolderPicker(
          key: UniqueKey(),
          start: start,
          browser: browser,
          recent: recent,
          home: home,
        ),
      ),
    ),
  );
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('where it opens', () {
    test('the folder a chat has, else the newest earlier session, else home, '
        'and "/" only as the last resort', () {
      expect(
        FolderPicker.startFor(chosen: '/a', recent: ['/b'], home: '/h'),
        '/a',
      );
      expect(FolderPicker.startFor(recent: ['/b', '/c'], home: '/h'), '/b');
      expect(FolderPicker.startFor(home: '/h'), '/h');
      expect(FolderPicker.startFor(), '/');
      expect(FolderPicker.startFor(chosen: '  ', recent: [''], home: ''), '/');
    });

    test('earlier sessions are ordered newest first', () {
      ClaudeAgent agent(String cwd, int? at) => ClaudeAgent(
        sessionId: cwd,
        name: cwd,
        cwd: cwd,
        kind: 'background',
        startedAt: at == null ? null : DateTime.fromMillisecondsSinceEpoch(at),
      );
      expect(
        FolderPicker.newestFirst([
          agent('/old', 1),
          agent('/none', null),
          agent('/new', 9),
        ]),
        ['/new', '/old', '/none'],
      );
    });

    testWidgets('it lists the folder it is given, not "/"', (tester) async {
      await _open(
        tester,
        start: '/Users/me/dev',
        browser: _mac(),
        home: '/Users/me',
      );
      expect(find.text('In /Users/me/dev'), findsOneWidget);
      expect(find.byKey(const ValueKey('folder-app')), findsOneWidget);
    });

    testWidgets('a path typed before the first listing arrives is kept, not '
        'replaced by the folder the dialog opened on', (tester) async {
      final gate = Completer<void>();
      final browser = _GatedBrowser(_mac().tree, gate.future);
      await _open(
        tester,
        start: '/Users/me/dev',
        browser: browser,
        home: '/Users/me',
      );
      await tester.enterText(find.byType(TextField).first, '/Users/me/typed');
      gate.complete();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      await tester.pump();
      expect(find.text('In /Users/me/dev'), findsOneWidget, reason: 'listed');
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        '/Users/me/typed',
      );
    });

    testWidgets('a start that is not there opens the closest folder above '
        'it that is, and says so once', (tester) async {
      final browser = _mac();
      await _open(
        tester,
        start: '/Users/me/dev/gone/deeper',
        browser: browser,
        home: '/Users/me',
      );
      expect(browser.listed, [
        '/Users/me/dev/gone/deeper',
        '/Users/me/dev/gone',
        '/Users/me/dev',
      ]);
      expect(find.text('In /Users/me/dev'), findsOneWidget);
      final said = find.textContaining('cannot be opened');
      expect(said, findsOneWidget);
      // One sentence: the path once as what failed, the folder shown, and the
      // reason not repeated with a second "Could not list".
      final text = tester.widget<Text>(said).data!;
      expect(text, contains('/Users/me/dev/gone/deeper cannot be opened'));
      expect(
        text,
        contains('Showing the closest folder above it, /Users/me/dev.'),
      );
      expect(text, isNot(contains('Could not list')));
    });

    testWidgets('a start with nothing above it that exists falls back to home, '
        'then "/"', (tester) async {
      final browser = _Browser({
        '/': [_dir('/', 'only')],
        '/Users/me': [_dir('/Users/me', 'x')],
      });
      await _open(tester, start: 'gone', browser: browser, home: '/Users/me');
      expect(find.text('In /Users/me'), findsOneWidget);
    });

    testWidgets('home is asked of the host when the caller did not know it, '
        'never guessed from a user name', (tester) async {
      final browser = _mac();
      await _open(tester, start: '', browser: browser);
      expect(browser.listed.first, '/Users/me');
      expect(find.text('In /Users/me'), findsOneWidget);
      expect(find.text('In /home/me'), findsNothing);
    });

    testWidgets('a ~ start is the home folder', (tester) async {
      final browser = _mac();
      await _open(tester, start: '~/dev', browser: browser, home: '/Users/me');
      expect(browser.listed.first, '/Users/me/dev');
    });
  });

  group('typing a path', () {
    Future<String?> use(WidgetTester tester, String typed) async {
      String? picked;
      tester.view
        ..physicalSize = const Size(900, 700)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final browser = _mac();
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(terminalSchemes.first.palette(Brightness.dark)),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async => picked = await showDialog<String>(
                  context: context,
                  builder: (_) => FolderPicker(
                    start: '/Users/me',
                    browser: browser,
                    recent: const [],
                    home: null,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      await tester.pump();
      await tester.enterText(find.byType(EditableText), typed);
      await tester.tap(find.text('Use this folder'));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      return picked;
    }

    testWidgets('~, ~/x and \$HOME/x are the host\'s home, taken from the '
        'host', (tester) async {
      expect(await use(tester, '~/dev'), '/Users/me/dev');
      expect(await use(tester, '~'), '/Users/me');
      expect(await use(tester, r'$HOME/dev/app'), '/Users/me/dev/app');
      expect(await use(tester, r'${HOME}/dev'), '/Users/me/dev');
    });

    testWidgets('a folder that is not there is not taken: one error, the '
        'closest folder shown', (tester) async {
      expect(await use(tester, '/home/triasbrata/dev/sshbox'), isNull);
      final said = find.textContaining('cannot be opened');
      expect(said, findsOneWidget);
      expect(
        tester.widget<Text>(said).data,
        startsWith('/home/triasbrata/dev/sshbox cannot be opened'),
      );
      expect(find.text('In /'), findsOneWidget);
    });

    testWidgets('a relative path is still refused', (tester) async {
      expect(await use(tester, 'dev/app'), isNull);
      expect(find.text('Use a full path, starting with /.'), findsOneWidget);
    });
  });

  group('the root', () {
    test('"/" and a drive root have no parent; others do', () {
      expect(FolderPicker.isRoot('/'), isTrue);
      expect(FolderPicker.isRoot('C:\\'), isTrue);
      expect(FolderPicker.isRoot('C:/'), isTrue);
      expect(FolderPicker.isRoot('D:'), isTrue);
      expect(FolderPicker.isRoot('/Users'), isFalse);
      expect(FolderPicker.isRoot('C:\\Users'), isFalse);
      expect(FolderPicker.parentOf('/Users/me'), '/Users');
      expect(FolderPicker.parentOf('/Users'), '/');
      expect(FolderPicker.parentOf('/'), '/');
      expect(FolderPicker.parentOf('C:\\Users'), 'C:\\');
      expect(FolderPicker.parentOf('C:\\Users\\me'), 'C:\\Users');
      expect(FolderPicker.parentOf('C:\\'), 'C:\\');
    });

    testWidgets('"/" shows no ".." and a folder below it does, which goes '
        'up', (tester) async {
      final browser = _mac();
      await _open(tester, start: '/', browser: browser);
      expect(find.byKey(const ValueKey('folder-up')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('folder-Users')));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(find.text('In /Users'), findsOneWidget);
      expect(find.byKey(const ValueKey('folder-up')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('folder-up')));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(find.text('In /'), findsOneWidget);
      expect(find.byKey(const ValueKey('folder-up')), findsNothing);
    });
  });

  group('hidden folders', () {
    testWidgets('are not listed until asked for, and the choice is '
        'remembered', (tester) async {
      await _open(tester, start: '/', browser: _mac());
      expect(find.byKey(const ValueKey('folder-Applications')), findsOneWidget);
      for (final dot in ['.nofollow', '.resolve', '.vol']) {
        expect(find.byKey(ValueKey('folder-$dot')), findsNothing, reason: dot);
      }
      await tester.tap(find.byKey(const ValueKey('folder-hidden')));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      for (final dot in ['.nofollow', '.resolve', '.vol']) {
        expect(find.byKey(ValueKey('folder-$dot')), findsOneWidget);
      }
      expect(find.text('☑ Show hidden folders'), findsOneWidget);
      expect(
        (await SharedPreferences.getInstance()).getBool(FolderPicker.hiddenKey),
        isTrue,
      );

      // Opened again: still shown. Switched off: gone, and remembered so.
      await _open(tester, start: '/', browser: _mac());
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(find.byKey(const ValueKey('folder-.vol')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('folder-hidden')));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(find.byKey(const ValueKey('folder-.vol')), findsNothing);
      expect(
        (await SharedPreferences.getInstance()).getBool(FolderPicker.hiddenKey),
        isFalse,
      );
    });
  });

  group('the list', () {
    testWidgets('scrolls to its last row inside the dialog, clear of the '
        'buttons', (tester) async {
      final many = {
        '/': [
          for (var i = 0; i < 60; i++)
            _dir('/', 'dir${i.toString().padLeft(2, '0')}'),
        ],
      };
      // A short window: the list must give way, not run under the buttons.
      await _open(tester, start: '/', browser: _Browser(many));
      tester.view.physicalSize = const Size(900, 420);
      await tester.pump();
      final last = find.byKey(const ValueKey('folder-dir59'));
      await tester.scrollUntilVisible(
        last,
        120,
        scrollable: find.descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pump();
      final use = tester.getRect(find.text('Use this folder'));
      final row = tester.getRect(last);
      expect(
        row.bottom,
        lessThanOrEqualTo(use.top),
        reason: 'above the buttons',
      );
      expect(row.top, greaterThan(0));
      final dialog = tester.getRect(find.byType(Dialog));
      expect(dialog.bottom, lessThanOrEqualTo(420));
      expect(tester.takeException(), isNull);
    });
  });
}
