import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/telemetry/app_log.dart';
import 'package:sshbox/src/ui/settings_page.dart' show showDotfiles;
import 'package:sshbox/src/ui/v2/files_mode.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

import 'fake_file_browser.dart';

const _auth = '/home/me/edot/svc-auth';
const _order = '/home/me/edot/svc-order';
const _web = '/home/me/edot/web-admin';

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
  };

  /// Folders [list] refuses.
  final refused = <String>{};

  /// Folders whose listing waits for this.
  final held = <String, Completer<void>>{};

  final listed = <String>[];

  @override
  Future<String> resolveHome() async => home;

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
      return Stream.fromIterable(status);
    }
    if (command.contains('find . ')) {
      final answer = files;
      if (answer == null) return Stream.error(StateError('gone'));
      return Stream.fromIterable(answer);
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
    browser: () => browser,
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
}

Future<_Fixture> _pump(
  WidgetTester tester, {
  _Host? host,
  bool sh = true,
  String? activePath,
  List<AgentProject> projects = _projects,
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
  await _show(tester, fixture, activePath: activePath);
  return fixture;
}

Future<void> _show(
  WidgetTester tester,
  _Fixture fixture, {
  String? activePath,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 236,
            child: FilesMode(
              controller: fixture.controller,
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

      expect(find.text('Reading ~/edot/svc-auth…'), findsOneWidget);
      expect(find.byType(SidebarSpinner), findsNWidgets(2));

      host.browser.held.remove(_auth)!.complete();
      await _frames(tester);

      expect(find.text('svc-auth'), findsOneWidget);
      expect(find.text('~/edot/svc-auth'), findsOneWidget);
      // The refresh button sits at the row's right edge.
      expect(
        tester.getTopRight(find.byTooltip('Refresh')).dx,
        tester.getTopRight(find.byType(FilesMode)).dx,
      );
      expect(_row(tester, 'internal').chevron, SidebarChevron.closed);
      expect(_row(tester, 'gateway.go').mark, 'A');
      expect(_rowNamed('.env'), findsNothing);
      // Only this project's tree.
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
      expect(_row(tester, 'limiter.go').depth, 1);
      expect(_row(tester, 'limiter.go').mark, 'M');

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

      await _tap(tester, find.byTooltip('Refresh'));

      expect(find.byTooltip('Refresh'), findsNothing);
      expect(find.byType(SidebarSpinner), findsOneWidget);
      expect(_rowNamed('limiter.go'), findsOneWidget);

      browser.held.remove(_auth)!.complete();
      await _frames(tester);

      expect(_row(tester, 'new.go').mark, 'A');
      expect(_rowNamed('limiter.go'), findsNothing);
      expect(find.byTooltip('Refresh'), findsOneWidget);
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

  group('the header', () {
    testWidgets('switches project from the list Home has', (tester) async {
      final fixture = await _pump(tester);

      await _tap(tester, find.text('svc-auth'));
      // The menu grows open; its last rows take no tap until it has.
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('PROJECTS IN EDOT'), findsOneWidget);
      expect(find.text('svc-order'), findsOneWidget);
      expect(find.text('web-admin'), findsOneWidget);
      await _tap(tester, find.text('svc-order'));

      expect(fixture.picked, ['svc-order']);
      expect(_rowNamed('middleware.go'), findsOneWidget);
      expect(_rowNamed('gateway.go'), findsNothing);
      // A folder outside home is said whole.
      expect(find.text('~/edot/svc-order'), findsOneWidget);
    });

    testWidgets('the shell can change the workspace and the project', (
      tester,
    ) async {
      final fixture = await _pump(tester);

      fixture.controller.update(const [
        AgentProject(id: 'api', name: 'api', path: '/srv/api'),
      ], 'api');
      await _frames(tester);

      expect(find.text('/srv/api'), findsOneWidget);
      expect(find.text('This folder is empty'), findsOneWidget);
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
      expect(find.text("2 files match 'LIM' in svc-auth"), findsOneWidget);

      showDotfiles.value = true;
      await _frames(tester);
      // Folders first, then names.
      expect(_rowNamed('.cache'), findsOneWidget);
      expect(
        tester.getTopLeft(_rowNamed('.cache')).dy,
        lessThan(tester.getTopLeft(_rowNamed('internal')).dy),
      );
      expect(find.text("3 files match 'LIM' in svc-auth"), findsOneWidget);

      await _type(tester, 'gate');
      expect(find.text("1 file matches 'gate' in svc-auth"), findsOneWidget);
      await _tap(tester, _rowNamed('gateway.go'));
      expect(fixture.opened.single.path, '$_auth/gateway.go');

      await _tap(tester, find.byTooltip('Clear'));
      expect(_rowNamed('tmp'), findsOneWidget);
      // Read once, however much is typed.
      expect(
        fixture.host.commands.where((c) => c.contains('find . ')),
        hasLength(1),
      );
    });

    testWidgets('says when nothing matches', (tester) async {
      await _pump(tester);

      await _type(tester, 'zzz');

      expect(find.text("No files match 'zzz' in svc-auth"), findsOneWidget);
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

      await _tap(tester, find.byTooltip('Refresh'));

      expect(_rowNamed('lima.txt'), findsOneWidget);
    });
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
      expect(find.byTooltip('Refresh'), findsNothing);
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
