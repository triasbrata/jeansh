import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/files/transfers.dart';
import 'package:sshbox/src/telemetry/app_log.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_chrome.dart'
    show TuiDivider, TuiSectionLabel;
import 'package:sshbox/src/ui/termul/tui_on_colour.dart';
import 'package:sshbox/src/ui/termul/tui_tooltip.dart' show TuiIconButton;
import 'package:sshbox/src/ui/settings_page.dart' show showDotfiles;
import 'package:sshbox/src/ui/tui.dart' show jeanshTheme, tuiContrast;
import 'package:sshbox/src/ui/v2/agent_tab.dart';
import 'package:sshbox/src/ui/v2/files_mode.dart';
import 'package:sshbox/src/ui/v2/files_rows.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

import 'fake_file_browser.dart';

const _auth = '/home/me/edot/svc-auth';
const _order = '/home/me/edot/svc-order';
const _web = '/home/me/edot/web-admin';
const _infra = '/srv/infra';

/// Three projects whose folders lie in different places.
const _apart = [
  AgentProject(id: 'svc-auth', name: 'svc-auth', path: '~/edot/svc-auth'),
  AgentProject(id: 'svc-order', name: 'svc-order', path: _order),
  AgentProject(id: 'infra', name: 'infra', path: _infra),
];

const _projects = [
  AgentProject(id: 'svc-auth', name: 'svc-auth', path: '~/edot/svc-auth'),
  AgentProject(id: 'svc-order', name: 'svc-order', path: _order),
  AgentProject(id: 'web-admin', name: 'web-admin', path: _web),
];

RemoteEntry _dir(String path) => RemoteEntry(
  name: RemotePath.basename(path),
  path: path,
  kind: RemoteEntryKind.directory,
);

RemoteEntry _file(String path, [RemoteEntryKind kind = RemoteEntryKind.file]) =>
    RemoteEntry(name: RemotePath.basename(path), path: path, kind: kind);

class _Browser extends FakeFileBrowser {
  String home = '/home/me';

  final dirs = <String, List<RemoteEntry>>{
    _auth: [
      _dir('$_auth/internal'),
      _dir('$_auth/tmp'),
      _file('$_auth/.env'),
      _file('$_auth/gateway.go'),
      _file('$_auth/dangling', RemoteEntryKind.symlink),
      _file('$_auth/socket', RemoteEntryKind.other),
    ],
    '$_auth/internal': [_file('$_auth/internal/limiter.go')],
    '$_auth/tmp': [],
    _order: [_file('$_order/middleware.go')],
    _web: [],
    _infra: [_file('$_infra/main.tf')],
  };

  /// Folders [list] refuses.
  final refused = <String>{};

  /// Set where the connection is gone and there is no browser to hand out.
  var away = false;

  /// Folders whose listing waits for this.
  final held = <String, Completer<void>>{};

  final listed = <String>[];

  @override
  Future<String> resolveHome() async => home;

  @override
  Future<FileStamp> writeText(
    String path,
    String content, {
    FileStamp? expected,
  }) async {
    dirs[RemotePath.parent(path)]?.add(_file(path));
    return super.writeText(path, content, expected: expected);
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    listed.add(path);
    await held[path]?.future;
    if (refused.contains(path)) {
      throw const FileBrowserException('Permission denied.');
    }
    return List.of(dirs[path] ?? const []);
  }
}

/// The host: its commands answered by [files], [status] and [matches].
class _Host {
  final browser = _Browser();
  var connected = true;
  var reconnects = 0;

  /// Each command asked, as sent.
  final commands = <String>[];

  /// Set to hold every search back until a test feeds it.
  var holdSearches = false;
  final held = <StreamController<String>>[];
  var cancelled = 0;

  List<String>? files = [
    'internal/limiter.go',
    'internal/limiter_test.go',
    '.cache/lim',
    'gateway.go',
    'JEND',
  ];

  var status = <String>[
    '1 .M N... 100644 100644 100644 a b internal/limiter.go',
    '? gateway.go',
  ];

  /// What the other projects' walks find.
  final otherFiles = <String, List<String>>{};

  /// What git says of a folder other than [status].
  final statusOf = <String, List<String>>{};

  Map<String, List<String>> matches = {
    _auth: [
      './internal/limiter.go:40:func (l *Limiter) rateLimit(c string)',
      './internal/limiter_test.go:23:err := l.RateLimit(c)',
      'JEND 2',
    ],
    _order: ['./middleware.go:17:limiter.rateLimit(client)', 'JEND 1'],
    _web: ['JEND 0'],
  };

  Stream<String> run(String command) {
    commands.add(command);
    if (command.contains('status --porcelain')) {
      final own = statusOf.entries
          .where((e) => command.contains("sh '${e.key}'"))
          .firstOrNull;
      return Stream.fromIterable(own?.value ?? status);
    }
    if (command.contains('find . ')) {
      final answer = files;
      if (answer == null) return Stream.error(StateError('gone'));
      final elsewhere = [
        _order,
        _web,
        _infra,
      ].any((f) => command.contains("sh '$f'"));
      return Stream.fromIterable(
        elsewhere
            ? otherFiles.entries
                      .where((e) => command.contains("sh '${e.key}'"))
                      .firstOrNull
                      ?.value ??
                  ['JEND']
            : answer,
      );
    }
    if (holdSearches) {
      final stream = StreamController<String>(onCancel: () => cancelled++);
      held.add(stream);
      return stream.stream;
    }
    final folder = matches.keys.firstWhere(
      (folder) => command.contains("sh '$folder' "),
    );
    return Stream.fromIterable(matches[folder]!);
  }

  FilesHost asFilesHost({bool sh = true}) => FilesHost(
    name: 'dev-box',
    browser: () => browser.away
        ? throw const FileBrowserException('Not connected.')
        : browser,
    run: sh ? run : null,
    isConnected: () => connected,
    reconnect: () async {
      reconnects++;
      connected = true;
    },
  );
}

typedef _Opened = ({String path, int? line, String? highlight});

class _Fixture {
  _Fixture(this.host, this.controller);

  final _Host host;
  final FilesModeController controller;
  final opened = <_Opened>[];
  final picked = <String>[];

  // What the shell of the app may be asked for; left out until a test sets it.
  Future<void> Function(String root)? saveRoot;
  void Function(String path)? openHtml;
  var phone = false;
  var width = 236.0;
  var height = 600.0;
  Widget? below;
}

Future<_Fixture> _pump(
  WidgetTester tester, {
  _Host? host,
  bool sh = true,
  String? activePath,
  List<AgentProject> projects = _projects,
  Color? Function(String project)? colourOf,
}) async {
  final fake = host ?? _Host();
  final controller = FilesModeController(
    host: fake.asFilesHost(sh: sh),
    projects: projects,
    projectId: 'svc-auth',
    workspaceName: 'edot',
  );
  addTearDown(controller.dispose);
  final fixture = _Fixture(fake, controller);
  await _show(tester, fixture, activePath: activePath, colourOf: colourOf);
  return fixture;
}

Future<void> _show(
  WidgetTester tester,
  _Fixture fixture, {
  String? activePath,
  Color? Function(String project)? colourOf,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: fixture.width,
            height: fixture.height,
            child: FilesMode(
              controller: fixture.controller,
              below: fixture.below,
              colourOf: colourOf,
              onSaveRoot: fixture.saveRoot,
              onOpenHtml: fixture.openHtml,
              phone: fixture.phone,
              activePath: activePath,
              onOpenFile: (path, {line, highlight}) => fixture.opened.add((
                path: path,
                line: line,
                highlight: highlight,
              )),
              onSelectProject: fixture.picked.add,
            ),
          ),
        ),
      ),
    ),
  );
  await _frames(tester);
}

/// Lets reads finish; never settles, a spinner turning for as long as one
/// hangs.
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _frames(tester);
}

Finder _rowNamed(String name) => find.widgetWithText(SidebarRow, name);

SidebarRow _row(WidgetTester tester, String name) =>
    tester.widget<SidebarRow>(_rowNamed(name));

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await _frames(tester);
}

/// The desktop head's root name, and the folder it says.
Finder _head() => find.byKey(const ValueKey('files-root'));
String? _said(WidgetTester tester) =>
    tester.widget<TuiSectionLabel>(_head()).tooltip;

/// Opens the menu of [opener]; one grows open, and its last rows take no tap
/// until it has.
Future<void> _open(WidgetTester tester, Finder opener) async {
  await _tap(tester, opener);
  await tester.pump(const Duration(milliseconds: 300));
}

/// Picks [label] from the head's ⋮.
Future<void> _more(WidgetTester tester, String label) async {
  await _open(tester, find.byTooltip('Tree actions'));
  await _tap(tester, find.text(label));
  await tester.pump(const Duration(milliseconds: 300));
}

/// The row of an open menu that says [label].
Finder _menuRow(String label) => find.ancestor(
  of: find.text(label),
  matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
);

Future<void> _search(WidgetTester tester, String query) async {
  await _tap(tester, find.text('Content'));
  await _type(tester, query);
  await tester.pump(FilesModeController.debounce);
  await _frames(tester);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => showDotfiles.value = false);

  group('the tree', () {
    testWidgets('the first read draws a skeleton, then the marked tree', (
      tester,
    ) async {
      final host = _Host();
      host.browser.held[_auth] = Completer();
      await _pump(tester, host: host);

      // The head's, and the chevron of the root being read. The others
      // are already there, shut.
      expect(find.byType(SidebarSpinner), findsNWidgets(2));
      expect(_row(tester, 'svc-order').chevron, SidebarChevron.closed);

      host.browser.held.remove(_auth)!.complete();
      await _frames(tester);

      // The head names the workspace, which no row of the tree says again, and
      // says the selected project's folder.
      expect(find.text('EDOT'), findsOneWidget);
      expect(find.text('edot'), findsNothing);
      expect(_said(tester), '~/edot/svc-auth');
      // The name opens a menu, and its chevron says so.
      expect(
        find.descendant(
          of: _head(),
          matching: find.byIcon(Icons.keyboard_arrow_down),
        ),
        findsOneWidget,
      );
      // ⋮ sits at the head's right edge.
      expect(
        tester.getTopRight(find.byTooltip('Tree actions')).dx,
        tester.getTopRight(find.byType(FilesMode)).dx,
      );
      expect(_row(tester, 'internal').chevron, SidebarChevron.closed);
      expect(_row(tester, 'gateway.go').git, SidebarGit.added);
      expect(_rowNamed('.env'), findsNothing);
      // Only the selected project is open.
      expect(_rowNamed('middleware.go'), findsNothing);

      showDotfiles.value = true;
      await _frames(tester);
      expect(_rowNamed('.env'), findsOneWidget);
    });

    testWidgets('a folder opens with a spinner for its chevron, and shuts', (
      tester,
    ) async {
      final fixture = await _pump(tester);
      fixture.host.browser.held['$_auth/internal'] = Completer();

      await _tap(tester, _rowNamed('internal'));
      expect(_row(tester, 'internal').chevron, SidebarChevron.loading);
      expect(_rowNamed('limiter.go'), findsNothing);

      fixture.host.browser.held.remove('$_auth/internal')!.complete();
      await _frames(tester);
      expect(_row(tester, 'internal').chevron, SidebarChevron.open);
      expect(_row(tester, 'limiter.go').depth, 2);
      expect(_row(tester, 'limiter.go').git, SidebarGit.modified);

      await _tap(tester, _rowNamed('tmp'));
      expect(find.text('This folder is empty'), findsOneWidget);

      await _tap(tester, _rowNamed('internal'));
      expect(_rowNamed('limiter.go'), findsNothing);
    });

    testWidgets('a folder that cannot be read says so under itself', (
      tester,
    ) async {
      final fixture = await _pump(tester);
      fixture.host.browser.refused.add('$_auth/internal');

      await _tap(tester, _rowNamed('internal'));

      expect(find.text('Could not read this folder'), findsOneWidget);
      expect(_rowNamed('gateway.go'), findsOneWidget);
      expect(fixture.controller.hostDropped.value, isFalse);
    });

    testWidgets('a folder read after the host went is the whole card', (
      tester,
    ) async {
      final fixture = await _pump(tester);
      fixture.host.browser.refused.add('$_auth/internal');
      fixture.host.connected = false;

      await _tap(tester, _rowNamed('internal'));

      expect(find.text('Could not read ~/edot/svc-auth'), findsOneWidget);
      expect(fixture.controller.hostDropped.value, isTrue);
    });

    testWidgets('a tapped file opens and is marked, the active one over it', (
      tester,
    ) async {
      final fixture = await _pump(tester);

      await _tap(tester, _rowNamed('gateway.go'));

      expect(fixture.opened, [
        (path: '$_auth/gateway.go', line: null, highlight: null),
      ]);
      expect(_row(tester, 'gateway.go').selected, isTrue);

      await _tap(tester, _rowNamed('internal'));
      await _show(tester, fixture, activePath: '$_auth/internal/limiter.go');
      expect(_row(tester, 'gateway.go').selected, isFalse);
      expect(_row(tester, 'limiter.go').selected, isTrue);
    });

    testWidgets('a link to nowhere or a socket is refused', (tester) async {
      final fixture = await _pump(tester);

      await _tap(tester, _rowNamed('dangling'));
      expect(find.text('dangling is a link that points nowhere.'), findsOne);
      await _tap(tester, _rowNamed('socket'));
      expect(find.text('socket is not a regular file.'), findsOne);
      expect(fixture.opened, isEmpty);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('refresh keeps the tree on show and reads open folders', (
      tester,
    ) async {
      final fixture = await _pump(tester);
      final browser = fixture.host.browser;
      await _tap(tester, _rowNamed('internal'));
      browser.held[_auth] = Completer();
      browser.dirs['$_auth/internal'] = [_file('$_auth/internal/new.go')];
      fixture.host.status = ['? internal/new.go'];

      await _more(tester, 'Refresh');

      // Reading: the head turns, and the tree stays.
      expect(find.byType(SidebarSpinner), findsOneWidget);
      expect(_rowNamed('limiter.go'), findsOneWidget);

      browser.held.remove(_auth)!.complete();
      await _frames(tester);

      expect(_row(tester, 'new.go').git, SidebarGit.added);
      expect(_rowNamed('limiter.go'), findsNothing);
      expect(find.byType(SidebarSpinner), findsNothing);
    });

    testWidgets('Refresh asked while a read runs reads once more after it, '
        'however often it is asked', (tester) async {
      final fixture = await _pump(tester);
      final browser = fixture.host.browser;
      int reads() => browser.listed.where((path) => path == _auth).length;
      browser.held[_auth] = Completer();
      final before = reads();

      await _more(tester, 'Refresh');
      // A menu opened meanwhile offers it still.
      await _more(tester, 'Refresh');
      await _more(tester, 'Refresh');
      expect(reads(), before + 1);

      browser.held.remove(_auth)!.complete();
      await _frames(tester);

      expect(reads(), before + 2);
      expect(find.byType(SidebarSpinner), findsNothing);
    });

    testWidgets('a dropped host shows the card; retry reconnects and reads', (
      tester,
    ) async {
      final host = _Host()..connected = false;
      host.browser.refused.add(_auth);
      final fixture = await _pump(tester, host: host);

      expect(find.text('Could not read ~/edot/svc-auth'), findsOneWidget);
      expect(
        find.text(
          'dev-box is not connected. Retry reconnects, then reads the folder '
          'again.',
        ),
        findsOneWidget,
      );
      expect(fixture.controller.hostDropped.value, isTrue);

      host.browser.refused.clear();
      await _tap(tester, find.bySemanticsLabel('Retry'));

      expect(host.reconnects, 1);
      expect(_rowNamed('gateway.go'), findsOneWidget);
      expect(fixture.controller.hostDropped.value, isFalse);
    });

    testWidgets('a folder refused on a live host says why, and no red dot', (
      tester,
    ) async {
      final host = _Host();
      host.browser.refused.add(_auth);
      final fixture = await _pump(tester, host: host);

      expect(find.text('Permission denied.'), findsOneWidget);
      await _tap(tester, find.bySemanticsLabel('Retry'));
      expect(host.reconnects, 0);
      expect(fixture.controller.hostDropped.value, isFalse);
    });

    testWidgets('an empty project folder, and marks the host cannot give', (
      tester,
    ) async {
      final host = _Host()..status = [];
      host.browser.dirs[_auth] = [];
      await _pump(tester, host: host);

      expect(find.text('This folder is empty'), findsOneWidget);
    });

    testWidgets('a status that fails costs the marks alone', (tester) async {
      final host = _Host();
      final filesHost = host.asFilesHost();
      final controller = FilesModeController(
        host: FilesHost(
          name: filesHost.name,
          browser: filesHost.browser,
          run: (_) => Stream.error(StateError('no git')),
          isConnected: filesHost.isConnected,
          reconnect: filesHost.reconnect,
        ),
        projects: _projects,
        projectId: 'svc-auth',
        workspaceName: 'edot',
      );
      addTearDown(controller.dispose);
      await _show(tester, _Fixture(host, controller));

      expect(_row(tester, 'gateway.go').mark, isNull);
    });
  });

  group('the folder the tree hangs from', () {
    const back = 'Back to the previous folder';
    Future<void> goBack(WidgetTester tester) async {
      await _open(tester, _head());
      await _tap(tester, find.text(back));
    }

    Future<void> menu(WidgetTester tester, Finder at) async {
      await tester.longPress(at);
      await _frames(tester);
    }

    Future<void> pathMenu(WidgetTester tester) => _open(tester, _head());

    Future<void> pick(WidgetTester tester, String label) async {
      await tester.pump(const Duration(milliseconds: 300));
      await _tap(tester, find.text(label));
    }

    Future<_Fixture> wide(WidgetTester tester, {_Host? host}) async {
      final fixture = await _pump(tester, host: host);
      fixture.width = 500;
      await _show(tester, fixture);
      return fixture;
    }

    testWidgets('Set as root hangs it from a folder, and the head\'s menu goes '
        'back', (tester) async {
      final fixture = await wide(tester);
      await pathMenu(tester);
      expect(find.text(back), findsNothing);
      await tester.tapAt(const Offset(700, 500));
      await _frames(tester);
      await menu(tester, _rowNamed('internal'));
      await pick(tester, 'Set as root');

      expect(_said(tester), '~/edot/svc-auth/internal');
      // Hung elsewhere, the head names the folder, not the workspace.
      expect(find.text('INTERNAL'), findsOneWidget);
      expect(find.text('EDOT'), findsNothing);
      expect(_rowNamed('limiter.go'), findsOneWidget);
      expect(_rowNamed('gateway.go'), findsNothing);
      expect(fixture.controller.canGoBack, isTrue);

      await goBack(tester);

      expect(_said(tester), '~/edot/svc-auth');
      expect(find.text('EDOT'), findsOneWidget);
      expect(_rowNamed('gateway.go'), findsOneWidget);
      await pathMenu(tester);
      expect(find.text(back), findsNothing);
    });

    testWidgets('Set as root clears the name filter', (tester) async {
      final fixture = await wide(tester);
      await _type(tester, 'limit');

      await menu(tester, _rowNamed('internal'));
      await pick(tester, 'Set as root');

      expect(fixture.controller.nameText.text, isEmpty);
      expect(_rowNamed('limiter.go'), findsOneWidget);
    });

    testWidgets('the filter and a search look from there, the palette from '
        'the project', (tester) async {
      final fixture = await wide(tester);
      await _search(tester, 'limit');
      await _tap(tester, find.text('Name'));
      fixture.host.commands.clear();

      await fixture.controller.setRoot('$_auth/internal');
      fixture.host.files = ['limiter.go', 'JEND'];
      await _frames(tester);
      await _type(tester, 'lim');

      expect(
        fixture.host.commands.where((c) => c.contains('find . ')),
        contains(contains("sh '$_auth/internal'")),
      );
      expect(_rowNamed('limiter.go'), findsOneWidget);
      expect(
        fixture.controller.names().map((file) => file.path),
        everyElement(startsWith('$_auth/')),
      );

      fixture.host.matches = {
        '$_auth/internal': ['JEND 0'],
        ...fixture.host.matches,
      };
      fixture.host.commands.clear();
      fixture.controller.searchContent();
      await _frames(tester);

      // The results went with the old tree; the words are searched again.
      expect(
        fixture.host.commands,
        contains(contains("sh '$_auth/internal' ")),
      );
      expect(fixture.host.commands, isNot(contains(contains("sh '$_auth' "))));
    });

    testWidgets('the path lists the folders above, nearest first', (
      tester,
    ) async {
      final fixture = await wide(tester);
      fixture.host.browser.dirs['/home/me/edot'] = [_dir(_auth), _dir(_order)];

      await pathMenu(tester);

      final labels = [
        for (final item
            in find.byWidgetPredicate((w) => w is PopupMenuItem).evaluate())
          tester
              .widgetList<Text>(
                find.descendant(
                  of: find.byElementPredicate((e) => e == item),
                  matching: find.byType(Text),
                ),
              )
              .first
              .data!,
      ];
      expect(labels, [
        'PROJECTS IN EDOT',
        'svc-auth',
        'svc-order',
        'web-admin',
        // The folder shown, its case kept, then those above it.
        '~/edot/svc-auth',
        '~/edot',
        '~',
        '/home',
        '/',
        'Search file contents…',
      ]);
      await _tap(tester, find.text('~/edot'));

      expect(_said(tester), '~/edot');
      // The folder under the root hung higher, and the project's own row.
      expect(_rowNamed('svc-order'), findsNWidgets(2));
      await goBack(tester);
      expect(_rowNamed('gateway.go'), findsOneWidget);
    });

    testWidgets('Search file contents… takes the box to the contents', (
      tester,
    ) async {
      final fixture = await wide(tester);

      await pathMenu(tester);
      await _tap(tester, find.text('Search file contents…'));

      expect(fixture.controller.mode, FilesSearchMode.content);
      expect(fixture.controller.focus.hasFocus, isTrue);
    });

    testWidgets('Save root asks, and writes the folder shown', (tester) async {
      final fixture = await _pump(tester);
      final saved = <String>[];
      fixture.saveRoot = (root) async => saved.add(root);
      fixture.width = 500;
      await _show(tester, fixture);
      await fixture.controller.setRoot('$_auth/internal');
      await _frames(tester);

      await pathMenu(tester);
      await _tap(tester, find.text('Save root to host config'));
      expect(find.textContaining('Update SSH config?'), findsOneWidget);
      expect(find.textContaining('dev-box will open at'), findsOneWidget);
      await _tap(tester, find.bySemanticsLabel('Cancel'));
      expect(saved, isEmpty);

      await pathMenu(tester);
      await _tap(tester, find.text('Save root to host config'));
      await _tap(tester, find.bySemanticsLabel('Update'));

      expect(saved, ['$_auth/internal']);
      expect(
        find.text('dev-box now opens its files at $_auth/internal'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('with several projects the folder\'s actions stay on their '
        'rows, not the head\'s menu', (tester) async {
      await _pump(tester);

      await pathMenu(tester);

      expect(find.text('Search file contents…'), findsOneWidget);
      expect(find.text('Copy path'), findsNothing);
    });

    testWidgets('with no connection the head\'s menu still opens', (
      tester,
    ) async {
      final fixture = await _pump(tester, projects: const [_Projects.one]);
      fixture.host.browser.away = true;

      await pathMenu(tester);

      expect(find.text('Copy path'), findsOneWidget);
      expect(find.text('Download as zip'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a folder that cannot be read says so once set as root', (
      tester,
    ) async {
      final fixture = await _pump(tester);
      fixture.host.browser.refused.add('$_auth/internal');

      await menu(tester, _rowNamed('internal'));
      await pick(tester, 'Set as root');

      expect(find.textContaining('Could not read'), findsOneWidget);
    });

    testWidgets('a root set while another is read is read after it', (
      tester,
    ) async {
      final fixture = await wide(tester);
      final browser = fixture.host.browser;
      browser.held[_auth] = Completer();
      // The old folder's read then fails, which says nothing of the new one.
      unawaited(fixture.controller.refresh());
      await _frames(tester);

      unawaited(fixture.controller.setRoot('$_auth/internal'));
      await _frames(tester);
      browser.refused.add(_auth);
      browser.held.remove(_auth)!.complete();
      await _frames(tester);

      expect(fixture.controller.failure, isNull);
      expect(_rowNamed('limiter.go'), findsOneWidget);
    });

    testWidgets('a project pointed elsewhere hangs from there', (tester) async {
      final fixture = await wide(tester);
      await fixture.controller.setRoot('$_auth/internal');

      fixture.controller.update(const [
        AgentProject(id: 'svc-auth', name: 'svc-auth', path: _order),
      ], 'svc-auth');
      await _frames(tester);

      expect(fixture.controller.root, _order);
      expect(fixture.controller.canGoBack, isFalse);
    });

    testWidgets('on a phone, back clears the filter, then goes back a root', (
      tester,
    ) async {
      final fixture = await _pump(tester);
      fixture.phone = true;
      fixture.width = 500;
      await _show(tester, fixture);
      final route = ModalRoute.of(tester.element(find.byType(FilesMode)))!;
      expect(route.popDisposition, RoutePopDisposition.bubble);

      await fixture.controller.setRoot('$_auth/internal');
      await _frames(tester);
      await _type(tester, 'lim');
      expect(route.popDisposition, RoutePopDisposition.doNotPop);

      await tester.binding.handlePopRoute();
      await _frames(tester);
      expect(fixture.controller.nameText.text, isEmpty);
      expect(fixture.controller.root, '$_auth/internal');

      await tester.binding.handlePopRoute();
      await _frames(tester);
      expect(fixture.controller.root, _auth);
      expect(route.popDisposition, RoutePopDisposition.bubble);
    });
  });

  group('the head\'s tools', () {
    /// The head control the keyboard is on, by its name.
    String? focused() {
      final context = FocusManager.instance.primaryFocus?.context;
      if (context == null) return null;
      if (context.findAncestorWidgetOfExactType<TuiIconButton>()
          case final button?) {
        return button.tooltip;
      }
      if (context.findAncestorWidgetOfExactType<TuiSectionLabel>() != null) {
        return 'root name';
      }
      // The arrow that folds the tree has no words of its own.
      if (context.findAncestorWidgetOfExactType<SidebarRow>() != null) {
        return 'fold arrow';
      }
      String? word;
      void visit(Element e) {
        if (e.widget case final Text text) word ??= text.data;
        e.visitChildElements(visit);
      }

      (context as Element).visitChildElements(visit);
      return word;
    }

    Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await _frames(tester);
    }

    testWidgets('the keyboard reaches the switch, the name, each button and '
        'what ⋮ holds', (tester) async {
      final fixture = await _pump(tester);
      fixture.controller.focus.requestFocus();
      await _frames(tester);

      final reached = <String?>[];
      for (var i = 0; i < 7; i++) {
        await key(tester, LogicalKeyboardKey.tab);
        reached.add(focused());
      }
      expect(reached, [
        'Name',
        'Content',
        'fold arrow',
        'root name',
        'New file',
        'New folder',
        'Tree actions',
      ]);

      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 300));
      for (var i = 0; i < 6 && focused() != 'Show hidden files'; i++) {
        await key(tester, LogicalKeyboardKey.arrowDown);
      }
      expect(focused(), 'Show hidden files');
      await key(tester, LogicalKeyboardKey.enter);

      expect(showDotfiles.value, isTrue);
      expect(_rowNamed('.env'), findsOneWidget);
    });

    testWidgets('a screen reader hears each by its name, and what is on', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await _pump(tester);

      for (final name in ['New file', 'New folder', 'Tree actions']) {
        expect(
          tester.getSemantics(
            find.descendant(
              of: find.byTooltip(name),
              matching: find.bySubtype<InkWell>(),
            ),
          ),
          isSemantics(
            label: name,
            isButton: true,
            isEnabled: true,
            isFocusable: true,
            hasTapAction: true,
          ),
        );
      }
      // The workspace's name as written, not the capitals drawn.
      expect(
        tester.getSemantics(find.text('EDOT')),
        isSemantics(label: 'edot', isButton: true, hasTapAction: true),
      );
      expect(
        tester.getSemantics(find.text('Name')),
        isSemantics(label: 'Name', isButton: true, isSelected: true),
      );
      expect(
        tester.getSemantics(find.text('Content')),
        isSemantics(label: 'Content', isButton: true, isSelected: false),
      );

      await _open(tester, find.byTooltip('Tree actions'));
      Matcher hidden({required bool on}) => isSemantics(
        label: 'Show hidden files',
        hasCheckedState: true,
        isChecked: on,
        hasTapAction: true,
      );
      final row = find.text('Show hidden files');
      expect(tester.getSemantics(row), hidden(on: false));
      await _tap(tester, row);
      await _open(tester, find.byTooltip('Tree actions'));
      expect(
        tester.getSemantics(find.text('Show hidden files')),
        isSemantics(hasCheckedState: true, isChecked: true),
      );
      semantics.dispose();
    });

    testWidgets('over a content search New file goes back to the tree', (
      tester,
    ) async {
      final fixture = await _pump(tester);
      await _search(tester, 'rate');

      await _tap(tester, find.byTooltip('New file'));

      expect(fixture.controller.mode, FilesSearchMode.name);
      expect(find.byType(FilesNameField), findsOneWidget);
    });

    testWidgets('the head fits 264, the panel at its narrowest', (
      tester,
    ) async {
      final host = _Host();
      final fixture = await _pump(tester, host: host)
        ..width = 264;
      await _show(tester, fixture);
      await _type(tester, 'a name too long for the box it is typed in');

      expect(tester.takeException(), isNull);
      expect(
        tester.getTopRight(find.byTooltip('Tree actions')).dx,
        tester.getTopRight(find.byType(FilesMode)).dx,
      );
    });

    testWidgets('New file and New folder make them in the folder shown', (
      tester,
    ) async {
      final fixture = await _pump(tester);
      await fixture.controller.setRoot('$_auth/internal');
      await _frames(tester);

      await _tap(tester, find.byTooltip('New file'));
      expect(fixture.controller.editing!.folder, '$_auth/internal');
      expect(fixture.controller.editing!.kind, FilesEditKind.newFile);
      fixture.controller.cancelEdit();
      await _tap(tester, find.byTooltip('New folder'));

      expect(fixture.controller.editing!.folder, '$_auth/internal');
      expect(fixture.controller.editing!.kind, FilesEditKind.newFolder);
    });

    testWidgets('⋮ offers the browser for an HTML file alone', (tester) async {
      final host = _Host();
      host.browser.dirs[_auth] = [
        _dir('$_auth/site.html'),
        _file('$_auth/index.html'),
        _file('$_auth/gateway.go'),
      ];
      final opened = <String>[];
      final fixture = await _pump(tester, host: host);
      const offer = 'Open in browser tab';
      Future<void> offers(Matcher matcher) async {
        await _open(tester, find.byTooltip('Tree actions'));
        expect(find.text(offer), matcher);
        await tester.tapAt(const Offset(700, 500));
        await _frames(tester);
      }

      // Nothing to open it with: not offered, whatever is picked.
      await _tap(tester, _rowNamed('index.html'));
      await offers(findsNothing);
      fixture.openHtml = opened.add;
      await _show(tester, fixture);

      await _tap(tester, _rowNamed('gateway.go'));
      await offers(findsNothing);
      // A folder named like a page is no page.
      await _tap(tester, _rowNamed('site.html'));
      await offers(findsNothing);

      await _tap(tester, _rowNamed('index.html'));
      await _more(tester, offer);

      expect(opened, ['$_auth/index.html']);
    });

    testWidgets('Collapse all shuts every folder', (tester) async {
      await _pump(tester);
      await _tap(tester, _rowNamed('internal'));
      expect(_rowNamed('limiter.go'), findsOneWidget);

      await _more(tester, 'Collapse all');

      expect(_rowNamed('limiter.go'), findsNothing);
      expect(_row(tester, 'internal').chevron, SidebarChevron.closed);
    });

    testWidgets('⋮ shows the hidden files, ticked while it does, and it is '
        'remembered', (tester) async {
      await _pump(tester);
      expect(_rowNamed('.env'), findsNothing);
      final tick = find.descendant(
        of: _menuRow('Show hidden files'),
        matching: find.text('✓'),
      );

      await _open(tester, find.byTooltip('Tree actions'));
      expect(tick, findsNothing);
      await _tap(tester, find.text('Show hidden files'));

      expect(_rowNamed('.env'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys().map(prefs.get), contains(true));
      await _open(tester, find.byTooltip('Tree actions'));
      expect(tick, findsOneWidget);
      await _tap(tester, find.text('Show hidden files'));
      expect(_rowNamed('.env'), findsNothing);
      expect(showDotfiles.value, isFalse);
    });

    testWidgets('a folder of hidden files alone says how to see them', (
      tester,
    ) async {
      const note = 'Only hidden files here. Turn on Show hidden files in ⋮.';
      final host = _Host();
      host.browser.dirs['$_auth/tmp'] = [_file('$_auth/tmp/.keep')];
      final fixture = await _pump(tester, host: host);

      await _tap(tester, _rowNamed('tmp'));
      expect(find.text(note), findsOneWidget);
      expect(find.text('This folder is empty'), findsNothing);

      // And as the folder the tree hangs from.
      await fixture.controller.setRoot('$_auth/tmp');
      await _frames(tester);
      expect(find.text(note), findsOneWidget);

      await _more(tester, 'Show hidden files');
      expect(_rowNamed('.keep'), findsOneWidget);
      expect(find.text(note), findsNothing);
    });

    testWidgets('where the tree is scrolled to is kept', (tester) async {
      final host = _Host();
      host.browser.dirs[_auth] = [
        for (var i = 10; i < 90; i++) _file('$_auth/f$i.go'),
      ];
      final fixture = await _pump(tester, host: host);
      await tester.drag(_rowNamed('f12.go'), const Offset(0, -400));
      await _frames(tester);
      final top = tester.getTopLeft(_rowNamed('f30.go')).dy;

      // The sidebar closed, or showing another mode, and back.
      await tester.pumpWidget(const SizedBox());
      await _show(tester, fixture);

      expect(tester.getTopLeft(_rowNamed('f30.go')).dy, top);
      // A filter's list is another list, and leaves the tree's place alone.
      await _type(tester, 'lim');
      await _type(tester, '');
      expect(tester.getTopLeft(_rowNamed('f30.go')).dy, top);
    });
  });

  group('the header', () {
    testWidgets('switches project from the list Home has', (tester) async {
      final fixture = await _pump(tester);

      await _open(tester, _head());
      expect(find.text('PROJECTS IN EDOT'), findsOneWidget);
      // Each under the tree's own row of it.
      expect(find.text('svc-order'), findsNWidgets(2));
      expect(find.text('web-admin'), findsNWidgets(2));
      await _tap(tester, find.text('svc-order').last);

      expect(fixture.picked, ['svc-order']);
      expect(_rowNamed('middleware.go'), findsOneWidget);
      expect(_rowNamed('gateway.go'), findsNothing);
      expect(_said(tester), '~/edot/svc-order');
    });

    testWidgets('the shell can change the workspace and the project', (
      tester,
    ) async {
      final fixture = await _pump(tester);

      fixture.controller.update(const [
        AgentProject(id: 'api', name: 'api', path: '/srv/api'),
      ], 'api');
      await _frames(tester);

      // One project: the head has its name, and a folder outside home is said
      // whole.
      expect(find.text('API'), findsOneWidget);
      expect(_said(tester), '/srv/api');
      expect(find.text('This folder is empty'), findsOneWidget);
    });

    testWidgets('a project\'s folder wears its colour, another\'s none', (
      tester,
    ) async {
      const teal = Color(0xFF3FE6F2);
      await _pump(tester, colourOf: (id) => id == 'svc-auth' ? teal : null);
      expect(_row(tester, 'svc-auth').colour, teal);
      expect(_row(tester, 'svc-order').colour, isNull);
    });

    testWidgets('a workspace with no project says so', (tester) async {
      await _pump(tester, projects: const []);

      expect(find.text('This workspace has no project.'), findsOneWidget);
    });
  });

  group('the name filter', () {
    testWidgets('narrows the whole tree, counts, and × restores it', (
      tester,
    ) async {
      final fixture = await _pump(tester);

      await _type(tester, 'LIM');

      // Under a folder never opened, and without the dotfile.
      expect(_row(tester, 'internal').chevron, SidebarChevron.open);
      expect(_row(tester, 'internal').onTap, isNull);
      expect(_rowNamed('limiter.go'), findsOneWidget);
      expect(_rowNamed('limiter_test.go'), findsOneWidget);
      expect(_rowNamed('gateway.go'), findsNothing);
      expect(_rowNamed('.cache'), findsNothing);
      expect(find.text("2 files match 'LIM' in edot"), findsOneWidget);

      showDotfiles.value = true;
      await _frames(tester);
      // Folders first, then names.
      expect(_rowNamed('.cache'), findsOneWidget);
      expect(
        tester.getTopLeft(_rowNamed('.cache')).dy,
        lessThan(tester.getTopLeft(_rowNamed('internal')).dy),
      );
      expect(find.text("3 files match 'LIM' in edot"), findsOneWidget);

      await _type(tester, 'gate');
      expect(find.text("1 file matches 'gate' in edot"), findsOneWidget);
      await _tap(tester, _rowNamed('gateway.go'));
      expect(fixture.opened.single.path, '$_auth/gateway.go');

      await _tap(tester, find.byTooltip('Clear'));
      expect(_rowNamed('tmp'), findsOneWidget);
      // Each project read once, however much is typed.
      expect(
        fixture.host.commands.where((c) => c.contains('find . ')),
        hasLength(3),
      );
    });

    testWidgets('matches folder names, and looks in node_modules where it is '
        'open, as the drawer does', (tester) async {
      final host = _Host()
        ..files = [
          './',
          'internal/',
          'limits/',
          'node_modules/',
          'internal/limiter.go',
          'JEND',
        ];
      const modules = '$_auth/node_modules';
      host.browser.dirs[_auth] = [_dir(modules), _dir('$_auth/internal')];
      host.browser.dirs[modules] = [
        _dir('$modules/rate-limit'),
        _file('$modules/limit.js'),
      ];
      host.browser.dirs['$modules/rate-limit'] = [
        _file('$modules/rate-limit/index.js'),
      ];
      final fixture = await _pump(tester, host: host);

      // Shut, node_modules is named and not looked in.
      await _type(tester, 'lim');
      expect(_rowNamed('limits'), findsOneWidget);
      expect(_row(tester, 'limits').chevron, SidebarChevron.open);
      expect(_rowNamed('limit.js'), findsNothing);
      expect(
        find.text("1 file and 1 folder match 'lim' in edot"),
        findsOneWidget,
      );
      // The palette names files alone.
      expect(fixture.controller.names().map((file) => file.path), [
        '$_auth/internal/limiter.go',
      ]);
      await _type(tester, 'node_mod');
      expect(_rowNamed('node_modules'), findsOneWidget);
      expect(find.text("1 folder matches 'node_mod' in edot"), findsOneWidget);

      await _tap(tester, find.byTooltip('Clear'));
      await _tap(tester, _rowNamed('node_modules'));
      await _type(tester, 'lim');
      expect(_rowNamed('limit.js'), findsOneWidget);
      expect(_rowNamed('rate-limit'), findsOneWidget);
      expect(
        find.text("2 files and 2 folders match 'lim' in edot"),
        findsOneWidget,
      );
      // A folder under it, still shut, is not looked in.
      await _type(tester, 'index');
      expect(_rowNamed('index.js'), findsNothing);

      await _tap(tester, find.byTooltip('Clear'));
      await _tap(tester, _rowNamed('rate-limit'));
      await _type(tester, 'index');
      expect(_rowNamed('index.js'), findsOneWidget);
      // Shut again at the top, nothing under it is, open or not.
      await _tap(tester, find.byTooltip('Clear'));
      await _tap(tester, _rowNamed('node_modules'));
      await _type(tester, 'index');
      expect(_rowNamed('index.js'), findsNothing);
    });

    testWidgets('the name filter also matches folders', (tester) async {
      final host = _Host()
        ..files = [
          './',
          'internal/',
          'internal/limits/',
          'internal/limits/rate.go',
          'JEND',
        ];
      await _pump(tester, host: host);

      await _type(tester, 'LIMIT');

      // The folder itself, under the ones leading to it, not its files.
      expect(_row(tester, 'limits').depth, 2);
      expect(_row(tester, 'limits').icon, Icons.folder_outlined);
      expect(_rowNamed('rate.go'), findsNothing);
      expect(find.text("1 folder matches 'LIMIT' in edot"), findsOneWidget);
    });

    testWidgets('says when nothing matches', (tester) async {
      await _pump(tester);

      await _type(tester, 'zzz');

      expect(find.text("No files match 'zzz' in edot"), findsOneWidget);
    });

    testWidgets('says when the names cannot be read, and tries again', (
      tester,
    ) async {
      final host = _Host()..files = null;
      final fixture = await _pump(tester, host: host);
      host.connected = false;

      await _type(tester, 'lim');

      expect(find.text('The file names could not be read.'), findsOneWidget);
      expect(fixture.controller.hostDropped.value, isTrue);

      host.files = ['internal/limiter.go', 'JEND'];
      await _type(tester, 'limi');
      expect(_rowNamed('limiter.go'), findsOneWidget);
    });

    testWidgets('shows the reading while the names are on their way', (
      tester,
    ) async {
      final host = _Host();
      final names = StreamController<String>();
      final filesHost = host.asFilesHost();
      final controller = FilesModeController(
        host: FilesHost(
          name: filesHost.name,
          browser: filesHost.browser,
          run: (command) =>
              command.contains('find . ') ? names.stream : host.run(command),
          isConnected: filesHost.isConnected,
          reconnect: filesHost.reconnect,
        ),
        projects: _projects,
        projectId: 'svc-auth',
        workspaceName: 'edot',
      );
      addTearDown(controller.dispose);
      await _show(tester, _Fixture(host, controller));

      await _type(tester, 'lim');
      expect(find.text('Reading file names…'), findsOneWidget);

      names
        ..add('internal/limiter.go')
        ..add('JEND');
      unawaited(names.close());
      await _frames(tester);
      expect(_rowNamed('limiter.go'), findsOneWidget);
    });

    testWidgets('a refresh reads the names again', (tester) async {
      final fixture = await _pump(tester);
      await _type(tester, 'lim');
      fixture.host.files = ['lima.txt', 'JEND'];

      await _more(tester, 'Refresh');

      expect(_rowNamed('lima.txt'), findsOneWidget);
    });
  });

  testWidgets('with one project of several on show, the filter lists its own '
      'matches alone', (tester) async {
    final host = _Host()..otherFiles[_order] = ['limiter.go', 'JEND'];
    final fixture = await _pump(tester, host: host);
    fixture.controller.update(_projects, 'svc-auth', whole: false);
    // As the palette does, which reads every project's names.
    await fixture.controller.readNames();
    await _frames(tester);

    await _type(tester, 'limiter.go');

    expect(_rowNamed('limiter.go'), findsOneWidget);
    expect(
      find.text("1 file matches 'limiter.go' in svc-auth"),
      findsOneWidget,
    );
  });

  group('the content search', () {
    testWidgets('says what it searches until something is typed', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final fixture = await _pump(tester);
      await _type(tester, 'lim');

      fixture.controller.searchContent();
      await _frames(tester);

      expect(fixture.controller.focus.hasFocus, isTrue);
      // The filter's word does not carry over.
      expect(fixture.controller.nameText.text, isEmpty);
      expect(
        find.text('⌘⇧F focuses this field from anywhere.'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Search runs across svc-auth, svc-order and web-admin as you type, '
          'ignoring case.',
        ),
        findsOneWidget,
      );
      // The head stays over a content search.
      expect(find.text('Search in files'), findsOneWidget);
      expect(find.byTooltip('New file'), findsOneWidget);
      expect(find.byTooltip('Tree actions'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('elsewhere the chord is Ctrl+Shift+F', (tester) async {
      await _pump(tester, projects: const [_Projects.one]);

      await _tap(tester, find.text('Content'));

      expect(
        find.text('Ctrl+Shift+F focuses this field from anywhere.'),
        findsOneWidget,
      );
      expect(
        find.text('Search runs across svc-auth as you type, ignoring case.'),
        findsOneWidget,
      );
    });

    testWidgets('waits for a pause, then groups what each project finds', (
      tester,
    ) async {
      final host = _Host()..holdSearches = true;
      final fixture = await _pump(tester, host: host);
      await _tap(tester, find.text('Content'));

      await _type(tester, 'rateLimit');
      expect(host.held, isEmpty);
      await tester.pump(FilesModeController.debounce);
      await _frames(tester);

      expect(host.held, hasLength(3));
      expect(find.text('Searching 3 projects…'), findsOneWidget);

      // The second project answers first, and shows at once.
      for (final line in host.matches[_order]!) {
        host.held[1].add(line);
      }
      unawaited(host.held[1].close());
      await _frames(tester);
      expect(_rowNamed('middleware.go'), findsOneWidget);
      expect(find.text('Searching 3 projects…'), findsOneWidget);

      for (final line in host.matches[_auth]!) {
        host.held[0].add(line);
      }
      host.held[2].add('JEND 0');
      unawaited(host.held[0].close());
      unawaited(host.held[2].close());
      await _frames(tester);

      expect(find.text('3 results in 2 projects'), findsOneWidget);
      expect(_row(tester, 'svc-auth').badge, '2');
      expect(_row(tester, 'svc-order').badge, '1');
      expect(_rowNamed('web-admin'), findsNothing);
      expect(_row(tester, 'limiter.go').detail, ':40');
      // The workspace's order, not the answers'.
      expect(
        tester.getTopLeft(_rowNamed('svc-auth')).dy,
        lessThan(tester.getTopLeft(_rowNamed('svc-order')).dy),
      );
      // Every occurrence is marked, whatever its case.
      final preview = tester.widget<Text>(find.text('err := l.RateLimit(c)'));
      final marked = (preview.textSpan! as TextSpan).children!
          .cast<TextSpan>()
          .where((span) => span.style?.backgroundColor != null);
      expect(marked.map((span) => span.text), ['RateLimit']);

      await _tap(tester, _rowNamed('middleware.go'));
      expect(fixture.opened, [
        (path: '$_order/middleware.go', line: 17, highlight: 'rateLimit'),
      ]);
      expect(_row(tester, 'middleware.go').selected, isTrue);
      expect(_row(tester, 'limiter.go').selected, isFalse);

      await _tap(tester, _rowNamed('svc-auth'));
      expect(_rowNamed('limiter.go'), findsNothing);
      expect(_row(tester, 'svc-auth').chevron, SidebarChevron.closed);
      await _tap(tester, _rowNamed('svc-auth'));
      expect(_rowNamed('limiter.go'), findsOneWidget);

      await _tap(tester, find.byTooltip('Clear'));
      expect(_rowNamed('limiter.go'), findsNothing);
      expect(
        find.textContaining('focuses this field from anywhere'),
        findsOneWidget,
      );
    });

    testWidgets('a result opened from a search is shown in the tree', (
      tester,
    ) async {
      final fixture = await _pump(tester);
      await _search(tester, 'rateLimit');

      await _tap(tester, _rowNamed('limiter.go'));
      expect(fixture.opened, hasLength(1));
      await _tap(tester, find.byTooltip('Clear'));
      await _tap(tester, find.text('Name'));

      // Its folder is open, though nobody opened it.
      expect(_row(tester, 'internal').chevron, SidebarChevron.open);
      expect(_rowNamed('limiter.go'), findsOneWidget);
    });

    testWidgets('a match far along a line is brought into view', (
      tester,
    ) async {
      final host = _Host()
        ..matches = {
          _auth: ['./a.go:1:const theVeryLongNameOfThings = rate', 'JEND 1'],
          _order: ['JEND 0'],
          _web: ['JEND 0'],
        };
      await _pump(tester, host: host);

      await _search(tester, 'rate');

      expect(find.text('…eOfThings = rate'), findsOneWidget);
    });

    testWidgets('typing on drops the search under way', (tester) async {
      final host = _Host()..holdSearches = true;
      await _pump(tester, host: host);
      await _search(tester, 'rate');
      expect(host.held, hasLength(3));

      await _type(tester, 'rateL');
      await tester.pump(FilesModeController.debounce);
      await _frames(tester);

      expect(host.cancelled, 3);
      expect(host.held, hasLength(6));
    });

    testWidgets('Enter searches without waiting', (tester) async {
      final fixture = await _pump(tester);
      await _tap(tester, find.text('Content'));
      await _type(tester, 'rateLimit');

      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _frames(tester);

      expect(find.text('3 results in 2 projects'), findsOneWidget);
      expect(fixture.controller.focus.hasFocus, isTrue);
      await tester.pump(FilesModeController.debounce);
    });

    testWidgets('searches four projects at a time', (tester) async {
      final host = _Host()..holdSearches = true;
      await _pump(
        tester,
        host: host,
        projects: [
          for (var i = 0; i < 6; i++)
            AgentProject(id: 'p$i', name: 'p$i', path: '/p$i'),
        ],
      );

      await _search(tester, 'x');
      expect(host.held, hasLength(FilesModeController.parallel));

      host.held.first.add('JEND 0');
      unawaited(host.held.first.close());
      await _frames(tester);
      expect(host.held, hasLength(5));
    });

    testWidgets('says when nothing matches anywhere', (tester) async {
      final host = _Host()
        ..matches = {
          _auth: ['JEND 0'],
          _order: ['JNODIR'],
          _web: ['JEND 0'],
        };
      await _pump(tester, host: host);

      await _search(tester, 'zzzzq');

      expect(find.text('No results'), findsOneWidget);
      expect(
        find.text("Nothing matches 'zzzzq' in any project of edot."),
        findsOneWidget,
      );
    });

    testWidgets('one result is one, in one project', (tester) async {
      final host = _Host()
        ..matches = {
          _auth: ['./a.go:1:x', 'JEND 1'],
          _order: ['JEND 0'],
          _web: ['JEND 0'],
        };
      await _pump(tester, host: host);

      await _search(tester, 'x');

      expect(find.text('1 result in 1 project'), findsOneWidget);
    });

    testWidgets('lists 200 between the projects and says each real count', (
      tester,
    ) async {
      List<String> many(int sent, int total) => [
        for (var i = 1; i <= sent; i++) './f.go:$i:x',
        'JEND $total',
      ];
      final host = _Host()
        ..matches = {
          _auth: many(200, 450),
          _order: many(62, 62),
          _web: many(4, 4),
        };
      final fixture = await _pump(tester, host: host);

      await _search(tester, 'x');

      expect(
        find.text('Showing first 200 results · refine your search'),
        findsOneWidget,
      );
      expect(_row(tester, 'svc-auth').badge, '450');
      // Few are never crowded out by many: 4 and 62 whole, the rest to the
      // first.
      expect(
        [for (final group in fixture.controller.groups) group.hits.length],
        [134, 62, 4],
      );
    });

    testWidgets('Stop ends the search and keeps what was found', (
      tester,
    ) async {
      final host = _Host()..holdSearches = true;
      final fixture = await _pump(tester, host: host);
      await _search(tester, 'rate');
      // The first project has answered, the other two are still walking.
      host.held[0].add('./internal/limiter.go:40:rate := 1');
      host.held[0].add('JEND 1');
      unawaited(host.held[0].close());
      await _frames(tester);
      // More is typed, and its search not yet begun.
      await _type(tester, 'rateL');

      await _tap(tester, find.text('Stop'));
      await tester.pump(FilesModeController.debounce);
      await _frames(tester);

      expect(fixture.controller.searching, isFalse);
      expect([
        for (final run in host.held) run.hasListener,
      ], everyElement(false));
      expect(find.text('1 result so far · stopped'), findsOneWidget);
      expect(find.text('Search again'), findsOneWidget);
      expect(find.text('Stop'), findsNothing);
      expect(find.textContaining('Searching'), findsNothing);
      expect(host.held, hasLength(3));
      expect(fixture.controller.total, 1);
      expect(_rowNamed('limiter.go'), findsOneWidget);
      expect(fixture.controller.contentText.text, 'rateL');
      expect(fixture.controller.searched, 'rate');
      expect(find.text('Search stopped'), findsNothing);

      // A new query is a new search, no longer a stopped one.
      await _type(tester, 'limit');
      await tester.pump(FilesModeController.debounce);
      await _frames(tester);
      expect(find.textContaining('stopped'), findsNothing);
      expect(find.text('Searching 3 projects…'), findsOneWidget);
    });

    testWidgets('stopped with nothing found says so', (tester) async {
      final host = _Host()..holdSearches = true;
      final fixture = await _pump(tester, host: host);
      await _search(tester, 'rate');

      await _tap(tester, find.text('Stop'));

      expect(find.text('Search stopped'), findsOneWidget);
      expect(find.text('Nothing found before you stopped.'), findsOneWidget);
      expect(find.text('Search again'), findsOneWidget);
      expect(find.text('No results'), findsNothing);

      // Emptying the box leaves nothing to have stopped.
      await _tap(tester, find.byTooltip('Clear'));
      expect(find.text('Search stopped'), findsNothing);
      expect(fixture.controller.stopped, isFalse);
    });

    testWidgets('Search again runs the query again', (tester) async {
      final host = _Host()..holdSearches = true;
      final fixture = await _pump(tester, host: host);
      await _search(tester, 'rateLimit');
      await _tap(tester, find.text('Stop'));

      host.holdSearches = false;
      final asked = host.commands.length;
      await _tap(tester, find.bySemanticsLabel('Search again'));

      expect(host.commands.length, asked + 3);
      expect(host.commands.last, contains('rateLimit'));
      expect(find.text('3 results in 2 projects'), findsOneWidget);
      expect(fixture.controller.stopped, isFalse);
      expect(find.text('Search again'), findsNothing);
    });

    testWidgets('a stopped search past the cap still says so', (tester) async {
      final host = _Host()..holdSearches = true;
      await _pump(tester, host: host);
      await _search(tester, 'x');
      host.held[0].add('./f.go:1:x');
      host.held[0].add('JEND 450');
      unawaited(host.held[0].close());
      await _frames(tester);

      await _tap(tester, find.text('Stop'));

      expect(find.text('450 results so far · stopped'), findsOneWidget);
      expect(
        find.text('Showing first 200 results · refine your search'),
        findsOneWidget,
      );
    });

    testWidgets("on a phone Stop and Search again are a finger's size", (
      tester,
    ) async {
      final host = _Host()..holdSearches = true;
      final fixture = await _pump(tester, host: host);
      fixture
        ..phone = true
        ..width = 393;
      await _show(tester, fixture);
      await _search(tester, 'rate');

      Size sizeOf(String label) => tester.getSize(find.bySemanticsLabel(label));
      double topOf(String label) =>
          tester.getTopLeft(find.bySemanticsLabel(label)).dy;
      final box = tester.getBottomLeft(find.byType(TextField)).dy;

      expect(sizeOf('Stop').height, SidebarRow.touchHeight);
      // Its target starts below the box and what is above it.
      expect(topOf('Stop'), greaterThan(box));
      await _tap(tester, find.text('Stop'));
      expect(sizeOf('Search again').height, SidebarRow.touchHeight);
      expect(topOf('Search again'), greaterThan(box));
    });

    testWidgets('phone Content search shows the scope line and its menu', (
      tester,
    ) async {
      final host = _Host()..holdSearches = true;
      final fixture = await _pump(tester, host: host);
      final path = find.byKey(const ValueKey('files-path'));
      final more = find.byTooltip('Tree actions');
      // The searches asked for, each naming the folder it looks in.
      Iterable<String> searched(String folder) =>
          host.commands.where((c) => c.contains("sh '$folder' "));
      Future<void> menu(Finder opener) async {
        await tester.tap(opener);
        // The sheet slides up; a search left running never settles.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
      }

      // A desktop's head, not the phone's line.
      await _tap(tester, find.text('Content'));
      expect(path, findsNothing);
      expect(_head(), findsOneWidget);

      fixture
        ..phone = true
        ..width = 393;
      await _show(tester, fixture);
      await _search(tester, 'rate');
      expect(find.text('svc-auth'), findsOneWidget);
      expect(
        find.descendant(of: path, matching: find.text('~/edot/svc-auth')),
        findsOneWidget,
      );
      // A finger's size, at the right, clear of the Stop under it.
      final button = tester.getRect(more);
      expect(button.size, const Size.square(SidebarRow.touchHeight));
      expect(button.right, tester.getRect(find.byType(FilesMode)).right);
      expect(
        tester.getTopLeft(find.bySemanticsLabel('Stop')).dy,
        greaterThanOrEqualTo(button.bottom),
      );

      // Another project, from its name: the line says it, and Home is told.
      await menu(find.text('svc-auth'));
      await menu(find.text('web-admin'));
      expect(fixture.picked, ['web-admin']);
      expect(find.text('web-admin'), findsOneWidget);

      // A folder above, from the path: searched at once, in place of the
      // project's own.
      await menu(path);
      host.commands.clear();
      await menu(find.text('~/edot'));
      expect(fixture.controller.root, '/home/me/edot');
      expect(searched('/home/me/edot'), hasLength(1));
      // And back, which searches the old one again.
      host.commands.clear();
      await _tap(tester, find.byTooltip('Back to the previous folder'));
      expect(searched(_web), hasLength(1));

      // ⋮ is the tree's sheet. What it makes is made in the tree.
      await menu(more);
      expect(find.text('Show hidden files'), findsOneWidget);
      await menu(find.text('New file…'));
      expect(fixture.controller.mode, FilesSearchMode.name);
      expect(find.byType(FilesNameField), findsOneWidget);
    });

    testWidgets('a phone searches every project, as a desktop does', (
      tester,
    ) async {
      final host = _Host();
      final fixture = await _pump(tester, host: host)
        ..phone = true
        ..width = 393;
      await _show(tester, fixture);

      await _search(tester, 'rate');

      expect(find.text('3 results in 2 projects'), findsOneWidget);
      expect(_rowNamed('middleware.go'), findsOneWidget);
    });

    testWidgets('a stopped search leaves no process (the fake host sees the '
        'kill)', (tester) async {
      final host = _Host()..holdSearches = true;
      final fixture = await _pump(
        tester,
        host: host,
        projects: [
          for (var i = 0; i < 6; i++)
            AgentProject(id: 'p$i', name: 'p$i', path: '/p$i'),
        ],
      );
      await _search(tester, 'x');
      expect(host.cancelled, 0);

      fixture.controller.stopSearch();
      await _frames(tester);

      // Every command running is ended, and those waiting never start.
      expect(host.cancelled, FilesModeController.parallel);
      expect(host.held, hasLength(FilesModeController.parallel));
    });

    testWidgets('a host that drops stops the search; retry runs it again', (
      tester,
    ) async {
      final host = _Host()..holdSearches = true;
      final fixture = await _pump(tester, host: host);
      await _search(tester, 'rateLimit');

      host.connected = false;
      // Ended without its last line.
      unawaited(host.held[0].close());
      await _frames(tester);

      expect(find.text('Search stopped'), findsOneWidget);
      expect(find.text('dev-box dropped during the search.'), findsOneWidget);
      expect(fixture.controller.hostDropped.value, isTrue);
      expect(host.cancelled, 3);

      host.holdSearches = false;
      await _tap(tester, find.bySemanticsLabel('Retry'));

      expect(host.reconnects, 1);
      expect(find.text('3 results in 2 projects'), findsOneWidget);
      expect(fixture.controller.hostDropped.value, isFalse);
    });

    testWidgets('a command that fails on a live host did not finish', (
      tester,
    ) async {
      final host = _Host()..holdSearches = true;
      final fixture = await _pump(tester, host: host);
      await _search(tester, 'rateLimit');

      host.held[0].addError(StateError('boom'));
      await _frames(tester);

      expect(find.text('Search stopped'), findsOneWidget);
      expect(
        find.text('The search on dev-box did not finish.'),
        findsOneWidget,
      );
      expect(fixture.controller.hostDropped.value, isFalse);
      await _tap(tester, find.bySemanticsLabel('Retry'));
      expect(host.reconnects, 0);
    });
  });

  group('a host with no sh', () {
    testWidgets('is not supported yet', (tester) async {
      await _pump(tester, sh: false);

      expect(
        find.text('Files on a Windows host are not supported yet.'),
        findsOneWidget,
      );
    });

    testWidgets('nor is one whose home is a drive', (tester) async {
      final host = _Host();
      host.browser.home = '/C:/Users/me';
      await _pump(tester, host: host);

      expect(
        find.text('Files on a Windows host are not supported yet.'),
        findsOneWidget,
      );
      expect(host.browser.listed, isEmpty);
    });
  });

  testWidgets('the view comes back as it was left', (tester) async {
    final fixture = await _pump(tester);
    await _tap(tester, _rowNamed('internal'));

    await tester.pumpWidget(const SizedBox());
    await _show(tester, fixture);

    expect(_rowNamed('limiter.go'), findsOneWidget);
    expect(
      fixture.host.browser.listed.where((path) => path == _auth),
      hasLength(1),
    );
  });

  testWidgets('a read that ends after the controller has gone is dropped', (
    tester,
  ) async {
    final host = _Host();
    host.browser.held[_auth] = Completer();
    final controller = FilesModeController(
      host: host.asFilesHost(),
      projects: _projects,
      projectId: 'svc-auth',
      workspaceName: 'edot',
    );
    final read = controller.open();
    controller.dispose();

    host.browser.held.remove(_auth)!.complete();
    await read;

    expect(tester.takeException(), isNull);
  });

  testWidgets('another workspace brings its own tree', (tester) async {
    final first = await _pump(tester);
    final host = _Host();
    host.browser.dirs['/srv/api'] = [_file('/srv/api/main.go')];
    final other = FilesModeController(
      host: host.asFilesHost(),
      projects: const [AgentProject(id: 'api', name: 'api', path: '/srv/api')],
      projectId: 'api',
      workspaceName: 'other',
    );
    addTearDown(other.dispose);
    expect(other.projectId, 'api');

    await _show(tester, _Fixture(host, other));

    expect(_rowNamed('main.go'), findsOneWidget);
    expect(_rowNamed('gateway.go'), findsNothing);
    // The first is no longer listened to.
    await first.controller.refresh();
    await _frames(tester);
    expect(tester.takeException(), isNull);
  });

  group('one tree for the workspace', () {
    int depth(WidgetTester tester, String name) => _row(tester, name).depth;

    /// Whether the host was asked anything about [folder].
    bool asked(_Host host, String folder) =>
        host.browser.listed.contains(folder) ||
        host.commands.any((c) => c.contains("sh '$folder'"));

    Future<void> menu(WidgetTester tester, Finder row) async {
      await tester.longPress(row);
      await _frames(tester);
      // A menu grows open; its rows take no tap until it has.
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> pick(WidgetTester tester, String action) async {
      await _tap(tester, find.text(action));
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> name(WidgetTester tester, String name) async {
      await tester.enterText(find.byType(TextField).last, name);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _frames(tester);
    }

    testWidgets(
      'the projects with no row of the workspace over them, the current '
      'one open, and a shut one asked nothing',
      (tester) async {
        final fixture = await _pump(tester, projects: _apart);
        final host = fixture.host;

        expect(_rowNamed('edot'), findsNothing);
        expect(depth(tester, 'svc-auth'), 0);
        expect(depth(tester, 'internal'), 1);
        for (final project in ['svc-order', 'infra']) {
          expect(depth(tester, project), 0);
          expect(_row(tester, project).chevron, SidebarChevron.closed);
        }
        expect(find.text('Search in edot'), findsOneWidget);
        expect(asked(host, _order), isFalse);
        expect(asked(host, _infra), isFalse);
        // Nor by Refresh.
        await _more(tester, 'Refresh');
        expect(asked(host, _infra), isFalse);

        await _tap(tester, _rowNamed('infra'));

        expect(depth(tester, 'main.tf'), 1);
        expect(asked(host, _infra), isTrue);
        expect(asked(host, _order), isFalse);
        expect(_rowNamed('gateway.go'), findsOneWidget);

        await _tap(tester, _rowNamed('infra'));
        expect(_rowNamed('main.tf'), findsNothing);
      },
    );

    testWidgets('one project shows what it holds under the head, and its name '
        'is said once', (tester) async {
      await _pump(tester, projects: const [_Projects.one]);

      expect(_rowNamed('edot'), findsNothing);
      expect(_rowNamed('svc-auth'), findsNothing);
      expect(find.text('SVC-AUTH'), findsOneWidget);
      expect(depth(tester, 'internal'), 0);
      expect(find.text('Search in svc-auth'), findsOneWidget);

      await _type(tester, 'lim');
      expect(_rowNamed('svc-auth'), findsNothing);
      expect(depth(tester, 'internal'), 0);
      expect(depth(tester, 'limiter.go'), 1);
    });

    testWidgets('a missing folder says so under its own root, and holds up '
        'nothing', (tester) async {
      final host = _Host();
      host.browser.refused.add(_auth);
      host.browser.held[_infra] = Completer();
      final fixture = await _pump(tester, host: host, projects: _apart);
      // The missing one is the current one.
      expect(find.text('Could not read ~/edot/svc-auth'), findsOneWidget);
      expect(fixture.controller.hostDropped.value, isFalse);

      // One still on its way holds up no other.
      await _tap(tester, _rowNamed('infra'));
      await _tap(tester, _rowNamed('svc-order'));

      expect(_row(tester, 'infra').chevron, SidebarChevron.loading);
      expect(_rowNamed('middleware.go'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Could not read ~/edot/svc-auth')).dy,
        lessThan(tester.getTopLeft(_rowNamed('svc-order')).dy),
      );
      host.browser.held.remove(_infra)!.complete();
      await _frames(tester);
    });

    testWidgets('a name is looked for in every project, each match under its '
        'own', (tester) async {
      final host = _Host()..otherFiles[_infra] = ['limits.tf', 'JEND'];
      await _pump(tester, host: host, projects: _apart);

      await _type(tester, 'lim');

      expect(depth(tester, 'svc-auth'), 0);
      expect(depth(tester, 'infra'), 0);
      expect(_rowNamed('svc-order'), findsNothing);
      expect(
        tester.getTopLeft(_rowNamed('limits.tf')).dy,
        greaterThan(tester.getTopLeft(_rowNamed('infra')).dy),
      );
      expect(find.text("3 files match 'lim' in edot"), findsOneWidget);
    });

    testWidgets('a project cannot be renamed or deleted', (tester) async {
      await _pump(tester, projects: _apart);

      await menu(tester, _rowNamed('svc-auth'));
      expect(find.text('New file…'), findsOneWidget);
      expect(find.text('Rename…'), findsNothing);
      expect(find.text('Delete…'), findsNothing);
      await tester.tapAt(const Offset(700, 500));
      await _frames(tester);

      // A folder inside one has both.
      await menu(tester, _rowNamed('internal'));
      expect(find.text('Rename…'), findsOneWidget);
      expect(find.text('Delete…'), findsOneWidget);
    });

    testWidgets('a file action lands in the project of its row', (
      tester,
    ) async {
      final fixture = await _pump(tester, projects: _apart);
      final host = fixture.host;

      // A shut project: its root is found, and it opens.
      await menu(tester, _rowNamed('infra'));
      expect(host.browser.listed, isNot(contains(_infra)));
      await pick(tester, 'New file…');
      host.statusOf[_infra] = ['? vars.tf'];
      await name(tester, 'vars.tf');

      expect(host.browser.contents, contains('$_infra/vars.tf'));
      expect(host.browser.contents, isNot(contains('$_auth/vars.tf')));
      // And it is that project's git that is asked again.
      expect(_row(tester, 'vars.tf').git, SidebarGit.added);
      expect(depth(tester, 'vars.tf'), 1);
      // The selected project is still the selected one.
      expect(fixture.controller.projectId, 'svc-auth');

      await menu(tester, _rowNamed('main.tf'));
      host.statusOf[_infra] = ['1 .M N... 100644 100644 100644 a b vars.tf'];
      await pick(tester, 'Delete…');
      await pick(tester, 'Delete');

      expect(host.browser.deleted, ['$_infra/main.tf']);
      expect(_row(tester, 'vars.tf').git, SidebarGit.modified);
    });

    testWidgets('git marks every project, and keeps a deleted file struck', (
      tester,
    ) async {
      final host = _Host()
        ..statusOf[_order] = [
          '1 .M N... 100644 100644 100644 a b middleware.go',
          '1 .D N... 100644 100644 000000 a b gone.go',
        ];
      final fixture = await _pump(tester, host: host, projects: _apart);

      await _tap(tester, _rowNamed('svc-order'));

      expect(_row(tester, 'middleware.go').git, SidebarGit.modified);
      expect(_row(tester, 'gone.go').git, SidebarGit.deleted);
      expect(tester.widget<Text>(find.text('D')).style!.color, isNotNull);
      // At the right edge, in the other letters' column.
      expect(
        tester.getTopRight(find.text('D')).dx,
        tester.getTopRight(find.text('M').first).dx,
      );
      // Nothing to open, rename or delete.
      expect(_row(tester, 'gone.go').onTap, isNull);
      await menu(tester, _rowNamed('gone.go'));
      expect(find.text('Copy path'), findsOneWidget);
      expect(find.text('Delete…'), findsNothing);
      expect(fixture.opened, isEmpty);
    });
  });

  group('the workspace over what the agent used', () {
    final used = find.textContaining('Used by this agent (');
    Finder fold([String name = 'edot']) => find.bySemanticsLabel('Fold $name');
    Finder unfold([String name = 'edot']) =>
        find.bySemanticsLabel('Unfold $name');

    AgentPane pane(int read) => AgentPane(
      subAgents: const [],
      changed: const [],
      read: [for (var i = 0; i < read; i++) '$_auth/used$i.go'],
      root: _auth,
      onOpenSub: (_) {},
      onStop: (_) {},
      onOpenAgent: (_) {},
      onOpenPeer: (_) {},
      onDiff: (_) {},
      onOpen: (_) {},
    );

    Future<_Fixture> pumpUsed(
      WidgetTester tester, {
      int read = 1,
      _Host? host,
      bool phone = false,
    }) async {
      final fake = host ?? _Host();
      final controller = FilesModeController(
        host: fake.asFilesHost(),
        projects: _projects,
        projectId: 'svc-auth',
        workspaceName: 'edot',
      );
      addTearDown(controller.dispose);
      final fixture = _Fixture(fake, controller)
        ..phone = phone
        ..below = AgentUsedSection(
          pane: pane(read),
          shut: <String>{},
          touch: phone,
        );
      await _show(tester, fixture);
      return fixture;
    }

    /// Sixty files over the folder's own.
    _Host full() {
      final host = _Host();
      host.browser.dirs[_auth] = [
        for (var i = 0; i < 60; i++)
          _file('$_auth/f${'$i'.padLeft(2, '0')}.go'),
      ];
      return host;
    }

    double top(WidgetTester tester, Finder finder) =>
        tester.getTopLeft(finder).dy;

    /// The used section starts where the head ends, whose tallest are its
    /// buttons.
    void expectUnderHead(WidgetTester tester) {
      expect(
        top(tester, find.byType(AgentUsedSection)),
        tester.getBottomLeft(find.byTooltip('Tree actions')).dy,
      );
    }

    testWidgets('the search box, the workspace with its tree, then the section '
        'at the bottom', (tester) async {
      await pumpUsed(tester);

      expect(
        top(tester, find.byType(TextField)),
        lessThan(top(tester, _head())),
      );
      expect(
        top(tester, _head()),
        lessThan(top(tester, _rowNamed('internal'))),
      );
      expect(top(tester, _rowNamed('gateway.go')), lessThan(top(tester, used)));
      // The tree takes the room: the section ends the panel.
      expect(
        tester.getBottomLeft(find.byType(AgentUsedSection)).dy,
        closeTo(tester.getBottomLeft(find.byType(FilesMode)).dy, 1),
      );
    });

    testWidgets('the arrow folds the tree and the section moves up under the '
        'head, the name still opening its menu', (tester) async {
      await pumpUsed(tester);

      await _tap(tester, fold());

      expect(_rowNamed('gateway.go'), findsNothing);
      expect(_rowNamed('used0.go'), findsOneWidget);
      expectUnderHead(tester);
      for (final name in ['New file', 'New folder', 'Tree actions']) {
        expect(find.byTooltip(name), findsOneWidget);
      }
      await _open(tester, _head());
      expect(find.text('Search file contents…'), findsOneWidget);
      await tester.tapAt(const Offset(600, 500));
      await _frames(tester);

      await _tap(tester, unfold());
      expect(_rowNamed('gateway.go'), findsOneWidget);
    });

    testWidgets('each folds on its own, and both folded leave two headers', (
      tester,
    ) async {
      await pumpUsed(tester);

      await _tap(tester, used);
      expect(_rowNamed('used0.go'), findsNothing);
      expect(_rowNamed('gateway.go'), findsOneWidget);
      // Still at the bottom.
      expect(
        tester.getBottomLeft(find.byType(AgentUsedSection)).dy,
        closeTo(tester.getBottomLeft(find.byType(FilesMode)).dy, 1),
      );

      await _tap(tester, fold());
      expect(_rowNamed('gateway.go'), findsNothing);
      expect(_rowNamed('used0.go'), findsNothing);
      expectUnderHead(tester);
    });

    testWidgets('a hairline parts the open tree from the section, and only '
        'then', (tester) async {
      final fixture = await pumpUsed(tester, host: full());
      final line = find.byType(TuiDivider);

      expect(line, findsOneWidget);
      expect(
        tester.getRect(line).bottom,
        lessThan(top(tester, find.byType(AgentUsedSection))),
      );
      expect(
        tester.getRect(find.byType(ListView).first).bottom,
        lessThan(tester.getRect(line).top),
      );

      await _tap(tester, fold());
      expect(line, findsNothing);
      await _tap(tester, unfold());
      expect(line, findsOneWidget);

      fixture.below = null;
      await _show(tester, fixture);
      expect(line, findsNothing);
    });

    testWidgets('with the tree folded, the section takes all the height left', (
      tester,
    ) async {
      await pumpUsed(tester, read: 40);
      await _tap(tester, fold());

      final panel = tester.getRect(find.byType(FilesMode));
      final section = tester.getRect(find.byType(AgentUsedSection));
      expectUnderHead(tester);
      expect(section.bottom, closeTo(panel.bottom, 1));
      expect(section.height, greaterThan(panel.height * 0.8));
      expect(tester.takeException(), isNull);

      await _tap(tester, unfold());
      expect(
        tester.getSize(find.byType(AgentUsedSection)).height,
        closeTo(panel.height * 0.4, 1),
      );
    });

    testWidgets('a folded tree\'s rows are not built again', (tester) async {
      var asked = 0;
      Color? colour(String project) {
        asked++;
        return null;
      }

      final fixture = await pumpUsed(tester);
      await _show(tester, fixture, colourOf: colour);
      expect(asked, greaterThan(0));
      await _tap(tester, fold());

      asked = 0;
      await _show(tester, fixture, colourOf: colour);
      expect(asked, 0);

      // What the folded tree was left with is what was last built.
      await _tap(tester, unfold());
      expect(asked, greaterThan(0));
      expect(_rowNamed('gateway.go'), findsOneWidget);
    });

    testWidgets('a name being typed is as it was after a fold', (tester) async {
      // A phone's field: a press elsewhere does not cancel it.
      final fixture = await pumpUsed(tester, phone: true);
      unawaited(
        fixture.controller.startNew(FilesEditKind.newFile, _auth, 'svc-auth'),
      );
      await _frames(tester);
      await tester.enterText(
        find.descendant(
          of: find.byType(FilesNameField),
          matching: find.byType(TextField),
        ),
        'half.go',
      );
      await _frames(tester);

      await _tap(tester, fold());
      expect(find.byType(FilesNameField), findsNothing);
      await _tap(tester, unfold());

      expect(find.widgetWithText(FilesNameField, 'half.go'), findsOneWidget);
    });

    testWidgets('a terminal\'s folder followed while folded is in view when '
        'the tree opens', (tester) async {
      final host = _Host();
      host.browser.dirs[_auth] = [
        for (var i = 0; i < 60; i++) _dir('$_auth/d${'$i'.padLeft(2, '0')}'),
      ];
      host.browser.dirs['$_auth/d50'] = [];
      final fixture = await pumpUsed(tester, host: host);
      await _tap(tester, fold());

      unawaited(fixture.controller.follow('$_auth/d50'));
      await _frames(tester);
      expect(fixture.controller.treeShut, isTrue);
      await _tap(tester, unfold());

      expect(_rowNamed('d50').hitTestable(), findsOneWidget);
    });

    testWidgets('with sixty files and many used, its header stays in view and '
        'it takes two fifths at most, scrolling by itself', (tester) async {
      await pumpUsed(tester, read: 40, host: full());

      final panel = tester.getRect(find.byType(FilesMode));
      final section = tester.getRect(find.byType(AgentUsedSection));
      expect(section.bottom, closeTo(panel.bottom, 1));
      expect(section.height, closeTo(panel.height * 0.4, 1));
      expect(used.hitTestable(), findsOneWidget);
      expect(_rowNamed('f59.go'), findsNothing);
      // The tree is the list that scrolls under it, and it under its header.
      final at = top(tester, used);
      final last = _rowNamed('used39.go');
      await tester.dragUntilVisible(
        last,
        find.descendant(
          of: find.byType(AgentUsedSection),
          matching: find.byType(SingleChildScrollView),
        ),
        const Offset(0, -100),
      );
      await _frames(tester);
      expect(top(tester, used), at);
      expect(tester.takeException(), isNull);
    });

    testWidgets('what was open, picked, scrolled to and on its way is as it '
        'was when the tree opens again', (tester) async {
      final host = full();
      host.browser.dirs[_auth]!.insert(0, _dir('$_auth/internal'));
      final fixture = await pumpUsed(tester, host: host);
      await _tap(tester, _rowNamed('internal'));
      await _tap(tester, _rowNamed('limiter.go'));
      final sent = Completer<void>();
      addTearDown(transfers.clearFinished);
      final job = FilesJob(upload: true, anchor: _auth, name: 'big.bin');
      unawaited(
        transfers.run(
          name: job.name,
          host: 'dev-box',
          direction: TransferDirection.upload,
          work: (transfer) {
            fixture.controller.attach(job, transfer);
            return sent.future;
          },
        ),
      );
      await _frames(tester);
      await tester.drag(find.byType(ListView).first, const Offset(0, -200));
      await _frames(tester);
      final at = fixture.controller.scroll;
      expect(at, greaterThan(0));
      final rowAt = top(tester, _rowNamed('f10.go'));

      await _tap(tester, fold());
      expect(_rowNamed('f10.go'), findsNothing);
      await _tap(tester, unfold());

      expect(fixture.controller.scroll, at);
      expect(top(tester, _rowNamed('f10.go')), rowAt);
      expect(fixture.controller.isExpanded('$_auth/internal'), isTrue);
      expect(fixture.controller.selected, '$_auth/internal/limiter.go');
      expect(fixture.controller.jobs, hasLength(1));
      sent.complete();
      await _frames(tester);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a content search keeps its results over a fold', (
      tester,
    ) async {
      final fixture = await pumpUsed(tester);
      await _search(tester, 'rateLimit');
      expect(find.textContaining('results'), findsWidgets);

      final asked = fixture.host.commands.length;

      await _tap(tester, fold());
      expect(find.textContaining('results'), findsNothing);
      await _tap(tester, unfold());
      expect(find.textContaining('results'), findsWidgets);
      // Not searched again.
      expect(fixture.host.commands.length, asked);
    });

    testWidgets('typing in the search opens the tree', (tester) async {
      final fixture = await pumpUsed(tester);
      await _tap(tester, fold());
      await _type(tester, 'gate');
      expect(fixture.controller.treeShut, isFalse);
      expect(_rowNamed('gateway.go'), findsOneWidget);

      await _tap(tester, fold());
      await _tap(tester, find.text('Content'));
      expect(fixture.controller.treeShut, isTrue);
      await _type(tester, 'rate');
      expect(fixture.controller.treeShut, isFalse);
      await tester.pump(FilesModeController.debounce);
      await _frames(tester);
    });

    for (final button in ['New file', 'New folder']) {
      testWidgets('$button opens the tree for its name field', (tester) async {
        final fixture = await pumpUsed(tester);
        await _tap(tester, fold());

        await _tap(tester, find.byTooltip(button));

        expect(fixture.controller.treeShut, isFalse);
        expect(find.byType(FilesNameField), findsOneWidget);
      });
    }

    testWidgets('a file revealed, a terminal\'s folder shown or a search asked '
        'for opens the tree', (tester) async {
      final fixture = await pumpUsed(tester);
      final files = fixture.controller;
      for (final (name, ask) in [
        (
          'reveal',
          () => files.reveal('$_auth/internal/limiter.go', 'svc-auth'),
        ),
        ('show folder', () => files.hangAt('svc-auth', '$_auth/internal')),
        ('search', () async => files.searchContent()),
      ]) {
        files.toggleTree();
        await _frames(tester);
        unawaited(ask());
        await _frames(tester);
        expect(files.treeShut, isFalse, reason: name);
      }
    });

    testWidgets('folds are kept for each workspace', (tester) async {
      final first = await pumpUsed(tester);
      await _tap(tester, used);
      await _tap(tester, fold());

      final second = await pumpUsed(tester);
      expect(_rowNamed('gateway.go'), findsOneWidget);
      expect(_rowNamed('used0.go'), findsOneWidget);

      first.below = second.below;
      await _show(tester, first);
      expect(_rowNamed('gateway.go'), findsNothing);
      expect(_rowNamed('used0.go'), findsNothing);
    });

    testWidgets('a phone has the same order and folds', (tester) async {
      await pumpUsed(tester, phone: true);
      final path = find.byKey(const ValueKey('files-path'));
      expect(top(tester, find.byType(TextField)), lessThan(top(tester, path)));
      expect(top(tester, path), lessThan(top(tester, _rowNamed('gateway.go'))));
      expect(top(tester, _rowNamed('gateway.go')), lessThan(top(tester, used)));
      final arrow = find.descendant(
        of: find.ancestor(of: path, matching: find.byType(SidebarRow)),
        matching: find.byIcon(Icons.keyboard_arrow_down),
      );
      // The arrow is the first thing in the row, and a finger's height.
      expect(tester.getRect(arrow.first).left, lessThan(10));
      expect(
        tester
            .getSize(
              find
                  .ancestor(of: arrow.first, matching: find.byType(InkWell))
                  .first,
            )
            .height,
        SidebarRow.touchHeight,
      );

      await _tap(tester, fold());
      expect(_rowNamed('gateway.go'), findsNothing);
      await _tap(tester, used);
      expect(_rowNamed('used0.go'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('folders wear their project\'s colour', () {
    const teal = Color(0xFF3FE6F2);
    const pale = Color(0xFFF0FFB0);
    final colours = <String, Color?>{'svc-auth': teal, 'svc-order': pale};

    Color ink(
      WidgetTester tester,
      String row, [
      IconData icon = Icons.folder_outlined,
    ]) => tester
        .widget<Icon>(
          find.descendant(of: _rowNamed(row), matching: find.byIcon(icon)),
        )
        .color!;

    TermulPalette palette(WidgetTester tester) =>
        TermulThemeData.of(tester.element(find.byType(FilesMode))).palette;

    Color worn(WidgetTester tester, Color picked) =>
        tuiProjectInk(tester.element(find.byType(FilesMode)), picked);

    _Host nested() {
      final host = _Host();
      host.browser.dirs['$_auth/internal'] = [
        _dir('$_auth/internal/deep'),
        _file('$_auth/internal/limiter.go'),
      ];
      host.browser.dirs['$_order/pkg'] = [];
      host.browser.dirs[_order] = [_dir('$_order/pkg')];
      return host;
    }

    Future<_Fixture> pumpColoured(WidgetTester tester) =>
        _pump(tester, host: nested(), colourOf: (id) => colours[id]);

    testWidgets('at any depth, each project its own, files and marks as they '
        'were', (tester) async {
      await pumpColoured(tester);
      await _tap(tester, _rowNamed('internal'));
      await _tap(tester, _rowNamed('svc-order'));

      expect(ink(tester, 'svc-auth'), worn(tester, teal));
      expect(ink(tester, 'internal'), worn(tester, teal));
      expect(ink(tester, 'deep'), worn(tester, teal));
      expect(ink(tester, 'svc-order'), worn(tester, pale));
      expect(ink(tester, 'pkg'), worn(tester, pale));
      expect(
        ink(tester, 'gateway.go', Icons.insert_drive_file_outlined),
        palette(tester).muted,
      );
      expect(_row(tester, 'gateway.go').colour, isNull);
      expect(_row(tester, 'limiter.go').git, SidebarGit.modified);
    });

    testWidgets('it is asked a few times a project a build, however many the '
        'folders', (tester) async {
      final names = [for (var i = 0; i < 200; i++) 'd${'$i'.padLeft(3, '0')}'];
      final host = _Host()
        ..files = [for (final name in names) '$name/', 'JEND'];
      host.browser.dirs[_auth] = [
        for (final name in names) _dir('$_auth/$name'),
      ];
      final asked = <String, int>{};
      Color? colour(String project) {
        asked[project] = (asked[project] ?? 0) + 1;
        return teal;
      }

      final fixture = await _pump(tester, host: host, colourOf: colour);
      Future<void> built() async {
        asked.clear();
        await _show(tester, fixture, colourOf: colour);
        expect(asked['svc-auth'], greaterThan(0));
        for (final MapEntry(key: project, value: times) in asked.entries) {
          expect(times, lessThanOrEqualTo(3), reason: project);
        }
      }

      await built();
      expect(ink(tester, 'd000'), worn(tester, teal));
      await _type(tester, 'd1');
      expect(ink(tester, 'd100'), worn(tester, teal));
      await built();
    });

    testWidgets('a colour changed while the tree shows is worn at once', (
      tester,
    ) async {
      final fixture = await pumpColoured(tester);
      expect(ink(tester, 'internal'), worn(tester, teal));

      await _show(tester, fixture, colourOf: (_) => const Color(0xFFE0407A));

      expect(ink(tester, 'internal'), worn(tester, const Color(0xFFE0407A)));
    });

    testWidgets('one project, its contents at the top', (tester) async {
      await _pump(
        tester,
        projects: const [_Projects.one],
        colourOf: (_) => teal,
      );
      expect(ink(tester, 'internal'), worn(tester, teal));
    });

    testWidgets('in what a name filter finds', (tester) async {
      final fixture = await pumpColoured(tester);
      await _type(tester, 'limiter');

      expect(ink(tester, 'internal'), worn(tester, teal));
      expect(fixture.controller.mode, FilesSearchMode.name);
    });

    testWidgets('with no colour picked, the accent as before', (tester) async {
      await _pump(tester);
      expect(ink(tester, 'internal'), palette(tester).accent);
      expect(ink(tester, 'svc-auth'), palette(tester).accent);
    });

    testWidgets('a folder being renamed or made keeps it', (tester) async {
      await pumpColoured(tester);
      Color field() => tester
          .widget<Icon>(
            find.descendant(
              of: find.byType(FilesNameField),
              matching: find.byIcon(Icons.folder_outlined),
            ),
          )
          .color!;

      await _tap(tester, find.byTooltip('New folder'));

      expect(
        field(),
        tuiProjectInk(
          tester.element(find.byType(FilesNameField)),
          teal,
          on: palette(tester).bg,
        ),
      );
    });

    for (final theme in [TermulPalette.paper, TermulPalette.paperDark]) {
      testWidgets('reads at 3:1 or more on the panel and on a picked row, '
          '${theme.isLight ? 'light' : 'dark'}', (tester) async {
        for (final picked in [
          teal,
          pale,
          const Color(0xFF101840),
          const Color(0xFF808080),
          const Color(0xFFE0407A),
        ]) {
          final controller = FilesModeController(
            host: nested().asFilesHost(),
            projects: _projects,
            projectId: 'svc-auth',
            workspaceName: 'edot',
          );
          addTearDown(controller.dispose);
          await tester.pumpWidget(
            MaterialApp(
              theme: jeanshTheme(theme),
              home: Scaffold(
                body: FilesMode(
                  controller: controller,
                  colourOf: (_) => picked,
                  onOpenFile: (path, {line, highlight}) {},
                ),
              ),
            ),
          );
          await _frames(tester);
          final p = palette(tester);
          final panel = Theme.of(tester.element(find.byType(FilesMode)))
              .scaffoldBackgroundColor;
          for (final ground in [panel, Color.alphaBlend(p.selection, panel)]) {
            expect(
              tuiContrast(ink(tester, 'internal'), ground),
              greaterThanOrEqualTo(3),
              reason: '$picked on $ground',
            );
          }
        }
      });
    }
  });

  testWidgets('taps are logged by fixed words, never by what was tapped', (
    tester,
  ) async {
    await _pump(tester);

    await _tap(tester, _rowNamed('gateway.go'));

    expect(appLog.current, contains('tap File (files)'));
    expect(appLog.current, contains('action files open'));
    expect(appLog.current, isNot(contains('gateway')));
  });
}

abstract final class _Projects {
  static const one = AgentProject(
    id: 'svc-auth',
    name: 'svc-auth',
    path: '~/edot/svc-auth',
  );
}
