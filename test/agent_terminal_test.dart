import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_focus.dart';
import 'package:sshbox/src/agent/agent_layout.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/agent/agent_terminal.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';
import 'package:xterm2/xterm.dart';

import 'fake_agent_host.dart';

const _host = HostProfile(
  id: 'box',
  label: 'dev box',
  host: 'box.example',
  username: 'me',
  agentMode: true,
);

Map<String, dynamic> _ws() => {
  'v': 2,
  'id': 'blur',
  'name': 'blurface',
  'projects': [
    {
      'id': 'svc',
      'name': 'svc',
      'path': '/srv/svc',
      'tabs': [
        {'id': 'svc-a', 'name': 'a', 'session': 's1'},
        {'id': 'svc-b', 'name': 'b', 'session': 's2'},
      ],
    },
    {
      'id': 'media',
      'name': 'media',
      'path': '/srv/media',
      'tabs': [
        {'id': 'media-c', 'name': 'c', 'session': 's3'},
      ],
    },
  ],
  'updated': 'u0',
  'by': 'x',
};

/// The host's tmux, as far as the terminals use it: sessions with a title and
/// what runs in them. Several devices share one.
class _Tmux {
  final sessions = <String, ({String title, String running})>{};
  final created = <String>[];
  final killed = <String>[];

  List<String> _args(String command) => [
    for (final m in RegExp(
      r"'((?:[^']|'\\'')*)'",
    ).allMatches(command.substring(command.lastIndexOf("' sh ") + 5)))
      m.group(1)!.replaceAll(r"'\''", "'"),
  ];

  Future<String> run(String command) async {
    if (command.contains('list-sessions')) {
      return [for (final e in sessions.entries) '${e.key} ${e.value.title}']
          .join('\n');
    }
    final a = _args(command);
    if (command.contains('new-session -d')) {
      sessions[a[0]] = (title: '', running: 'zsh');
      created.add(a[0]);
      return 'ok';
    }
    if (command.contains('set-option')) {
      final old = sessions[a[0]]!;
      sessions[a[0]] = (title: a[1], running: old.running);
      return 'ok';
    }
    if (command.contains('list-panes')) return '${sessions[a[0]]?.running}\n';
    if (command.contains('kill-session')) {
      sessions.remove(a[0]);
      killed.add(a[0]);
      return 'ok';
    }
    return '';
  }
}

/// tmux's control mode for a terminal's view: answers each command with an
/// empty reply and the layout to the question of where things stand, and
/// keeps what it was asked.
class _Control {
  _Control(this.layout);

  final String layout;
  final commands = <String>[];
  var _number = 0;

  /// Holds the next attaches until completed.
  Completer<void>? gate;

  Future<CommandChannel> open(String command) async {
    await gate?.future;
    final output = StreamController<Uint8List>();
    scheduleMicrotask(
      () => output.add(
        Uint8List.fromList(utf8.encode('%session-changed \$1 x\n')),
      ),
    );
    return (
      output: output.stream,
      write: (Uint8List data) {
        for (final command in utf8.decode(data).trim().split('\n')) {
          commands.add(command);
          final number = ++_number;
          final reply = ['%begin 1789000000 $number 1'];
          if (command.startsWith('display -p "#{window_id}')) {
            reply.add('@1\t$layout\t%1');
          }
          reply.add('%end 1789000000 $number 1');
          for (final line in reply) {
            output.add(Uint8List.fromList(utf8.encode('$line\n')));
          }
        }
      },
      close: () {},
    );
  }

  Iterable<String> get splits =>
      commands.where((c) => c.startsWith('split-window'));
}

class _Ptys {
  final opened = <String>[];
  final closed = <String>[];
  final controllers = <StreamController<Uint8List>>[];

  /// What was typed into the ptys, in order.
  final typed = <String>[];

  /// The size each pty opened at, and every size it was told of afterwards.
  final openedAt = <(int, int)>[];
  final resized = <(int, int)>[];

  Future<CommandChannel> open(String command, int cols, int rows) async {
    final name =
        RegExp(r"sh '(ade_[^']+)'").firstMatch(command)?.group(1) ?? command;
    opened.add(name);
    final c = StreamController<Uint8List>();
    controllers.add(c);
    openedAt.add((cols, rows));
    final channel = (
      output: c.stream,
      write: (Uint8List data) => typed.add(utf8.decode(data)),
      close: () => closed.add(name),
    );
    registerTerminalResize(channel, (c, r) => resized.add((c, r)));
    return channel;
  }
}

class _Files implements FileBrowser {
  /// The folders that are there; null says every folder is, as most tests
  /// need.
  _Files([this.folders, this.kinds]);
  final Set<String>? folders;

  /// What each path is, where a test needs files and not only folders; a path
  /// not listed is not there.
  final Map<String, RemoteEntryKind>? kinds;

  @override
  Future<RemoteEntryKind?> stat(String path) async => kinds != null
      ? kinds![path]
      : folders == null || folders!.contains(path)
      ? RemoteEntryKind.directory
      : null;

  @override
  Future<String> resolveHome() async => '/home/me';

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Wire {
  final out = StreamController<Uint8List>();
  final written = <String>[];
  CommandChannel get channel => (
    output: out.stream,
    write: (Uint8List data) => written.add(utf8.decode(data)),
    close: () {},
  );

  void say(int seq, Map<String, dynamic> ev) =>
      out.add(utf8.encode('${jsonEncode({'seq': seq, 'ev': ev})}\n'));
}

class _Harness {
  _Harness({
    _Tmux? tmux,
    this.files,
    this.control,
    String? path,
    this.composer = false,
  }) : tmux = tmux ?? _Tmux() {
    host.files['blur'] = _ws();
    if (path != null) {
      ((host.files['blur']!['projects'] as List).first as Map)['path'] = path;
    }
    ws = AgentWorkspaces(AgentCli(host.run));
    session = SessionManager().create(_host);
  }

  final host = FakeAgentHost();
  final _Files? files;
  final _Tmux tmux;
  final ptys = _Ptys();
  late final AgentWorkspaces ws;
  late final LiveSession session;

  /// What the sidebar asks the window to show.
  final focus = ValueNotifier<AgentFocus?>(null);

  /// The files the window was asked to open.
  final opened = <String>[];

  /// Opens a terminal's tmux in control mode instead of a pty, when set.
  final _Control? control;

  /// The agent's tab as the app draws it, composer and all, instead of its
  /// name, and each agent's relay.
  final bool composer;
  final wires = <String, _Wire>{};

  Widget app() => MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: AgentWorkspaceView(
      session: session,
      onClose: () {},
      workspaces: ws,
      focus: focus,
      browser: files ?? _Files(),
      gitRun: (_) async => 'NOGIT\n',
      terminalRun: tmux.run,
      openPty: control == null ? ptys.open : null,
      openCommand: control?.open,
      pollEvery: const Duration(days: 1),
      chatFor: (wsId, tab, sid) => AgentChat(
        open: (_) async => (wires[tab.id] ??= _Wire()).channel,
        ws: wsId,
        tab: tab.id,
        device: 'test',
        sessionId: sid,
        reconnectDelay: const Duration(days: 1),
      ),
      tabView: composer
          ? null
          : (context, t) => Text('VIEW ${t.project.name}/${t.tab.name}'),
      editor: (context, path, line, close) => Text('EDITOR $path'),
      onOpenFile: (path, line) => opened.add(path),
    ),
  );
}

void _size(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

Future<void> _pump(
  WidgetTester tester,
  _Harness h, {
  Size size = const Size(1400, 800),
}) async {
  _size(tester, size);
  await tester.pumpWidget(h.app());
  await _frames(tester, 12);
}

Future<void> _frames(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
}

Finder _k(String key) => find.byKey(ValueKey(key));

Future<void> _select(WidgetTester tester, String key) async {
  await tester.tap(_k(key));
  await _frames(tester, 8);
}

/// Picks a project, or an agent in it, as the sidebar does.
Future<void> _show(
  WidgetTester tester,
  _Harness h,
  String project, [
  String? tab,
]) async {
  h.focus.value = AgentFocus(workspace: 'blur', project: project, tab: tab);
  await _frames(tester, 8);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    agentLayout.reset();
  });

  test('the attach command reaches tmux as new-session -A in the folder, '
      'with a name and a folder that no shell reads', () async {
    final dir = Directory.systemTemp.createTempSync('agent-term');
    addTearDown(() => dir.deleteSync(recursive: true));
    final bin = Directory('${dir.path}/bin')..createSync();
    final home = Directory('${dir.path}/home')..createSync();
    final weird = Directory("${dir.path}/it's \$(touch pwned) `x`")
      ..createSync();
    File('${bin.path}/tmux')
      ..writeAsStringSync(
        '#!/bin/sh\necho "in \$PWD"\nfor a in "\$@"; do echo "[\$a]"; done\n',
      )
      ..createSync();
    await Process.run('chmod', ['+x', '${bin.path}/tmux']);

    Future<List<String>> run(String name, String folder) async {
      final r = await Process.run(
        'sh',
        ['-c', terminalAttachCommand(name, folder)],
        environment: {
          'PATH': '${bin.path}:/usr/bin:/bin',
          'HOME': home.path,
          'SHELL': '/bin/sh',
        },
      );
      return const LineSplitter().convert(r.stdout as String);
    }

    expect(await run('ade_blur_svc_1', weird.path), [
      'in ${weird.path}',
      '[-u]',
      '[new-session]',
      '[-A]',
      '[-s]',
      '[ade_blur_svc_1]',
      // window-size latest for this session: it follows the client that moved.
      '[;]',
      '[set-option]',
      '[window-size]',
      '[latest]',
    ]);
    expect(File('${dir.path}/pwned').existsSync(), isFalse);
    expect((await run('n', '~')).first, 'in ${home.path}');
    expect((await run('n', '/no/such/folder')).first, 'in ${home.path}');
  });

  testWidgets('a path the terminal printed opens with a Ctrl+tap: a file in '
      'full, a relative one from the project folder; a folder, a missing '
      'file and a plain tap do not', (tester) async {
    final h = _Harness(
      files: _Files(null, {
        '/srv/svc/notes.txt': RemoteEntryKind.file,
        '/home/me/todo.md': RemoteEntryKind.file,
        '/srv/svc/src': RemoteEntryKind.directory,
      }),
    );
    await _pump(tester, h);
    h.ptys.controllers.first.add(
      Uint8List.fromList(
        utf8.encode('./notes.txt ~/todo.md /srv/svc/src /srv/svc/gone.txt'),
      ),
    );
    await _frames(tester, 4);
    final render = tester
        .state<TerminalViewState>(find.byType(TerminalView).first)
        .renderTerminal;
    Offset at(int column) => render.localToGlobal(
      render.getOffset(CellOffset(column, 0)) +
          render.cellSize.center(Offset.zero),
    );
    Future<void> ctrlTap(int column, {bool ctrl = true}) async {
      if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.tapAt(at(column));
      await tester.pump(const Duration(milliseconds: 400));
      await _frames(tester, 3);
      if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    await ctrlTap(3, ctrl: false);
    expect(h.opened, isEmpty);

    await ctrlTap(3);
    expect(h.opened, ['/srv/svc/notes.txt']);

    await ctrlTap(15);
    expect(h.opened, ['/srv/svc/notes.txt', '/home/me/todo.md']);

    await ctrlTap(30);
    expect(find.text('Not a file: /srv/svc/src'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));

    await ctrlTap(45);
    expect(find.text('Not found: /srv/svc/gone.txt'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('the pty follows the view: a dock made taller tells the pty its '
      'new rows, once, after it settles; a fold and unfold lands on the same '
      'size', (tester) async {
    agentTerminalResizeDelay = const Duration(milliseconds: 30);
    addTearDown(
      () => agentTerminalResizeDelay = const Duration(milliseconds: 120),
    );
    _size(tester, const Size(900, 900));
    final ptys = _Ptys();
    Widget app(double height) => MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: Scaffold(
        body: SizedBox(
          height: height,
          child: AgentTerminalView(
            name: 'ade_blur_svc_1',
            folder: '/srv/svc',
            open: ptys.open,
          ),
        ),
      ),
    );
    await tester.pumpWidget(app(300));
    await _frames(tester, 10);
    final (cols0, rows0) = ptys.openedAt.single;
    expect(ptys.resized, isEmpty, reason: 'nothing changed yet');
    // Dragged taller in steps.
    for (final h in [340.0, 420.0, 520.0]) {
      await tester.pumpWidget(app(h));
      await tester.pump(const Duration(milliseconds: 10));
    }
    await _frames(tester, 6);
    expect(ptys.resized, isNotEmpty, reason: 'the pty was not told');
    final (cols1, rows1) = ptys.resized.last;
    expect(rows1, greaterThan(rows0));
    expect(cols1, cols0);
    expect(ptys.resized.length, 1, reason: 'a drag is one size, not a frame');
    // Back to the first height: told again, to the size it opened at.
    await tester.pumpWidget(app(300));
    await _frames(tester, 6);
    expect(ptys.resized.last, (cols0, rows0));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a terminal view opens its pty once, at the size the view had, '
      'and closing it only hangs up', (tester) async {
    _size(tester, const Size(900, 700));
    final ptys = _Ptys();
    Widget app({bool show = true}) => MaterialApp(
      theme: jeanshTheme(TermulPalette.paper),
      home: Scaffold(
        body: show
            ? SizedBox(
                height: 300,
                child: AgentTerminalView(
                  name: 'ade_blur_svc_1',
                  folder: '/srv/svc',
                  open: ptys.open,
                ),
              )
            : const SizedBox(),
      ),
    );
    await tester.pumpWidget(app());
    await tester.pump(const Duration(milliseconds: 100));
    expect(ptys.opened, ['ade_blur_svc_1']);
    await tester.pump(const Duration(milliseconds: 100));
    expect(ptys.opened, hasLength(1));
    await tester.pumpWidget(app(show: false));
    expect(ptys.closed, ['ade_blur_svc_1']);
  });

  group('what the sidebar asks the window', () {
    testWidgets('an agent asked for before the host was read is shown, a later '
        'one too, and one made since is read first', (tester) async {
      final h = _Harness();
      h.focus.value = AgentFocus(
        workspace: 'blur',
        project: 'media',
        tab: 'media-c',
      );
      await _pump(tester, h);
      expect(find.text('VIEW media/c'), findsOneWidget);

      h.focus.value = AgentFocus(
        workspace: 'blur',
        project: 'svc',
        tab: 'svc-b',
      );
      await _frames(tester, 8);
      expect(find.text('VIEW svc/b'), findsOneWidget);

      // Another device, or the sidebar, added it after this window read.
      h.host.otherDeviceWrites('blur', (doc) {
        ((doc['projects'] as List).first['tabs'] as List).add({
          'id': 'svc-new',
          'name': 'new',
          'session': 's9',
        });
      });
      h.focus.value = AgentFocus(
        workspace: 'blur',
        project: 'svc',
        tab: 'svc-new',
      );
      await _frames(tester, 8);
      expect(find.text('VIEW svc/new'), findsOneWidget);

      h.focus.value = AgentFocus(workspace: 'blur', project: 'nowhere');
      await _frames(tester, 8);
      expect(find.text('That is gone.'), findsOneWidget);
      expect(find.text('VIEW svc/new'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await _end(tester);
    });

    testWidgets('a terminal asked for is the one in front, the dock unfolded, '
        'and again after it was left for another', (tester) async {
      final tmux = _Tmux()
        ..sessions['ade_blur_svc_1'] = (title: '', running: 'zsh')
        ..sessions['ade_blur_svc_2'] = (title: '', running: 'zsh');
      final h = _Harness(tmux: tmux);
      await agentLayout.setTerminal(AgentTerminalSize.folded);
      h.focus.value = AgentFocus(
        workspace: 'blur',
        project: 'svc',
        terminal: 2,
      );
      await _pump(tester, h);
      expect(agentLayout.terminal, AgentTerminalSize.normal);
      expect(h.ptys.opened, ['ade_blur_svc_2']);

      await _select(tester, 'terminal-row-1');
      expect(h.ptys.opened, ['ade_blur_svc_2', 'ade_blur_svc_1']);
      tmux.sessions['ade_blur_svc_3'] = (title: 'build', running: 'zsh');
      h.focus.value = AgentFocus(
        workspace: 'blur',
        project: 'svc',
        terminal: 3,
      );
      await _frames(tester, 10);
      expect(h.ptys.opened.last, 'ade_blur_svc_3');
      await _end(tester);
    });

    testWidgets('a new agent asked for opens the launcher, and a project with '
        'no agent has its terminal', (tester) async {
      final h = _Harness();
      h.host.files['blur']!['projects'] = [
        ...h.host.files['blur']!['projects'] as List,
        {'id': 'bare', 'name': 'bare', 'path': '/srv/bare', 'tabs': []},
      ];
      await _pump(tester, h);
      h.focus.value = AgentFocus(
        workspace: 'blur',
        project: 'bare',
        newAgent: true,
      );
      await _frames(tester, 10);
      expect(_k('launcher-field'), findsOneWidget);
      expect(h.tmux.created, contains('ade_blur_bare_1'));
      await _end(tester);
    });
  });

  group('the project\'s terminal', () {
    testWidgets('is made when the project has none, in tmux, named after the '
        'workspace and project', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      expect(h.tmux.created, ['ade_blur_svc_1']);
      expect(h.ptys.opened, ['ade_blur_svc_1']);
      expect(find.text('Terminal 1'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('two agents of one project share it, switching between them '
        'keeps it, and another project has its own', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await _show(tester, h, 'svc');
      expect(find.text('VIEW svc/a'), findsOneWidget);
      await _show(tester, h, 'svc', 'svc-b');
      expect(find.text('VIEW svc/b'), findsOneWidget);
      await _show(tester, h, 'svc', 'svc-a');
      // One terminal for the project, opened once.
      expect(h.tmux.created, ['ade_blur_svc_1']);
      expect(h.ptys.opened, ['ade_blur_svc_1']);

      await _show(tester, h, 'media');
      expect(h.tmux.created, ['ade_blur_svc_1', 'ade_blur_media_1']);
      expect(h.ptys.opened, ['ade_blur_svc_1', 'ade_blur_media_1']);
      // Back: the first is still there, not opened again, and not ended.
      await _show(tester, h, 'svc');
      expect(h.ptys.opened, hasLength(2));
      expect(h.ptys.closed, isEmpty);
      expect(
        find.descendant(
          of: _k('terminal-dock-blur-svc'),
          matching: find.text('Terminal 1'),
        ),
        findsOneWidget,
      );
      await _end(tester);
    });

    testWidgets('text for the person is typed into the project\'s terminal on '
        'show, with no Enter, and only there', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await _frames(tester, 12);
      // For another project: not typed here.
      agentTerminalInput.value = const AgentTerminalInput(
        wsId: 'blur',
        projectId: 'media',
        text: 'elsewhere',
      );
      await _frames(tester);
      expect(h.ptys.typed.join(), isNot(contains('elsewhere')));
      expect(agentTerminalInput.value?.projectId, 'media', reason: 'not ours');
      agentTerminalInput.value = const AgentTerminalInput(
        wsId: 'blur',
        projectId: 'svc',
        text: 'security unlock-keychain',
      );
      await _frames(tester);
      expect(h.ptys.typed.join(), contains('security unlock-keychain'));
      expect(h.ptys.typed.join(), isNot(contains('\n')));
      expect(h.ptys.typed.join(), isNot(contains('\r')));
      expect(agentTerminalInput.value, isNull, reason: 'taken, once');
      agentTerminalInput.value = null;
      await _end(tester);
    });

    testWidgets('a project whose folder is not on the host has a terminal '
        'header that says so instead of the path', (tester) async {
      // /srv/svc is gone; the media project's folder is there.
      final h = _Harness(files: _Files({'/srv/media'}));
      await _pump(tester, h);
      await _frames(tester, 12);
      await _show(tester, h, 'svc');
      expect(find.text('folder missing, opened in ~'), findsOneWidget);
      expect(find.text('/srv/svc'), findsNothing);
      await _show(tester, h, 'media');
      expect(find.text('folder missing, opened in ~'), findsNothing);
      await _end(tester);
    });

    testWidgets('in the all-agents view it follows the selected agent\'s '
        'project', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await _show(tester, h, 'svc', 'svc-a');
      expect(
        tester.getSize(_k('terminal-dock-blur-svc')).height,
        greaterThan(100),
      );
      expect(_k('terminal-dock-blur-media'), findsNothing);
      await _show(tester, h, 'media', 'media-c');
      expect(
        tester.getSize(_k('terminal-dock-blur-media')).height,
        greaterThan(100),
      );
      await _end(tester);
    });

    testWidgets('a lower number appearing after a higher one leaves the '
        'higher one\'s terminal open', (tester) async {
      final tmux = _Tmux()
        ..sessions['ade_blur_svc_2'] = (title: '', running: 'zsh');
      final h = _Harness(tmux: tmux);
      await _pump(tester, h);
      expect(h.ptys.opened, ['ade_blur_svc_2']);

      // Another device made terminal 1 later; this one reads it on a look.
      tmux.sessions['ade_blur_svc_1'] = (title: '', running: 'zsh');
      final dock = tester.state(find.byType(AgentTerminalDock));
      await _terminalsOf(dock).refresh();
      await _frames(tester);
      expect(
        h.ptys.opened.where((n) => n == 'ade_blur_svc_2'),
        hasLength(1),
        reason: 'terminal 2 was made again',
      );
      expect(h.ptys.closed, isNot(contains('ade_blur_svc_2')));
      // Going to it, and back, makes nothing again either.
      await tester.tap(_k('terminal-row-1'));
      await _frames(tester);
      await tester.tap(_k('terminal-row-2'));
      await _frames(tester);
      expect(
        h.ptys.opened.where((n) => n == 'ade_blur_svc_2'),
        hasLength(1),
        reason: 'terminal 2 was made again',
      );
      expect(h.ptys.closed, isEmpty);
      await _end(tester);
    });

    testWidgets('+ adds a tab in the project folder that a second client '
        'sees; rename and close show on both', (tester) async {
      final tmux = _Tmux();
      final h = _Harness(tmux: tmux);
      await _pump(tester, h);
      await tester.tap(_k('terminal-add'));
      await _frames(tester);
      expect(tmux.created, ['ade_blur_svc_1', 'ade_blur_svc_2']);
      expect(find.text('Terminal 2'), findsOneWidget);
      expect(h.ptys.opened, ['ade_blur_svc_1', 'ade_blur_svc_2']);

      // A second device, on the same host's tmux, reads the same two.
      final other = AgentTerminals(tmux.run, 'blur', 'svc', '/srv/svc');
      await other.refresh();
      expect([for (final t in other.tabs) t.n], [1, 2]);

      // Renamed on the second device; the first sees it when it looks.
      await other.rename(other.tabs.first, 'server');
      final dock = tester.state(find.byType(AgentTerminalDock));
      await _terminalsOf(dock).refresh();
      await _frames(tester);
      expect(find.text('server'), findsOneWidget);

      // Closing the idle one asks nothing; the session is killed.
      await tester.longPress(_k('terminal-row-2'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close…'));
      await _frames(tester, 10);
      expect(tmux.killed, ['ade_blur_svc_2']);
      expect(find.text('Terminal 2'), findsNothing);
      expect(h.ptys.closed, ['ade_blur_svc_2']);
      await _end(tester);
    });

    testWidgets('closing the last terminal leaves a said empty state with a '
        'way to make one, never a bare mark', (tester) async {
      final tmux = _Tmux();
      final h = _Harness(tmux: tmux);
      await _pump(tester, h);
      await tester.longPress(_k('terminal-name'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close…'));
      await _frames(tester, 10);
      expect(tmux.killed, ['ade_blur_svc_1']);
      expect(find.text('…'), findsNothing);
      expect(_k('terminal-empty'), findsOneWidget);
      expect(find.text('No terminal in this project yet.'), findsOneWidget);
      await tester.tap(find.widgetWithText(TuiButton, 'New terminal'));
      await _frames(tester, 10);
      expect(_k('terminal-empty'), findsNothing);
      expect(tmux.created, ['ade_blur_svc_1', 'ade_blur_svc_1']);
      expect(find.text('Terminal 1'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('closing a terminal with something running asks first', (
      tester,
    ) async {
      final tmux = _Tmux();
      final h = _Harness(tmux: tmux);
      await _pump(tester, h);
      tmux.sessions['ade_blur_svc_1'] = (title: '', running: 'vim');
      await tester.longPress(_k('terminal-name'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close…'));
      await _frames(tester, 6);
      expect(
        find.text('Something is running in it. Closing ends it.'),
        findsOneWidget,
      );
      expect(tmux.killed, isEmpty);
      await tester.tap(find.bySemanticsLabel('Keep it'));
      await tester.pumpAndSettle();
      expect(tmux.killed, isEmpty);

      await tester.longPress(_k('terminal-name'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close…'));
      await _frames(tester, 6);
      await tester.tap(find.bySemanticsLabel('Close'));
      await _frames(tester, 8);
      expect(tmux.killed, ['ade_blur_svc_1']);
      await _end(tester);
    });

    for (final folded in [false, true]) {
      testWidgets('the dock bar\'s split buttons split the terminal on show '
          '${folded ? 'and open a folded dock first' : ''}', (tester) async {
        final control = _Control('b25d,80x24,0,0,1');
        final h = _Harness(control: control);
        await _pump(tester, h);
        if (folded) {
          await agentLayout.setTerminal(AgentTerminalSize.folded);
          await _frames(tester);
          addTearDown(() => agentLayout.setTerminal(AgentTerminalSize.normal));
          expect(tester.getSize(_k('terminal-dock-blur-svc')).height, 33);
        }
        await tester.tap(_k('terminal-split-right'));
        await _frames(tester);
        expect(control.splits, hasLength(1));
        expect(control.splits.single, startsWith('split-window -h -t %1 '));
        await tester.tap(_k('terminal-split-down'));
        await _frames(tester);
        expect(control.splits, hasLength(2));
        expect(control.splits.last, startsWith('split-window -v -t %1 '));
        if (folded) {
          expect(
            tester.getSize(_k('terminal-dock-blur-svc')).height,
            greaterThan(33),
            reason: 'the folded dock did not open',
          );
        }
        await _end(tester);
      });
    }

    testWidgets('a tab is renamed from its menu', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.longPress(_k('terminal-name'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename…'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'logs');
      await tester.tap(find.bySemanticsLabel('Save'));
      await _frames(tester, 8);
      expect(find.text('logs'), findsOneWidget);
      expect(h.tmux.sessions['ade_blur_svc_1']!.title, 'logs');
      await _end(tester);
    });
  });

  group('its size', () {
    testWidgets('folded is one bar and makes nothing on the host until it '
        'is opened', (tester) async {
      SharedPreferences.setMockInitialValues({
        'sshbox.agent.terminal.size': 'folded',
      });
      final h = _Harness();
      await _pump(tester, h);
      expect(h.tmux.created, isEmpty);
      expect(h.ptys.opened, isEmpty);
      expect(tester.getSize(_k('terminal-dock-blur-svc')).height, 33);
      await tester.tap(_k('terminal-fold'));
      await _frames(tester, 10);
      expect(agentLayout.terminal, AgentTerminalSize.normal);
      expect(h.tmux.created, ['ade_blur_svc_1']);
      await _end(tester);
    });

    testWidgets('in a narrow window the arrow opens the folded dock and '
        'folds it again', (tester) async {
      final h = _Harness();
      await _pump(tester, h, size: const Size(400, 800));
      expect(tester.getSize(_k('terminal-dock-blur-svc')).height, 33);
      await tester.tap(_k('terminal-fold'));
      await _frames(tester, 10);
      expect(agentLayout.terminal, AgentTerminalSize.normal);
      expect(tester.getSize(_k('terminal-dock-blur-svc')).height, 190);
      await tester.tap(_k('terminal-fold'));
      await _frames(tester);
      expect(agentLayout.terminal, AgentTerminalSize.folded);
      await _end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('the arrow alone folds the dock, its glyph and tooltip '
        'following', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      expect(_k('terminal-minimize'), findsNothing);
      expect(find.byTooltip('Hide the terminal (Ctrl+J)'), findsOneWidget);
      expect(find.text('▾'), findsOneWidget);
      await tester.tap(_k('terminal-fold'));
      await _frames(tester);
      expect(agentLayout.terminal, AgentTerminalSize.folded);
      expect(tester.getSize(_k('terminal-dock-blur-svc')).height, 33);
      expect(find.byTooltip('Show the terminal (Ctrl+J)'), findsOneWidget);
      expect(find.text('▸'), findsOneWidget);
      await tester.tap(_k('terminal-fold'));
      await _frames(tester);
      expect(agentLayout.terminal, AgentTerminalSize.normal);
      await _end(tester);
    });

    testWidgets('a tap on the bar\'s empty part folds and opens it, and the '
        'arrow still does', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.tap(_k('terminal-header-blank'));
      await _frames(tester);
      expect(agentLayout.terminal, AgentTerminalSize.folded);
      await tester.tap(_k('terminal-header-blank'));
      await _frames(tester);
      expect(agentLayout.terminal, AgentTerminalSize.normal);
      await tester.tap(_k('terminal-fold'));
      await _frames(tester);
      expect(agentLayout.terminal, AgentTerminalSize.folded);
      await _end(tester);
    });

    for (final width in [1100.0, 1400.0, 1700.0, 2100.0]) {
      testWidgets('at $width wide the folder and the buttons hug the bar\'s '
          'right end, and the empty part still folds', (tester) async {
        final h = _Harness();
        await _pump(tester, h, size: Size(width, 800));
        final dock = tester.getRect(_k('terminal-dock-blur-svc'));
        final folder = tester.getRect(
          find.descendant(
            of: _k('terminal-dock-blur-svc'),
            matching: find.text('/srv/svc'),
          ),
        );
        final name = tester.getRect(_k('terminal-name'));
        final add = tester.getRect(_k('terminal-add'));
        expect(
          tester.getRect(_k('terminal-maximize')).right,
          moreOrLessEquals(dock.right, epsilon: 1),
        );
        // The folder, the one terminal's name in its margins, the buttons.
        expect(folder.right, moreOrLessEquals(name.left - 8, epsilon: 1));
        expect(name.right + 16, moreOrLessEquals(add.left, epsilon: 1));
        await tester.tapAt(Offset(folder.left - 8, folder.center.dy));
        await _frames(tester);
        expect(agentLayout.terminal, AgentTerminalSize.folded);
        await _end(tester);
      });
    }

    testWidgets('more terminals than the column has room for scroll with a '
        'wheel, and the one asked for is brought into sight', (tester) async {
      final h = _Harness();
      for (var n = 1; n <= 20; n++) {
        h.tmux.sessions['ade_blur_svc_$n'] = (title: '', running: 'zsh');
      }
      await _pump(tester, h, size: const Size(900, 800));
      final list = tester.getRect(_k('terminal-column-list'));
      bool inSight(int n) {
        final row = tester.getRect(_k('terminal-row-$n'));
        return row.top >= list.top - 1 && row.bottom <= list.bottom + 1;
      }

      expect(inSight(20), isFalse);
      final mouse = TestPointer(1, PointerDeviceKind.mouse)..hover(list.center);
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, 5000)));
      await _frames(tester);
      expect(inSight(20), isTrue);
      expect(inSight(1), isFalse);
      await tester.tap(_k('terminal-row-20'));
      await _frames(tester);
      h.focus.value = AgentFocus(
        workspace: 'blur',
        project: 'svc',
        terminal: 1,
      );
      await _frames(tester, 10);
      expect(inSight(1), isTrue);
      expect(tester.takeException(), isNull);
      await _end(tester);
    });

    testWidgets('a folder too long for the bar is cut short, not the kinds or '
        'the buttons', (tester) async {
      final path = '/srv/${'a-very-long-folder-name/' * 8}svc';
      final h = _Harness(path: path);
      await _pump(tester, h, size: const Size(900, 800));
      for (var i = 0; i < 2; i++) {
        await tester.tap(_k('terminal-add'));
        await _frames(tester, 10);
      }
      final folder = tester.getRect(
        find.descendant(
          of: _k('terminal-dock-blur-svc'),
          matching: find.text(path),
        ),
      );
      final kind = tester.getRect(_k('terminal-kind-terminal'));
      final add = tester.getRect(_k('terminal-add'));
      expect(folder.width, lessThanOrEqualTo(260));
      expect(folder.left, greaterThanOrEqualTo(kind.right + 32 - 1));
      expect(folder.right, moreOrLessEquals(add.left - 8, epsilon: 1));
      await tester.tapAt(Offset(folder.left - 8, folder.center.dy));
      await _frames(tester);
      expect(agentLayout.terminal, AgentTerminalSize.folded);
      expect(tester.takeException(), isNull);
      await _end(tester);
    });

    testWidgets('maximize and restore swap their icon', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      IconData icon() => tester
          .widget<Icon>(
            find.descendant(
              of: _k('terminal-maximize'),
              matching: find.byType(Icon),
            ),
          )
          .icon!;
      expect(icon(), Icons.open_in_full);
      await tester.tap(_k('terminal-maximize'));
      await _frames(tester);
      expect(icon(), Icons.close_fullscreen);
      await tester.tap(_k('terminal-maximize'));
      await _frames(tester);
      expect(icon(), Icons.open_in_full);
      expect(agentLayout.terminal, AgentTerminalSize.normal);
      await _end(tester);
    });

    testWidgets('a dock with no terminal in it folds too', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.longPress(_k('terminal-name'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close…'));
      await _frames(tester, 10);
      expect(find.text('No terminal in this project yet.'), findsOneWidget);
      await tester.tap(_k('terminal-fold'));
      await _frames(tester);
      expect(agentLayout.terminal, AgentTerminalSize.folded);
      expect(tester.getSize(_k('terminal-dock-blur-svc')).height, 33);
      await _end(tester);
    });

    testWidgets('normal drags to a height that is kept; maximized covers '
        'nearly the whole area and the conversation is a thin bar, and '
        'restoring finds it as it was', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      final normal = tester.getSize(_k('terminal-dock-blur-svc')).height;
      expect(normal, 190);
      await tester.drag(_k('terminal-resize'), const Offset(0, -60));
      await _frames(tester);
      expect(tester.getSize(_k('terminal-dock-blur-svc')).height, 250);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble('sshbox.agent.terminal.height'), 250);

      await tester.tap(_k('terminal-maximize'));
      await _frames(tester);
      expect(_k('conversation-bar'), findsOneWidget);
      expect(find.text('VIEW svc/a'), findsNothing);
      final big = tester.getSize(_k('terminal-dock-blur-svc')).height;
      expect(big, greaterThan(400));
      expect(prefs.getString('sshbox.agent.terminal.size'), 'maximized');
      // The terminal is the same one: not opened again.
      expect(h.ptys.opened, hasLength(1));

      await tester.tap(find.bySemanticsLabel('Show conversation'));
      await _frames(tester);
      expect(_k('conversation-bar'), findsNothing);
      expect(find.text('VIEW svc/a'), findsOneWidget);
      expect(tester.getSize(_k('terminal-dock-blur-svc')).height, 250);
      expect(h.ptys.opened, hasLength(1));
      await _end(tester);
    });

    testWidgets('the size and height come back after a restart', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.tap(_k('terminal-maximize'));
      await _frames(tester);
      agentLayout.dragTerminalHeight(333);
      await agentLayout.saveTerminalHeight();
      agentLayout.reset();
      expect(agentLayout.terminal, AgentTerminalSize.normal);
      await agentLayout.load();
      expect(agentLayout.terminal, AgentTerminalSize.maximized);
      expect(agentLayout.terminalHeight, 333);
      await _end(tester);
    });

    testWidgets('Ctrl+J folds and unfolds, Ctrl+Shift+J maximizes and '
        'restores, and no other pair does either', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      Future<void> chord({bool shift = false, bool alt = false}) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
        if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await _frames(tester);
      }

      await chord();
      expect(agentLayout.terminal, AgentTerminalSize.folded);
      await chord();
      expect(agentLayout.terminal, AgentTerminalSize.normal);
      await chord(shift: true);
      expect(agentLayout.terminal, AgentTerminalSize.maximized);
      await chord(shift: true);
      expect(agentLayout.terminal, AgentTerminalSize.normal);
      await chord(alt: true);
      expect(agentLayout.terminal, AgentTerminalSize.normal);
      await _end(tester);
    });

    testWidgets('a narrow window starts with it folded', (tester) async {
      final h = _Harness();
      await _pump(tester, h, size: const Size(400, 800));
      expect(tester.getSize(_k('terminal-dock-blur-svc')).height, 33);
      expect(h.tmux.created, isEmpty);
      await _end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    for (final by in ['the name\'s list', 'the + button']) {
      testWidgets('a folded narrow dock opens for a terminal asked for with '
          '$by', (tester) async {
        final h = _Harness()
          ..tmux.sessions['ade_blur_svc_1'] = (title: '', running: 'zsh')
          ..tmux.sessions['ade_blur_svc_2'] = (title: '', running: 'zsh');
        await _pump(tester, h, size: const Size(400, 800));
        expect(tester.getSize(_k('terminal-dock-blur-svc')).height, 33);
        if (by == 'the + button') {
          await tester.tap(_k('terminal-add'));
        } else {
          await tester.tap(_k('terminal-picker'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Terminal 2').last);
        }
        await tester.pumpAndSettle();
        await _frames(tester, 10);
        expect(
          tester.getSize(_k('terminal-dock-blur-svc')).height,
          greaterThan(33),
        );
        await _end(tester);
      }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
    }

    testWidgets('a phone has no dock until Project terminal asks for it', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h, size: const Size(400, 800));
      expect(_k('terminal-dock-blur-svc'), findsNothing);
      expect(h.tmux.created, isEmpty);
      await tester.tap(_k('agent-header-more'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show the terminal'));
      await _frames(tester, 10);
      expect(_k('terminal-dock-blur-svc'), findsOneWidget);
      expect(h.tmux.created, ['ade_blur_svc_1']);
      await tester.tap(find.bySemanticsLabel('Show conversation'));
      await _frames(tester);
      expect(_k('terminal-dock-blur-svc'), findsNothing);
      await _end(tester);
    });
  });

  group('a row and the agent\'s composer', () {
    /// An agent in the middle of a turn, three terminals in its project.
    Future<_Harness> busy(WidgetTester tester, {_Control? control}) async {
      final h = _Harness(composer: true, control: control);
      for (var n = 1; n <= 3; n++) {
        h.tmux.sessions['ade_blur_svc_$n'] = (title: '', running: 'zsh');
      }
      await _pump(tester, h);
      await _show(tester, h, 'svc', 'svc-a');
      h.wires['svc-a']!
        ..say(0, {'relay': 'attached', 'protocol': 1})
        ..say(0, {'relay': 'live', 'upto': 0})
        ..say(1, {
          'relay': 'user',
          'message': {
            'type': 'user',
            'message': {'role': 'user', 'content': 'go'},
          },
        });
      await _frames(tester);
      return h;
    }

    String draft(WidgetTester tester) =>
        tester.widget<TextField>(find.byType(TextField)).controller!.text;

    Iterable<String> stops(_Harness h) =>
        h.wires['svc-a']!.written.where((l) => l.contains('"interrupt"'));

    /// The terminal that has the keyboard, by its session.
    String? typedInto() => FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<AgentTerminalView>()
        ?.name;

    Future<void> press(WidgetTester tester) async {
      for (final key in [
        LogicalKeyboardKey.keyL,
        LogicalKeyboardKey.escape,
        LogicalKeyboardKey.delete,
      ]) {
        await tester.sendKeyEvent(key);
        await _frames(tester);
      }
    }

    for (final which in ['picked', 'visited', 'unvisited']) {
      testWidgets(
        'a click on the $which terminal\'s row gives it the keyboard at once',
        (tester) async {
          final h = await busy(tester);
          if (which == 'visited') {
            await _select(tester, 'terminal-row-2');
            await _select(tester, 'terminal-row-1');
          }
          // The user was writing to the agent.
          await tester.tap(find.byType(TextField));
          await tester.enterText(find.byType(TextField), 'draft');
          await _frames(tester);
          final n = which == 'picked' ? 1 : 2;
          await _select(tester, 'terminal-row-$n');
          expect(typedInto(), 'ade_blur_svc_$n');
          h.ptys.typed.clear();
          await press(tester);
          expect(h.ptys.typed, containsAllInOrder(['\x1b', '\x1b[3~']));
          expect(draft(tester), 'draft');
          expect(stops(h), isEmpty);
          expect(h.tmux.killed, isEmpty);
          await _end(tester);
        },
        variant: const TargetPlatformVariant({
          TargetPlatform.linux,
          TargetPlatform.android,
        }),
      );
    }

    for (final used in [true, false]) {
      for (final how in ['click', 'drag']) {
        testWidgets('one Delete too many is typed nowhere'
            '${used ? ', the terminal used before' : ', the composer'}, then '
            'Esc and letters are the composer\'s, and a $how in the terminal '
            'left gives it the typing', (tester) async {
          final h = await busy(tester);
          await _select(tester, 'terminal-row-3');
          await tester.enterText(find.byType(TextField), 'draft');
          if (used) await _select(tester, 'terminal-row-3');
          tester
              .widget<SidebarRow>(_k('terminal-row-1'))
              .focusNode!
              .requestFocus();
          await _frames(tester);
          for (var i = 0; i < 2; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.delete);
            await _frames(tester, 10);
          }
          h.ptys.typed.clear();
          await tester.sendKeyEvent(LogicalKeyboardKey.delete);
          await _frames(tester);
          expect(h.tmux.killed, ['ade_blur_svc_1', 'ade_blur_svc_2']);
          expect(draft(tester), 'draft');
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await _frames(tester);
          expect(stops(h), hasLength(1));
          await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
          await _frames(tester);
          expect(draft(tester), 'draftl');
          expect(h.ptys.typed, isEmpty);

          final mouse = await tester.startGesture(
            tester.getTopLeft(_k('terminal-body')) + const Offset(60, 40),
            kind: PointerDeviceKind.mouse,
          );
          if (how == 'drag') await mouse.moveBy(const Offset(80, 0));
          await mouse.up();
          await tester.pump(const Duration(milliseconds: 600));
          await _frames(tester);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
          await _frames(tester);
          expect(h.ptys.typed, ['l']);
          expect(draft(tester), 'draftl');
          await _end(tester);
        }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
      }
    }

    testWidgets('a row reached by keyboard keeps its keys: the composer takes '
        'none, and Esc stops no turn', (tester) async {
      final h = await busy(tester);
      tester.widget<SidebarRow>(_k('terminal-row-2')).focusNode!.requestFocus();
      await _frames(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester);
      expect(draft(tester), '');
      expect(stops(h), isEmpty);
      await _end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('⌘J over a row folds the panel: Delete ends nothing, and a '
        'letter is the composer\'s, not the hidden terminal\'s', (
      tester,
    ) async {
      final h = await busy(tester);
      await _select(tester, 'terminal-row-2');
      tester.widget<SidebarRow>(_k('terminal-row-1')).focusNode!.requestFocus();
      await _frames(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await _frames(tester, 10);
      expect(agentLayout.terminal, AgentTerminalSize.folded);
      h.ptys.typed.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
      await _frames(tester);
      expect(h.tmux.killed, isEmpty);
      expect(h.ptys.typed, isEmpty);
      expect(draft(tester), 'l');
      await _end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a terminal still attaching holds the keyboard till its pane '
        'is there', (tester) async {
      final control = _Control('b25d,80x24,0,0,1');
      final h = await busy(tester, control: control);
      await tester.tap(find.byType(TextField));
      await tester.enterText(find.byType(TextField), 'draft');
      await _frames(tester);
      control.gate = Completer<void>();
      await _select(tester, 'terminal-row-2');
      await press(tester);
      expect(draft(tester), 'draft');
      expect(stops(h), isEmpty);
      control.gate!.complete();
      await _frames(tester, 12);
      expect(typedInto(), 'ade_blur_svc_2');
      control.commands.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await _frames(tester);
      expect(control.commands, contains(startsWith('send')));
      await _end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('one attaching takes nothing back from the composer picked '
        'meanwhile', (tester) async {
      final control = _Control('b25d,80x24,0,0,1');
      await busy(tester, control: control);
      control.gate = Completer<void>();
      await _select(tester, 'terminal-row-2');
      await tester.tap(find.byType(TextField));
      await _frames(tester);
      control.gate!.complete();
      await _frames(tester, 12);
      expect(typedInto(), isNull);
      await _end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });
}

AgentTerminals _terminalsOf(State dock) =>
    (dock as dynamic).testTerminals() as AgentTerminals;
