import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/files/folder_archive.dart';
import 'package:sshbox/src/files/transfers.dart';
import 'package:sshbox/src/ui/termul/tui_dialog.dart';
import 'package:sshbox/src/ui/termul/tui_sheet.dart';
import 'package:sshbox/src/ui/settings_page.dart' show showDotfiles;
import 'package:sshbox/src/ui/toast.dart' show shownToasts;
import 'package:sshbox/src/ui/v2/files_mode.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

import 'fake_file_browser.dart';
import 'fake_file_picker.dart';
import 'tui_finders.dart';

const _root = '/home/me';

class _Browser extends FakeFileBrowser implements FolderArchiveCapable {
  final refused = <String>{};
  final archived = <String>[];
  FileBrowserException? failDelete;

  @override
  Future<List<RemoteEntry>> list(String path) async {
    if (refused.contains(path)) {
      throw const FileBrowserException('Permission denied.');
    }
    return super.list(path);
  }

  @override
  Future<void> delete(String path, {bool recursive = false}) async {
    final failure = failDelete;
    if (failure != null) throw failure;
    return super.delete(path, recursive: recursive);
  }

  @override
  Future<ArchiveTool?> findArchiveTool() async => tool;

  ArchiveTool? tool = const ArchiveTool(ArchiveKind.zip, '/usr/bin/zip');
  Completer<void>? compressing;

  @override
  Future<({String path, int size})> archiveFolder(
    String folder,
    ArchiveTool tool, {
    Future<void>? cancel,
  }) async {
    archived.add(folder);
    await compressing?.future;
    putBinary('/tmp/jeansh.zip', utf8.encode('zip'));
    return (path: '/tmp/jeansh.zip', size: 3);
  }

  @override
  Future<void> removeArchive(String archivePath) async {}
}

class _Fixture {
  _Fixture(this.browser, this.controller);

  final _Browser browser;
  final FilesModeController controller;
  var connected = true;
  final opened = <String>[];
  final removed = <String>[];
  final renamed = <(String, String)>[];
  final terminals = <String>[];
  final typed = <String>[];
  final html = <String>[];
}

Future<_Fixture> _pump(
  WidgetTester tester, {
  _Browser? browser,
  bool hooks = true,
  String? defaultProjectId,
  Size? phone,
}) async {
  if (phone != null) {
    tester.view.physicalSize = phone;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }
  final fake = browser ?? _Browser();
  late final _Fixture fixture;
  final controller = FilesModeController(
    host: FilesHost(
      name: 'dev-box',
      browser: () => fake,
      // git has nothing to say, the filter's walk finds two files and a
      // content search one line.
      run: (command) => Stream.fromIterable(
        command.contains('status --porcelain')
            ? []
            : command.contains('find . ')
            ? ['notes.txt', 'dev/main.dart', 'JEND']
            : ['./notes.txt:1:first line', 'JEND 1'],
      ),
      isConnected: () => fixture.connected,
      reconnect: () async {},
    ),
    projects: const [AgentProject(id: 'p', name: 'svc-auth', path: _root)],
    projectId: 'p',
    workspaceName: 'edot',
    defaultProjectId: defaultProjectId,
  );
  addTearDown(controller.dispose);
  addTearDown(transfers.clearFinished);
  fixture = _Fixture(fake, controller);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: phone?.width ?? 236,
            child: FilesMode(
              controller: controller,
              phone: phone != null,
              onOpenFile: (path, {line, highlight}) => fixture.opened.add(path),
              onOpenTerminal: hooks ? fixture.terminals.add : null,
              onTypePath: hooks ? fixture.typed.add : null,
              onOpenHtml: hooks ? fixture.html.add : null,
              onRemoved: hooks ? fixture.removed.add : null,
              onRenamed: hooks
                  ? (from, to) => fixture.renamed.add((from, to))
                  : null,
            ),
          ),
        ),
      ),
    ),
  );
  await _frames(tester);
  return fixture;
}

/// Long enough for a menu or a dialog to open and for the throttled transfer
/// notices; never settles, a progress bar running for as long as one hangs.
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _frames(tester);
}

Finder _rowNamed(String name) => find.widgetWithText(SidebarRow, name);

SidebarRow _row(WidgetTester tester, String name) =>
    tester.widget<SidebarRow>(_rowNamed(name));

Future<void> _menu(WidgetTester tester, String name) async {
  await tester.longPress(_rowNamed(name));
  await _frames(tester);
}

Future<void> _pick(WidgetTester tester, String name, String action) async {
  await _menu(tester, name);
  await _tap(tester, find.text(action));
}

/// The menu's lines, top to bottom.
List<String> _menuLines(WidgetTester tester) {
  final items = find.byWidgetPredicate((w) => w is PopupMenuItem);
  return [
    for (final element in items.evaluate())
      tester
          .widgetList<Text>(
            find.descendant(
              of: find.byElementPredicate((e) => e == element),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data!)
          .join(' '),
  ];
}

Finder get _field => find.byType(TextField).last;

Future<void> _name(WidgetTester tester, String name) async {
  await tester.enterText(_field, name);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await _frames(tester);
}

int get _fields => find.byType(TextField).evaluate().length;

/// The name field on show, beside the filter box.
bool get _naming => _fields == 2;

/// An empty spot of the tree, under its rows.
Offset _emptySpot(WidgetTester tester) =>
    tester.getBottomLeft(find.byType(FilesMode)) + const Offset(100, -20);

void main() {
  late List<String> copied;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    copied = [];
    shownToasts.clear();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
  });

  group('menus', () {
    testWidgets('a file has its own, its row lit while it is open', (
      tester,
    ) async {
      await _pump(tester);

      await _menu(tester, 'notes.txt');

      expect(_menuLines(tester), [
        'Open',
        'Download',
        'Type path in terminal',
        'Copy content',
        'Copy path',
        'Rename…',
        'Delete…',
      ]);
      expect(_row(tester, 'notes.txt').selected, isTrue);
      await tester.tapAt(const Offset(700, 500));
      await _frames(tester);
      expect(_row(tester, 'notes.txt').selected, isFalse);
    });

    testWidgets('a folder has its own', (tester) async {
      await _pump(tester);

      await _menu(tester, 'dev');

      expect(_menuLines(tester), [
        'New file…',
        'New folder…',
        'Upload here…',
        'Set as root',
        'Download as zip',
        'Open in terminal',
        'Type path in terminal',
        'Copy path',
        'Rename…',
        'Delete…',
      ]);
    });

    testWidgets('a right-click opens it on a desktop, with Download folder', (
      tester,
    ) async {
      await _pump(tester);

      await tester.tap(_rowNamed('dev'), buttons: kSecondaryButton);
      await _frames(tester);

      expect(find.text('Download folder'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a dead link offers neither Download nor Copy content', (
      tester,
    ) async {
      await _pump(tester);

      await _menu(tester, 'dangling');

      expect(find.text('Rename…'), findsOneWidget);
      expect(find.text('Download'), findsNothing);
      expect(find.text('Copy content'), findsNothing);
    });

    testWidgets('Open opens, Copy path and Copy content copy', (tester) async {
      final fixture = await _pump(tester);

      await _pick(tester, 'notes.txt', 'Open');
      expect(fixture.opened, ['$_root/notes.txt']);

      await _pick(tester, 'notes.txt', 'Copy path');
      expect(copied, ['$_root/notes.txt']);

      await _pick(tester, 'notes.txt', 'Copy content');
      expect(copied.last, 'first line\nsecond line\n');
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('empty space is the project folder', (tester) async {
      final fixture = await _pump(tester);

      await tester.longPressAt(_emptySpot(tester));
      await _frames(tester);
      expect(_menuLines(tester), [
        'New file…',
        'New folder…',
        'Upload here…',
        'Download as zip',
        'Open in terminal',
        'Type path in terminal',
        'Copy path',
      ]);
      await _tap(tester, find.text('Open in terminal'));
      expect(fixture.terminals, [_root]);

      await tester.tapAt(_emptySpot(tester), buttons: kSecondaryButton);
      await _frames(tester);
      await _tap(tester, find.text('New file…'));
      await _name(tester, 'top.go');
      expect(fixture.opened, ['$_root/top.go']);
    });

    testWidgets('a folder opens a terminal there', (tester) async {
      final fixture = await _pump(tester);

      await _pick(tester, 'dev', 'Open in terminal');

      expect(fixture.terminals, ['$_root/dev']);
    });

    testWidgets('an HTML file opens in a browser tab', (tester) async {
      final browser = _Browser()..putBinary('$_root/page.html', [60]);
      final fixture = await _pump(tester, browser: browser);

      await _pick(tester, 'page.html', 'Open in browser tab');

      expect(fixture.html, ['$_root/page.html']);
    });

    testWidgets('a picture has no content to copy', (tester) async {
      final browser = _Browser()..putBinary('$_root/cat.png', [1]);
      await _pump(tester, browser: browser);

      await _menu(tester, 'cat.png');

      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Copy content'), findsNothing);
    });

    testWidgets('without the shell\'s hooks there is no terminal or paste', (
      tester,
    ) async {
      await _pump(tester, hooks: false);

      await _menu(tester, 'dev');

      expect(find.text('Open in terminal'), findsNothing);
      expect(find.text('Type path in terminal'), findsNothing);
    });

    testWidgets('the project list says its workspace and the default', (
      tester,
    ) async {
      await _pump(tester, defaultProjectId: 'p');

      await _tap(tester, find.byKey(const ValueKey('files-root')));

      expect(find.text('PROJECTS IN EDOT'), findsOneWidget);
      expect(find.text('svc-auth · default'), findsOneWidget);
      expect(find.text('✓'), findsOneWidget);
    });

    testWidgets('Type path types the folder, the file or the project', (
      tester,
    ) async {
      final fixture = await _pump(tester);

      await tester.longPressAt(_emptySpot(tester));
      await _frames(tester);
      await _tap(tester, find.text('Type path in terminal'));
      await _pick(tester, 'dev', 'Type path in terminal');
      await _tap(tester, _rowNamed('dev'));
      await _pick(tester, 'main.dart', 'Type path in terminal');

      expect(fixture.typed, [_root, '$_root/dev', '$_root/dev/main.dart']);
    });
  });

  // An only project has no root row, and a tree taller than the panel no
  // empty space either: its folder's menu has to be in the head.
  group('a tree taller than the panel', () {
    _Browser tall() {
      final browser = _Browser();
      for (var i = 0; i < 60; i++) {
        browser.putBinary('$_root/file$i.txt', [1]);
      }
      return browser;
    }

    Future<void> head(WidgetTester tester, String label) async {
      await _tap(tester, find.byKey(const ValueKey('files-root')));
      await tester.ensureVisible(find.text(label));
      await _frames(tester);
      await _tap(tester, find.text(label));
    }

    testWidgets('has the project folder\'s actions in the head\'s menu', (
      tester,
    ) async {
      useFakePicker();
      final dialog = useFakeSaveDialog(null);
      final browser = tall();
      final fixture = await _pump(tester, browser: browser);

      await _tap(tester, find.byKey(const ValueKey('files-root')));
      for (final label in [
        'Download as zip',
        'Download folder',
        'Open in terminal',
        'Type path in terminal',
        'Copy path',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      await tester.tapAt(const Offset(700, 500));
      await _frames(tester);

      await head(tester, 'Open in terminal');
      await head(tester, 'Type path in terminal');
      await head(tester, 'Copy path');
      expect(fixture.terminals, [_root]);
      expect(fixture.typed, [_root]);
      expect(copied, [_root]);
      await head(tester, 'Download folder');
      expect(dialog.directoryAsked, 1);
      await head(tester, 'Download as zip');
      expect(browser.archived, [_root]);
      await tester.pump(const Duration(seconds: 6));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('has them in a phone\'s path sheet', (tester) async {
      useFakePicker();
      final browser = tall();
      final fixture = await _pump(
        tester,
        browser: browser,
        phone: const Size(390, 844),
      );
      Future<void> pick(String label) async {
        await _tap(tester, find.byKey(const ValueKey('files-path')));
        await _tap(tester, find.widgetWithText(TuiSheetOption, label));
      }

      await pick('Open in terminal');
      await pick('Type path in terminal');
      await pick('Copy path');
      await pick('Download as zip');

      expect(fixture.terminals, [_root]);
      expect(fixture.typed, [_root]);
      expect(copied, [_root]);
      expect(browser.archived, [_root]);
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('naming', () {
    testWidgets('New file makes it in the folder, opened, and opens it', (
      tester,
    ) async {
      final fixture = await _pump(tester);

      await _pick(tester, 'dev', 'New file…');
      expect(_naming, isTrue);
      expect(_rowNamed('main.dart'), findsOneWidget);
      await _name(tester, 'util.dart');

      expect(fixture.browser.contents['$_root/dev/util.dart'], '');
      expect(_naming, isFalse);
      expect(fixture.opened, ['$_root/dev/util.dart']);
      expect(_row(tester, 'util.dart').depth, 1);
    });

    testWidgets('something new shows the whole tree again', (tester) async {
      await _pump(tester);
      await tester.enterText(find.byType(TextField), 'nothing like it');
      await _frames(tester);

      await tester.longPressAt(_emptySpot(tester));
      await _frames(tester);
      await _tap(tester, find.text('New folder…'));

      expect(_naming, isTrue);
      expect(_rowNamed('notes.txt'), findsOneWidget);
    });

    testWidgets('New folder makes a folder', (tester) async {
      final fixture = await _pump(tester);

      await _pick(tester, 'dev', 'New folder…');
      await _name(tester, 'lib');

      expect(fixture.browser.madeDirectories, ['$_root/dev/lib']);
      expect(_rowNamed('lib'), findsOneWidget);
      expect(fixture.opened, isEmpty);
    });

    testWidgets('a name taken or with a slash stays under the field', (
      tester,
    ) async {
      final fixture = await _pump(tester);

      await _pick(tester, 'dev', 'New file…');
      await _name(tester, 'main.dart');
      expect(
        find.text('A file named main.dart already exists'),
        findsOneWidget,
      );
      expect(fixture.browser.contents['$_root/dev/main.dart'], isNot(''));

      await tester.enterText(_field, 'a/b');
      await _frames(tester);
      expect(find.textContaining('already exists'), findsNothing);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _frames(tester);
      expect(find.textContaining('cannot be'), findsOneWidget);
      expect(_naming, isTrue);
    });

    testWidgets('a folder in the way is said to be a folder', (tester) async {
      await _pump(tester);

      await _pick(tester, 'notes.txt', 'Rename…');
      await _name(tester, 'dev');

      expect(find.text('A folder named dev already exists'), findsOneWidget);
    });

    testWidgets('a host that refuses says why under the field', (tester) async {
      final fixture = await _pump(tester);
      fixture.browser.failWriteWith = const FileBrowserException('Read-only.');

      await _pick(tester, 'dev', 'New file…');
      await _name(tester, 'x');

      expect(find.text('Read-only.'), findsOneWidget);
    });

    testWidgets('Esc, a tap elsewhere and no change all cancel', (
      tester,
    ) async {
      final fixture = await _pump(tester);

      await _pick(tester, 'notes.txt', 'Rename…');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester);
      expect(_naming, isFalse);

      await _pick(tester, 'notes.txt', 'Rename…');
      await tester.tapAt(const Offset(700, 500));
      await _frames(tester);
      expect(_naming, isFalse);

      await _pick(tester, 'notes.txt', 'Rename…');
      await _name(tester, 'notes.txt');
      expect(_naming, isFalse);

      await _pick(tester, 'dev', 'New file…');
      await _name(tester, '  ');
      expect(_naming, isFalse);
      expect(fixture.browser.renames, isEmpty);
    });

    testWidgets('Rename starts from the old name and tells the shell', (
      tester,
    ) async {
      final fixture = await _pump(tester);

      await _pick(tester, 'notes.txt', 'Rename…');
      final controller = tester.widget<TextField>(_field).controller!;
      expect(controller.text, 'notes.txt');
      expect(controller.selection.textInside(controller.text), 'notes');
      expect(_rowNamed('notes.txt'), findsNothing);
      await _name(tester, 'todo.txt');

      expect(fixture.browser.renames, [
        ('$_root/notes.txt', '$_root/todo.txt'),
      ]);
      expect(fixture.renamed, fixture.browser.renames);
      expect(_rowNamed('todo.txt'), findsOneWidget);
    });

    testWidgets('a renamed folder stays open', (tester) async {
      await _pump(tester);

      await _tap(tester, _rowNamed('dev'));
      await _pick(tester, 'dev', 'Rename…');
      await _name(tester, 'src');

      expect(_row(tester, 'src').chevron, SidebarChevron.open);
      expect(_rowNamed('main.dart'), findsOneWidget);
    });

    testWidgets('it works on the filtered tree too', (tester) async {
      final fixture = await _pump(tester);
      await tester.enterText(find.byType(TextField), 'main');
      await _frames(tester);

      await _pick(tester, 'main.dart', 'Rename…');
      await _name(tester, 'app.dart');

      expect(fixture.browser.renames, [
        ('$_root/dev/main.dart', '$_root/dev/app.dart'),
      ]);
    });
  });

  group('delete', () {
    testWidgets('a file asks first, then goes and closes its tab', (
      tester,
    ) async {
      final fixture = await _pump(tester);

      await _pick(tester, 'notes.txt', 'Delete…');
      expect(find.text('Delete notes.txt?'), findsOneWidget);
      // The question is the title, with no second heading above it.
      expect(find.text('Delete file'), findsNothing);
      expect(
        find.text('This removes the file on dev-box. It cannot be undone.'),
        findsOneWidget,
      );
      await _tap(tester, findTuiButton('Cancel'));
      expect(fixture.browser.deleted, isEmpty);
      expect(fixture.removed, isEmpty);

      await _pick(tester, 'notes.txt', 'Delete…');
      await _tap(tester, findTuiButton('Delete'));

      expect(fixture.browser.deleted, ['$_root/notes.txt']);
      expect(fixture.browser.recursiveDeletes, isEmpty);
      expect(fixture.removed, ['$_root/notes.txt']);
      expect(_rowNamed('notes.txt'), findsNothing);
    });

    testWidgets('a folder goes with everything in it', (tester) async {
      final fixture = await _pump(tester);
      await _tap(tester, _rowNamed('dev'));
      await _tap(tester, _rowNamed('main.dart'));

      await _pick(tester, 'dev', 'Delete…');
      expect(
        find.text(
          'This removes the folder and everything in it on dev-box. It cannot '
          'be undone.',
        ),
        findsOneWidget,
      );
      await _tap(tester, findTuiButton('Delete'));

      expect(fixture.browser.recursiveDeletes, ['$_root/dev']);
      expect(_rowNamed('dev'), findsNothing);
      expect(_rowNamed('main.dart'), findsNothing);
      // Nothing gone is still pointed at.
      expect(fixture.controller.selected, isNull);
      expect(fixture.controller.focused, isNull);
    });

    testWidgets('a refusal is said and the row stays', (tester) async {
      final browser = _Browser()
        ..failDelete = const FileBrowserException('Permission denied.');
      final fixture = await _pump(tester, browser: browser);

      await _pick(tester, 'notes.txt', 'Delete…');
      await _tap(tester, findTuiButton('Delete'));

      expect(find.text('Permission denied.'), findsOneWidget);
      expect(_rowNamed('notes.txt'), findsOneWidget);
      expect(fixture.removed, isEmpty);
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('says it worked', () {
    testWidgets('a new file, a new folder and a rename are named', (
      tester,
    ) async {
      await _pump(tester);

      await _pick(tester, 'dev', 'New file…');
      await _name(tester, 'util.dart');
      await _pick(tester, 'dev', 'New folder…');
      await _name(tester, 'lib');
      await _pick(tester, 'notes.txt', 'Rename…');
      await _name(tester, 'todo.txt');

      expect(shownToasts, [
        'Created util.dart',
        'Created lib',
        'Renamed to todo.txt',
      ]);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a name refused or left as it was says nothing', (
      tester,
    ) async {
      final fixture = await _pump(tester);

      await _pick(tester, 'notes.txt', 'Rename…');
      await _name(tester, 'notes.txt');
      await _pick(tester, 'notes.txt', 'Rename…');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester);
      fixture.browser.failWriteWith = const FileBrowserException('Read-only.');
      await _pick(tester, 'dev', 'New file…');
      await _name(tester, 'x');

      expect(shownToasts, isEmpty);
    });

    testWidgets('a delete says Deleted', (tester) async {
      await _pump(tester);

      await _pick(tester, 'notes.txt', 'Delete…');
      await _tap(tester, findTuiButton('Delete'));

      expect(shownToasts, ['Deleted notes.txt']);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a cancelled delete says nothing', (tester) async {
      await _pump(tester);

      await _pick(tester, 'notes.txt', 'Delete…');
      await _tap(tester, findTuiButton('Cancel'));

      expect(shownToasts, isEmpty);
    });

    testWidgets('an upload says Uploaded', (tester) async {
      useFakePicker().next = [PhoneFile('report.csv')];
      final browser = _Browser()..hold = Completer();
      await _pump(tester, browser: browser);

      await _pick(tester, 'dev', 'Upload here…');
      expect(shownToasts, isEmpty);
      browser.hold!.complete();
      await _frames(tester);

      expect(shownToasts, ['Uploaded report.csv to $_root/dev']);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('several uploads are counted, once', (tester) async {
      useFakePicker().next = [
        PhoneFile('a.bin'),
        PhoneFile('b.bin'),
        PhoneFile('c.bin'),
      ];
      await _pump(tester);

      await _pick(tester, 'dev', 'Upload here…');

      expect(shownToasts, ['Uploaded 3 files to $_root/dev']);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a failed upload says so once a retry lands it', (
      tester,
    ) async {
      useFakePicker().next = [PhoneFile('a.bin')];
      final browser = _Browser()
        ..failWriteWith = const FileBrowserException('No space left.');
      await _pump(tester, browser: browser);

      await _pick(tester, 'dev', 'Upload here…');
      expect(shownToasts, isEmpty);

      browser.failWriteWith = null;
      await _tap(tester, findTuiButton('Retry'));

      expect(shownToasts, ['Uploaded a.bin to $_root/dev']);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('into a folded tree opens it again', (tester) async {
      useFakePicker().next = [PhoneFile('a.bin')];
      final browser = _Browser()..hold = Completer();
      final fixture = await _pump(tester, browser: browser);
      await _tap(tester, find.bySemanticsLabel('Fold svc-auth'));
      expect(_rowNamed('notes.txt'), findsNothing);

      await _tap(tester, find.byTooltip('Tree actions'));
      await _tap(tester, find.text('Upload here…'));

      expect(fixture.controller.treeShut, isFalse);
      expect(find.byTooltip('Cancel transfer'), findsOneWidget);
      await _tap(tester, find.byTooltip('Cancel transfer'));
    });

    testWidgets('an upload stopped with ✕ says nothing', (tester) async {
      useFakePicker().next = [PhoneFile('a.bin')];
      final browser = _Browser()..hold = Completer();
      await _pump(tester, browser: browser);

      await _pick(tester, 'dev', 'Upload here…');
      await _tap(tester, find.byTooltip('Cancel transfer'));

      expect(shownToasts, isEmpty);
    });
  });

  group('download', () {
    testWidgets('has a row while it runs, and ✕ stops it', (tester) async {
      useFakePicker();
      final browser = _Browser()..hold = Completer();
      await _pump(tester, browser: browser);

      await _pick(tester, 'notes.txt', 'Download');
      expect(find.text('Downloading · 47%'), findsOneWidget);
      expect(find.byType(SidebarRow), findsNWidgets(5));

      await _tap(tester, find.byTooltip('Cancel transfer'));

      expect(find.textContaining('Downloading'), findsNothing);
      expect(find.byType(SidebarRow), findsNWidgets(4));
      expect(transfers.items.first.state, TransferState.cancelled);
    });

    testWidgets('the row goes once it is saved', (tester) async {
      final picker = useFakePicker();
      await _pump(tester);

      await _pick(tester, 'notes.txt', 'Download');

      expect(picker.saved?.name, 'notes.txt');
      expect(find.byType(SidebarRow), findsNWidgets(4));
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a lost connection leaves a red row that retries', (
      tester,
    ) async {
      final picker = useFakePicker();
      final browser = _Browser()
        ..failReadWith = const FileBrowserException(
          'The connection to the host was lost.',
          fault: FileBrowserFault.disconnected,
        );
      final fixture = await _pump(tester, browser: browser);
      fixture.connected = false;

      await _pick(tester, 'notes.txt', 'Download');

      expect(find.text('Download failed · connection lost'), findsOneWidget);
      expect(fixture.controller.hostDropped.value, isTrue);

      browser.failReadWith = null;
      fixture.connected = true;
      await _tap(tester, findTuiButton('Retry'));

      expect(picker.saved?.name, 'notes.txt');
      expect(find.textContaining('Download failed'), findsNothing);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a refusal is said in its row, which ✕ removes', (
      tester,
    ) async {
      useFakePicker();
      final browser = _Browser()
        ..failReadWith = const FileBrowserException('Permission denied.');
      await _pump(tester, browser: browser);

      await _pick(tester, 'notes.txt', 'Download');
      expect(find.text('Download failed · Permission denied.'), findsOneWidget);
      await _tap(tester, find.byTooltip('Remove'));

      expect(find.textContaining('Download failed'), findsNothing);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('stopped from Transfers, it offers Retry', (tester) async {
      useFakePicker();
      final browser = _Browser()..hold = Completer();
      await _pump(tester, browser: browser);
      await _pick(tester, 'notes.txt', 'Download');

      transfers.cancel(transfers.items.first);
      await _frames(tester);

      expect(find.text('Download cancelled'), findsOneWidget);
      expect(findTuiButton('Retry'), findsOneWidget);
    });

    testWidgets('the only project\'s own folder has its row at the top of the '
        'tree', (tester) async {
      useFakePicker();
      final browser = _Browser()..hold = Completer();
      await _pump(tester, browser: browser);

      await tester.longPressAt(_emptySpot(tester));
      await _frames(tester);
      await _tap(tester, find.text('Download as zip'));

      expect(find.byTooltip('Cancel transfer'), findsOneWidget);
      expect(
        tester.getTopLeft(find.byTooltip('Cancel transfer')).dy,
        lessThan(tester.getTopLeft(_rowNamed('dev')).dy),
      );
      await _tap(tester, find.byTooltip('Cancel transfer'));
    });

    testWidgets('one asked for from a content search shows its row in the '
        'tree', (tester) async {
      useFakePicker();
      final browser = _Browser()..hold = Completer();
      final fixture = await _pump(tester, browser: browser);
      await _tap(tester, find.text('Content'));

      await _tap(tester, find.byKey(const ValueKey('files-root')));
      await _tap(tester, find.text('Download as zip'));

      expect(fixture.controller.mode, FilesSearchMode.name);
      expect(find.byTooltip('Cancel transfer'), findsOneWidget);
      await _tap(tester, find.byTooltip('Cancel transfer'));
    });

    testWidgets('a save dialog dismissed leaves nothing', (tester) async {
      useFakePicker().save = false;
      await _pump(tester);

      await _pick(tester, 'notes.txt', 'Download');

      expect(find.byType(SidebarRow), findsNWidgets(4));
    });

    testWidgets('a zip says it is compressing first', (tester) async {
      useFakePicker();
      final browser = _Browser()..compressing = Completer();
      await _pump(tester, browser: browser);

      await _pick(tester, 'dev', 'Download as zip');
      expect(find.text('Compressing with zip…'), findsOneWidget);

      browser.compressing!.complete();
      await _frames(tester);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a folder comes down as a zip', (tester) async {
      final picker = useFakePicker();
      final browser = _Browser();
      await _pump(tester, browser: browser);

      await _pick(tester, 'dev', 'Download as zip');

      expect(browser.archived, ['$_root/dev']);
      expect(picker.saved?.name, 'dev.zip');
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('with no zip tool, a desktop offers the plain folder', (
      tester,
    ) async {
      final browser = _Browser()..tool = null;
      final dialog = useFakeSaveDialog(null);
      await _pump(tester, browser: browser);

      await tester.tap(_rowNamed('dev'), buttons: kSecondaryButton);
      await _frames(tester);
      await _tap(tester, find.text('Download as zip'));
      await _tap(tester, findTuiButton('Plain download'));

      expect(dialog.directoryAsked, 1);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('Download folder asks where to put it', (tester) async {
      final dialog = useFakeSaveDialog(null);
      await _pump(tester);

      await tester.tap(_rowNamed('dev'), buttons: kSecondaryButton);
      await _frames(tester);
      await _tap(tester, find.text('Download folder'));

      expect(dialog.directoryAsked, 1);
      expect(find.byType(SidebarRow), findsNWidgets(4));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  });

  group('upload', () {
    testWidgets('has a row in the folder, then the file', (tester) async {
      useFakePicker().next = [PhoneFile('report.csv')];
      final browser = _Browser()..hold = Completer();
      await _pump(tester, browser: browser);

      await _pick(tester, 'dev', 'Upload here…');
      expect(find.text('Uploading · 0%'), findsOneWidget);
      expect(_row(tester, 'report.csv').depth, 1);

      browser.hold!.complete();
      await _frames(tester);

      expect(browser.uploads, [
        (
          from: '/phone/report.csv',
          to: '$_root/dev/report.csv',
          replace: false,
        ),
      ]);
      expect(find.textContaining('Uploading'), findsNothing);
      expect(_rowNamed('report.csv'), findsOneWidget);
    });

    testWidgets('its row shows whatever the filter was', (tester) async {
      useFakePicker().next = [PhoneFile('a.bin')];
      final browser = _Browser()..hold = Completer();
      final fixture = await _pump(tester, browser: browser);
      await tester.enterText(find.byType(TextField), 'nothing like it');
      await _frames(tester);

      await tester.longPressAt(_emptySpot(tester));
      await _frames(tester);
      await _tap(tester, find.text('Upload here…'));

      expect(fixture.controller.nameText.text, isEmpty);
      expect(_rowNamed('a.bin'), findsOneWidget);
      browser.hold!.complete();
      await _frames(tester);
    });

    testWidgets('a taken name asks: cancel, keep both or replace', (
      tester,
    ) async {
      useFakePicker().next = [PhoneFile('notes.txt')];
      final browser = _Browser();
      await _pump(tester, browser: browser);
      Future<void> answer(String button) async {
        await tester.longPressAt(_emptySpot(tester));
        await _frames(tester);
        await _tap(tester, find.text('Upload here…'));
        expect(find.text('notes.txt already exists'), findsOneWidget);
        await _tap(tester, findTuiButton(button));
      }

      await answer('Cancel');
      expect(browser.uploads, isEmpty);
      await answer('Keep both');
      expect(browser.uploads.single.to, '$_root/notes (1).txt');
      await answer('Replace');
      expect(browser.uploads.last, (
        from: '/phone/notes.txt',
        to: '$_root/notes.txt',
        replace: true,
      ));
    });

    testWidgets('a failure keeps a red row that retries', (tester) async {
      useFakePicker().next = [PhoneFile('a.bin')];
      final browser = _Browser()
        ..failWriteWith = const FileBrowserException('No space left.');
      await _pump(tester, browser: browser);

      await _pick(tester, 'dev', 'Upload here…');
      expect(find.text('Upload failed · No space left.'), findsOneWidget);

      browser.failWriteWith = null;
      await _tap(tester, findTuiButton('Retry'));

      expect(browser.uploads.single.to, '$_root/dev/a.bin');
      expect(find.textContaining('Upload failed'), findsNothing);
    });

    testWidgets('a file not on the device is skipped, and said', (
      tester,
    ) async {
      useFakePicker().next = [PhoneFile('cloud.txt', local: false)];
      final browser = _Browser();
      await _pump(tester, browser: browser);

      await _pick(tester, 'dev', 'Upload here…');

      expect(
        find.text('cloud.txt is not on this device, so it was skipped'),
        findsOneWidget,
      );
      expect(browser.uploads, isEmpty);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('⋮\'s Upload here uploads into the folder shown', (
      tester,
    ) async {
      useFakePicker().next = [PhoneFile('a.bin')];
      final browser = _Browser();
      final fixture = await _pump(tester, browser: browser);
      await fixture.controller.setRoot('$_root/dev');
      await _frames(tester);

      await _tap(tester, find.byTooltip('Tree actions'));
      await _tap(tester, find.text('Upload here…'));

      expect(browser.uploads.single.to, '$_root/dev/a.bin');
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('nothing picked, nothing done', (tester) async {
      useFakePicker();
      final browser = _Browser();
      await _pump(tester, browser: browser);

      await _pick(tester, 'dev', 'Upload here…');

      expect(browser.uploads, isEmpty);
    });

    testWidgets('a folder that cannot be read says why', (tester) async {
      useFakePicker().next = [PhoneFile('a.bin')];
      final browser = _Browser();
      await _pump(tester, browser: browser);
      browser.refused.add('$_root/dev');

      await _pick(tester, 'dev', 'Upload here…');

      expect(find.text('Permission denied.'), findsOneWidget);
      expect(browser.uploads, isEmpty);
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('on a phone', () {
    const screen = Size(390, 844);

    double height(WidgetTester tester, Finder finder) =>
        tester.getSize(finder).height;

    Finder option(String label) => find.widgetWithText(TuiSheetOption, label);

    List<String> options(WidgetTester tester) => [
      for (final o in tester.widgetList<TuiSheetOption>(
        find.byType(TuiSheetOption),
      ))
        o.label,
    ];

    Future<void> dismiss(WidgetTester tester) async {
      await tester.tapAt(const Offset(10, 10));
      await _frames(tester);
      expect(find.byType(TuiSheetOption), findsNothing);
    }

    Future<void> treeActions(WidgetTester tester) =>
        _tap(tester, find.byTooltip('Tree actions'));

    testWidgets('⋮ opens the tree\'s actions, titled with the project', (
      tester,
    ) async {
      final browser = _Browser()..putBinary('$_root/page.html', [60]);
      final fixture = await _pump(tester, browser: browser, phone: screen);

      await treeActions(tester);
      expect(options(tester), [
        'New file…',
        'New folder…',
        'Upload here…',
        'Refresh',
        'Collapse all',
        'Show hidden files',
      ]);
      // The project's name heads the sheet, over the line.
      expect(find.text('svc-auth'), findsNWidgets(2));
      await dismiss(tester);

      await _tap(tester, _rowNamed('page.html'));
      await treeActions(tester);
      await _tap(tester, option('Open in browser tab'));
      expect(fixture.html, ['$_root/page.html']);
    });

    testWidgets('⋮ refreshes, collapses, and ticks the hidden files', (
      tester,
    ) async {
      addTearDown(() => showDotfiles.value = false);
      final browser = _Browser();
      await _pump(tester, browser: browser, phone: screen);
      await _tap(tester, _rowNamed('dev'));
      browser.putBinary('$_root/late.txt', [1]);
      expect(_rowNamed('late.txt'), findsNothing);

      await treeActions(tester);
      await _tap(tester, option('Refresh'));
      expect(_rowNamed('late.txt'), findsOneWidget);
      expect(_rowNamed('main.dart'), findsOneWidget);

      await treeActions(tester);
      await _tap(tester, option('Collapse all'));
      expect(_rowNamed('main.dart'), findsNothing);

      await treeActions(tester);
      expect(find.text('✓'), findsNothing);
      await _tap(tester, option('Show hidden files'));
      expect(showDotfiles.value, isTrue);

      await treeActions(tester);
      expect(
        find.descendant(
          of: option('Show hidden files'),
          matching: find.text('✓'),
        ),
        findsOneWidget,
      );
      await _tap(tester, option('Show hidden files'));
      expect(showDotfiles.value, isFalse);
    });

    testWidgets('⋮ makes a file in the folder shown', (tester) async {
      final fixture = await _pump(tester, phone: screen);

      await treeActions(tester);
      await _tap(tester, option('New file…'));
      await _name(tester, 'top.go');

      expect(fixture.opened, ['$_root/top.go']);
    });

    testWidgets('the path opens what acts on the folder, titled with it', (
      tester,
    ) async {
      final fixture = await _pump(tester, phone: screen);

      await _tap(tester, find.byKey(const ValueKey('files-path')));
      expect(options(tester).last, 'Search file contents…');
      expect(
        find.text(fixture.controller.said(_root)),
        findsAtLeastNWidgets(1),
      );
      await _tap(tester, option('Search file contents…'));

      expect(fixture.controller.mode, FilesSearchMode.content);
    });

    testWidgets(
      'a long press on a folder has its menu, with Download folder in a narrow '
      'desktop window',
      (tester) async {
        final dialog = useFakeSaveDialog(null);
        await _pump(tester, phone: screen);

        await _menu(tester, 'dev');

        expect(options(tester), [
          'New file…',
          'New folder…',
          'Upload here…',
          'Set as root',
          'Download as zip',
          'Download folder',
          'Open in terminal',
          'Type path in terminal',
          'Copy path',
          'Rename…',
          'Delete…',
        ]);
        expect(find.text('dev'), findsNWidgets(2));
        expect(
          tester.widget<TuiSheetOption>(option('Delete…')).destructive,
          isTrue,
        );
        await _tap(tester, option('Download folder'));
        expect(dialog.directoryAsked, 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets("a folder's menu offers Download on a narrow desktop window", (
      tester,
    ) async {
      await _pump(tester, phone: screen);

      await tester.tap(_rowNamed('dev'), buttons: kSecondaryButton);
      await _frames(tester);

      expect(option('Download as zip'), findsOneWidget);
      expect(option('Download folder'), findsOneWidget);
    }, variant: TargetPlatformVariant.desktop());

    // There is no folder on a phone to put one in.
    testWidgets('a phone has no Download folder', (tester) async {
      await _pump(tester, phone: screen);

      await _menu(tester, 'dev');

      expect(option('Download as zip'), findsOneWidget);
      expect(option('Download folder'), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('rows and buttons are sized for a finger', (tester) async {
      await _pump(tester, phone: screen);

      expect(height(tester, _rowNamed('notes.txt')), 44);
      expect(
        tester.getSize(find.byTooltip('Tree actions')),
        const Size(44, 44),
      );
      // No tree toolbar on a phone.
      expect(find.byTooltip('Refresh'), findsNothing);
      expect(find.byTooltip('New file'), findsNothing);
      expect(height(tester, find.byKey(const ValueKey('files-path'))), 44);
      expect(tester.takeException(), isNull);
      expect(
        height(tester, find.byKey(const ValueKey('files-picker'))),
        greaterThanOrEqualTo(44),
      );
    });

    testWidgets('a long press opens a sheet of the desktop\'s menu', (
      tester,
    ) async {
      await _pump(tester, phone: screen);

      await _menu(tester, 'notes.txt');

      expect(find.byType(PopupMenuItem<VoidCallback>), findsNothing);
      expect(
        tester
            .widgetList<TuiSheetOption>(find.byType(TuiSheetOption))
            .map((o) => o.label),
        [
          'Open',
          'Download',
          'Type path in terminal',
          'Copy content',
          'Copy path',
          'Rename…',
          'Delete…',
        ],
      );
      // Full width, from the bottom, as tall as its rows.
      expect(tester.getSize(option('Open')), const Size(390, 42));
      expect(tester.getBottomLeft(option('Delete…')).dy, closeTo(844 - 8, 1));
      await _tap(tester, option('Copy path'));
      expect(copied, ['$_root/notes.txt']);
      expect(find.byType(TuiSheetOption), findsNothing);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('its rows stay clear of the system bar', (tester) async {
      tester.view.padding = const FakeViewPadding(bottom: 40);
      await _pump(tester, phone: screen);

      await _menu(tester, 'notes.txt');

      expect(
        tester.getBottomLeft(option('Delete…')).dy,
        lessThanOrEqualTo(844 - 40),
      );
    });

    testWidgets('a long menu on a short screen scrolls', (tester) async {
      await _pump(tester, phone: const Size(700, 320));

      await _menu(tester, 'dev');

      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        option('Download as zip'),
        100,
        scrollable: find.byType(Scrollable).last,
      );
      expect(option('Download as zip'), findsOneWidget);
    });

    testWidgets('empty space opens the project folder\'s sheet', (
      tester,
    ) async {
      final fixture = await _pump(tester, phone: screen);

      await tester.longPressAt(_emptySpot(tester));
      await _frames(tester);
      await _tap(tester, option('Open in terminal'));

      expect(fixture.terminals, [_root]);
    });

    testWidgets('the name field keeps through a scroll, and ✕ cancels it', (
      tester,
    ) async {
      final fixture = await _pump(tester, phone: screen);
      await _menu(tester, 'dev');
      await _tap(tester, option('New file…'));
      expect(_naming, isTrue);
      expect(tester.widget<TextField>(_field).focusNode!.hasFocus, isTrue);

      await tester.dragFrom(_emptySpot(tester), const Offset(0, -80));
      await _frames(tester);
      expect(_naming, isTrue);

      await _tap(tester, find.byTooltip('Cancel'));
      expect(_naming, isFalse);
      expect(fixture.opened, isEmpty);
    });

    testWidgets('a row renamed at the bottom stays above the keyboard', (
      tester,
    ) async {
      final browser = _Browser();
      for (var i = 0; i < 20; i++) {
        browser.putBinary('$_root/file$i.txt', [1]);
      }
      await _pump(tester, browser: browser, phone: screen);
      // The lowest row the screen has whole.
      final name = [
        for (var i = 19; i >= 0; i--)
          if (_rowNamed('file$i.txt').evaluate().isNotEmpty &&
              tester.getBottomLeft(_rowNamed('file$i.txt')).dy <= 844)
            'file$i.txt',
      ].first;
      await _menu(tester, name);
      await _tap(tester, option('Rename…'));

      tester.view.viewInsets = const FakeViewPadding(bottom: 340);
      await _frames(tester);

      expect(tester.getBottomLeft(_field).dy, lessThanOrEqualTo(844 - 340));
    });

    testWidgets('delete asks in a sheet', (tester) async {
      final fixture = await _pump(tester, phone: screen);
      Future<void> ask() async {
        await _menu(tester, 'notes.txt');
        await _tap(tester, option('Delete…'));
        expect(find.byType(TuiSheet), findsOneWidget);
        expect(find.byType(TuiDialog), findsNothing);
        expect(find.text('Delete notes.txt?'), findsOneWidget);
      }

      await ask();
      await _tap(tester, findTuiButton('Cancel'));
      await ask();
      await tester.tapAt(const Offset(10, 10));
      await _frames(tester);
      expect(fixture.browser.deleted, isEmpty);

      await ask();
      await _tap(tester, findTuiButton('Delete'));
      expect(fixture.browser.deleted, ['$_root/notes.txt']);
      expect(fixture.removed, ['$_root/notes.txt']);
    });

    testWidgets('a taken name asks in a sheet', (tester) async {
      useFakePicker().next = [PhoneFile('notes.txt')];
      final browser = _Browser();
      await _pump(tester, browser: browser, phone: screen);

      for (final button in ['Cancel', 'Keep both', 'Replace']) {
        await tester.longPressAt(_emptySpot(tester));
        await _frames(tester);
        await _tap(tester, option('Upload here…'));
        expect(find.byType(TuiSheet), findsOneWidget);
        expect(find.byType(TuiDialog), findsNothing);
        await _tap(tester, findTuiButton(button));
      }

      expect(browser.uploads.map((u) => (u.to, u.replace)), [
        ('$_root/notes (1).txt', false),
        ('$_root/notes.txt', true),
      ]);
    });

    testWidgets('no zip tool is said in a sheet', (tester) async {
      final browser = _Browser()..tool = null;
      await _pump(tester, browser: browser, phone: screen);

      await _menu(tester, 'dev');
      await _tap(tester, option('Download as zip'));

      expect(find.byType(TuiDialog), findsNothing);
      expect(find.text('No zip tool on dev-box'), findsOneWidget);
      await _tap(tester, findTuiButton('OK'));
      expect(find.byType(TuiSheet), findsNothing);
    });

    testWidgets('the project switcher is a sheet', (tester) async {
      await _pump(tester, phone: screen, defaultProjectId: 'p');

      await _tap(tester, find.byKey(const ValueKey('files-picker')));

      expect(find.text('PROJECTS IN EDOT'), findsOneWidget);
      expect(
        tester.widget<TuiSheetOption>(option('svc-auth · default')).selected,
        isTrue,
      );
      await _tap(tester, option('svc-auth · default'));
      expect(find.byType(TuiSheetOption), findsNothing);
    });

    testWidgets('a transfer\'s ✕ and Retry are sized for a finger', (
      tester,
    ) async {
      final picker = useFakePicker();
      final browser = _Browser()..hold = Completer();
      await _pump(tester, browser: browser, phone: screen);
      await _menu(tester, 'notes.txt');
      await _tap(tester, option('Download'));
      expect(
        tester.getSize(find.byTooltip('Cancel transfer')),
        const Size(44, 44),
      );

      transfers.cancel(transfers.items.first);
      await _frames(tester);
      expect(height(tester, findTuiButton('Retry')), greaterThanOrEqualTo(44));

      browser.hold = null;
      await _tap(tester, findTuiButton('Retry'));
      expect(picker.saved?.name, 'notes.txt');
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('the failure card\'s Retry is too', (tester) async {
      final browser = _Browser()..refused.add(_root);
      await _pump(tester, browser: browser, phone: screen);

      expect(height(tester, findTuiButton('Retry')), greaterThanOrEqualTo(44));
    });

    testWidgets('content search names no keys, its rows tall', (tester) async {
      await _pump(tester, phone: screen);

      await _tap(tester, find.text('Content'));
      expect(find.textContaining('focuses this field'), findsNothing);
      expect(find.textContaining('Search runs across'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'first');
      await tester.pump(FilesModeController.debounce);
      await _frames(tester);
      // The group's heading, not the head's row, which names the project too.
      final group = find.byWidgetPredicate(
        (w) => w is SidebarRow && w.label == 'svc-auth',
      );
      expect(height(tester, group), 44);
      expect(height(tester, _rowNamed('notes.txt')), greaterThanOrEqualTo(44));
    });
  });
}
