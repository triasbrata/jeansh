import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_files.dart' show fileLinkScheme;
import 'package:sshbox/src/agent/agent_focus.dart';
import 'package:sshbox/src/agent/agent_layout.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/workspace.dart' show AgentTab;
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/git/git_diff.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/agent/sub_agent_view.dart';
import 'package:sshbox/src/ui/agent_card.dart';
import 'package:sshbox/src/ui/git_diff_page.dart';
import 'package:sshbox/src/ui/settings_page.dart' show copyOnSelect;
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/agent_tab.dart';
import 'package:sshbox/src/ui/v2/shell_scope.dart';

import 'fake_agent_host.dart';

import 'support/timed_click.dart';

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
        {'id': 'svc-main', 'name': 'main', 'session': 's1'},
      ],
    },
  ],
  'updated': 'u0',
  'by': 'x',
};

class _Files implements FileBrowser {
  final files = <String, String>{};
  final reads = <String>[];
  final dirs = <String>{};

  @override
  Future<RemoteText> readText(String path, {int maxBytes = 0}) async {
    reads.add(path);
    if (dirs.contains(path)) {
      throw const FileBrowserException(
        'That is a directory, not a file.',
        fault: FileBrowserFault.notText,
      );
    }
    final text = files[path];
    if (text == null) throw const FileBrowserException('No such file.');
    return (text: text, stamp: (modified: null, size: text.length));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Wire {
  final out = StreamController<Uint8List>();
  final written = <String>[];
  int seq = 0;
  CommandChannel get channel => (
    output: out.stream,
    write: (d) => written.add(utf8.decode(d)),
    close: () {},
  );
  void ev(Map<String, dynamic> ev) =>
      out.add(utf8.encode('${jsonEncode({'seq': ++seq, 'ev': ev})}\n'));
  void relay(String kind) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': kind},
      })}\n',
    ),
  );

  void edit(String id, String file, String before, String after) {
    ev({
      'type': 'assistant',
      'message': {
        'content': [
          {
            'type': 'tool_use',
            'id': id,
            'name': 'Edit',
            'input': {
              'file_path': file,
              'old_string': before,
              'new_string': after,
            },
          },
        ],
      },
    });
    ev({
      'type': 'user',
      'message': {
        'content': [
          {'type': 'tool_result', 'tool_use_id': id, 'content': 'ok'},
        ],
      },
    });
  }

  void call(
    String id,
    String name,
    Map<String, dynamic> input, {
    String? result = 'ok',
    bool failed = false,
  }) {
    ev({
      'type': 'assistant',
      'message': {
        'content': [
          {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
        ],
      },
    });
    if (result == null) return;
    ev({
      'type': 'user',
      'message': {
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': id,
            'content': result,
            'is_error': failed,
          },
        ],
      },
    });
  }

  /// An Agent call that runs as a task, saying [line].
  void subAgent(String id, String type, String line, {bool waits = false}) {
    call(id, 'Agent', {
      'subagent_type': type,
      'description': 'd',
      'prompt': 'Look for $type',
    }, result: null);
    ev({
      'type': 'system',
      'subtype': 'task_started',
      'task_id': 't-$id',
      'tool_use_id': id,
      'task_type': 'local_agent',
      'description': 'd',
      if (waits) 'is_backgrounded': false,
    });
    ev({
      'type': 'assistant',
      'parent_tool_use_id': id,
      'message': {
        'content': [
          {'type': 'text', 'text': line},
        ],
      },
    });
  }

  /// A Bash call that runs in the background as task [task].
  void background(
    String id,
    String task,
    String command, {
    bool waits = false,
  }) {
    call(id, 'Bash', {
      'command': command,
      'run_in_background': !waits,
    }, result: waits ? null : 'Command running in background with ID: $task');
    ev({
      'type': 'system',
      'subtype': 'task_started',
      'task_id': task,
      'tool_use_id': id,
      'task_type': 'local_bash',
      'description': 'd',
      'is_backgrounded': !waits,
    });
  }

  void updated(String task, String status) => ev({
    'type': 'system',
    'subtype': 'task_updated',
    'task_id': task,
    'patch': {'status': status},
  });

  void jobs(List<Map<String, dynamic>> rows) =>
      ev({'relay': 'jobs', 'jobs': rows});

  void taskEnded(String id, String status) => ev({
    'type': 'system',
    'subtype': 'task_notification',
    'task_id': 't-$id',
    'tool_use_id': id,
    'status': status,
    'summary': '',
  });

  void say(String text) => ev({
    'type': 'assistant',
    'message': {
      'content': [
        {'type': 'text', 'text': text},
      ],
    },
  });
}

const _numstat = 'GITNUMSTAT';

class _Harness {
  final host = FakeAgentHost();
  final files = _Files();
  final wire = _Wire();
  final gitCommands = <String>[];
  final editors = <String>[];
  String gitProbe = 'NOGIT\n';
  String diffText = '';
  String listText = '';

  /// What `tasktail` prints of a background task.
  String taskOutput = '';
  final recent = <String>[];
  late final AgentWorkspaces ws;
  late final LiveSession session;

  _Harness() {
    host.files['blur'] = _ws();
    ws = AgentWorkspaces(AgentCli(host.run));
    session = SessionManager().create(_host);
  }

  void gitRepo({String status = ''}) {
    gitProbe =
        'GITSTATUS\n# branch.head main\n# branch.upstream origin/main\n'
        '# branch.ab +1 -0\n$status\n$_numstat\n'
        '2\t1\tsrc/a.go\nGITEND\n';
  }

  bool realView = false;

  /// Gives the top bar its SSH terminal button.
  VoidCallback? onOpenTerminal;

  /// Gives the panel "Open in Git".
  void Function(String workspace, String project, String? file)? onOpenGit;

  Widget app() =>
      MaterialApp(theme: jeanshTheme(TermulPalette.paper), home: view());

  /// The window's tabs, what picks the card's agent, and the files it asked
  /// the window to open.
  final tabs = SessionManager();
  final focus = ValueNotifier<AgentFocus?>(null);
  final opened = <String>[];

  /// The diffs the view asked the window to open.
  final diffs = <GitDiff>[];

  /// The view as the page behind the window's agent tabs, wired as the app
  /// wires it; [around] is what the shell puts about it.
  Widget card({Widget Function(Widget card)? around}) => MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: (around ?? (card) => card)(_card()),
  );

  Widget _card() => ListenableBuilder(
    listenable: tabs,
    builder: (context, _) => AgentCard(
      sessions: tabs,
      host: _host,
      focus: focus,
      builder: (context, active, subs, onShow, onRemoved) =>
          view(subTabs: subs, onShowAgent: onShow, onAgentRemoved: onRemoved),
    ),
  );

  OpenAgentTab openTab() => tabs.openAgent(
    _host,
    workspaceId: 'blur',
    agentTabId: 'svc-main',
    title: 'main',
  );

  Widget view({
    AgentSubTabs? subTabs,
    void Function(String workspaceId, AgentTab tab)? onShowAgent,
    void Function(String workspaceId, String tabId)? onAgentRemoved,
  }) {
    final inCard = subTabs != null;
    return AgentWorkspaceView(
      session: session,
      onClose: () {},
      focus: focus,
      subTabs: subTabs,
      onShowAgent: onShowAgent,
      onAgentRemoved: onAgentRemoved,
      onOpenSubTab: !inCard
          ? null
          : (ws, tab, chain, title) => tabs.openAgent(
              _host,
              workspaceId: ws,
              agentTabId: tab,
              title: title,
              chain: chain,
            ),
      onOpenFile: (path, line) => opened.add('$path:$line'),
      onOpenDiff: inCard ? diffs.add : null,
      onOpenTerminal: onOpenTerminal,
      onOpenGit: onOpenGit,
      workspaces: ws,
      browser: files,
      pollEvery: const Duration(days: 1),
      gitRun: (command) async {
        gitCommands.add(command);
        if (command.contains('-uall')) return listText;
        return command.contains('GITSTATUS') ? gitProbe : diffText;
      },
      editor: (context, path, line, close) {
        editors.add('$path:$line');
        return Column(
          children: [
            Text('EDITOR $path'),
            TextButton(onPressed: close, child: const Text('close editor')),
          ],
        );
      },
      chatFor: (wsId, tab, sid) => AgentChat(
        open: (_) async => wire.channel,
        ws: wsId,
        tab: tab.id,
        device: 'test',
        sessionId: sid,
        reconnectDelay: const Duration(days: 1),
        taskTail: (session, task) async => taskOutput,
      ),
    );
  }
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
  await tester.pumpAndSettle();
  h.wire
    ..relay('attached')
    ..relay('live');
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _frames(WidgetTester tester, [int n = 4]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
}

Finder _k(String key) => find.byKey(ValueKey(key));

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    agentLayout.reset();
  });

  group('the sections', () {
    testWidgets('a folder that is no git work tree shows File alone, filling '
        'the panel', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      expect(_k('section-file'), findsOneWidget);
      expect(_k('section-git'), findsNothing);
      expect(h.gitCommands, hasLength(1));
      expect(h.gitCommands.single, contains('rev-parse --is-inside-work-tree'));
      await _end(tester);
    });

    testWidgets('a git work tree shows both: the branch with ahead and behind, '
        'the changed files with their counts', (tester) async {
      final h = _Harness()
        ..gitRepo(
          status:
              '1 .M N... 1 1 1 a b src/a.go\n? notes.md\n'
              '2 R. N... 1 1 1 a b R100 new/b.go\told/b.go',
        );
      await _pump(tester, h);
      expect(_k('section-file'), findsOneWidget);
      expect(_k('section-git'), findsOneWidget);
      expect(find.text('main  ↑1'), findsOneWidget);
      expect(find.text('+2'), findsOneWidget);
      expect(find.text('−1'), findsOneWidget);
      expect(_k('git-src/a.go'), findsOneWidget);
      expect(
        find.descendant(of: _k('git-notes.md'), matching: find.text('new')),
        findsOneWidget,
      ); // untracked, marked
      expect(_k('git-new/b.go'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('a clean work tree says so', (tester) async {
      final h = _Harness()..gitRepo();
      h.gitProbe = h.gitProbe.replaceAll('2\t1\tsrc/a.go\n', '');
      await _pump(tester, h);
      expect(find.text('Working tree clean.'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('each section collapses on its own, and the choice is kept', (
      tester,
    ) async {
      final h = _Harness()..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go');
      await _pump(tester, h);
      expect(_k('git-src/a.go'), findsOneWidget);
      await tester.tap(_k('section-git'));
      await tester.pumpAndSettle();
      expect(_k('git-src/a.go'), findsNothing);
      expect(_k('panel-files'), findsOneWidget);
      await tester.tap(_k('section-file'));
      await tester.pumpAndSettle();
      expect(_k('panel-files'), findsNothing);
      await tester.tap(_k('section-agents'));
      await tester.pumpAndSettle();
      expect(_k('panel-agents'), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('sshbox.agent.panel.gitCollapsed'), isTrue);
      expect(prefs.getBool('sshbox.agent.panel.fileCollapsed'), isTrue);
      expect(prefs.getBool('sshbox.agent.panel.agentsCollapsed'), isTrue);
      await _end(tester);
    });

    testWidgets('the divider between them drags and is remembered', (
      tester,
    ) async {
      final h = _Harness()..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go');
      await _pump(tester, h);
      final before = agentLayout.panelSplit;
      await tester.drag(_k('agent-panel-split'), const Offset(0, 80));
      await tester.pumpAndSettle();
      expect(agentLayout.panelSplit, greaterThan(before));
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getDouble('sshbox.agent.panel.split'),
        agentLayout.panelSplit,
      );
      await _end(tester);
    });
  });

  group('Git refreshes', () {
    testWidgets('when the agent\'s turn ends, and by the button, not when '
        'nothing happened', (tester) async {
      final h = _Harness()..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go');
      await _pump(tester, h);
      int probes() =>
          h.gitCommands.where((c) => c.contains('GITSTATUS')).length;
      expect(probes(), 1);
      await _frames(tester);
      expect(probes(), 1);

      // A turn: the user speaks, the agent works, the result comes.
      h.wire.ev({
        'relay': 'user',
        'by': 'x',
        'message': {
          'type': 'user',
          'message': {'content': 'go'},
        },
      });
      await _frames(tester);
      expect(probes(), 1);
      h.wire.ev({'type': 'result', 'subtype': 'success'});
      await _frames(tester);
      expect(probes(), 2);

      await tester.tap(_k('git-refresh'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(probes(), 3);
      await _end(tester);
    });

    testWidgets('when the window comes back', (tester) async {
      final h = _Harness()..gitRepo();
      await _pump(tester, h);
      final before = h.gitCommands.length;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _frames(tester);
      expect(h.gitCommands.length, before + 1);
      await _end(tester);
    });
  });

  group('the files of the agent', () {
    testWidgets('lists what the agent read and edited, the edited with their '
        'counts at the right, and a peek shows before and after', (
      tester,
    ) async {
      final h = _Harness();
      h.files.files['/srv/svc/src/auth.go'] = 'package auth\nfunc New() {}\n';
      await _pump(tester, h);
      // FILES and AGENTS, both empty.
      expect(find.text('Nothing yet.'), findsNWidgets(2));
      h.wire.edit('t1', 'src/auth.go', 'old line', 'new line\nsecond');
      await _frames(tester);
      expect(_k('file-row-/srv/svc/src/auth.go'), findsOneWidget);
      Finder tag(String path, String word) =>
          find.descendant(of: _k('file-row-$path'), matching: find.text(word));
      // The counts stand where the word was: green and red, at the right.
      expect(tag('/srv/svc/src/auth.go', 'edited'), findsNothing);
      final added = tag('/srv/svc/src/auth.go', '+2');
      final removed = tag('/srv/svc/src/auth.go', '−1');
      final row = tester.getRect(_k('file-row-/srv/svc/src/auth.go'));
      expect(tester.getRect(removed).right, closeTo(row.right, 12));
      expect(
        tester.getRect(added).right,
        lessThan(tester.getRect(removed).left),
      );
      Color? ink(Finder f) => tester.widget<Text>(f).style?.color;
      final palette = TermulThemeData.of(
        tester.element(_k('file-row-/srv/svc/src/auth.go')),
      ).palette;
      expect(ink(added), palette.green);
      expect(ink(removed), palette.red);
      // A file only read is listed as read.
      h.wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': 'r1',
              'name': 'Read',
              'input': {'file_path': '/srv/svc/readme.md'},
            },
          ],
        },
      });
      h.wire.ev({
        'type': 'user',
        'message': {
          'content': [
            {'type': 'tool_result', 'tool_use_id': 'r1', 'content': 'text'},
          ],
        },
      });
      await _frames(tester);
      expect(tag('/srv/svc/readme.md', 'read'), findsOneWidget);

      await tester.tap(_k('file-row-/srv/svc/src/auth.go'));
      await tester.pumpAndSettle();
      // Agent changes first, red and green, the full file behind a toggle.
      expect(_k('peek-changes'), findsOneWidget);
      expect(find.text('old line'), findsOneWidget);
      expect(find.text('new line'), findsOneWidget);
      expect(h.files.reads, isEmpty);
      await tester.tap(find.bySemanticsLabel('Full file'));
      await tester.pumpAndSettle();
      expect(_k('peek-file'), findsOneWidget);
      expect(find.text('func New() {}'), findsOneWidget);
      expect(h.files.reads, ['/srv/svc/src/auth.go']);
      await _end(tester);
    });

    testWidgets('a file that is not changed opens as the full file, and a '
        'banner says when the agent changes a peeked file', (tester) async {
      final h = _Harness();
      h.files.files['/srv/svc/main.go'] = 'package main\n';
      await _pump(tester, h);
      h.wire.edit('t1', 'main.go', 'a', 'b');
      await _frames(tester);
      await tester.tap(_k('file-row-/srv/svc/main.go'));
      await tester.pumpAndSettle();
      expect(_k('peek-banner'), findsNothing);
      h.wire.edit('t2', 'main.go', 'b', 'c');
      await _frames(tester);
      expect(_k('peek-banner'), findsOneWidget);
      expect(find.text('Changed by the agent · reload'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Reload'));
      await tester.pumpAndSettle();
      expect(_k('peek-banner'), findsNothing);
      await _end(tester);
    });

    testWidgets('several peeks are small tabs, and closing them goes back to '
        'the list', (tester) async {
      final h = _Harness();
      h.files.files['/srv/svc/a.go'] = 'a';
      h.files.files['/srv/svc/b.go'] = 'b';
      await _pump(tester, h);
      h.wire.edit('t1', 'a.go', 'x', 'y');
      h.wire.edit('t2', 'b.go', 'x', 'y');
      await _frames(tester);
      await tester.tap(_k('file-row-/srv/svc/a.go'));
      await tester.pumpAndSettle();
      // Back to the list, then the other.
      await tester.tap(find.byTooltip('Back to the list'));
      await tester.pumpAndSettle();
      await tester.tap(_k('file-row-/srv/svc/b.go'));
      await tester.pumpAndSettle();
      expect(_k('peek-tab-file:/srv/svc/a.go'), findsOneWidget);
      expect(_k('peek-tab-file:/srv/svc/b.go'), findsOneWidget);
      await tester.tap(find.byTooltip('Close b.go'));
      await tester.pumpAndSettle();
      expect(_k('peek-tab-file:/srv/svc/b.go'), findsNothing);
      await tester.tap(find.byTooltip('Close a.go'));
      await tester.pumpAndSettle();
      expect(_k('panel-files'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('Recently opened lists what was peeked, newest first, and '
        'keeps it for next time', (tester) async {
      final h = _Harness();
      h.files.files['/srv/svc/a.go'] = 'a';
      h.files.files['/srv/svc/b.go'] = 'b';
      await _pump(tester, h);
      expect(find.text('Recently opened'), findsNothing);
      h.wire.edit('t1', 'a.go', 'x', 'y');
      h.wire.edit('t2', 'b.go', 'x', 'y');
      await _frames(tester);
      for (final f in ['a.go', 'b.go']) {
        await tester.tap(_k('file-row-/srv/svc/$f'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Back to the list'));
        await tester.pumpAndSettle();
      }
      final b = tester.getTopLeft(_k('recent-/srv/svc/b.go'));
      final a = tester.getTopLeft(_k('recent-/srv/svc/a.go'));
      expect(b.dy, lessThan(a.dy));
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getStringList('sshbox.agent.files.recent.box.blur.svc-main'),
        ['/srv/svc/b.go', '/srv/svc/a.go'],
      );
      await _end(tester);
    });
  });

  group('untracked folders in the Git list', () {
    testWidgets('a folder is a folder: icon, a trailing /, it opens inline to '
        'its files, a file peeks, and only the file is a recent one', (
      tester,
    ) async {
      final h = _Harness()..gitRepo(status: '? .claude/\n? my dir/');
      h.listText = '?? .claude/a.md\n?? .claude/sub/b.md\n';
      h.files.files['/srv/svc/.claude/a.md'] = 'hello a';
      await _pump(tester, h);
      expect(find.text('.claude/'), findsOneWidget);
      expect(
        find.text('my dir/'),
        findsOneWidget,
        reason: 'a path with a space',
      );
      // The two folders in the list; the composer's strip has one of its own.
      for (final path in ['.claude', 'my dir']) {
        expect(
          find.descendant(
            of: _k('git-$path'),
            matching: find.byIcon(Icons.folder_outlined),
          ),
          findsOneWidget,
        );
      }
      await tester.tap(_k('git-.claude'));
      await tester.pumpAndSettle();
      expect(h.files.reads, isEmpty, reason: 'a folder is never read');
      expect(find.text('That is a directory, not a file.'), findsNothing);
      expect(_k('git-file-.claude/a.md'), findsOneWidget);
      expect(_k('git-file-.claude/sub/b.md'), findsOneWidget);
      expect(
        h.gitCommands.where((c) => c.contains('-uall')).single,
        contains(".claude"),
      );
      await tester.tap(_k('git-file-.claude/a.md'));
      await tester.pumpAndSettle();
      expect(find.text('hello a'), findsOneWidget);
      await tester.tap(find.byTooltip('Back to the list'));
      await tester.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getStringList('sshbox.agent.files.recent.box.blur.svc-main'),
        ['/srv/svc/.claude/a.md'],
        reason: 'recents get the file and never the folder',
      );
      await tester.tap(_k('git-.claude'));
      await tester.pumpAndSettle();
      expect(_k('git-file-.claude/a.md'), findsNothing, reason: 'folds again');
      await _end(tester);
    });

    testWidgets('a long folder shows 200 and says how many more', (
      tester,
    ) async {
      final h = _Harness()..gitRepo(status: '? big/');
      h.listText = [for (var i = 0; i < 230; i++) '?? big/f$i.txt'].join('\n');
      await _pump(tester, h);
      await tester.tap(_k('git-big'));
      await tester.pumpAndSettle();
      expect(_k('git-more'), findsOneWidget);
      expect(find.text('+30 more'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('a submodule says so and opens nothing', (tester) async {
      final h = _Harness()
        ..gitRepo(status: '1 .M S.M. 160000 160000 160000 a b libs/dep');
      await _pump(tester, h);
      expect(find.text('submodule'), findsOneWidget);
      await tester.tap(_k('git-libs/dep'));
      await tester.pumpAndSettle();
      expect(h.files.reads, isEmpty);
      expect(find.byTooltip('Back to the list'), findsNothing);
      await _end(tester);
    });

    testWidgets('a directory peeked at anyway shows its listing, not an '
        'error, and is not a recent one', (tester) async {
      final h = _Harness()..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go');
      h.listText = '?? docs/x.md\n';
      h.files.dirs.add('/srv/svc/docs');
      // A folder an older version had put in Recently opened.
      SharedPreferences.setMockInitialValues({
        'sshbox.agent.files.recent.box.blur.svc-main': ['/srv/svc/docs'],
      });
      await _pump(tester, h);
      await tester.tap(_k('recent-/srv/svc/docs'));
      await tester.pumpAndSettle();
      expect(find.text('That is a directory, not a file.'), findsNothing);
      expect(_k('peek-folder'), findsOneWidget);
      expect(_k('git-file-docs/x.md'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getStringList('sshbox.agent.files.recent.box.blur.svc-main'),
        ['/srv/svc/docs'],
        reason: 'nothing new was recorded',
      );
      await _end(tester);
    });
  });

  group('sending with a peek open', () {
    testWidgets('a message typed while a file is peeked reaches the agent, '
        'asleep or not, from the very chat the view shows', (tester) async {
      final h = _Harness();
      h.files.files['/srv/svc/a.go'] = 'a';
      await _pump(tester, h);
      h.wire.relay('sleeping');
      h.wire.edit('t1', 'a.go', 'x', 'y');
      await _frames(tester);
      await tester.tap(_k('file-row-/srv/svc/a.go'));
      await tester.pumpAndSettle();
      expect(_k('peek-changes'), findsOneWidget);
      expect(find.text('Sleeping. A message wakes it.'), findsOneWidget);

      await tester.enterText(find.byType(EditableText).last, 'after the peek');
      await tester.tap(find.bySemanticsLabel('Send'));
      await _frames(tester);
      final sent = h.wire.written.where((l) => l.contains('after the peek'));
      expect(sent, hasLength(1), reason: '${h.wire.written}');
      await _end(tester);
    });
  });

  group('paths in the conversation', () {
    testWidgets('a path with a line is a link that peeks at that line; text '
        'in code is not', (tester) async {
      final h = _Harness();
      h.files.files['/srv/svc/src/auth.go'] = [
        for (var i = 1; i <= 60; i++) 'line number $i',
      ].join('\n');
      await _pump(tester, h);
      h.wire.say('The bug is in src/auth.go:42, not in `src/other.go`.');
      await _frames(tester);
      final link = find.textContaining('src/auth.go:42', findRichText: true);
      expect(link, findsWidgets);
      // Tap the link: the paragraph's span whose recogniser is the link's.
      var tapped = 0;
      for (final e in find.byType(RichText).evaluate()) {
        void walk(InlineSpan s) {
          if (s is TextSpan) {
            final r = s.recognizer;
            if (r is TapGestureRecognizer &&
                s.toPlainText().contains('auth.go')) {
              r.onTap?.call();
              tapped++;
            }
            s.children?.forEach(walk);
          }
        }

        walk((e.widget as RichText).text);
      }
      expect(tapped, 1);
      // `src/other.go` in code is no link.
      await _frames(tester);
      await tester.pumpAndSettle();
      expect(_k('peek-file'), findsOneWidget);
      expect(h.files.reads, ['/srv/svc/src/auth.go']);
      // Scrolled to the line and marked.
      expect(find.text('line number 42'), findsOneWidget);
      await _end(tester);
    });
  });

  group('a narrow window', () {
    Finder field() => find.byWidgetPredicate(
      (w) => w is TuiInput && w.hint.startsWith('Message'),
    );

    Future<void> panelKey(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    for (final width in [650.0, 700.0]) {
      testWidgets('at $width the panel is its rail, the conversation keeps its '
          'composer and the panel opens as a page', (tester) async {
        final h = _Harness()..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go');
        h.files.files['/srv/svc/a.go'] = 'a';
        await _pump(tester, h, size: Size(width, 720));
        h.wire.edit('t1', 'a.go', 'x', 'y');
        await _frames(tester);
        expect(_k('agent-panel'), findsNothing);
        expect(_k('agent-panel-rail'), findsOneWidget);
        expect(tester.getSize(field()).width, greaterThanOrEqualTo(280));

        for (final icon in ['rail-file', 'rail-agents', 'rail-git']) {
          await tester.tap(_k(icon));
          await tester.pumpAndSettle();
          expect(find.widgetWithText(AppBar, 'Files'), findsOneWidget);
          expect(_k('file-row-/srv/svc/a.go'), findsOneWidget);
          await tester.pageBack();
          await tester.pumpAndSettle();
        }
        await panelKey(tester);
        expect(find.widgetWithText(AppBar, 'Files'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // A path in the conversation is peeked on the page, and Open full
        // comes back to the card for the file's tab.
        final state = tester.state(find.byType(AgentWorkspaceView)) as dynamic;
        state.peekForTest('a.go', 1);
        await tester.pumpAndSettle();
        expect(_k('peek-file'), findsOneWidget);
        await tester.tap(find.bySemanticsLabel('Open full'));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(AppBar, 'Files'), findsNothing);
        expect(h.opened, ['/srv/svc/a.go:1']);
        // The saved state is the user's: with room again the panel is back.
        expect(agentLayout.panel, AgentPanelState.normal);
        _size(tester, const Size(1400, 800));
        await tester.pumpAndSettle();
        expect(_k('agent-panel'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await _end(tester);
      });
    }

    testWidgets('minimized stays minimized, and its rail still opens the '
        'panel', (tester) async {
      final h = _Harness();
      unawaited(agentLayout.setPanel(AgentPanelState.minimized));
      await _pump(tester, h, size: const Size(650, 720));
      await tester.tap(_k('rail-file'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'Files'), findsOneWidget);
      expect(agentLayout.panel, AgentPanelState.minimized);
      await _end(tester);
    });

    testWidgets('where the panel just fits, a peek widens it no further than '
        'the conversation can spare', (tester) async {
      final h = _Harness();
      h.files.files['/srv/svc/a.go'] = 'a';
      await _pump(tester, h, size: const Size(751, 720));
      expect(tester.getSize(_k('agent-panel')).width, 300);
      final state = tester.state(find.byType(AgentWorkspaceView)) as dynamic;
      state.peekForTest('a.go', 1);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // 751 less the conversation's 420.
      expect(tester.getSize(_k('agent-panel')).width, 331);
      await _end(tester);
    });
  });

  group('the panel\'s size', () {
    testWidgets('minimized is a rail with Files and Agents icons and, in a git '
        'tree, a Git icon, with badges; an icon brings the panel back', (
      tester,
    ) async {
      final h = _Harness()
        ..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go\n? one.md\n? two.md');
      await _pump(tester, h);
      h.wire.edit('t1', 'a.go', 'x', 'y');
      await _frames(tester);
      await tester.tap(_k('panel-minimize'));
      await tester.pumpAndSettle();
      expect(_k('agent-panel-rail'), findsOneWidget);
      expect(tester.getSize(_k('agent-panel-rail')).width, 36);
      // Only the section icons: no expand button of its own.
      expect(
        find.descendant(
          of: _k('agent-panel-rail'),
          matching: find.byType(IconButton),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: _k('agent-panel-rail'),
          matching: find.byType(InkWell),
        ),
        findsNWidgets(3),
      );
      expect(_k('agent-panel'), findsNothing);
      expect(
        find.descendant(of: _k('rail-file'), matching: find.text('1')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: _k('rail-git'), matching: find.text('3')),
        findsOneWidget,
      );
      await tester.tap(_k('rail-git'));
      await tester.pumpAndSettle();
      expect(_k('agent-panel'), findsOneWidget);
      expect(agentLayout.panel, AgentPanelState.normal);
      await _end(tester);
    });

    testWidgets('a project with no git has no Git icon on the rail', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.tap(_k('panel-minimize'));
      await tester.pumpAndSettle();
      expect(_k('rail-file'), findsOneWidget);
      expect(_k('rail-git'), findsNothing);
      expect(
        find.descendant(
          of: _k('agent-panel-rail'),
          matching: find.byType(InkWell),
        ),
        findsNWidgets(2),
      );
      await _end(tester);
    });

    testWidgets('expanded is about half the window and restores; a peek from '
        'the rail opens the panel at its normal width with the viewer', (
      tester,
    ) async {
      final h = _Harness();
      h.files.files['/srv/svc/a.go'] = 'a';
      await _pump(tester, h);
      expect(tester.getSize(_k('agent-panel')).width, 300);
      await tester.tap(_k('panel-expand'));
      await tester.pumpAndSettle();
      expect(tester.getSize(_k('agent-panel')).width, 700);
      await tester.tap(_k('panel-expand'));
      await tester.pumpAndSettle();
      expect(tester.getSize(_k('agent-panel')).width, 300);

      h.wire.edit('t1', 'a.go', 'x', 'y');
      await _frames(tester);
      await tester.tap(_k('panel-minimize'));
      await tester.pumpAndSettle();
      // The conversation links to a path while the panel is a rail.
      h.wire.say('See a.go:1 for it.');
      await _frames(tester);
      final state = tester.state(find.byType(AgentWorkspaceView)) as dynamic;
      state.peekForTest('a.go', 1);
      await tester.pumpAndSettle();
      expect(_k('agent-panel-rail'), findsNothing);
      expect(agentLayout.panel, AgentPanelState.normal);
      expect(_k('peek-file'), findsOneWidget);
      // Widened for the viewer.
      expect(
        tester.getSize(_k('agent-panel')).width,
        greaterThanOrEqualTo(520),
      );
      await _end(tester);
    });

    testWidgets('the width drags within its limits, and the state, the width '
        'and the sections come back after a restart', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.drag(_k('agent-panel-resize'), const Offset(-80, 0));
      await tester.pumpAndSettle();
      expect(tester.getSize(_k('agent-panel')).width, 380);
      await tester.drag(_k('agent-panel-resize'), const Offset(-900, 0));
      await tester.pumpAndSettle();
      expect(
        tester.getSize(_k('agent-panel')).width,
        AgentLayoutSetting.maxWidth,
      );
      await tester.tap(_k('panel-expand'));
      await tester.pumpAndSettle();
      final width = agentLayout.panelWidth;
      agentLayout.reset();
      expect(agentLayout.panel, AgentPanelState.normal);
      await agentLayout.load();
      expect(agentLayout.panel, AgentPanelState.expanded);
      expect(agentLayout.panelWidth, width);
      await _end(tester);
    });

    testWidgets('Ctrl+Shift+B toggles minimized, and Ctrl+B alone is not it', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      Future<void> chord({required bool shift}) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
        if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      await chord(shift: false);
      expect(agentLayout.panel, AgentPanelState.normal);
      await chord(shift: true);
      expect(agentLayout.panel, AgentPanelState.minimized);
      await chord(shift: true);
      expect(agentLayout.panel, AgentPanelState.normal);
      await _end(tester);
    });
  });

  group('the git diff peek', () {
    testWidgets('a changed file opens its diff against HEAD, coloured; an '
        'untracked file opens as the file', (tester) async {
      final h = _Harness()
        ..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go\n? notes.md')
        ..diffText =
            'diff --git a/src/a.go b/src/a.go\n@@ -1 +1 @@\n-old\n+new\n';
      h.files.files['/srv/svc/notes.md'] = 'untracked text';
      await _pump(tester, h);
      await tester.tap(_k('git-src/a.go'));
      await tester.pumpAndSettle();
      expect(_k('peek-diff'), findsOneWidget);
      expect(find.text('+new'), findsOneWidget);
      expect(find.text('-old'), findsOneWidget);
      final diffCmd = h.gitCommands.lastWhere((c) => c.contains('HEAD -- '));
      expect(diffCmd, contains("'src/a.go'"));
      expect(diffCmd, contains('HEAD'));
      await tester.tap(find.byTooltip('Back to the list'));
      await tester.pumpAndSettle();
      await tester.tap(_k('git-notes.md'));
      await tester.pumpAndSettle();
      expect(_k('peek-diff'), findsNothing);
      expect(find.text('untracked text'), findsOneWidget);
      await _end(tester);
    });
  });

  group('working with', () {
    Finder inRow(String key, String text) =>
        find.descendant(of: _k(key), matching: find.text(text));

    testWidgets('the header says so, and a file that failed is not listed', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      expect(find.text('Working with'), findsOneWidget);
      h.wire.call('r1', 'Read', {'file_path': '/srv/svc/a.md'});
      h.wire.call(
        'r2',
        'Read',
        {'file_path': '/srv/svc/gone.md'},
        result: 'no such file',
        failed: true,
      );
      // Read and then written: edited, and the latest is first.
      h.wire.call('r3', 'Read', {'file_path': '/srv/svc/b.md'});
      h.wire.edit('e1', 'b.md', 'x', 'y');
      await _frames(tester);
      expect(_k('file-row-/srv/svc/gone.md'), findsNothing);
      expect(_k('file-row-/srv/svc/b.md'), findsOneWidget);
      expect(inRow('file-row-/srv/svc/b.md', '+1'), findsOneWidget);
      expect(inRow('file-row-/srv/svc/b.md', '−1'), findsOneWidget);
      expect(inRow('file-row-/srv/svc/a.md', 'read'), findsOneWidget);
      expect(
        tester.getTopLeft(_k('file-row-/srv/svc/b.md')).dy,
        lessThan(tester.getTopLeft(_k('file-row-/srv/svc/a.md')).dy),
      );
      await _end(tester);
    });

    testWidgets('a click peeks at a file and a double-click opens it as a tab', (
      tester,
    ) async {
      final h = _Harness();
      h.files.files['/srv/svc/a.go'] = 'a';
      await _pump(tester, h);
      h.wire.call('r1', 'Read', {'file_path': '/srv/svc/a.go'});
      await _frames(tester);
      await tester.tap(_k('file-row-/srv/svc/a.go'));
      await tester.pumpAndSettle();
      expect(_k('peek-file'), findsOneWidget);
      expect(h.editors, isEmpty);
      // Past the double-click time, a press in the same place is just a press.
      await tester.tap(find.byTooltip('Back to the list'));
      await tester.pumpAndSettle();
      final at = tester.getCenter(_k('file-row-/srv/svc/a.go'));
      final before = h.opened.length;
      await clickAt(tester, at, 1000);
      await tester.pumpAndSettle();
      await clickAt(tester, at, 1400);
      await tester.pumpAndSettle();
      expect(h.opened, hasLength(before));
      await tester.tap(find.byTooltip('Back to the list'));
      await tester.pumpAndSettle();
      await clickAt(tester, at, 5000);
      await tester.pumpAndSettle();
      await clickAt(tester, at, 5080);
      await tester.pumpAndSettle();
      expect(h.opened, hasLength(before + 1));
      expect(h.opened.last, '/srv/svc/a.go:null');
      await _end(tester);
    });

    // #1088: the peek can take longer than the double-click time to build
    // while the second press waits. The presses' own times still count.
    testWidgets('a double-click the app gets to late still opens the tab', (
      tester,
    ) async {
      final h = _Harness();
      h.files.files['/srv/svc/a.go'] = 'a';
      await _pump(tester, h);
      h.wire.call('r1', 'Read', {'file_path': '/srv/svc/a.go'});
      await _frames(tester);
      final at = tester.getCenter(_k('file-row-/srv/svc/a.go'));
      await clickAt(tester, at, 1000);
      await tester.pump(const Duration(seconds: 2));
      await clickAt(tester, at, 1060);
      await tester.pumpAndSettle();
      expect(h.opened, contains('/srv/svc/a.go:null'));
      await _end(tester);
    });

    testWidgets(
      'sub-agents are listed with how they stand and their last line, '
      'running ones first',
      (tester) async {
        final h = _Harness();
        await _pump(tester, h);
        h.wire.subAgent('a1', 'Explore', 'Looking at the tests');
        h.wire.subAgent('a2', 'Plan', 'first\nWriting the plan\n');
        h.wire.taskEnded('a2', 'completed');
        await _frames(tester);
        expect(inRow('sub-a1', 'Explore'), findsOneWidget);
        expect(inRow('sub-a1', 'sub-agent'), findsOneWidget);
        expect(inRow('sub-a1', 'running'), findsOneWidget);
        expect(inRow('sub-a1', 'Looking at the tests'), findsOneWidget);
        expect(inRow('sub-a2', 'done'), findsOneWidget);
        expect(inRow('sub-a2', 'Writing the plan'), findsOneWidget);
        expect(
          tester.getTopLeft(_k('sub-a1')).dy,
          lessThan(tester.getTopLeft(_k('sub-a2')).dy),
        );
        h.wire.taskEnded('a1', 'failed');
        await _frames(tester);
        expect(inRow('sub-a1', 'failed'), findsOneWidget);
        await _end(tester);
      },
    );

    testWidgets('a session it talks with links to the sidebar agent of that '
        'name, and never makes a second one', (tester) async {
      final h = _Harness();
      final ws = _ws();
      (((ws['projects'] as List).first as Map)['tabs'] as List).add({
        'id': 'svc-api',
        'name': 'api',
        'session': 's2',
      });
      h.host.files['blur'] = ws;
      h.host.states['blur/svc-api'] = 'running';
      h.host.holds['blur/svc-api'] = {'asking': 1};
      await _pump(tester, h);
      h.wire.ev({
        'relay': 'peers',
        'peers': [
          {
            'name': 'API',
            'direction': 'both',
            'count': 2,
            'last_preview': 'may I push?',
          },
          {'name': 'elsewhere', 'direction': 'out', 'count': 1},
          // The agent itself is no link.
          {'name': 'main', 'direction': 'in', 'count': 1},
        ],
      });
      await _frames(tester);
      expect(inRow('peer-API', 'needs you'), findsOneWidget);
      expect(inRow('peer-API', 'may I push?'), findsOneWidget);
      expect(inRow('peer-API', '↗'), findsOneWidget);
      expect(inRow('peer-elsewhere', '↗'), findsNothing);
      expect(inRow('peer-main', '↗'), findsNothing);
      await tester.tap(_k('peer-API'));
      await tester.pumpAndSettle();
      final state = tester.state(find.byType(AgentWorkspaceView)) as dynamic;
      expect(state.selectedForTest, 'blur/svc-api');
      expect(h.ws.workspaces.single.allTabs, hasLength(2));
      await _end(tester);
    });

    testWidgets("the agent's own files are marked in the Git changes", (
      tester,
    ) async {
      final h = _Harness()
        ..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go\n? notes.md');
      await _pump(tester, h);
      h.wire.edit('e1', 'src/a.go', 'x', 'y');
      await _frames(tester);
      expect(find.text('GIT CHANGES'), findsOneWidget);
      Finder mark(String path) => find.descendant(
        of: _k('git-$path'),
        matching: find.byTooltip('Edited by this agent'),
      );
      expect(mark('src/a.go'), findsOneWidget);
      expect(mark('notes.md'), findsNothing);
      await _end(tester);
    });

    testWidgets('× closes the panel, the header button puts it back, and the '
        'choice is kept', (tester) async {
      final h = _Harness();
      h.files.files['/srv/svc/a.go'] = 'a';
      await _pump(tester, h);
      final wide = tester.getSize(find.byType(AgentTabView)).width;
      expect(_k('panel-reopen'), findsNothing);
      await tester.tap(_k('panel-close'));
      await tester.pumpAndSettle();
      expect(_k('agent-panel'), findsNothing);
      expect(_k('agent-panel-rail'), findsNothing);
      expect(
        tester.getSize(find.byType(AgentTabView)).width,
        greaterThan(wide),
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('sshbox.agent.panel.state'), 'closed');
      await tester.tap(_k('panel-reopen'));
      await tester.pumpAndSettle();
      expect(_k('agent-panel'), findsOneWidget);
      expect(_k('panel-reopen'), findsNothing);

      // A path tapped in the conversation brings it back too, and the old one
      // is not peeked again after the next close.
      final state = tester.state(find.byType(AgentWorkspaceView)) as dynamic;
      await tester.tap(_k('panel-close'));
      await tester.pumpAndSettle();
      state.peekForTest('a.go', 1);
      await tester.pumpAndSettle();
      expect(_k('peek-file'), findsOneWidget);
      await tester.tap(_k('panel-close'));
      await tester.pumpAndSettle();
      await tester.tap(_k('panel-reopen'));
      await tester.pumpAndSettle();
      expect(_k('peek-file'), findsNothing);
      await _end(tester);
    });

    testWidgets('a click on a sub-agent peeks at its conversation read only, '
        'and back returns', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking at the tests');
      await _frames(tester);
      await tester.tap(_k('sub-a1'));
      await _frames(tester);
      expect(_k('sub-view'), findsOneWidget);
      expect(inRow('sub-prompt', 'Look for Explore'), findsOneWidget);
      expect(find.textContaining('Looking at the tests'), findsWidgets);
      expect(find.textContaining('Read-only · 0 tools'), findsOneWidget);
      // Nothing to type into but the agent's own composer.
      expect(
        find.descendant(
          of: _k('agent-panel'),
          matching: find.byType(TextField),
        ),
        findsNothing,
      );
      await tester.tap(_k('sub-back'));
      await _frames(tester);
      expect(_k('sub-view'), findsNothing);
      expect(_k('sub-a1'), findsOneWidget);
      await _end(tester);
    });

    for (final (waits, words) in [
      (false, 'main keeps running and gets no result from it.'),
      (true, "main's turn stops too and waits for you."),
    ]) {
      testWidgets('Stop on a ${waits ? 'foreground' : 'background'} sub-agent '
          'asks first, saying what becomes of the agent', (tester) async {
        final h = _Harness();
        await _pump(tester, h);
        h.wire.subAgent('a1', 'Explore', 'Looking', waits: waits);
        await _frames(tester);
        bool asked() => h.wire.written.any((w) => w.contains('stop_task'));
        await tester.tap(_k('sub-stop-a1'));
        await _frames(tester, 8);
        expect(find.text('Stop the Explore sub-agent?'), findsOneWidget);
        expect(find.text(words), findsOneWidget);
        await tester.tap(find.bySemanticsLabel('Cancel'));
        await _frames(tester, 8);
        expect(asked(), isFalse);
        await tester.tap(_k('sub-stop-a1'));
        await _frames(tester, 8);
        await tester.tap(find.bySemanticsLabel('Stop').last);
        await _frames(tester);
        expect(asked(), isTrue);
        expect(h.wire.written.join(), contains('"task_id":"t-a1"'));
        expect(inRow('sub-a1', 'stopping…'), findsOneWidget);
        expect(_k('sub-stop-a1'), findsNothing);
        h.wire.taskEnded('a1', 'stopped');
        await _frames(tester);
        expect(inRow('sub-a1', 'stopped'), findsOneWidget);
        await _end(tester);
      });
    }
  });

  group('in the card', () {
    Future<void> pumpCard(WidgetTester tester, _Harness h) async {
      _size(tester, const Size(1400, 800));
      h.openTab();
      await tester.pumpWidget(h.card());
      await tester.pumpAndSettle();
      h.wire
        ..relay('attached')
        ..relay('live');
      await tester.pump(const Duration(milliseconds: 50));
    }

    Future<void> openSubTab(WidgetTester tester) async {
      await tester.tap(_k('sub-a1'));
      await _frames(tester);
      await tester.tap(_k('sub-open'));
      await _frames(tester);
    }

    String status(WidgetTester tester) =>
        tester.widget<TuiText>(_k('sub-status')).data;

    testWidgets('Open as tab adds a sub-agent tab to the card', (tester) async {
      final h = _Harness();
      await pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      h.wire.ev({
        'type': 'assistant',
        'parent_tool_use_id': 'a1',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': 'a2',
              'name': 'Agent',
              'input': {'subagent_type': 'Search', 'prompt': 'deeper'},
            },
          ],
        },
      });
      await _frames(tester);
      await openSubTab(tester);

      final sub = h.tabs.agentTabs.last;
      expect(h.tabs.agentTabs, hasLength(2));
      expect(h.tabs.activeAgent, sub);
      expect(sub.title, 'Explore');
      expect(sub.chain, ['a1']);
      expect(find.byType(SubAgentTabView), findsOneWidget);
      expect(status(tester), startsWith('running · 1 tool'));
      // The window's strip holds the tab: the view draws none, no panel and
      // no close of its own, and there is nothing to type into.
      expect(_k('sub-tab-blur/svc-main/a1'), findsNothing);
      expect(_k('sub-close'), findsNothing);
      expect(_k('agent-panel'), findsNothing);
      expect(find.byType(TextField), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyX, character: 'x');
      await _frames(tester);
      expect(
        tester
            .widget<TextField>(
              find.byType(TextField, skipOffstage: false).first,
            )
            .controller!
            .text,
        isEmpty,
      );

      // A nested one is a tab of its own, with no Stop of its own.
      await tester.tap(_k('sub-open-a2'));
      await _frames(tester);
      expect(h.tabs.activeAgent!.chain, ['a1', 'a2']);
      expect(h.tabs.agentTabs, hasLength(3));
      expect(_k('sub-tab-stop'), findsNothing);
      await tester.tap(_k('sub-crumb-0'));
      await _frames(tester);
      expect(h.tabs.activeAgent, sub);
      expect(h.tabs.agentTabs, hasLength(3));

      // Stop asks first; the tab says how it ended and stays readable.
      await tester.tap(_k('sub-tab-stop'));
      await _frames(tester, 8);
      expect(find.text('Stop the Explore sub-agent?'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Stop').last);
      await _frames(tester, 8);
      expect(h.wire.written.join(), contains('"task_id":"t-a1"'));
      expect(status(tester), startsWith('stopping…'));
      expect(_k('sub-tab-stop'), findsNothing);
      h.wire.taskEnded('a1', 'stopped');
      await _frames(tester);
      expect(status(tester), startsWith('stopped'));
      expect(find.textContaining('Looking'), findsWidgets);

      // The agent's crumb shows its own tab, and the sub-agent's stays.
      await tester.tap(_k('sub-crumb-agent'));
      await _frames(tester);
      expect(h.tabs.activeAgent, h.tabs.agentTabs.first);
      expect(h.tabs.agentTabs, contains(sub));
      expect(find.byType(SubAgentTabView), findsNothing);
      expect(_k('agent-panel'), findsOneWidget);
      // Picked again, and closed: back to the agent.
      h.tabs.select(null, agent: sub);
      await _frames(tester);
      expect(find.byType(SubAgentTabView), findsOneWidget);
      h.tabs.closeAgent(sub);
      await _frames(tester);
      expect(h.tabs.activeAgent, h.tabs.agentTabs.first);
      expect(find.byType(SubAgentTabView), findsNothing);
      await _end(tester);
    });

    testWidgets('a file opens as a file tab of the host', (tester) async {
      final h = _Harness();
      h.files.files['/srv/svc/a.go'] = 'a';
      await pumpCard(tester, h);
      h.wire.edit('t1', 'a.go', 'x', 'y');
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await tester.tap(_k('file-row-/srv/svc/a.go'));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.bySemanticsLabel('Open full'));
      await _frames(tester);
      expect(h.opened, ['/srv/svc/a.go:null']);
      expect(find.textContaining('EDITOR'), findsNothing);
      expect(_k('file-tab-/srv/svc/a.go'), findsNothing);

      // A path in a sub-agent's conversation, with no panel to peek in.
      await tester.tap(find.byTooltip('Back to the list'));
      await _frames(tester);
      await openSubTab(tester);
      tester
          .widget<SubAgentTabView>(find.byType(SubAgentTabView))
          .onTapLink('b.go', '$fileLinkScheme:b.go#L3', '');
      await _frames(tester);
      expect(h.opened.last, '/srv/svc/b.go:3');
      await _end(tester);
    });

    testWidgets("closing the agent's tab keeps the sub-agent tab", (
      tester,
    ) async {
      final h = _Harness();
      await pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);
      final view = tester.state(find.byType(AgentWorkspaceView));

      h.tabs.closeAgent(h.tabs.agentTabs.first);
      await _frames(tester);
      expect(h.tabs.agentTabs.single.isSubAgent, isTrue);
      expect(tester.state(find.byType(AgentWorkspaceView)), same(view));
      // It still follows.
      h.wire.ev({
        'type': 'assistant',
        'parent_tool_use_id': 'a1',
        'message': {
          'content': [
            {'type': 'text', 'text': 'Found it'},
          ],
        },
      });
      await _frames(tester);
      expect(find.textContaining('Found it'), findsWidgets);
      h.wire.taskEnded('a1', 'completed');
      await _frames(tester);
      expect(status(tester), startsWith('done'));
      // Nothing was asked of the host: no stop.
      expect(h.wire.written.where((w) => w.contains('stop_task')), isEmpty);

      // Its agent's crumb opens the agent's tab again.
      await tester.tap(_k('sub-crumb-agent'));
      await _frames(tester);
      expect(h.tabs.agentTabs, hasLength(2));
      expect(h.tabs.activeAgent!.isSubAgent, isFalse);
      expect(find.byType(SubAgentTabView), findsNothing);
      await _end(tester);
    });
  });

  group('selecting in the read-only views', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
    final copied = <String>[];
    setUp(() {
      copied.clear();
      copyOnSelect.value = true;
    });

    /// A sub-agent that has said something, and a background command that has
    /// written something.
    Future<void> show(WidgetTester tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final h = _Harness()..taskOutput = 'ready on port 3000\n';
      _size(tester, const Size(1400, 800));
      h.openTab();
      await tester.pumpWidget(h.card());
      await tester.pumpAndSettle();
      h.wire
        ..relay('attached')
        ..relay('live');
      await tester.pump(const Duration(milliseconds: 50));
      h.wire.subAgent('a1', 'Explore', 'Looking at the tests');
      h.wire.background('b1', 'bg1', 'npm run dev');
      await _frames(tester);
    }

    /// Drags the mouse over [words], shown in [view].
    Future<void> drag(WidgetTester tester, Finder view, String words) async {
      final para = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: view,
          matching: find.textContaining(words, findRichText: true),
        ),
      );
      final from = para.text.toPlainText().indexOf(words);
      Rect box(int at) => para
          .getBoxesForSelection(
            TextSelection(baseOffset: at, extentOffset: at + 1),
          )
          .first
          .toRect()
          .shift(para.localToGlobal(Offset.zero));
      final start = box(from).centerLeft + const Offset(1, 0);
      final end = box(from + words.length - 1).centerRight - const Offset(1, 0);
      final g = await tester.startGesture(start, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      await g.moveTo(Offset.lerp(start, end, 0.5)!);
      await tester.pump(const Duration(milliseconds: 16));
      await g.moveTo(end);
      await tester.pump(const Duration(milliseconds: 16));
      await g.up();
      await tester.pump();
      await g.removePointer();
      await tester.pump(const Duration(milliseconds: 400));
    }

    /// Until the "Copied" toast is gone, so the next one is told apart.
    Future<void> toastGone(WidgetTester tester) async {
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Copied'), findsNothing);
    }

    Future<void> end(WidgetTester tester) async {
      await _end(tester);
      await tester.pump(const Duration(seconds: 6));
    }

    testWidgets('a selection in a sub-agent view is copied on mouse-up', (
      tester,
    ) async {
      await show(tester);
      await tester.tap(_k('sub-a1'));
      await _frames(tester);
      // A click selects nothing: nothing is copied and nothing said.
      await tester.tap(
        find.descendant(of: _k('sub-view'), matching: _k('sub-prompt')),
        kind: PointerDeviceKind.mouse,
      );
      await _frames(tester);
      expect(copied, isEmpty);
      expect(find.text('Copied'), findsNothing);
      await drag(tester, _k('sub-view'), 'at the tests');
      expect(copied, ['at the tests']);
      expect(find.text('Copied'), findsOneWidget);
      // And in a tab of its own.
      copied.clear();
      await toastGone(tester);
      await tester.tap(_k('sub-open'));
      await _frames(tester);
      await drag(tester, find.byType(SubAgentTabView), 'Looking at');
      expect(copied, ['Looking at']);
      expect(find.text('Copied'), findsOneWidget);
      await end(tester);
    }, variant: mac);

    testWidgets('a selection in a process\'s output is copied', (tester) async {
      await show(tester);
      await tester.tap(_k('process-tab-bg1'));
      await _frames(tester);
      await drag(tester, _k('process-output'), 'on port');
      expect(copied, ['on port']);
      expect(find.text('Copied'), findsOneWidget);
      await end(tester);
    }, variant: mac);

    testWidgets('with the setting off nothing is copied', (tester) async {
      copyOnSelect.value = false;
      addTearDown(() => copyOnSelect.value = true);
      await show(tester);
      await tester.tap(_k('sub-a1'));
      await _frames(tester);
      await tester.tap(_k('process-tab-bg1'));
      await _frames(tester);
      for (final (view, words) in [
        ('sub-view', 'at the tests'),
        ('process-output', 'on port'),
      ]) {
        copied.clear();
        await drag(tester, _k(view), words);
        expect(copied, isEmpty, reason: view);
        expect(find.text('Copied'), findsNothing);
        // The chord still copies what was selected.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();
        expect(copied, [words], reason: view);
      }
      await end(tester);
    }, variant: mac);
  });

  group('the processes of an agent', () {
    String outcome(WidgetTester tester) =>
        tester.widget<TuiText>(_k('process-outcome')).data;
    Color dot(WidgetTester tester, String id) =>
        (tester.widget<Container>(_k('process-dot-$id')).decoration!
                as BoxDecoration)
            .color!;
    Finder inside(String key, String text) =>
        find.descendant(of: _k(key), matching: find.textContaining(text));

    testWidgets('a background command is a read-only tab after the terminals, '
        'and Stop process ends it as stopped by you', (tester) async {
      final h = _Harness()..taskOutput = 'ready on :3000\n';
      await _pump(tester, h);
      expect(_k('processes-of'), findsNothing);
      h.wire.background('b1', 'bg1', 'npm run dev');
      // One that the turn waits for is no process.
      h.wire.background('f1', 'fg1', 'sleep 30', waits: true);
      await _frames(tester);
      expect(inside('processes-of', 'Processes of main'), findsOneWidget);
      expect(inside('process-tab-bg1', 'npm run dev'), findsOneWidget);
      expect(_k('process-tab-fg1'), findsNothing);
      expect(dot(tester, 'bg1'), TermulPalette.paper.green);
      expect(_k('process-close-bg1'), findsNothing);
      // Nothing ends in the row of a command that still runs.
      expect(_k('outcome-b1'), findsNothing);
      await tester.tap(_k('process-tab-bg1'));
      await _frames(tester);
      expect(inside('process-output', 'ready on :3000'), findsOneWidget);
      expect(outcome(tester), startsWith('running'));
      expect(
        find.descendant(
          of: _k('process-output'),
          matching: find.byType(TextField),
        ),
        findsNothing,
      );
      await tester.tap(_k('process-stop'));
      await _frames(tester);
      expect(h.wire.written.join(), contains('"task_id":"bg1"'));
      expect(outcome(tester), startsWith('stopping…'));
      h.wire.updated('bg1', 'killed');
      await _frames(tester);
      expect(outcome(tester), startsWith('stopped by you'));
      expect(_k('process-stop'), findsNothing);
      expect(dot(tester, 'bg1'), TermulPalette.paper.muted);
      expect(inside('outcome-b1', 'stopped by you'), findsOneWidget);
      // It keeps its last output, until its ×.
      expect(inside('process-output', 'ready on :3000'), findsOneWidget);
      await tester.tap(_k('process-close-bg1'));
      await _frames(tester);
      expect(_k('process-tab-bg1'), findsNothing);
      expect(_k('process-output'), findsNothing);
      expect(inside('outcome-b1', 'stopped by you'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('one that failed is red and says its exit code', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      h.wire.background('b1', 'bg1', 'make');
      h.wire.ev({
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': 'bg1',
        'tool_use_id': 'b1',
        'status': 'failed',
        'summary': 'Background command "d" failed with exit code 3',
      });
      await _frames(tester);
      expect(dot(tester, 'bg1'), TermulPalette.paper.red);
      expect(inside('outcome-b1', 'exit 3'), findsOneWidget);
      await tester.tap(_k('process-tab-bg1'));
      await _frames(tester);
      expect(outcome(tester), startsWith('exit 3'));
      await _end(tester);
    });

    testWidgets('a jeansh job is read and stopped through the host', (
      tester,
    ) async {
      final h = _Harness()..host.jobOutput = 'tick 1\ntick 2\n';
      await _pump(tester, h);
      h.wire.jobs([
        {'id': 'j1', 'state': 'running', 'command': './watch.sh'},
      ]);
      await _frames(tester);
      await tester.tap(_k('process-tab-j1'));
      await _frames(tester);
      expect(inside('process-output', 'tick 2'), findsOneWidget);
      await tester.tap(_k('process-stop'));
      await _frames(tester);
      expect(
        h.host.commands.where((c) => c.contains(' jobs stop ')),
        hasLength(1),
      );
      h.wire.jobs([
        {
          'id': 'j1',
          'state': 'stopped',
          'command': './watch.sh',
          'exit': 143,
          'by': 'user',
        },
      ]);
      await _frames(tester);
      expect(outcome(tester), startsWith('stopped by you'));
      expect(inside('process-output', 'tick 2'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('they belong to their agent: another shows none of them, and '
        'Remove says they stop', (tester) async {
      final h = _Harness();
      h.host.files['blur'] = _ws()
        ..['projects'][0]['tabs'] = [
          {'id': 'svc-main', 'name': 'main', 'session': 's1'},
          {'id': 'svc-other', 'name': 'other', 'session': 's2'},
        ];
      h.host.states['blur/svc-main'] = 'running';
      await _pump(tester, h);
      h.wire.background('b1', 'bg1', 'npm run dev');
      h.wire.jobs([
        {'id': 'j1', 'state': 'running', 'command': './watch.sh'},
      ]);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      // Two processes and a background sub-agent, which has no tab down here.
      expect(_k('process-tab-t-a1'), findsNothing);
      Future<void> ask(String tab, {AgentMenuAction? action}) async {
        h.focus.value = AgentFocus(
          workspace: 'blur',
          project: 'svc',
          tab: tab,
          action: action,
        );
        await _frames(tester, 8);
      }

      await ask('svc-other');
      expect(_k('processes-of'), findsNothing);
      await ask('svc-main');
      expect(_k('process-tab-bg1'), findsOneWidget);
      await ask('svc-main', action: AgentMenuAction.removeAgent);
      expect(
        find.text(
          'Its conversation leaves this list. 3 running jobs will stop.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.bySemanticsLabel('Cancel'));
      await _frames(tester, 8);
      await _end(tester);
    });
  });

  group('the schedules of an agent', () {
    Finder inside(String key, String text) =>
        find.descendant(of: _k(key), matching: find.textContaining(text));

    Map<String, dynamic> job(List<Map<String, dynamic>> runs) => {
      'id': 's1',
      'kind': 'cron',
      'recurring': true,
      'human': 'Every 15 minutes',
      'prompt': 'check the deploy',
      // A little under four minutes from now, said as four.
      'next': DateTime.now()
          .add(const Duration(minutes: 3, seconds: 30))
          .millisecondsSinceEpoch,
      'state': 'active',
      'runs': runs,
    };

    void schedules(
      _Harness h,
      List<Map<String, dynamic>> jobs, [
      List<Map<String, dynamic>> past = const [],
    ]) => h.wire.ev({'relay': 'schedules', 'jobs': jobs, 'past': past});

    testWidgets('a tab of their own while one is to come, cancelled by asking '
        'the agent', (tester) async {
      final h = _Harness();
      h.host.states['blur/svc-main'] = 'running';
      await _pump(tester, h);
      expect(_k('schedules-tab'), findsNothing);
      schedules(h, [job(const [])]);
      await _frames(tester);
      await tester.tap(_k('schedules-tab'));
      await _frames(tester);
      expect(inside('schedule-s1', 'check the deploy'), findsOneWidget);
      expect(
        inside('schedule-s1', 'every 15 minutes · next in 4 min'),
        findsOneWidget,
      );
      expect(inside('schedules-view', 'Nothing yet.'), findsOneWidget);
      await tester.tap(_k('schedule-cancel-s1'));
      await _frames(tester);
      expect(h.wire.written.join(), contains('Delete the schedule s1 '));
      expect(inside('schedule-s1', 'Cancelling…'), findsOneWidget);
      expect(_k('schedule-cancel-s1'), findsNothing);
      // Gone once Claude says so, and its tab with it.
      schedules(h, const [], [
        {...job(const []), 'state': 'cancelled'},
      ]);
      await _frames(tester);
      expect(_k('schedules-tab'), findsNothing);
      expect(_k('schedules-view'), findsNothing);
      await _end(tester);
    });

    testWidgets('the run history says how each went, and a row takes the '
        'conversation back to it', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      final first = h.wire.seq + 1;
      h.wire.say('deploy is green');
      for (var i = 0; i < 40; i++) {
        h.wire.say('later $i\n\nand more\n\nand more');
      }
      final at = DateTime.now().millisecondsSinceEpoch;
      schedules(h, [
        job([
          {'at': at - 900000, 'seq': first, 'result': 'deploy is green'},
          {'at': at, 'seq': h.wire.seq, 'result': 'timed out', 'failed': true},
        ]),
      ]);
      await _frames(tester, 8);
      final old = find.textContaining('deploy is green');
      expect(old, findsNothing, reason: 'the conversation is at its end');
      await tester.tap(_k('schedules-tab'));
      await _frames(tester);
      // Newest first.
      expect(inside('schedule-run-0', 'timed out'), findsOneWidget);
      expect(inside('schedule-run-1', 'deploy is green'), findsOneWidget);
      final failed = tester.widget<TuiText>(
        find.descendant(
          of: _k('schedule-run-0'),
          matching: find.byWidgetPredicate(
            (w) => w is TuiText && w.data == 'timed out',
          ),
        ),
      );
      expect(failed.tone, TuiTextTone.red);
      Future<void> goes() async {
        await tester.tap(_k('schedule-run-1'));
        await _frames(tester, 40);
        // The conversation, not only the history's own row.
        expect(old, findsNWidgets(2));
      }

      await goes();
      // The same row works a second time.
      await tester.drag(
        find.textContaining('later 1').first,
        const Offset(0, -20000),
        warnIfMissed: false,
      );
      await _frames(tester, 8);
      expect(old, findsOneWidget);
      await goes();
      await _end(tester);
    });
  });

  group('a reload', () {
    testWidgets('lists each shell, sub-agent and schedule it stops, and counts '
        'what only the host knows of', (tester) async {
      final h = _Harness();
      h.host.states['blur/svc-main'] = 'running';
      h.host.oldRelays.add('blur/svc-main');
      // Four tasks and two scheduled jobs, by the host's listing.
      h.host.holds['blur/svc-main'] = {'bg': 4, 'cron': 2};
      await _pump(tester, h);
      h.wire.background('b1', 'bg1', 'npm run dev');
      h.wire.background('b2', 'bg2', 'tail -f api.log');
      // Ended, so it is not stopped by anything.
      h.wire.background('b3', 'bg3', 'npm test');
      h.wire.updated('bg3', 'completed');
      h.wire.subAgent('a1', 'Explore', 'map the routes');
      h.wire.ev({
        'relay': 'schedules',
        'jobs': [
          {
            'id': 's1',
            'kind': 'cron',
            'recurring': true,
            'human': 'Every 15 minutes',
            'prompt': 'check the deploy',
            'state': 'active',
            'runs': <Object>[],
          },
        ],
        'past': <Object>[],
      });
      await _frames(tester);
      h.focus.value = AgentFocus(
        workspace: 'blur',
        project: 'svc',
        tab: 'svc-main',
        action: AgentMenuAction.reloadAgent,
      );
      await _frames(tester, 8);
      expect(find.text('Reload main?'), findsOneWidget);
      for (final line in [
        '• npm run dev',
        '• tail -f api.log',
        '• Sub-agent: d',
        '• Schedule: check the deploy',
        '• 1 more background task',
        '• 1 more scheduled job',
      ]) {
        expect(find.text(line), findsOneWidget, reason: line);
      }
      expect(find.text('• npm test'), findsNothing);
      await tester.tap(find.text('Cancel'));
      await _frames(tester);
      expect(h.host.commands.where((c) => c.contains(' stop --ws')), isEmpty);
      await _end(tester);
    });
  });

  group('a phone (D10p)', () {
    const phone = Size(400, 800);

    Future<void> details(WidgetTester tester) async {
      await tester.tap(_k('agent-details-button'));
      await _frames(tester, 12);
      expect(_k('agent-details'), findsOneWidget);
    }

    /// Scrolls the sheet to [finder] and taps it.
    Future<void> pick(WidgetTester tester, Finder finder) async {
      await tester.ensureVisible(finder);
      await _frames(tester, 12);
      await tester.tap(finder);
      await _frames(tester, 8);
    }

    String status(WidgetTester tester) =>
        tester.widget<TuiText>(_k('agent-phone-status')).data;

    testWidgets('has the name, a status line and Details over the '
        'conversation, and no panel, dock or tab strip', (tester) async {
      final h = _Harness()..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go');
      h.host.states['blur/svc-main'] = 'running';
      await _pump(tester, h, size: phone);
      expect(status(tester), 'Idle · svc');
      expect(_k('agent-details-button'), findsOneWidget);
      expect(_k('agent-panel'), findsNothing);
      expect(_k('agent-panel-rail'), findsNothing);
      expect(_k('terminal-dock-blur-svc'), findsNothing);
      expect(_k('agent-new'), findsNothing);

      // The project's terminal is one item away, and leaves again.
      await tester.tap(_k('agent-header-more'));
      await _frames(tester, 12);
      await tester.tap(find.text('Show the terminal'));
      await _frames(tester, 10);
      expect(_k('terminal-dock-blur-svc'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Show conversation'));
      await _frames(tester);
      expect(_k('terminal-dock-blur-svc'), findsNothing);
      await _end(tester);
    });

    testWidgets('Details lists files, sub-agents and changes; a file opens as '
        'the editor’s page, a change as its diff and a sub-agent as a screen '
        'with no composer', (tester) async {
      final asked = <String>[];
      final h = _Harness()
        ..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go')
        ..diffText =
            'diff --git a/src/a.go b/src/a.go\n'
            '--- a/src/a.go\n+++ b/src/a.go\n@@ -1 +1 @@\n-x\n+y\n'
        ..onOpenGit = (workspace, project, file) =>
            asked.add('$workspace $project $file');
      h.host.states['blur/svc-main'] = 'running';
      h.files.files['/srv/svc/b.go'] = 'b';
      await _pump(tester, h, size: phone);
      h.wire
        ..edit('e1', '/srv/svc/b.go', 'x', 'y')
        ..subAgent('a1', 'Explore', 'Looking around');
      await _frames(tester);

      await details(tester);
      for (final title in ['FILES', 'AGENTS', 'GIT CHANGES']) {
        expect(find.text(title), findsOneWidget);
      }
      // What the agent changed has its counts at the right, not the word.
      Finder inFile(String text) => find.descendant(
        of: _k('file-row-/srv/svc/b.go'),
        matching: find.text(text),
      );
      expect(inFile('edited'), findsNothing);
      expect(inFile('+1'), findsOneWidget);
      expect(inFile('−1'), findsOneWidget);
      expect(
        tester.getRect(inFile('−1')).right,
        closeTo(tester.getRect(_k('file-row-/srv/svc/b.go')).right, 12),
      );
      // Nothing runs behind and nothing is scheduled: neither is listed.
      expect(find.text('BACKGROUND'), findsNothing);
      expect(find.text('SCHEDULES'), findsNothing);
      expect(find.byTooltip('Stage'), findsNothing);
      expect(find.text('Commit'), findsNothing);

      await pick(tester, _k('file-row-/srv/svc/b.go'));
      await _frames(tester, 12);
      expect(find.text('EDITOR /srv/svc/b.go'), findsOneWidget);
      await tester.tap(find.text('close editor'));
      await _frames(tester, 12);
      expect(_k('agent-details'), findsOneWidget);

      await pick(tester, _k('git-src/a.go'));
      await _frames(tester, 12);
      expect(find.byType(GitDiffPage), findsOneWidget);
      await tester.binding.handlePopRoute();
      await _frames(tester, 12);

      await pick(tester, _k('sub-a1'));
      await _frames(tester, 12);
      expect(find.text('main › Explore'), findsOneWidget);
      expect(find.textContaining('Looking around'), findsWidgets);
      expect(find.byType(TextField).hitTestable(), findsNothing);
      await tester.tap(find.byTooltip('Back'));
      await _frames(tester, 12);

      // Open in Git leaves the sheet for Git mode.
      await pick(tester, _k('git-open'));
      await _frames(tester, 12);
      expect(asked, ['blur svc null']);
      expect(_k('agent-details'), findsNothing);
      await _end(tester);
    });

    testWidgets('a process opens full screen, read only, and Stop process '
        'ends it as stopped by you', (tester) async {
      final h = _Harness()..taskOutput = 'ready on :3000\n';
      h.host.states['blur/svc-main'] = 'running';
      await _pump(tester, h, size: phone);
      h.wire.background('b1', 'bg1', 'npm run dev');
      await _frames(tester);
      await details(tester);
      expect(find.text('BACKGROUND'), findsOneWidget);
      await pick(tester, _k('details-process-bg1'));
      expect(_k('agent-details').hitTestable(), findsNothing);
      expect(find.textContaining('ready on :3000'), findsOneWidget);
      String outcome() =>
          tester.widget<TuiText>(_k('process-outcome').last).data;
      expect(outcome(), allOf(startsWith('running'), endsWith(' · main')));
      await tester.tap(_k('process-stop'));
      await _frames(tester);
      expect(h.wire.written.join(), contains('"task_id":"bg1"'));
      h.wire.updated('bg1', 'killed');
      await _frames(tester);
      expect(outcome(), startsWith('stopped by you'));
      expect(_k('process-stop'), findsNothing);
      await _end(tester);
    });

    testWidgets('schedules are in Details, cancelled by asking the agent', (
      tester,
    ) async {
      final h = _Harness();
      h.host.states['blur/svc-main'] = 'running';
      await _pump(tester, h, size: phone);
      h.wire.ev({
        'relay': 'schedules',
        'jobs': [
          {
            'id': 's1',
            'kind': 'cron',
            'recurring': true,
            'human': 'Every 15 minutes',
            'prompt': 'check the deploy',
            'next': DateTime.now()
                .add(const Duration(minutes: 3, seconds: 30))
                .millisecondsSinceEpoch,
            'state': 'active',
            'runs': <Map<String, dynamic>>[],
          },
        ],
        'past': <Map<String, dynamic>>[],
      });
      await _frames(tester);
      expect(status(tester), 'Idle · 1 schedule · next in 4 min · svc');
      await details(tester);
      expect(find.text('SCHEDULES'), findsOneWidget);
      expect(find.text('RUN HISTORY'), findsOneWidget);
      expect(
        find.textContaining('every 15 minutes · next in 4 min'),
        findsOneWidget,
      );
      await pick(tester, _k('schedule-cancel-s1'));
      expect(find.text('Cancelling…'), findsOneWidget);
      expect(h.wire.written.join(), contains('CronDelete'));
      await _end(tester);
    });
  });

  group('Open in Git', () {
    testWidgets('is on the Git changes and on a change’s peek, naming the '
        'project and the file', (tester) async {
      final asked = <String>[];
      final h = _Harness()
        ..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go')
        ..onOpenGit = (workspace, project, file) =>
            asked.add('$workspace $project $file');
      await _pump(tester, h);
      await tester.tap(_k('git-open'));
      await tester.pumpAndSettle();
      await tester.tap(_k('git-src/a.go'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open in Git'));
      await tester.pumpAndSettle();
      expect(asked, ['blur svc null', 'blur svc src/a.go']);
      await _end(tester);
    });

    testWidgets('is nowhere where there is no sidebar to show it in', (
      tester,
    ) async {
      final h = _Harness()..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go');
      await _pump(tester, h);
      expect(_k('git-open'), findsNothing);
      await tester.tap(_k('git-src/a.go'));
      await tester.pumpAndSettle();
      expect(find.text('Open in Git'), findsNothing);
      await _end(tester);
    });
  });

  group('with the right panel’s Agent tab (#1094)', () {
    late AgentPanes panes;
    var shown = 0;

    /// The card beside its Agent tab, as the shell has them on a desktop.
    Future<void> pumpTabbed(WidgetTester tester, _Harness h) async {
      shown = 0;
      _size(tester, const Size(1400, 800));
      panes = AgentPanes()..onShow = () => shown++;
      addTearDown(panes.dispose);
      h.openTab();
      await tester.pumpWidget(
        h.card(
          around: (card) => ShellScope(
            beside: true,
            agentPanes: panes,
            child: Row(
              children: [
                Expanded(child: card),
                SizedBox(
                  width: 300,
                  child: Material(
                    child: ListenableBuilder(
                      listenable: panes,
                      builder: (context, _) {
                        final pane = panes.pane(_host.id, 'blur', 'svc-main');
                        return pane == null
                            ? const SizedBox()
                            : AgentTabBody(pane: pane, shut: panes.shut);
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      h.wire
        ..relay('attached')
        ..relay('live');
      await _frames(tester);
    }

    Finder inTab(Finder matching) =>
        find.descendant(of: _k('agent-tab'), matching: matching);
    Finder inOld(Finder matching) =>
        find.descendant(of: _k('agent-panel'), matching: matching);

    testWidgets('lists the sub-agents and the changed files once, each section '
        'folding, and says when there are none', (tester) async {
      final h = _Harness()..gitRepo(status: '? src/new.go');
      await pumpTabbed(tester, h);
      for (final text in [
        'Sub-agents (0)',
        'No sub-agents yet',
        'Changed files (0)',
        'No files changed yet',
      ]) {
        expect(inTab(find.text(text)), findsOneWidget, reason: text);
      }
      // Nothing to list, so the old panel has neither heading.
      expect(_k('section-file'), findsNothing);
      expect(_k('section-agents'), findsNothing);
      expect(find.text('Nothing yet.'), findsNothing);
      expect(_k('section-git'), findsOneWidget);

      h.wire.call('r1', 'Read', {'file_path': '/srv/svc/a.md'});
      h.wire.call('w1', 'Write', {
        'file_path': '/srv/svc/src/new.go',
        'content': 'a\nb\n',
      });
      h.wire.edit('e1', 'b.md', 'x', 'y\nz');
      h.wire.subAgent('a1', 'Explore', 'Reading the limiter');
      await _frames(tester);

      expect(inTab(find.text('Sub-agents (1)')), findsOneWidget);
      expect(inTab(find.text('Changed files (2)')), findsOneWidget);
      final row = _k('sub-a1');
      for (final text in ['Explore', 'running', 'Reading the limiter']) {
        expect(
          find.descendant(of: row, matching: find.text(text)),
          findsOneWidget,
          reason: text,
        );
      }
      final added = _k('changed-/srv/svc/src/new.go');
      for (final text in ['new.go', 'src', '+2 -0', 'A']) {
        expect(
          find.descendant(of: added, matching: find.textContaining(text)),
          findsWidgets,
          reason: text,
        );
      }
      expect(
        find.descendant(
          of: _k('changed-/srv/svc/b.md'),
          matching: find.text('M'),
        ),
        findsOneWidget,
      );
      // The old panel keeps what was only read, and lists the rest no more.
      expect(_k('file-row-/srv/svc/a.md'), findsOneWidget);
      expect(_k('file-row-/srv/svc/b.md'), findsNothing);
      expect(_k('file-row-/srv/svc/src/new.go'), findsNothing);
      expect(inOld(_k('sub-a1')), findsNothing);
      expect(_k('section-agents'), findsNothing);

      await tester.tap(inTab(find.text('Sub-agents (1)')));
      await tester.tap(inTab(find.text('Changed files (2)')));
      await _frames(tester);
      expect(_k('sub-a1'), findsNothing);
      expect(added, findsNothing);
      expect(inTab(find.text('Sub-agents (1)')), findsOneWidget);
      expect(panes.shut, {'Sub-agents', 'Changed files'});
      await tester.tap(inTab(find.text('Sub-agents (1)')));
      await _frames(tester);
      expect(_k('sub-a1'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('a sub-agent opens its tab, and a running one stops once '
        'asked', (tester) async {
      final h = _Harness();
      await pumpTabbed(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(_k('sub-a1')));
      await _frames(tester);
      await tester.tap(_k('sub-stop-a1'));
      await _frames(tester, 8);
      expect(find.text('Stop the Explore sub-agent?'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Stop').last);
      await _frames(tester);
      expect(h.wire.written.join(), contains('"task_id":"t-a1"'));
      expect(
        find.descendant(of: _k('sub-a1'), matching: find.text('stopping…')),
        findsOneWidget,
      );
      expect(_k('sub-stop-a1'), findsNothing);
      // Its own tab, not the stop's.
      expect(h.tabs.activeAgent?.isSubAgent, isFalse);

      await tester.tap(_k('sub-a1'));
      await _frames(tester);
      expect(h.tabs.activeAgent?.chain, ['a1']);
      expect(find.byType(SubAgentTabView), findsOneWidget);
      await _end(tester);
    });

    testWidgets('a changed file opens the agent’s own edits as a diff tab, and '
        'its menu the full file or Git', (tester) async {
      final asked = <String?>[];
      final h = _Harness()
        ..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go')
        ..onOpenGit = (_, _, file) => asked.add(file);
      await pumpTabbed(tester, h);
      h.wire.edit('e1', 'src/a.go', 'x', 'y');
      await _frames(tester);
      final row = _k('changed-/srv/svc/src/a.go');

      await tester.tap(row);
      await _frames(tester);
      final diff = h.diffs.single;
      expect(diff.title, 'a.go');
      expect(diff.subtitle, 'src/a.go · edited by main');
      // Read again, it holds what was edited since.
      h.wire.edit('e2', 'src/a.go', '', 'w');
      await _frames(tester);
      final file = parseDiff(await diff.read()).files.single;
      expect(file.path, 'src/a.go');
      expect(
        [for (final l in file.hunks.expand((h) => h.lines)) l.text],
        ['x', 'y', 'w'],
      );

      for (final (label, check) in [
        ('Full file', () => expect(h.opened, ['/srv/svc/src/a.go:null'])),
        ('Open in Git', () => expect(asked, ['src/a.go'])),
      ]) {
        await tester.tap(row, buttons: kSecondaryButton);
        await _frames(tester, 8);
        await tester.tap(find.text(label));
        await _frames(tester, 8);
        check();
      }
      await _end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('the rail opens the Agent tab for sub-agents and changes, and '
        'keeps a way to the sessions', (tester) async {
      final h = _Harness();
      await pumpTabbed(tester, h);
      h.wire
        ..subAgent('a1', 'Explore', 'Looking')
        ..ev({
          'relay': 'peers',
          'peers': [
            {'name': 'elsewhere', 'direction': 'out', 'count': 1},
          ],
        });
      await _frames(tester);
      await tester.tap(_k('panel-minimize'));
      await _frames(tester);
      // No file read: no Files icon.
      expect(_k('rail-file'), findsNothing);
      await tester.tap(_k('rail-agents'));
      await _frames(tester);
      expect(shown, 1);
      expect(_k('agent-panel-rail'), findsOneWidget);
      await tester.tap(_k('rail-sessions'));
      await _frames(tester);
      expect(_k('peer-elsewhere'), findsOneWidget);
      await _end(tester);
    });
  });
}
