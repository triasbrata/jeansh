import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_background.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_files.dart' show fileLinkScheme;
import 'package:sshbox/src/agent/agent_focus.dart';
import 'package:sshbox/src/agent/agent_import.dart';
import 'package:sshbox/src/agent/agent_layout.dart';
import 'package:sshbox/src/agent/message_time.dart';
import 'package:sshbox/src/agent/sub_message.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/workspace.dart' show AgentTab, Workspace;
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/git/git_diff.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_details.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/agent/peer_view.dart';
import 'package:sshbox/src/ui/agent/permission_card.dart';
import 'package:sshbox/src/ui/agent/sub_agent_view.dart';
import 'package:sshbox/src/ui/agent_card.dart';
import 'package:sshbox/src/ui/chat_page.dart' show markdownRunLimit;
import 'package:sshbox/src/ui/git_diff_page.dart';
import 'package:sshbox/src/ui/settings_page.dart' show copyOnSelect;
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/agent_tab.dart';
import 'package:sshbox/src/ui/v2/right_panel.dart';
import 'package:sshbox/src/ui/v2/shell_scope.dart';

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
  Future<RemoteEntryKind?> stat(String path) async => dirs.contains(path)
      ? RemoteEntryKind.directory
      : files.containsKey(path)
      ? RemoteEntryKind.file
      : null;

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
  void subAgent(
    String id,
    String type,
    String line, {
    bool waits = false,
    String asked = '',
  }) {
    call(id, 'Agent', {
      'subagent_type': type,
      'description': asked,
      'prompt': 'Look for $type',
    }, result: null);
    ev({
      'type': 'system',
      'subtype': 'task_started',
      'task_id': 't-$id',
      'tool_use_id': id,
      'task_type': 'local_agent',
      'subagent_type': type,
      'description': asked,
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
    String said = '',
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
      'description': said,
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

  /// How often a sub-agent's transcript was looked for, and what it is.
  int subLooks = 0;
  List<String> subListing = const [];
  List<String> subLines = const [];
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

  /// Gives the lists "Open in Git".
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
  /// wires it; [around] is what the shell puts about it: the right panel, else
  /// none, as in a narrow window.
  Widget card({Widget Function(Widget card)? around}) => MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: (around ?? beside)(_card()),
  );

  /// The right panel's lists of the agent, as the shell has them beside the
  /// card on a desktop.
  final panes = AgentPanes();

  /// How often the agent view asked for the panel.
  var toggled = 0;

  Widget beside(Widget card) => ShellScope(
    beside: true,
    agentPanes: panes..onToggle = () => toggled++,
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
                if (pane == null) return const SizedBox();
                return Column(
                  children: [
                    if (pane.used)
                      AgentUsedSection(pane: pane, shut: panes.shut),
                    Expanded(
                      child: AgentTabBody(pane: pane, shut: panes.shut),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ],
    ),
  );

  Widget _card() => ListenableBuilder(
    listenable: tabs,
    builder: (context, _) => AgentCard(
      sessions: tabs,
      host: _host,
      focus: focus,
      builder: (context, active, subs, openTabs, onShow, onRemoved) =>
          view(subTabs: subs, onShowAgent: onShow, onAgentRemoved: onRemoved),
    ),
  );

  OpenAgentTab openTab() => tabs.openAgent(
    _host,
    workspaceId: 'blur',
    agentTabId: 'svc-main',
    title: 'main',
  );

  /// The page a phone's Details opens, with the agent's own lists on it: the
  /// shell gives it the Files and Git tabs, tested with the app's.
  Future<void> openPanel(AgentPanelAsk ask) {
    final route = rightPanelRoute(
      changes: ask.source.paneChanges,
      title: ask.title,
      needsYou: () => false,
      panel: (_) {
        final pane = ask.source.agentPane(ask.workspaceId, ask.tabId)!;
        return ShellScope(
          beside: false,
          child: Column(
            children: [
              if (pane.used)
                AgentUsedSection(pane: pane, shut: panes.shut, touch: true),
              Expanded(
                child: AgentTabBody(pane: pane, shut: panes.shut, touch: true),
              ),
            ],
          ),
        );
      },
    );
    unawaited(Navigator.of(ask.context).push(route));
    return route.completed;
  }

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
      onOpenPanel: openPanel,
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
        subAgents: (_) async {
          subLooks++;
          return subListing;
        },
        subAgentLines: (_, _) async => subLines,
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

/// The relay's echo of the last message written, as every device hears it.
Future<Map<String, dynamic>> _echo(WidgetTester tester, _Harness h) async {
  final line = jsonDecode(
    h.wire.written.lastWhere((l) => l.contains('"type":"user"')),
  ) as Map<String, dynamic>;
  h.wire.ev({'relay': 'user', 'by': 'test', 'message': line});
  await _frames(tester);
  return line;
}

String _contentOf(Map<String, dynamic> line) =>
    (line['message'] as Map)['content'] as String;

Future<void> _frames(WidgetTester tester, [int n = 4]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
}

Finder _k(String key) => find.byKey(ValueKey(key));

/// The dock's tab of the processes, and the number on it.
Finder get _processes => _k('terminal-kind-processes');

/// Picks process [id] in the dock: its kind, then its row.
Future<void> _process(WidgetTester tester, String id) async {
  if (_k('process-row-$id').evaluate().isEmpty) {
    await tester.tap(_processes);
    await _frames(tester);
  }
  await tester.tap(_k('process-row-$id'));
}

/// The card beside the right panel's lists, its agent attached.
Future<void> _pumpCard(
  WidgetTester tester,
  _Harness h, {
  Size size = const Size(1400, 800),
  bool panel = true,
}) async {
  _size(tester, size);
  addTearDown(h.panes.dispose);
  h.openTab();
  await tester.pumpWidget(h.card(around: panel ? null : (card) => card));
  await tester.pumpAndSettle();
  h.wire
    ..relay('attached')
    ..relay('live');
  await _frames(tester);
}

const _phone = Size(400, 800);

/// Opens a phone's Details, the page with the lists, a phone having no room
/// for the panel beside its agent.
Future<void> _details(WidgetTester tester) async {
  await tester.tap(_k('agent-details-button'));
  await _frames(tester, 12);
  expect(_k('right-panel-page'), findsOneWidget);
}

/// Scrolls a list to [finder] and taps it.
Future<void> _pick(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await _frames(tester, 12);
  await tester.tap(finder);
  await _frames(tester, 8);
}

Finder _in(String key, String text) =>
    find.descendant(of: _k(key), matching: find.text(text));

Future<void> _panelKey(WidgetTester tester, {bool shift = true}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await _frames(tester, 8);
}

/// Taps the link to a file in the conversation that says [words].
Future<void> _tapLink(WidgetTester tester, String words) async {
  var tapped = 0;
  for (final e in find.byType(RichText).evaluate()) {
    void walk(InlineSpan s) {
      if (s is TextSpan) {
        final r = s.recognizer;
        if (r is TapGestureRecognizer && s.toPlainText().contains(words)) {
          r.onTap?.call();
          tapped++;
        }
        s.children?.forEach(walk);
      }
    }

    walk((e.widget as RichText).text);
  }
  expect(tapped, 1, reason: words);
  await _frames(tester, 8);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    agentLayout.reset();
    shownToasts.clear();
  });

  group('Used by this agent', () {
    testWidgets('lists what the agent read, not what it changed or failed to '
        'read, folds, and is not there with nothing to list', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      expect(find.byType(AgentUsedSection), findsNothing);
      h.wire.call('r1', 'Read', {'file_path': '/srv/svc/docs/a.md'});
      h.wire.call(
        'r2',
        'Read',
        {'file_path': '/srv/svc/gone.md'},
        result: 'no such file',
        failed: true,
      );
      // Read and then written: it is a changed file.
      h.wire.call('r3', 'Read', {'file_path': '/srv/svc/b.md'});
      h.wire.edit('e1', 'b.md', 'x', 'y');
      await _frames(tester);
      expect(find.text('Used by this agent (1)'), findsOneWidget);
      expect(_in('used-/srv/svc/docs/a.md', 'a.md'), findsOneWidget);
      expect(_in('used-/srv/svc/docs/a.md', 'docs'), findsOneWidget);
      expect(_k('used-/srv/svc/gone.md'), findsNothing);
      expect(_k('used-/srv/svc/b.md'), findsNothing);
      expect(_k('changed-/srv/svc/b.md'), findsOneWidget);
      await tester.tap(find.text('Used by this agent (1)'));
      await _frames(tester);
      expect(_k('used-/srv/svc/docs/a.md'), findsNothing);
      expect(h.panes.shut, {'Used by this agent'});
      await _end(tester);
    });

    testWidgets('a tap opens the file as a tab, and Recently opened keeps '
        'what was opened, newest first', (tester) async {
      final h = _Harness();
      h.files.files['/srv/svc/a.go'] = 'a';
      h.files.files['/srv/svc/b.go'] = 'b';
      await _pumpCard(tester, h);
      h.wire.call('r1', 'Read', {'file_path': '/srv/svc/a.go'});
      h.wire.call('r2', 'Read', {'file_path': '/srv/svc/b.go'});
      await _frames(tester);
      expect(find.text('Recently opened'), findsNothing);
      for (final f in ['a.go', 'b.go']) {
        await tester.tap(_k('used-/srv/svc/$f'));
        await _frames(tester, 8);
      }
      expect(h.opened, ['/srv/svc/a.go:null', '/srv/svc/b.go:null']);
      expect(find.text('Recently opened'), findsOneWidget);
      expect(
        tester.getTopLeft(_k('recent-/srv/svc/b.go')).dy,
        lessThan(tester.getTopLeft(_k('recent-/srv/svc/a.go')).dy),
      );
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getStringList('sshbox.agent.files.recent.box.blur.svc-main'),
        ['/srv/svc/b.go', '/srv/svc/a.go'],
      );
      await _end(tester);
    });
  });

  group('paths in the conversation', () {
    testWidgets('a very long answer is plain text, its paths as written', (
      tester,
    ) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.say('See src/auth.go:42 now.\n${'more words here. ' * 3000}');
      await _frames(tester);
      expect(
        find.textContaining('See src/auth.go:42 now.', skipOffstage: false),
        findsOneWidget,
      );
      expect(
        find.textContaining(fileLinkScheme, skipOffstage: false),
        findsNothing,
      );
      await _end(tester);
    });

    testWidgets('an answer with a long run with no space is plain text too, '
        'its paths as written', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.say('See src/auth.go:42 now.\n${'a' * (markdownRunLimit + 1)}');
      await _frames(tester);
      expect(
        find.textContaining('See src/auth.go:42 now.', skipOffstage: false),
        findsOneWidget,
      );
      expect(
        find.textContaining(fileLinkScheme, skipOffstage: false),
        findsNothing,
      );
      await _end(tester);
    });

    testWidgets('a path with a line is a link that opens a file tab at that '
        'line; text in code is not', (tester) async {
      final h = _Harness();
      h.files.files['/srv/svc/src/auth.go'] = 'package auth';
      await _pumpCard(tester, h);
      h.wire.say('The bug is in src/auth.go:42, not in `src/other.go`.');
      await _frames(tester);
      await _tapLink(tester, 'auth.go');
      expect(h.opened, ['/srv/svc/src/auth.go:42']);
      expect(shownToasts, isEmpty);
      await _end(tester);
    });

    testWidgets('a missing file and a folder say so, and open no tab', (
      tester,
    ) async {
      final h = _Harness();
      h.files.dirs.add('/srv/svc/docs');
      await _pumpCard(tester, h);
      h.wire.say(
        'See [gone]($fileLinkScheme:gone.go) and '
        '[the docs]($fileLinkScheme:docs).',
      );
      await _frames(tester);
      await _tapLink(tester, 'gone');
      expect(shownToasts, contains('Not found: /srv/svc/gone.go'));
      await tester.pump(const Duration(seconds: 6));
      await _tapLink(tester, 'the docs');
      expect(shownToasts, contains('Not a file: /srv/svc/docs'));
      expect(h.opened, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getStringList('sshbox.agent.files.recent.box.blur.svc-main'),
        isNull,
      );
      await tester.pump(const Duration(seconds: 6));
      await _end(tester);
    });
  });

  group('one panel button', () {
    testWidgets('beside the right panel the view has none of its own, and '
        'Ctrl+Shift+B is the panel’s; Ctrl+B alone is not', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      expect(_k('agent-files-button'), findsNothing);
      await _panelKey(tester, shift: false);
      expect(h.toggled, 0);
      await _panelKey(tester);
      expect(h.toggled, 1);
      expect(find.widgetWithText(AppBar, 'Files'), findsNothing);
      await _end(tester);
    });
  });

  group('the Agent tab', () {
    Finder inTab(Finder matching) =>
        find.descendant(of: _k('agent-tab'), matching: matching);

    testWidgets('lists the sub-agents and the changed files, each section '
        'folding, and says when there are none', (tester) async {
      final h = _Harness()..gitRepo(status: '? src/new.go');
      await _pumpCard(tester, h);
      for (final text in [
        'Sub-agents (0)',
        'No sub-agents running',
        'Changed files (0)',
        'No files changed yet',
      ]) {
        expect(inTab(find.text(text)), findsOneWidget, reason: text);
      }
      // No sessions, no heading for them: nor with a helper that never says.
      expect(find.textContaining('Working with ('), findsNothing);

      h.wire.call('w1', 'Write', {
        'file_path': '/srv/svc/src/new.go',
        'content': 'a\nb\n',
      });
      h.wire.edit('e1', 'b.md', 'x', 'y\nz');
      h.wire.subAgent('a1', 'Explore', 'Reading the limiter');
      await _frames(tester);

      expect(inTab(find.text('Sub-agents (1)')), findsOneWidget);
      expect(inTab(find.text('Changed files (2)')), findsOneWidget);
      for (final text in ['Explore', 'Reading the limiter']) {
        expect(_in('sub-a1', text), findsOneWidget, reason: text);
      }
      final added = _k('changed-/srv/svc/src/new.go');
      for (final text in ['new.go', 'src', '+2 -0', 'A']) {
        expect(
          find.descendant(of: added, matching: find.textContaining(text)),
          findsWidgets,
          reason: text,
        );
      }
      expect(_in('changed-/srv/svc/b.md', 'M'), findsOneWidget);

      await tester.tap(inTab(find.text('Sub-agents (1)')));
      await tester.tap(inTab(find.text('Changed files (2)')));
      await _frames(tester);
      expect(_k('sub-a1'), findsNothing);
      expect(added, findsNothing);
      expect(inTab(find.text('Sub-agents (1)')), findsOneWidget);
      expect(h.panes.shut, {'Sub-agents', 'Changed files'});
      await tester.tap(inTab(find.text('Sub-agents (1)')));
      await _frames(tester);
      expect(_k('sub-a1'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('only running sub-agents are listed: one that ends, fails or '
        'is stopped leaves, and one started again comes back', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking at the tests');
      h.wire.subAgent('a2', 'Plan', 'first\nWriting the plan\n');
      h.wire.subAgent('a3', 'Search', 'Searching');
      await _frames(tester);
      expect(inTab(find.text('Sub-agents (3)')), findsOneWidget);
      expect(_in('sub-a2', 'Writing the plan'), findsOneWidget);
      // The latest started first.
      expect(
        tester.getTopLeft(_k('sub-a3')).dy,
        lessThan(tester.getTopLeft(_k('sub-a1')).dy),
      );
      for (final (id, status, left) in [
        ('a2', 'completed', 2),
        ('a1', 'failed', 1),
        ('a3', 'stopped', 0),
      ]) {
        h.wire.taskEnded(id, status);
        await _frames(tester);
        expect(_k('sub-$id'), findsNothing, reason: status);
        expect(inTab(find.text('Sub-agents ($left)')), findsOneWidget);
      }
      expect(inTab(find.text('No sub-agents running')), findsOneWidget);

      // One the log no longer holds the call of leaves the same way.
      h.wire.ev({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 't-gone',
        'tool_use_id': 'gone',
        'task_type': 'local_agent',
        'subagent_type': 'Explore',
        'description': 'Cut from the log',
      });
      await _frames(tester);
      expect(_in('sub-gone', 'Cut from the log'), findsOneWidget);
      h.wire.taskEnded('gone', 'completed');
      await _frames(tester);
      expect(_k('sub-gone'), findsNothing);

      // A SendMessage starts an ended one again, under its task's id.
      h.wire.ev({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 't-a1',
        'tool_use_id': 'send1',
        'task_type': 'local_agent',
        'description': 'again',
      });
      await _frames(tester);
      expect(_k('sub-a1'), findsOneWidget);
      expect(_k('sub-stop-a1'), findsOneWidget);
      expect(inTab(find.text('Sub-agents (1)')), findsOneWidget);
      await _end(tester);
    });

    testWidgets('the ✕ is in sight with no pointer, asks first, sends one '
        'stop_task, and is back on a sub-agent started again', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking', asked: 'Review PR 1172');
      await _frames(tester);
      expect(_k('sub-stop-a1'), findsOneWidget);
      expect(find.byTooltip('Stop Review PR 1172'), findsOneWidget);
      int stops() => h.wire.written
          .where((l) => l.contains('"subtype":"stop_task"'))
          .length;
      await tester.tap(_k('sub-stop-a1'));
      await _frames(tester, 8);
      expect(stops(), 0);
      expect(find.text('Stop the Review PR 1172 sub-agent?'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Stop').last);
      await _frames(tester, 8);
      expect(stops(), 1);
      expect(_in('sub-a1', 'stopping…'), findsOneWidget);
      expect(_k('sub-stop-a1'), findsNothing);

      h.wire.taskEnded('a1', 'stopped');
      await _frames(tester);
      expect(_k('sub-a1'), findsNothing);
      h.wire.ev({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 't-a1',
        'task_type': 'local_agent',
      });
      await _frames(tester);
      expect(_in('sub-a1', 'stopping…'), findsNothing);
      expect(_k('sub-stop-a1'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('one with no task yet has no ✕ and no Stop in its menu; the '
        'menu opens and stops the others', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.call('a0', 'Agent', {
        'subagent_type': 'Explore',
        'description': 'Not started',
        'prompt': 'p',
      }, result: null);
      h.wire.subAgent('a1', 'Plan', 'Planning', asked: 'Plan it');
      await _frames(tester);
      expect(_k('sub-a0'), findsOneWidget);
      expect(_k('sub-stop-a0'), findsNothing);

      Future<void> menu(String id) async {
        await tester.tap(_k('sub-$id'), buttons: kSecondaryButton);
        await _frames(tester, 8);
      }

      await menu('a0');
      expect(find.text('Open'), findsOneWidget);
      expect(find.text('Stop sub-agent…'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester, 8);

      await menu('a1');
      await tester.tap(find.text('Stop sub-agent…'));
      await _frames(tester, 8);
      expect(find.text('Stop the Plan it sub-agent?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _frames(tester, 8);

      await menu('a1');
      await tester.tap(find.text('Open'));
      await _frames(tester, 8);
      expect(h.tabs.activeAgent!.chain, ['a1']);
      await _end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a row is what it was asked to do, its type second, and what '
        'it does now in words, never a tool’s name', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'general-purpose', 'x', asked: 'Review PR 1172');
      h.wire.subAgent('a2', 'Explore', 'y');
      await _frames(tester);
      expect(_in('sub-a1', 'Review PR 1172'), findsOneWidget);
      expect(_in('sub-a1', 'general-purpose'), findsOneWidget);
      expect(
        tester.getTopLeft(_in('sub-a1', 'general-purpose')).dx,
        greaterThan(tester.getTopLeft(_in('sub-a1', 'Review PR 1172')).dx),
      );
      // With nothing asked, the type alone.
      expect(_in('sub-a2', 'Explore'), findsOneWidget);

      void call(String id, String name, Map<String, dynamic> input) =>
          h.wire.ev({
            'type': 'assistant',
            'parent_tool_use_id': 'a1',
            'message': {
              'content': [
                {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
              ],
            },
          });
      call('r1', 'Read', {'file_path': '/srv/svc/lib/main.dart'});
      await _frames(tester);
      expect(_in('sub-a1', 'Reading main.dart'), findsOneWidget);
      call('h1', 'SubagentHandback', {'report': 'all done'});
      await _frames(tester);
      expect(_in('sub-a1', 'Reading main.dart'), findsOneWidget);
      expect(find.textContaining('SubagentHandback'), findsNothing);

      // Nor from Claude's line of its progress.
      h.wire.subAgent('a3', 'Plan', ' ', asked: 'Plan it');
      h.wire.ev({
        'type': 'system',
        'subtype': 'task_progress',
        'task_id': 't-a3',
        'tool_use_id': 'a3',
        'description': 'SubagentHandback',
        'last_tool_name': 'SubagentHandback',
      });
      await _frames(tester);
      expect(_k('sub-a3'), findsOneWidget);
      expect(find.textContaining('SubagentHandback'), findsNothing);

      // The same name in the view's header; the tab keeps its agent's.
      await tester.tap(_k('sub-a1'));
      await _frames(tester);
      expect(h.tabs.activeAgent!.title, 'main');
      expect(_in('sub-crumbs', 'Review PR 1172'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('a row keeps the keyboard, and a press held on ✕, when another '
        'row comes or goes', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking', asked: 'First');
      await _frames(tester);
      Focus.of(tester.element(_in('sub-a1', 'First'))).requestFocus();
      await _frames(tester);
      // The latest started stands on top: the row moves down.
      h.wire.subAgent('a2', 'Plan', 'Planning', asked: 'Second');
      await _frames(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(tester, 8);
      expect(h.tabs.activeAgent!.chain, ['a1']);
      h.tabs.closeAgent(h.tabs.activeAgent!);
      await _frames(tester, 8);

      final press = await tester.startGesture(
        tester.getCenter(_k('sub-stop-a1')),
      );
      await tester.pump(const Duration(milliseconds: 50));
      h.wire.taskEnded('a2', 'completed');
      await _frames(tester);
      // The row moved up from under the finger: it is still the one pressed.
      await press.up();
      await _frames(tester, 8);
      expect(find.text('Stop the First sub-agent?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await _frames(tester, 8);
      await _end(tester);
    });

    testWidgets('one that ended while the question was open is said to have '
        'ended already', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking', asked: 'Review');
      await _frames(tester);
      await tester.tap(_k('sub-stop-a1'));
      await _frames(tester, 8);
      h.wire.taskEnded('a1', 'completed');
      await _frames(tester);
      await tester.tap(find.bySemanticsLabel('Stop').last);
      await _frames(tester, 8);
      expect(find.text('Not stopped: it has ended already.'), findsOneWidget);
      expect(h.wire.written.where((l) => l.contains('stop_task')), isEmpty);
      await tester.pump(const Duration(seconds: 8));
      await _end(tester);
    });

    testWidgets('a call that is no Agent call opens the sub-agent its task '
        'names, ended or nested', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      void task(String id, String call) => h.wire.ev({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 't-$call',
        'tool_use_id': id,
        'task_type': 'local_agent',
        'description': 'Fork $call',
      });
      h.wire.call('s1', 'Skill', {'skill': 'review'}, result: null);
      task('s1', 's1');
      h.wire.ev({
        'type': 'assistant',
        'parent_tool_use_id': 's1',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': 'n1',
              'name': 'Skill',
              'input': {'skill': 'deeper'},
            },
          ],
        },
      });
      task('n1', 'n1');
      h.wire.taskEnded('n1', 'completed');
      h.wire.taskEnded('s1', 'completed');
      await _frames(tester);
      expect(_k('sub-s1'), findsNothing);
      await tester.tap(_k('sub-card-s1'));
      await _frames(tester, 8);
      expect(h.tabs.activeAgent!.chain, ['s1']);
      await tester.tap(_k('sub-open-n1'));
      await _frames(tester, 8);
      expect(h.tabs.activeAgent!.chain, ['s1', 'n1']);
      await _end(tester);
    });

    testWidgets('an MCP tool reads "Using <server>", and a long name squeezes '
        'the type out', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      final long = 'Review every open pull request and ${'more ' * 20}';
      h.wire.subAgent('a1', 'general-purpose', 'x', asked: long);
      h.wire.ev({
        'type': 'assistant',
        'parent_tool_use_id': 'a1',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': 'm1',
              'name': 'mcp__github__list_prs',
              'input': <String, dynamic>{},
            },
          ],
        },
      });
      await _frames(tester);
      expect(tester.takeException(), isNull);
      expect(_in('sub-a1', 'Using github'), findsOneWidget);
      expect(find.textContaining('list_prs'), findsNothing);
      final name = _in('sub-a1', long.trim());
      expect(name, findsOneWidget);
      // The name has the row; the type has none of it.
      expect(tester.getSize(_in('sub-a1', 'general-purpose')).width, 0);
      expect(
        tester.getRect(name).right,
        lessThanOrEqualTo(tester.getRect(_k('sub-stop-a1')).left),
      );
      await _end(tester);
    });

    testWidgets('one that ended opens from its row in the conversation, failed '
        'in red with the reason; a view open when its sub-agent ends stays', (
      tester,
    ) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking at it', asked: 'Look');
      await _frames(tester);
      await tester.tap(_k('sub-a1'));
      await _frames(tester);
      final sub = h.tabs.activeAgent!;
      h.wire.ev({
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': 't-a1',
        'tool_use_id': 'a1',
        'status': 'failed',
        'summary': 'API Error: overloaded\nmore',
      });
      await _frames(tester);
      expect(h.tabs.activeAgent, sub);
      expect(find.byType(SubAgentTabView), findsOneWidget);
      expect(_k('sub-a1'), findsNothing);
      TuiText status() => tester.widget<TuiText>(_k('sub-status'));
      expect(status().data, startsWith('failed'));
      expect(status().data, endsWith('API Error: overloaded'));
      expect(status().tone, TuiTextTone.red);

      // Left by the way back, and found again under its Agent row.
      await tester.tap(_k('sub-crumb-agent'));
      await _frames(tester, 8);
      expect(find.byType(SubAgentTabView), findsNothing);
      await tester.tap(_k('sub-card-a1'));
      await _frames(tester, 8);
      expect(h.tabs.activeAgent!.chain, ['a1']);
      expect(find.textContaining('Looking at it'), findsWidgets);
      expect(status().tone, TuiTextTone.red);
      await _end(tester);
    });

    testWidgets('Working with stands under the sub-agents, says who needs you, '
        'and a tap goes to the sidebar agent of that name', (tester) async {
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
      await _pumpCard(tester, h);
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
      expect(inTab(find.text('Working with (3)')), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Working with (3)')).dy,
        greaterThan(tester.getTopLeft(find.text('Sub-agents (0)')).dy),
      );
      expect(
        tester.getTopLeft(find.text('Working with (3)')).dy,
        lessThan(tester.getTopLeft(find.text('Changed files (0)')).dy),
      );
      expect(_in('peer-API', 'needs you'), findsOneWidget);
      expect(_in('peer-API', 'both · may I push?'), findsOneWidget);
      expect(_in('peer-API', '↗'), findsOneWidget);
      expect(_in('peer-elsewhere', '↗'), findsNothing);
      expect(_in('peer-main', '↗'), findsNothing);
      await tester.tap(_k('peer-API'));
      await tester.pumpAndSettle();
      final state = tester.state(find.byType(AgentWorkspaceView)) as dynamic;
      expect(state.selectedForTest, 'blur/svc-api');
      expect(h.ws.workspaces.single.allTabs, hasLength(2));
      await _end(tester);
    });

    testWidgets('a sub-agent opens in its agent’s tab, and a running one '
        'stops once asked', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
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
      expect(h.tabs.activeAgent?.showsSubAgent, isFalse);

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
      h.files.files['/srv/svc/src/a.go'] = 'y';
      await _pumpCard(tester, h);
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
  });

  group('Git refreshes', () {
    testWidgets('when the agent\'s turn ends, not when nothing happened', (
      tester,
    ) async {
      final h = _Harness()..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go');
      await _pumpCard(tester, h, size: _phone, panel: false);
      await _details(tester);
      int probes() =>
          h.gitCommands.where((c) => c.contains('GITSTATUS')).length;
      // Read once for the header, and again as Details opens.
      final read = probes();
      await _frames(tester);
      expect(probes(), read);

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
      expect(probes(), read);
      h.wire.ev({'type': 'result', 'subtype': 'success'});
      await _frames(tester);
      expect(probes(), read + 1);
      await _end(tester);
    });

    testWidgets('when the window comes back', (tester) async {
      final h = _Harness()..gitRepo();
      await _pumpCard(tester, h, size: _phone, panel: false);
      await _details(tester);
      final before = h.gitCommands.length;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _frames(tester);
      expect(h.gitCommands.length, before + 1);
      await _end(tester);
    });
  });

  group('in the card', () {
    Future<void> openSubTab(WidgetTester tester) async {
      await tester.tap(_k('sub-a1'));
      await _frames(tester);
    }

    String status(WidgetTester tester) =>
        tester.widget<TuiText>(_k('sub-status')).data;

    testWidgets('a sub-agent is shown in its agent’s tab, a nested one in its '
        'place', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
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
      final tab = h.tabs.activeAgent!;
      await openSubTab(tester);

      // No tab of its own: the agent's, under the agent's name.
      expect(h.tabs.agentTabs, [tab]);
      expect(h.tabs.activeAgent, tab);
      expect(tab.title, 'main');
      expect(tab.chain, ['a1']);
      expect(find.byType(SubAgentTabView), findsOneWidget);
      expect(status(tester), startsWith('running · 1 tool'));
      // The window's strip holds the tab: the view draws none, no panel and
      // no close of its own, and the only box is the sub-agent's.
      expect(_k('sub-tab-blur/svc-main/a1'), findsNothing);
      expect(_k('sub-close'), findsNothing);
      expect(_k('agent-files-button'), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      expect(_k('sub-composer-note'), findsOneWidget);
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

      // A nested one takes its place, with no Stop and no box of its own.
      await tester.tap(_k('sub-open-a2'));
      await _frames(tester);
      expect(h.tabs.activeAgent!.chain, ['a1', 'a2']);
      expect(h.tabs.agentTabs, [tab]);
      expect(_k('sub-tab-stop'), findsNothing);
      expect(_k('sub-field'), findsNothing);
      expect(
        find.textContaining('another sub-agent started it'),
        findsOneWidget,
      );
      await tester.tap(_k('sub-crumb-0'));
      await _frames(tester);
      expect(tab.chain, ['a1']);
      expect(h.tabs.agentTabs, [tab]);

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

      // The way back shows the agent's conversation in the same tab.
      await tester.tap(_k('sub-crumb-agent'));
      await _frames(tester);
      expect(h.tabs.activeAgent, tab);
      expect(tab.showsSubAgent, isFalse);
      expect(find.byType(SubAgentTabView), findsNothing);
      expect(find.byType(SubAgentTabView, skipOffstage: false), findsNothing);
      await _end(tester);
    });

    // #1121: words for a sub-agent, passed on by the main agent.
    String field(WidgetTester tester) => tester
        .widget<TextField>(
          find.descendant(
            of: _k('sub-field'),
            matching: find.byType(TextField),
          ),
        )
        .controller!
        .text;

    Future<void> type(WidgetTester tester, String words) async {
      await tester.enterText(
        find.descendant(of: _k('sub-field'), matching: find.byType(TextField)),
        words,
      );
      await tester.pump();
    }

    /// Sends [words], and the relay's echo of them; the line written.
    Future<Map<String, dynamic>> pass(
      WidgetTester tester,
      _Harness h,
      String words,
    ) async {
      await type(tester, words);
      await tester.tap(_k('sub-send'));
      await _frames(tester);
      return _echo(tester, h);
    }

    testWidgets('five sub-agents opened are one tab, the last replacing the '
        'one before, and what was typed stays', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      for (var i = 1; i <= 5; i++) {
        h.wire.subAgent('a$i', 'Explore', 'Looking $i');
      }
      await _frames(tester);
      final tab = h.tabs.activeAgent!;
      await openSubTab(tester);
      await type(tester, 'not sent');
      for (var i = 2; i <= 5; i++) {
        await tester.ensureVisible(_k('sub-a$i'));
        await tester.tap(_k('sub-a$i'));
        await _frames(tester);
        expect(h.tabs.agentTabs, [tab]);
        expect(tab.chain, ['a$i']);
        expect(
          find.byType(SubAgentTabView, skipOffstage: false),
          findsOneWidget,
        );
      }
      await tester.ensureVisible(_k('sub-a1'));
      await tester.tap(_k('sub-a1'));
      await _frames(tester);
      expect(field(tester), 'not sent');
      await _end(tester);
    });

    testWidgets('words for a sub-agent go through the main agent and show '
        'once it has them', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);
      expect(find.text('The main agent passes this on.'), findsOneWidget);
      expect(find.text('Message Explore…'), findsOneWidget);

      const words = 'only the "tests", <b>please</b>';
      final line = await pass(tester, h, '  $words ');
      expect(parseSubMessage(_contentOf(line)), (
        taskId: 't-a1',
        name: 'Explore',
        words: words,
      ));
      expect(field(tester), isEmpty);
      expect(find.text(words), findsOneWidget);
      expect(find.text('Waiting'), findsOneWidget);
      expect(find.textContaining('jeansh-to-sub-agent'), findsNothing);

      // In the main conversation it is one short row.
      await tester.tap(_k('sub-crumb-agent'));
      await _frames(tester);
      expect(find.text('To Explore: $words'), findsOneWidget);
      expect(find.textContaining('jeansh-to-sub-agent'), findsNothing);

      h.wire.call('s1', 'SendMessage', {'to': 't-a1', 'message': words});
      h.wire.ev({'type': 'result', 'subtype': 'success'});
      await _frames(tester);
      await openSubTab(tester);
      expect(find.text('Waiting'), findsOneWidget);
      expect(find.text('Not passed on'), findsNothing);
      // Passed on, it stands where it was, above what the sub-agent says next.
      h.wire.ev({
        'type': 'assistant',
        'parent_tool_use_id': 'a1',
        'message': {
          'content': [
            {'type': 'text', 'text': 'Looking at the tests'},
          ],
        },
      });
      await _frames(tester);
      double top(String text) => tester
          .getTopLeft(
            find.descendant(
              of: find.byType(SubAgentView),
              matching: find.textContaining(text),
            ),
          )
          .dy;
      expect(top(words), lessThan(top('Looking at the tests')));

      h.wire.ev({
        'type': 'user',
        'parent_tool_use_id': 'a1',
        'message': {
          'content': [
            {'type': 'text', 'text': words},
          ],
        },
      });
      await _frames(tester);
      expect(find.text(words), findsOneWidget);
      expect(find.text('Waiting'), findsNothing);
      await _end(tester);
    });

    testWidgets('a turn that ends without the SendMessage says so, and Try '
        'again sends it once more', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);
      final line = await pass(tester, h, 'and the docs');
      // A message to another task is not this one's.
      h.wire.call('s1', 'SendMessage', {'to': 't-zz', 'message': 'x'});
      h.wire.say('I will not.');
      h.wire.ev({'type': 'result', 'subtype': 'success'});
      await _frames(tester);
      expect(find.text('Not passed on'), findsOneWidget);
      expect(find.text('Waiting'), findsNothing);

      await tester.tap(_k('sub-try-again-0'));
      await _frames(tester);
      final again = await _echo(tester, h);
      expect(_contentOf(again), _contentOf(line));
      expect(find.text('and the docs'), findsOneWidget);
      expect(find.text('Waiting'), findsOneWidget);
      expect(find.text('Not passed on'), findsNothing);
      await _end(tester);
    });

    testWidgets('while the main agent holds it queued, the line says so', (
      tester,
    ) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);
      h.wire.ev({'type': 'system', 'subtype': 'init'});
      await _frames(tester);
      final line = await pass(tester, h, 'later');
      h.wire.ev({
        'type': 'command_lifecycle',
        'state': 'queued',
        'command_uuid': line['uuid'],
      });
      await _frames(tester);
      expect(find.text("Waits for the main agent's turn"), findsOneWidget);
      expect(find.text('The main agent passes this on.'), findsNothing);
      expect(find.text('Waiting'), findsOneWidget);

      h.wire.ev({
        'type': 'command_lifecycle',
        'state': 'started',
        'command_uuid': line['uuid'],
      });
      await _frames(tester);
      expect(find.text('The main agent passes this on.'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('an ended sub-agent takes a message and is heard under its '
        'first call', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);
      h.wire.taskEnded('a1', 'completed');
      await _frames(tester);
      expect(status(tester), startsWith('done'));

      await pass(tester, h, 'once more');
      h.wire.call('s1', 'SendMessage', {'to': 't-a1', 'message': 'once more'});
      h.wire.ev({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 't-a1',
        'tool_use_id': 's1',
        'task_type': 'local_agent',
      });
      h.wire.ev({
        'type': 'assistant',
        'parent_tool_use_id': 'a1',
        'message': {
          'content': [
            {'type': 'text', 'text': 'Looked again'},
          ],
        },
      });
      await _frames(tester);
      expect(status(tester), startsWith('running'));
      expect(
        find.descendant(
          of: find.byType(SubAgentView),
          matching: find.textContaining('Looked again'),
        ),
        findsOneWidget,
      );
      expect(_k('sub-field'), findsOneWidget);
      h.wire.ev({
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': 't-a1',
        'tool_use_id': 's1',
        'status': 'completed',
        'summary': '',
      });
      await _frames(tester);
      expect(status(tester), startsWith('done'));
      await _end(tester);
    });

    testWidgets('no "Not passed on" before the turn that took it up ends', (
      tester,
    ) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);

      // Asleep: the echo, the process starting, and only then its init.
      await pass(tester, h, 'first');
      h.wire.ev({'relay': 'started', 'pid': 1});
      await _frames(tester);
      expect(find.text('Not passed on'), findsNothing);
      h.wire.ev({'type': 'system', 'subtype': 'init'});

      // Queued mid-turn: the turn before it ends, then it is taken up.
      final line = await pass(tester, h, 'second');
      void lifecycle(String state) => h.wire.ev({
        'type': 'command_lifecycle',
        'state': state,
        'command_uuid': line['uuid'],
      });
      lifecycle('queued');
      h.wire.call('s1', 'SendMessage', {'to': 't-a1', 'message': 'first'});
      h.wire.ev({'type': 'result', 'subtype': 'success'});
      lifecycle('started');
      await _frames(tester);
      expect(find.text('Not passed on'), findsNothing);
      h.wire.ev({'type': 'result', 'subtype': 'success'});
      await _frames(tester);
      expect(find.text('Not passed on'), findsOneWidget);

      // Tapped twice before it is echoed: one message.
      final before = h.wire.written.length;
      await tester.tap(_k('sub-try-again-0'));
      await tester.tap(_k('sub-try-again-0'), warnIfMissed: false);
      await tester.pump();
      await tester.tap(_k('sub-try-again-0'), warnIfMissed: false);
      await _frames(tester);
      expect(h.wire.written.length, before + 1);
      // Nor by the view left and opened again.
      await tester.tap(_k('sub-crumb-agent'));
      await _frames(tester);
      h.tabs.openAgent(
        _host,
        workspaceId: 'blur',
        agentTabId: 'svc-main',
        title: 'main',
        chain: ['a1'],
      );
      await _frames(tester);
      expect(tester.widget<TuiButton>(_k('sub-try-again-0')).onPressed, isNull);
      await _end(tester);
    });

    testWidgets('a reworded message shows as the sub-agent got it, and one an '
        'old host never shows waits only while the sub-agent runs', (
      tester,
    ) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);
      await pass(tester, h, 'plz tests');
      h.wire.call('s1', 'SendMessage', {
        'to': 't-a1',
        'message': 'Run the tests.',
      });
      await _frames(tester);
      expect(find.text('Run the tests.'), findsOneWidget);
      expect(find.text('plz tests'), findsNothing);
      expect(find.text('Waiting'), findsOneWidget);
      // However long: it reads at its next tool round.
      await tester.pump(const Duration(minutes: 10));
      expect(find.text('Waiting'), findsOneWidget);
      h.wire.taskEnded('a1', 'completed');
      await _frames(tester);
      expect(find.text('Waiting'), findsNothing);
      expect(find.text('Run the tests.'), findsOneWidget);
      expect(find.text('Not passed on'), findsNothing);
      await _end(tester);
    });

    testWidgets('the transcript is looked at again for each new thing the '
        'sub-agent does and each new message, and not otherwise', (
      tester,
    ) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);
      Future<void> later() async {
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(minutes: 3));
          await _frames(tester);
        }
      }

      void does(String text) => h.wire.ev({
        'type': 'assistant',
        'parent_tool_use_id': 'a1',
        'message': {
          'content': [
            {'type': 'text', 'text': text},
          ],
        },
      });
      await later();
      final opened = h.subLooks;
      does('before anything was said');
      await later();
      expect(h.subLooks, opened);

      await pass(tester, h, 'one');
      h.wire.call('s1', 'SendMessage', {'to': 't-a1', 'message': 'one'});
      await later();
      final first = h.subLooks;
      expect(first, greaterThan(opened));
      await later();
      expect(h.subLooks, first);
      does('still at it');
      await later();
      expect(h.subLooks, first + 1);
      await pass(tester, h, 'two');
      h.wire.call('s2', 'SendMessage', {'to': 't-a1', 'message': 'two'});
      await later();
      expect(h.subLooks, first + 2);

      // A real Claude says what the sub-agent was told only in its transcript:
      // waiting until it did something and that was read, not until it ends.
      String line(String type, String text) => jsonEncode({
        'type': type,
        'message': {'content': text},
      });
      h.subListing = ['agent-t1\t{"toolUseId":"a1"}\t0\t1\t'];
      h.subLines = [
        line('user', 'the prompt'),
        line('assistant', 'before anything was said'),
        line('user', 'one'),
        line('assistant', 'still at it'),
        line('user', 'two'),
        line('assistant', 'read them'),
      ];
      Finder shown(String text) => find.descendant(
        of: find.byType(SubAgentView),
        matching: find.text(text),
      );
      expect(shown('Waiting'), findsNWidgets(2));
      does('read them');
      await tester.pump(const Duration(seconds: 3));
      await _frames(tester);
      expect(shown('Waiting'), findsNothing);
      expect(shown('one'), findsOneWidget);
      expect(shown('two'), findsOneWidget);

      // At its most entries, what it does next is still seen.
      for (var i = 0; i <= SubAgentRun.maxEntries; i++) {
        does('step $i');
      }
      await _frames(tester);
      // What it read long ago is not taken for unread.
      expect(shown('Waiting'), findsNothing);
      await pass(tester, h, 'three');
      h.wire.call('s3', 'SendMessage', {'to': 't-a1', 'message': 'three'});
      await later();
      final full = h.subLooks;
      does('one more');
      await later();
      expect(h.subLooks, full + 1);
      await _end(tester);
    });

    testWidgets('a wake that failed is proof, a SendMessage that says it did '
        'not arrive too, and without either nothing is marked', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);
      await pass(tester, h, 'first');
      expect(find.text('Waiting'), findsOneWidget);
      // Asleep again with no turn ended: sent, and that is all that is known.
      h.wire.ev({'relay': 'sleeping'});
      await _frames(tester);
      expect(find.text('first'), findsOneWidget);
      expect(find.text('Waiting'), findsNothing);
      expect(find.text('Not passed on'), findsNothing);
      h.wire.ev({'relay': 'wake_failed', 'error': 'no'});
      await _frames(tester);
      expect(find.text('Not passed on'), findsOneWidget);

      await pass(tester, h, 'second');
      h.wire.call('s1', 'SendMessage', {
        'to': 't-a1',
        'message': 'second',
      }, result: '{"success":false,"message":"No agent named t-a1"}');
      await _frames(tester);
      expect(find.text('Not passed on'), findsNWidgets(2));
      // Mid-turn: Try again is withheld until the turn ends so the model can
      // retry by itself without passing the words on twice.
      expect(_k('sub-try-again-1'), findsNothing);
      h.wire.ev({'type': 'result', 'subtype': 'success'});
      await _frames(tester);
      expect(_k('sub-try-again-1'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('an old host message settled on end does not revert to Waiting '
        'after a restart', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);
      await pass(tester, h, 'first');
      h.wire.call('s1', 'SendMessage', {'to': 't-a1', 'message': 'first'});
      await _frames(tester);
      expect(find.text('Waiting'), findsOneWidget);

      h.wire.taskEnded('a1', 'completed');
      await _frames(tester);
      expect(find.text('Waiting'), findsNothing);

      // Restart via a second message: only the new message shows Waiting.
      await pass(tester, h, 'second');
      h.wire.call('s2', 'SendMessage', {'to': 't-a1', 'message': 'second'});
      h.wire.ev({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 't-a1',
        'tool_use_id': 's2',
        'task_type': 'local_agent',
      });
      await _frames(tester);
      expect(find.text('Waiting'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('repeat transcript looks back off while the sub-agent works '
        'and resets on a new message', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);
      final before = h.subLooks;
      await pass(tester, h, 'one');
      h.wire.call('s1', 'SendMessage', {'to': 't-a1', 'message': 'one'});
      await _frames(tester);
      // 60 events over 10 minutes (one every 10 s): backed off well below 60.
      for (var i = 0; i < 60; i++) {
        h.wire.ev({
          'type': 'assistant',
          'parent_tool_use_id': 'a1',
          'message': {
            'content': [
              {'type': 'text', 'text': 'work $i'},
            ],
          },
        });
        await tester.pump(const Duration(seconds: 10));
        await _frames(tester);
      }
      final looks = h.subLooks - before;
      expect(looks, lessThan(20));

      // A new message resets backoff and triggers a look promptly.
      final atNew = h.subLooks;
      await pass(tester, h, 'two');
      h.wire.call('s2', 'SendMessage', {'to': 't-a1', 'message': 'two'});
      await tester.pump(const Duration(seconds: 3));
      await _frames(tester);
      expect(h.subLooks, greaterThan(atNew));
      await _end(tester);
    });

    testWidgets('a message the sub-agent was told shows though the main '
        'conversation loaded does not hold it', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      h.wire.ev({
        'type': 'user',
        'parent_tool_use_id': 'a1',
        'message': {'content': 'told long ago'},
      });
      await _frames(tester);
      await openSubTab(tester);
      expect(find.text('told long ago'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('a message for a sub-agent names no agent', (tester) async {
      final h = _Harness();
      final ws = _ws();
      (ws['projects'] as List).single['tabs'] = [
        {'id': 'svc-main', 'name': 'main', 'session': 's1', 'auto_name': true},
      ];
      h.host.files['blur'] = ws;
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);
      await pass(tester, h, 'fix the build');
      await _frames(tester, 12);
      final chat = tester
          .widget<SubAgentTabView>(find.byType(SubAgentTabView))
          .chat;
      expect(chat.firstSaid, isNull);
      expect(h.ws.workspaces.single.allTabs.single.name, 'main');
      await _end(tester);
    });

    testWidgets('each sub-agent keeps its own draft, and Enter sends it', (
      tester,
    ) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      h.wire.subAgent('a2', 'Plan', 'Planning');
      await _frames(tester);
      await openSubTab(tester);
      await type(tester, 'one');
      await tester.tap(_k('sub-crumb-agent'));
      await _frames(tester);
      await tester.tap(_k('sub-a2'));
      await _frames(tester);
      expect(field(tester), isEmpty);
      await type(tester, 'two');
      await tester.tap(_k('sub-a1'));
      await _frames(tester);
      expect(field(tester), 'one');

      await tester.tap(
        find.descendant(of: _k('sub-field'), matching: find.byType(TextField)),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(tester);
      expect(parseSubMessage(_contentOf(await _echo(tester, h))), (
        taskId: 't-a1',
        name: 'Explore',
        words: 'one',
      ));
      expect(field(tester), isEmpty);
      await tester.tap(_k('sub-crumb-agent'));
      await _frames(tester);
      await tester.tap(_k('sub-a2'));
      await _frames(tester);
      expect(field(tester), 'two');
      await _end(tester);
    });

    testWidgets('no box where it takes no messages or is part of a workflow', (
      tester,
    ) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      h.wire.ev({
        'type': 'system',
        'subtype': 'task_progress',
        'task_id': 't-a1',
        'accepts_messages': false,
      });
      await _frames(tester);
      await openSubTab(tester);
      expect(_k('sub-field'), findsNothing);
      expect(find.textContaining('it takes no messages'), findsOneWidget);

      final chat = tester
          .widget<SubAgentTabView>(find.byType(SubAgentTabView))
          .chat;
      h.wire.call('w1', 'Workflow', {'script': 's'}, result: null);
      h.wire.ev({
        'type': 'system',
        'subtype': 'task_started',
        'task_id': 'flow',
        'tool_use_id': 'w1',
        'task_type': 'local_workflow',
      });
      h.wire.ev({
        'type': 'assistant',
        'parent_tool_use_id': 'w1',
        'message': {
          'content': [
            {'type': 'text', 'text': 'step'},
          ],
        },
      });
      await _frames(tester);
      expect(
        subReadOnlyReason(chat, 'w1', chat.backgroundTasks.last),
        'it is part of a workflow',
      );
      expect(
        subReadOnlyReason(chat, 'nobody', null),
        'its task id is not known',
      );
      await _end(tester);
    });

    testWidgets('a path in a sub-agent’s conversation opens a file tab of '
        'the host at its line', (tester) async {
      final h = _Harness();
      h.files.files['/srv/svc/b.go'] = 'b';
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);
      tester
          .widget<SubAgentTabView>(find.byType(SubAgentTabView))
          .onTapLink('b.go', '$fileLinkScheme:b.go#L3', '');
      await _frames(tester);
      expect(h.opened, ['/srv/svc/b.go:3']);
      expect(find.textContaining('EDITOR'), findsNothing);
      await _end(tester);
    });

    testWidgets('a sub-agent opened again is where it was left, and one left '
        'at its end follows it', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      void say(int from, int to) {
        for (var i = from; i < to; i++) {
          h.wire.ev({
            'type': 'assistant',
            'parent_tool_use_id': 'a1',
            'message': {
              'content': [
                {'type': 'text', 'text': 'step $i'},
              ],
            },
          });
        }
      }

      say(0, 60);
      await _frames(tester);
      await openSubTab(tester);
      ScrollPosition at() => tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: _k('sub-view'),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      Future<void> again() async {
        await openSubTab(tester);
        await _frames(tester, 8);
      }

      Future<void> back() async {
        await tester.tap(_k('sub-crumb-agent'));
        await _frames(tester);
        expect(_k('sub-view'), findsNothing);
      }

      expect(at().maxScrollExtent, greaterThan(800));
      at().jumpTo(400);
      await _frames(tester);
      await back();
      await again();
      expect(at().pixels, 400);
      // More said since: what is read stays put.
      say(60, 62);
      await _frames(tester);
      expect(at().pixels, 400);

      at().jumpTo(at().maxScrollExtent);
      await _frames(tester);
      at().jumpTo(at().maxScrollExtent);
      await _frames(tester);
      await back();
      say(62, 80);
      await _frames(tester);
      await again();
      expect(at().pixels, at().maxScrollExtent);
      // The panel's row says the same line.
      expect(
        find.descendant(
          of: find.byType(SubAgentView),
          matching: find.text('step 79'),
        ),
        findsOneWidget,
      );
      subPlaces.clear();
      await _end(tester);
    });

    testWidgets("closing the agent's tab closes its sub-agent's view, and "
        'stops nothing', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking');
      await _frames(tester);
      await openSubTab(tester);

      h.tabs.closeAgent(h.tabs.activeAgent!);
      await _frames(tester);
      expect(h.tabs.agentTabs, isEmpty);
      expect(find.byType(SubAgentTabView, skipOffstage: false), findsNothing);
      expect(h.wire.written.where((w) => w.contains('stop_task')), isEmpty);

      // Opened again, the agent shows its conversation.
      h.openTab();
      await _frames(tester);
      expect(h.tabs.activeAgent!.showsSubAgent, isFalse);
      expect(find.byType(SubAgentTabView), findsNothing);
      await _end(tester);
    });

    testWidgets("a sub-agent's tab shows the sub-agent's name once per turn", (
      tester,
    ) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      h.wire.subAgent('a1', 'Explore', 'Looking', asked: 'Review auth');
      await _frames(tester);
      await openSubTab(tester);

      h.wire.ev({
        'type': 'assistant',
        'parent_tool_use_id': 'a1',
        'message': {
          'content': [
            {'type': 'text', 'text': 'Checking files.'},
            {
              'type': 'tool_use',
              'id': 'st1',
              'name': 'Read',
              'input': {'file_path': '/srv/svc/auth.dart'},
            },
            {'type': 'text', 'text': 'Found the issue.'},
          ],
        },
      });
      await _frames(tester);

      final inSubAnswers = find.descendant(
        of: find.descendant(
          of: find.byType(SubAgentView),
          matching: find.byType(TuiChatAnswer),
        ),
        matching: find.text('Review auth'),
      );
      expect(inSubAnswers, findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SubAgentView),
          matching: find.byKey(const ValueKey('answer-header')),
        ),
        findsOneWidget,
      );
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
        find.descendant(
          of: find.byType(SubAgentTabView),
          matching: _k('sub-prompt'),
        ),
        kind: PointerDeviceKind.mouse,
      );
      await _frames(tester);
      expect(copied, isEmpty);
      expect(find.text('Copied'), findsNothing);
      await drag(tester, find.byType(SubAgentTabView), 'Looking at');
      expect(copied, ['Looking at']);
      expect(find.text('Copied'), findsOneWidget);
      await end(tester);
    }, variant: mac);

    testWidgets('a selection in a process\'s output is copied', (tester) async {
      await show(tester);
      await _process(tester, 'bg1');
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
      for (final (tab, view, words) in [
        ('bg1', _k('process-output'), 'on port'),
        ('sub-a1', find.byType(SubAgentTabView), 'at the tests'),
      ]) {
        tab == 'bg1' ? await _process(tester, tab) : await tester.tap(_k(tab));
        await _frames(tester);
        copied.clear();
        await drag(tester, view, words);
        expect(copied, isEmpty, reason: tab);
        expect(find.text('Copied'), findsNothing);
        // The chord still copies what was selected.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();
        expect(copied, [words], reason: tab);
      }
      await end(tester);
    }, variant: mac);
  });

  group('the processes of an agent', () {
    String outcome(WidgetTester tester) =>
        tester.widget<TuiText>(_k('process-outcome')).data;

    /// The colour of a process's mark.
    Color dot(WidgetTester tester, String id) => tester
        .widget<TuiBolt>(
          find.descendant(
            of: _k('process-mark-$id'),
            matching: find.byType(TuiBolt),
          ),
        )
        .color;
    Finder inside(String key, String text) =>
        find.descendant(of: _k(key), matching: find.textContaining(text));

    testWidgets('a background command is a read-only row under Processes, '
        'and Stop process ends it as stopped by you', (tester) async {
      final h = _Harness()..taskOutput = 'ready on :3000\n';
      await _pump(tester, h);
      expect(_processes, findsNothing);
      h.wire.background('b1', 'bg1', 'npm run dev');
      // One that the turn waits for is no process.
      h.wire.background('f1', 'fg1', 'sleep 30', waits: true);
      await _frames(tester);
      // The number still running stands by the kind.
      expect(
        tester.widget<TuiCountBadge>(find.byType(TuiCountBadge).last).count,
        1,
      );
      await tester.tap(_processes);
      await _frames(tester);
      expect(inside('processes-of', 'Processes of main'), findsOneWidget);
      expect(inside('process-row-bg1', 'npm run dev'), findsOneWidget);
      expect(_k('process-row-fg1'), findsNothing);
      expect(dot(tester, 'bg1'), TermulPalette.paper.green);
      expect(_k('process-close'), findsNothing);
      // Nothing ends in the row of a command that still runs.
      expect(_k('outcome-b1'), findsNothing);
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
      await tester.tap(_k('process-close'));
      await _frames(tester);
      expect(_processes, findsNothing);
      expect(_k('process-row-bg1'), findsNothing);
      expect(_k('process-output'), findsNothing);
      expect(inside('outcome-b1', 'stopped by you'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('a row is named after what the command is for, and says the '
        'command and that nothing was printed; one that ended well goes once '
        'it is left', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      h.wire.background('b1', 'bg1', 'bash wait.sh 1', said: 'Wait for CI');
      h.wire.background('b2', 'bg2', 'bash wait.sh 2', said: 'Wait for E2E');
      await _frames(tester);
      await _process(tester, 'bg1');
      await _frames(tester);
      expect(inside('process-row-bg1', 'Wait for CI'), findsOneWidget);
      expect(inside('process-row-bg1', 'wait.sh'), findsNothing);
      expect(inside('process-output', 'Nothing printed yet.'), findsOneWidget);
      expect(inside('process-output', r'$ bash wait.sh 1'), findsOneWidget);
      h.wire.updated('bg1', 'completed');
      h.wire.updated('bg2', 'completed');
      await _frames(tester);
      // The one on show stays to be read; the other has gone by itself.
      expect(_k('process-row-bg2'), findsNothing);
      expect(inside('process-output', 'It printed nothing.'), findsOneWidget);
      // There is nothing to add to processes: a terminal is its own tab.
      expect(_k('terminal-add'), findsNothing);
      await tester.tap(_k('terminal-kind-terminal'));
      await _frames(tester);
      expect(_k('process-row-bg1'), findsNothing);
      expect(_processes, findsNothing);
      await _end(tester);
    });

    testWidgets('one that ended keeps its row while the mouse is on the '
        'column', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      h.wire.background('b1', 'bg1', 'one', said: 'First');
      h.wire.background('b2', 'bg2', 'two', said: 'Second');
      await _frames(tester);
      await _process(tester, 'bg2');
      await _frames(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(_k('process-row-bg2')));
      await _frames(tester);
      final at = tester.getRect(_k('process-row-bg2'));
      h.wire.updated('bg1', 'completed');
      await _frames(tester);
      expect(tester.getRect(_k('process-row-bg2')), at);
      await mouse.moveTo(Offset.zero);
      await _frames(tester);
      expect(_k('process-row-bg1'), findsNothing);
      expect(_k('process-row-bg2'), findsOneWidget);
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
      await tester.tap(_processes);
      await _frames(tester);
      expect(dot(tester, 'bg1'), TermulPalette.paper.red);
      expect(inside('outcome-b1', 'exit 3'), findsOneWidget);
      await _process(tester, 'bg1');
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
      await _process(tester, 'j1');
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
        'Close agent says they run', (tester) async {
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
      // Two processes and a background sub-agent, which has no row down here.
      await tester.tap(_processes);
      await _frames(tester);
      expect(_k('process-row-bg1'), findsOneWidget);
      expect(_k('process-row-t-a1'), findsNothing);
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
      expect(_processes, findsNothing);
      expect(_k('processes-of'), findsNothing);
      await ask('svc-main');
      await tester.tap(_processes);
      await _frames(tester);
      expect(_k('process-row-bg1'), findsOneWidget);
      _size(tester, const Size(400, 800));
      await _frames(tester, 8);
      await tester.tap(_k('agent-header-more'));
      await _frames(tester, 8);
      await tester.tap(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Close agent'),
        ),
      );
      await _frames(tester, 8);
      expect(
        find.textContaining('has 3 jobs running. Closing stops it.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Keep it'));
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

    testWidgets('a kind of their own while one is to come, cancelled by asking '
        'the agent', (tester) async {
      final h = _Harness();
      h.host.states['blur/svc-main'] = 'running';
      await _pump(tester, h);
      expect(_k('terminal-kind-schedules'), findsNothing);
      schedules(h, [job(const [])]);
      await _frames(tester);
      await tester.tap(_k('terminal-kind-schedules'));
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
      // Gone once Claude says so, and its kind with it.
      schedules(h, const [], [
        {...job(const []), 'state': 'cancelled'},
      ]);
      await _frames(tester);
      expect(_k('terminal-kind-schedules'), findsNothing);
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
      await tester.tap(_k('terminal-kind-schedules'));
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
      h.wire.subAgent('a1', 'Explore', 'map the routes', asked: 'd');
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

  group('Working with', () {
    final now = DateTime(2026, 12, 30, 15, 0);
    int ms(DateTime t) => t.millisecondsSinceEpoch;
    setUp(() => messageNow = () => now);
    tearDown(() => messageNow = DateTime.now);

    Map<String, dynamic> peer(
      String name,
      String direction, {
      DateTime? at,
      String preview = '',
      String? uuid,
    }) => {
      'name': name,
      'direction': direction,
      'count': 1,
      'last_at': ms(at ?? DateTime(2026, 12, 30, 14, 2)),
      'last_preview': preview,
      'uuid': ?uuid,
    };

    void say(_Harness h, List<Map<String, dynamic>> peers) =>
        h.wire.ev({'relay': 'peers', 'peers': peers});

    Map<String, dynamic> message(
      String direction,
      String text, {
      String? show,
      DateTime? at,
    }) => {
      'direction': direction,
      'text': text,
      'at': ms(at ?? DateTime(2026, 12, 30, 14, 2)),
      'show': ?show,
    };

    /// Two sessions, and `reviewer`, which is not an agent of Wren's, with
    /// what was said to it.
    Future<_Harness> start(
      WidgetTester tester, {
      List<Map<String, dynamic>>? messages,
    }) async {
      final h = _Harness();
      h.host.states['blur/svc-main'] = 'running';
      h.host.peerMessages!['reviewer'] = {
        'messages':
            messages ??
            [
              message(
                'out',
                'please review',
                show: 'u-sent',
                at: DateTime(2026, 12, 29, 9, 15),
              ),
              message('in', 'first line\n\nsecond line', show: 'gone'),
            ],
        'more': false,
      };
      await _pumpCard(tester, h);
      h.wire.ev({
        'type': 'assistant',
        'uuid': 'u-sent',
        'message': {
          'content': [
            {'type': 'text', 'text': 'I asked the reviewer.'},
          ],
        },
      });
      say(h, [peer('reviewer', 'both', preview: 'ok', uuid: 'u9')]);
      await _frames(tester);
      return h;
    }

    int reads(_Harness h) =>
        h.host.commands.where((c) => c.contains(' peermessages ')).length;

    Finder inView(Finder matching) =>
        find.descendant(of: find.byType(PeerView), matching: matching);

    testWidgets('a row says which way messages went and when, marks an ended '
        'agent, and a long name fits', (tester) async {
      final h = _Harness();
      final ws = _ws();
      (((ws['projects'] as List).first as Map)['tabs'] as List).add({
        'id': 'svc-old',
        'name': 'old',
        'session': 's3',
      });
      h.host.files['blur'] = ws;
      h.host.states['blur/svc-old'] = 'exited';
      await _pumpCard(tester, h);
      // As long as a name is kept.
      final long = 'a-very-long-session-name-${'x' * 70}';
      say(h, [
        peer('old', 'in'),
        peer('yesterday', 'out', at: DateTime(2026, 12, 29, 9, 15)),
        peer(long, 'both', at: DateTime(2026, 12, 14, 8, 5), preview: 'on it'),
      ]);
      await _frames(tester);
      expect(tester.takeException(), isNull);
      expect(_in('peer-old', 'ended'), findsOneWidget);
      expect(_in('peer-old', 'received · 14:02'), findsOneWidget);
      expect(_in('peer-yesterday', 'sent · Yesterday 09:15'), findsOneWidget);
      expect(_in('peer-yesterday', 'not in Wren'), findsOneWidget);
      expect(
        _in('peer-$long', 'both · Mon, 14 Dec 08:05 · on it'),
        findsOneWidget,
      );
      // As the host orders them, newest first.
      expect(
        tester.getTopLeft(_k('peer-old')).dy,
        lessThan(tester.getTopLeft(_k('peer-yesterday')).dy),
      );

      await tester.tap(find.text('Working with (3)'));
      await _frames(tester);
      expect(_k('peer-old'), findsNothing);
      expect(h.panes.shut, contains('Working with'));
      await _end(tester);
    });

    testWidgets('one of Wren’s opens in another workspace too', (tester) async {
      final h = _Harness();
      h.host.files['api'] = {
        'v': 2,
        'id': 'api',
        'name': 'api',
        'projects': [
          {
            'id': 'gw',
            'name': 'gw',
            'path': '/srv/gw',
            'tabs': [
              {'id': 'gw-main', 'name': 'gateway', 'session': 's9'},
            ],
          },
        ],
        'updated': 'u0',
        'by': 'x',
      };
      await _pumpCard(tester, h);
      say(h, [peer('gateway', 'out')]);
      await _frames(tester);
      await tester.tap(_k('peer-gateway'));
      await tester.pumpAndSettle();
      final state = tester.state(find.byType(AgentWorkspaceView)) as dynamic;
      expect(state.selectedForTest, 'api/gw-main');
      expect(find.byType(PeerView), findsNothing);
      expect(reads(h), 0);
      await _end(tester);
    });

    testWidgets('another session opens its messages in the conversation’s '
        'place, read only then, and Back keeps what was typed and where it '
        'was scrolled to', (tester) async {
      final h = await start(tester);
      for (var i = 0; i < 30; i++) {
        h.wire.say('line $i');
      }
      await _frames(tester, 8);
      await tester.enterText(
        find.byType(TextField).hitTestable(),
        'half typed',
      );
      final scroll = tester.state<ScrollableState>(
        find
            .descendant(
              of: _k('conversation'),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      scroll.position.jumpTo(scroll.position.maxScrollExtent / 2);
      await _frames(tester);
      final kept = scroll.position.pixels;
      // Not read with the list.
      expect(reads(h), 0);

      await tester.tap(_k('peer-reviewer'));
      await _frames(tester, 8);
      expect(reads(h), 1);
      expect(
        h.host.commands.lastWhere((c) => c.contains(' peermessages ')),
        contains(
          "peermessages --ws 'blur' --tab 'svc-main' --of 'u9' "
          "--name 'reviewer'",
        ),
      );
      expect(inView(find.text('reviewer')), findsOneWidget);
      expect(inView(find.text('Not in Wren')), findsOneWidget);
      // Read only: nothing to write in.
      expect(find.byType(TextField).hitTestable(), findsNothing);
      // Oldest first, each whole, with its direction and time.
      expect(inView(find.text('Sent · Yesterday 09:15')), findsOneWidget);
      expect(inView(find.text('Received · 14:02')), findsOneWidget);
      expect(inView(find.textContaining('second line')), findsOneWidget);
      expect(
        tester.getTopLeft(_k('peer-message-0')).dy,
        lessThan(tester.getTopLeft(_k('peer-message-1')).dy),
      );

      // A key pressed here is not typed into the conversation under it.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ, character: 'z');
      await tester.tap(_k('peer-back'));
      await _frames(tester, 8);
      expect(find.byType(PeerView), findsNothing);
      expect(
        tester
            .widget<TextField>(find.byType(TextField).hitTestable())
            .controller!
            .text,
        'half typed',
      );
      expect(scroll.position.pixels, kept);
      await _end(tester);
    });

    testWidgets('Esc goes back, and stops no turn on the way', (tester) async {
      final h = await start(tester);
      h.wire.ev({'type': 'system', 'subtype': 'init'});
      await _frames(tester);
      await tester.tap(_k('peer-reviewer'));
      await _frames(tester, 8);
      final written = h.wire.written.length;
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester, 8);
      expect(find.byType(PeerView), findsNothing);
      expect(h.wire.written.skip(written).join(), isNot(contains('interrupt')));
      // The next Esc is the conversation's again.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester);
      expect(h.wire.written.skip(written).join(), contains('interrupt'));
      await _end(tester);
    });

    testWidgets('opens at the newest, and reads again when the agent says of '
        'a new message', (tester) async {
      final h = await start(
        tester,
        messages: [for (var i = 0; i < 60; i++) message('in', 'note $i')],
      );
      await tester.tap(_k('peer-reviewer'));
      await _frames(tester, 8);
      expect(inView(find.textContaining('note 59')), findsOneWidget);
      expect(inView(find.textContaining('note 0')), findsNothing);
      await _frames(tester, 20);
      expect(reads(h), 1);

      h.host.peerMessages!['reviewer'] = {
        'messages': [message('in', 'fresh word')],
        'more': true,
      };
      say(h, [peer('reviewer', 'in', uuid: 'u10')]);
      await _frames(tester, 8);
      expect(reads(h), 2);
      expect(inView(find.textContaining('fresh word')), findsOneWidget);
      expect(
        inView(find.text('Earlier messages are not shown.')),
        findsOneWidget,
      );
      await _end(tester);
    });

    testWidgets('Show in conversation goes to the message’s place, and says so '
        'where it has none', (tester) async {
      final h = await start(tester);
      await tester.tap(_k('peer-reviewer'));
      await _frames(tester, 8);
      await tester.tap(_k('peer-show-1'));
      await _frames(tester, 8);
      expect(shownToasts, contains('That message is not in the conversation.'));
      expect(find.byType(PeerView), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));

      for (var i = 0; i < 40; i++) {
        h.wire.say('later $i');
      }
      await _frames(tester, 8);
      await tester.tap(_k('peer-show-0'));
      await _frames(tester, 30);
      expect(find.byType(PeerView), findsNothing);
      expect(
        find.textContaining('I asked the reviewer.').hitTestable(),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 3));
      await _end(tester);
    });

    testWidgets('a helper without the command says so, with a way to try '
        'again', (tester) async {
      final h = await start(tester);
      h.host.peerMessages = null;
      await tester.tap(_k('peer-reviewer'));
      await _frames(tester, 8);
      expect(
        inView(find.textContaining('The helper on the host is older')),
        findsOneWidget,
      );
      h.host.peerMessages = {
        'reviewer': {
          'messages': [message('in', 'here now')],
        },
      };
      await tester.tap(_k('peer-retry'));
      await _frames(tester, 8);
      expect(inView(find.textContaining('here now')), findsOneWidget);
      await _end(tester);
    });

    testWidgets('both rows work by keyboard and are buttons to a screen '
        'reader', (tester) async {
      final semantics = tester.ensureSemantics();
      await start(tester);
      expect(
        tester.getSemantics(
          find.descendant(
            of: _k('peer-reviewer'),
            matching: find.byType(InkWell),
          ),
        ),
        isSemantics(isButton: true, hasTapAction: true, isFocusable: true),
      );
      Focus.of(tester.element(_in('peer-reviewer', 'reviewer'))).requestFocus();
      await _frames(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _frames(tester, 8);
      expect(find.byType(PeerView), findsOneWidget);
      // The keys went with it: Esc is heard there at once.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester, 8);
      expect(find.byType(PeerView), findsNothing);
      semantics.dispose();
      await _end(tester);
    });

    Map<String, dynamic> permission() => {
      'type': 'control_request',
      'request_id': 'r1',
      'request': {
        'subtype': 'can_use_tool',
        'tool_name': 'Bash',
        'input': {'command': 'git push'},
        'tool_use_id': 'c-r1',
      },
    };

    testWidgets('a card that waits is said over a session’s messages, which '
        'stay until its button or the agent picked again', (tester) async {
      final h = await start(tester);
      // A question only read back, which nobody asks this device, is none.
      h.wire.call('q1', 'AskUserQuestion', {
        'questions': [
          {
            'question': 'Which?',
            'header': 'Which',
            'options': [
              {'label': 'A', 'description': 'a'},
              {'label': 'B', 'description': 'b'},
            ],
          },
        ],
      }, result: null);
      Future<void> open() async {
        await tester.tap(_k('peer-reviewer'));
        await _frames(tester, 8);
        expect(find.byType(PeerView), findsOneWidget);
      }

      await open();
      expect(_k('peer-needs-you'), findsNothing);
      h.wire.ev(permission());
      await _frames(tester);
      expect(_k('peer-needs-you'), findsOneWidget);
      // What is being read stays.
      expect(inView(find.textContaining('second line')), findsOneWidget);
      await tester.tap(_k('peer-to-agent'));
      await _frames(tester, 8);
      expect(find.byType(PeerView), findsNothing);
      expect(find.byType(PermissionCard), findsOneWidget);

      // Each way of picking the agent again shows the card.
      for (final pick in <void Function()>[
        () => h.focus.value = AgentFocus(workspace: 'blur', tab: 'svc-main'),
        () => h.focus.value = AgentFocus(workspace: 'blur', project: 'svc'),
        () => h.panes.pane(_host.id, 'blur', 'svc-main')!.onOpenAgent((
          ws: 'blur',
          tab: 'svc-main',
        )),
      ]) {
        await open();
        expect(_k('peer-needs-you'), findsOneWidget);
        pick();
        await _frames(tester, 8);
        expect(find.byType(PeerView), findsNothing);
        expect(find.byType(PermissionCard), findsOneWidget);
      }

      await open();
      h.wire.ev({'relay': 'answered', 'request_id': 'r1', 'by': 'phone'});
      await _frames(tester);
      expect(_k('peer-needs-you'), findsNothing);
      // A database's question waits too.
      h.wire.ev({'relay': 'db_ask', 'request_id': 'db-1'});
      await _frames(tester);
      expect(_k('peer-needs-you'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('one opened while a sub-agent shows stays open', (
      tester,
    ) async {
      final h = await start(tester);
      h.wire.subAgent('a1', 'Explore', 'Looking', asked: 'Look');
      await _frames(tester);
      await tester.tap(_k('sub-a1'));
      await _frames(tester, 8);
      expect(find.byType(SubAgentTabView), findsOneWidget);
      await tester.tap(_k('peer-reviewer'));
      await _frames(tester, 8);
      expect(find.byType(PeerView), findsOneWidget);
      await _end(tester);
    });

    testWidgets('a sub-agent opened over one takes its place, and the way back '
        'leads to the conversation', (tester) async {
      final h = await start(tester);
      h.wire.subAgent('a1', 'Explore', 'Looking', asked: 'Look');
      await _frames(tester);
      await tester.tap(_k('peer-reviewer'));
      await _frames(tester, 8);
      expect(find.byType(PeerView), findsOneWidget);
      await tester.tap(_k('sub-a1'));
      await _frames(tester, 8);
      expect(find.byType(SubAgentTabView), findsOneWidget);
      await tester.tap(_k('sub-crumb-agent'));
      await _frames(tester, 8);
      expect(find.byType(SubAgentTabView), findsNothing);
      expect(find.byType(PeerView), findsNothing);
      await _end(tester);
    });

    testWidgets('a name two agents share is not said to be outside Wren, and '
        'opens its messages', (tester) async {
      final h = _Harness();
      final ws = _ws();
      (((ws['projects'] as List).first as Map)['tabs'] as List)
        ..add({'id': 'svc-t1', 'name': 'twin', 'session': 's3'})
        ..add({'id': 'svc-t2', 'name': 'Twin', 'session': 's4'});
      h.host.files['blur'] = ws;
      h.host.peerMessages!['twin'] = {
        'messages': [message('in', 'hello from a twin')],
      };
      await _pumpCard(tester, h);
      say(h, [peer('twin', 'in'), peer('stranger', 'in')]);
      await _frames(tester);
      expect(_in('peer-stranger', 'not in Wren'), findsOneWidget);
      expect(_in('peer-twin', 'not in Wren'), findsNothing);
      expect(_in('peer-twin', '↗'), findsNothing);
      await tester.tap(_k('peer-twin'));
      await _frames(tester, 8);
      expect(inView(find.textContaining('hello from a twin')), findsOneWidget);
      expect(inView(find.text('Not in Wren')), findsNothing);
      await _end(tester);
    });

    testWidgets('on a phone, a card that waits sends back to the agent, past '
        'Details', (tester) async {
      final h = _Harness();
      h.host.states['blur/svc-main'] = 'running';
      h.host.peerMessages!['reviewer'] = {
        'messages': [message('out', 'please review')],
      };
      await _pump(tester, h, size: const Size(400, 800));
      say(h, [peer('reviewer', 'out')]);
      await _frames(tester);
      await tester.tap(_k('agent-details-button'));
      await _frames(tester, 12);
      await _pick(tester, _k('peer-reviewer'));
      await _frames(tester, 12);
      h.wire.ev(permission());
      await _frames(tester);
      await tester.tap(_k('peer-to-agent'));
      await _frames(tester, 30);
      expect(find.byType(PeerView), findsNothing);
      expect(_k('right-panel-page'), findsNothing);
      expect(find.byType(PermissionCard), findsOneWidget);
      await _end(tester);
    });

    testWidgets('on a phone it is a screen of its own, and Show in '
        'conversation closes it and Details', (tester) async {
      final h = _Harness();
      h.host.states['blur/svc-main'] = 'running';
      h.host.peerMessages!['reviewer'] = {
        'messages': [message('out', 'please review', show: 'u-sent')],
      };
      await _pump(tester, h, size: const Size(400, 800));
      h.wire.ev({
        'type': 'assistant',
        'uuid': 'u-sent',
        'message': {
          'content': [
            {'type': 'text', 'text': 'I asked the reviewer.'},
          ],
        },
      });
      say(h, [peer('reviewer', 'out', uuid: 'u9')]);
      await _frames(tester);
      await tester.tap(_k('agent-details-button'));
      await _frames(tester, 12);
      await _pick(tester, _k('peer-reviewer'));
      await _frames(tester, 12);
      expect(inView(find.textContaining('please review')), findsOneWidget);
      await tester.tap(_k('peer-back'));
      await _frames(tester, 12);
      expect(find.byType(PeerView), findsNothing);
      expect(_k('right-panel-page'), findsOneWidget);

      await _pick(tester, _k('peer-reviewer'));
      await _frames(tester, 12);
      await tester.tap(_k('peer-show-0'));
      await _frames(tester, 30);
      expect(find.byType(PeerView), findsNothing);
      expect(_k('right-panel-page'), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await _end(tester);
    });
  });

  group('Bring into Wren', () {
    const id = '11111111-1111-4111-8111-111111111111';

    /// `reviewer`, a Claude Code session in the project's folder that Wren
    /// does not run.
    Map<String, dynamic> row({
      bool live = false,
      bool busy = false,
      String bg = 'bg1',
      String state = 'done',
      String session = id,
    }) => {
      'id': bg,
      'sessionId': session,
      'name': 'reviewer',
      'live': live,
      'busy': busy,
      'state': busy ? 'working' : state,
    };

    Future<_Harness> start(
      WidgetTester tester,
      List<Map<String, dynamic>> rows, {
      String cwd = '/srv/svc',
      Size? phone,
    }) async {
      final h = _Harness();
      h.host.states['blur/svc-main'] = 'running';
      h.host.importGroups = [
        {'cwd': cwd, 'sessions': rows},
      ];
      if (phone == null) {
        await _pumpCard(tester, h);
      } else {
        await _pump(tester, h, size: phone);
      }
      h.wire.ev({
        'relay': 'peers',
        'peers': [
          {'name': 'reviewer', 'direction': 'in', 'count': 1, 'last_at': 1000},
        ],
      });
      await _frames(tester);
      return h;
    }

    Future<void> view(WidgetTester tester) async {
      await tester.tap(_k('peer-reviewer'));
      await _frames(tester, 8);
      expect(find.byType(PeerView), findsOneWidget);
    }

    Future<void> press(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await _frames(tester, 12);
    }

    List<String> adopts(_Harness h) =>
        h.host.commands.where((c) => c.contains('import adopt')).toList();

    Map<String, dynamic> project(_Harness h, String name) =>
        (h.host.files['blur']!['projects'] as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((p) => p['name'] == name);

    List<String?> sessionsOf(_Harness h, String name) => [
      for (final t in project(h, name)['tabs'] as List)
        (t as Map)['session'] as String?,
    ];

    String? selected(WidgetTester tester) => (tester.state(
      find.byType(AgentWorkspaceView),
    ) as dynamic).selectedForTest;

    Finder dialog(String text) => find.descendant(
      of: find.byType(TuiDialog),
      matching: find.textContaining(text),
    );

    testWidgets('a finished one comes in without a question, and is opened', (
      tester,
    ) async {
      final h = await start(tester, [row()]);
      await view(tester);
      await press(tester, _k('peer-bring'));
      expect(find.byType(TuiDialog), findsNothing);
      expect(adopts(h).single, isNot(contains('--stop')));
      expect(adopts(h).single, contains("--name 'reviewer'"));
      expect(sessionsOf(h, 'svc'), ['s1', id]);
      expect(find.byType(PeerView), findsNothing);
      expect(selected(tester), 'blur/svc-reviewer');
      await _end(tester);
    });

    testWidgets(
      'a running one is asked about first, Cancel being the default',
      (tester) async {
        final h = await start(tester, [row(live: true)]);
        await view(tester);
        await press(tester, _k('peer-bring'));
        expect(dialog('It is stopped where it runs now'), findsOneWidget);
        expect(dialog('It goes into the project svc.'), findsOneWidget);
        expect(dialog('the work in progress'), findsNothing);
        expect(dialog('A turn begun at this very moment'), findsOneWidget);
        // Nothing is stopped before the answer, and Enter gives the default.
        expect(adopts(h), isEmpty);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await _frames(tester, 12);
        expect(find.byType(TuiDialog), findsNothing);
        expect(adopts(h), isEmpty);
        expect(sessionsOf(h, 'svc'), ['s1']);
        expect(find.byType(PeerView), findsOneWidget);

        await press(tester, _k('peer-bring'));
        await press(tester, find.text('Stop and bring in'));
        expect(adopts(h).single, contains('--stop'));
        expect(adopts(h).single, isNot(contains('--force')));
        expect(sessionsOf(h, 'svc'), ['s1', id]);
        await _end(tester);
      },
    );

    testWidgets('in the middle of a turn the question says the work is cut '
        'off, and its button is the danger one', (tester) async {
      final h = await start(tester, [row(live: true, busy: true)]);
      await view(tester);
      await press(tester, _k('peer-bring'));
      expect(dialog('the work in progress is cut off'), findsOneWidget);
      final yes = find.widgetWithText(TuiButton, 'Cut it off and bring it in');
      expect(tester.widget<TuiButton>(yes).variant, TuiButtonVariant.danger);
      await press(tester, find.text('Cancel'));
      expect(adopts(h), isEmpty);
      await press(tester, _k('peer-bring'));
      await press(tester, yes);
      expect(adopts(h).single, contains('--stop --force'));
      await _end(tester);
    });

    testWidgets('a turn that began while the question was open asks again', (
      tester,
    ) async {
      final r = row(live: true);
      final h = await start(tester, [r]);
      await view(tester);
      await press(tester, _k('peer-bring'));
      r['busy'] = true;
      r['state'] = 'working';
      await press(tester, find.text('Stop and bring in'));
      expect(adopts(h), isEmpty);
      expect(dialog('the work in progress is cut off'), findsOneWidget);
      await press(tester, find.text('Cut it off and bring it in'));
      expect(adopts(h).single, contains('--stop --force'));
      await _end(tester);
    });

    testWidgets(
      'one that began between the last look and the stop asks again',
      (tester) async {
        final r = row(live: true);
        final h = await start(tester, [r]);
        h.host.beforeAdopt = () {
          r['busy'] = true;
          r['state'] = 'working';
        };
        await view(tester);
        await press(tester, _k('peer-bring'));
        await press(tester, find.text('Stop and bring in'));
        expect(r['live'], isTrue);
        expect(sessionsOf(h, 'svc'), ['s1']);
        expect(dialog('the work in progress is cut off'), findsOneWidget);
        await press(tester, find.text('Cut it off and bring it in'));
        expect(adopts(h).last, contains('--stop --force'));
        expect(sessionsOf(h, 'svc'), ['s1', id]);
        await _end(tester);
      },
    );

    testWidgets('a start that fails after the stop says it was stopped, and '
        'bringing it in again goes on', (tester) async {
      final h = await start(tester, [
        row(live: true),
        // An older one of the same name, which the next look must not mix up.
        row(session: '22222222-2222-4222-8222-222222222222'),
      ]);
      h.host.failAdoptStart = 'start: no room';
      await view(tester);
      await press(tester, _k('peer-bring'));
      await press(tester, find.text('Stop and bring in'));
      expect(dialog('was stopped where it ran'), findsOneWidget);
      expect(dialog('start: no room'), findsOneWidget);
      expect(sessionsOf(h, 'svc'), ['s1']);
      await press(tester, find.text('OK'));
      await press(tester, _k('peer-bring'));
      expect(adopts(h).last, contains(id));
      expect(adopts(h).last, isNot(contains('--stop')));
      expect(sessionsOf(h, 'svc'), ['s1', id]);
      await _end(tester);
    });

    testWidgets('a workspace that will not be written lets the agent go and '
        'leaves no project', (tester) async {
      final h = await start(tester, [row()], cwd: '/srv/other');
      // Another device writes before each of the two tries.
      var writes = 0;
      void elsewhere() {
        h.host.otherDeviceWrites('blur', (_) {});
        if (++writes < 2) scheduleMicrotask(() => h.host.beforePut = elsewhere);
      }

      h.host.beforePut = elsewhere;
      await view(tester);
      await press(tester, _k('peer-bring'));
      await press(tester, find.text('Bring it in'));
      expect(writes, 2);
      expect(dialog('"reviewer" is as it was.'), findsOneWidget);
      expect(
        h.host.commands.where((c) => c.contains(' stop --ws')),
        hasLength(1),
      );
      expect(h.host.files['blur']!['projects'], hasLength(1));
      await press(tester, find.text('OK'));
      await tester.pump(const Duration(seconds: 6));
      await _end(tester);
    });

    testWidgets('one of another folder names the project it adds, which is '
        'made only after the answer', (tester) async {
      final h = await start(tester, [row()], cwd: '/srv/other');
      await view(tester);
      await press(tester, _k('peer-bring'));
      expect(dialog('Adds the project other, for /srv/other.'), findsOneWidget);
      expect(h.host.files['blur']!['projects'], hasLength(1));
      await press(tester, find.text('Cancel'));
      expect(h.host.files['blur']!['projects'], hasLength(1));
      await press(tester, _k('peer-bring'));
      await press(tester, find.text('Bring it in'));
      expect(sessionsOf(h, 'other'), [id]);
      expect(selected(tester), 'blur/other-reviewer');
      await _end(tester);
    });

    testWidgets('a project written with ~ is the session’s folder', (
      tester,
    ) async {
      final h = _Harness();
      final ws = _ws();
      ((ws['projects'] as List).first as Map)['path'] = '~/svc';
      h.host.files['blur'] = ws;
      h.host.home = '/home/u';
      h.host.importGroups = [
        {
          'cwd': '/home/u/svc',
          'sessions': [row()],
        },
      ];
      final model = AgentWorkspaces(AgentCli(h.host.run));
      final check = await model.checkBring('blur', 'svc-main', 'reviewer');
      expect(check.asks, isFalse);
      expect(check.project, 'svc');
    });

    testWidgets('one in a terminal has no button, and says to end it there', (
      tester,
    ) async {
      final h = await start(tester, [row(live: true, bg: '')]);
      await view(tester);
      expect(_k('peer-bring'), findsNothing);
      expect(
        find.text('It runs in a terminal. End it there first.'),
        findsOneWidget,
      );
      await press(tester, _k('peer-back'));
      // Its menu says the same, and stops nothing.
      await press(tester, _k('peer-reviewer').hitTestable());
      await press(tester, _k('peer-back'));
      await tester.longPress(_k('peer-reviewer'));
      await _frames(tester, 12);
      await press(tester, find.text('Bring into Wren'));
      expect(dialog('End it there first.'), findsOneWidget);
      expect(adopts(h), isEmpty);
      await press(tester, find.text('OK'));
      await _end(tester);
    });

    testWidgets('one Wren runs already is not offered', (tester) async {
      final h = await start(tester, [row(session: 's1')]);
      await view(tester);
      expect(_k('peer-bring'), findsNothing);
      expect(_k('peer-bring-why'), findsNothing);
      expect(find.text('Not in Wren'), findsNothing);
      expect(adopts(h), isEmpty);
      await _end(tester);
    });

    testWidgets('one an agent’s relay holds, listed in no workspace, is added: '
        'nothing is stopped and nothing started', (tester) async {
      // Its own claude is listed as a terminal would be.
      final h = await start(tester, [row(), row(live: true, bg: '')]);
      h.host.states['blur/svc-lost'] = 'running';
      h.host.agentSessions['blur/svc-lost'] = id;
      await view(tester);
      await press(tester, _k('peer-bring'));
      expect(find.byType(TuiDialog), findsNothing);
      expect(adopts(h), isEmpty);
      expect(h.host.commands.where((c) => c.contains(' stop --ws')), isEmpty);
      expect(sessionsOf(h, 'svc'), ['s1', id]);
      expect(selected(tester), 'blur/svc-lost');
      await _end(tester);
    });

    testWidgets('one held for a workspace that is gone says so', (
      tester,
    ) async {
      final h = await start(tester, [row()]);
      h.host.states['other/tab'] = 'sleeping';
      h.host.agentSessions['other/tab'] = id;
      await view(tester);
      expect(_k('peer-bring'), findsNothing);
      expect(
        find.text(
          'Wren holds it for a workspace that is gone. Pick it in Import '
          'Claude sessions.',
        ),
        findsOneWidget,
      );
      await _end(tester);
    });

    testWidgets('several of the name, or none, say why there is no button', (
      tester,
    ) async {
      final h = await start(tester, [
        row(),
        row(session: '22222222-2222-4222-8222-222222222222'),
      ]);
      await view(tester);
      expect(find.textContaining('Several sessions here'), findsOneWidget);
      expect(_k('peer-bring'), findsNothing);
      await press(tester, _k('peer-back'));
      h.host.importGroups = [];
      await view(tester);
      expect(find.textContaining('lists no session'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('the row’s menu brings it in without opening its messages, on '
        'a phone past Details', (tester) async {
      final h = await start(tester, [
        row(live: true),
      ], phone: const Size(400, 800));
      await tester.tap(_k('agent-details-button'));
      await _frames(tester, 12);
      await tester.ensureVisible(_k('peer-reviewer'));
      await _frames(tester, 12);
      await tester.longPress(_k('peer-reviewer'));
      await _frames(tester, 12);
      await press(tester, find.text('Bring into Wren'));
      await press(tester, find.text('Stop and bring in'));
      await _frames(tester, 30);
      expect(sessionsOf(h, 'svc'), ['s1', id]);
      expect(_k('right-panel-page'), findsNothing);
      expect(selected(tester), 'blur/svc-reviewer');
      await _end(tester);
    });

    /// The model alone, over [rows] in [cwd].
    ({_Harness h, AgentWorkspaces model}) bare(
      List<Map<String, dynamic>> rows, {
      String cwd = '/srv/svc',
    }) {
      final h = _Harness();
      h.host.states['blur/svc-main'] = 'running';
      h.host.importGroups = [
        {'cwd': cwd, 'sessions': rows},
      ];
      return (h: h, model: AgentWorkspaces(AgentCli(h.host.run)));
    }

    Future<BringCheck> check(AgentWorkspaces model) =>
        model.checkBring('blur', 'svc-main', 'reviewer');

    Iterable<String> stops(_Harness h) =>
        h.host.commands.where((c) => c.contains(' stop --ws'));

    /// Another device writes before each of the two tries of a write.
    void refuseWrites(_Harness h) {
      var writes = 0;
      void elsewhere() {
        h.host.otherDeviceWrites('blur', (_) {});
        if (++writes < 2) scheduleMicrotask(() => h.host.beforePut = elsewhere);
      }

      h.host.beforePut = elsewhere;
    }

    test(
      'an agent another device made is not stopped when the write is lost',
      () async {
        final (:h, :model) = bare([row()]);
        final seen = await check(model);
        // It takes the same session over between the look and the adopt.
        h.host.beforeAdopt = () {
          h.host.states['blur/svc-reviewer'] = 'running';
          h.host.agentSessions['blur/svc-reviewer'] = id;
        };
        refuseWrites(h);
        await expectLater(
          model.bringIn('blur', 'svc-main', 'reviewer', seen),
          throwsA(isA<AgentCliException>()),
        );
        expect(stops(h), isEmpty);
      },
    );

    test(
      'an agent that holds another session is neither taken nor stopped',
      () async {
        final (:h, :model) = bare([row()]);
        final seen = await check(model);
        h.host.beforeAdopt = () {
          h.host.states['blur/svc-reviewer'] = 'running';
          h.host.agentSessions['blur/svc-reviewer'] = 'another';
        };
        await expectLater(
          model.bringIn('blur', 'svc-main', 'reviewer', seen),
          throwsA(isA<AgentCliException>()),
        );
        expect(stops(h), isEmpty);
        expect(
          (h.host.files['blur']!['projects'] as List).single['tabs'],
          hasLength(1),
        );
      },
    );

    test(
      'one another device listed meanwhile is opened, with nothing stopped',
      () async {
        final (:h, :model) = bare([row(live: true)]);
        final seen = await check(model);
        h.host.otherDeviceWrites('blur', (doc) {
          ((doc['projects'] as List).first['tabs'] as List).add({
            'id': 'svc-theirs',
            'name': 'reviewer',
            'session': id,
          });
        });
        final agent = await model.bringIn(
          'blur',
          'svc-main',
          'reviewer',
          seen,
          stop: true,
        );
        expect(agent, (ws: 'blur', tab: 'svc-theirs'));
        expect(adopts(h), isEmpty);
        expect(stops(h), isEmpty);
      },
    );

    test('one an agent of another workspace holds is added there, and the question names it', () async {
      final (:h, :model) = bare([row()]);
      h.host.files['two'] = {
        ..._ws(),
        'id': 'two',
        'name': 'second',
        'projects': <dynamic>[],
      };
      h.host.states['two/x'] = 'sleeping';
      h.host.agentSessions['two/x'] = id;
      final seen = await check(model);
      expect(seen.state, BringState.unlisted);
      expect(seen.asks, isTrue);
      expect(seen.workspace, 'second');
      expect(await model.bringIn('blur', 'svc-main', 'reviewer', seen), (
        ws: 'two',
        tab: 'x',
      ));
      expect(adopts(h), isEmpty);
    });

    testWidgets(
      'an archived project is brought back, and the question says so',
      (tester) async {
        final h = await start(tester, [row()], cwd: '/srv/old');
        (h.host.files['blur']!['projects'] as List).add({
          'id': 'old',
          'name': 'old',
          'path': '/srv/old',
          'tabs': <dynamic>[],
        });
        h.host.prefs['archived'] = <String, dynamic>{
          'blur': <dynamic>['old'],
        };
        await view(tester);
        await press(tester, _k('peer-bring'));
        expect(dialog('Brings back the archived project old.'), findsOneWidget);
        await press(tester, find.text('Bring it in'));
        expect((h.host.prefs['archived'] as Map)['blur'], isEmpty);
        expect(sessionsOf(h, 'old'), [id]);
        await _end(tester);
      },
    );

    test('a project that is not archived goes before one that is', () {
      final ws = Workspace.fromJson({
        ..._ws(),
        'projects': [
          {'id': 'a', 'name': 'a', 'path': '/srv/x', 'tabs': <dynamic>[]},
          {'id': 'b', 'name': 'b', 'path': '/srv/x', 'tabs': <dynamic>[]},
        ],
      })!;
      final plan = planBring(
        ws,
        '',
        const ImportSession(sessionId: id, cwd: '/srv/x'),
        archived: {'a'},
      );
      expect(plan.project.id, 'b');
    });

    testWidgets('a session that waits for an answer: the question says it is '
        'lost, and the button is the danger one', (tester) async {
      final r = row(live: true)..['status'] = 'waiting';
      await start(tester, [r]);
      await view(tester);
      await press(tester, _k('peer-bring'));
      expect(dialog('A question it is waiting on is lost.'), findsOneWidget);
      expect(dialog('A turn begun at this very moment'), findsOneWidget);
      final yes = find.widgetWithText(TuiButton, 'Stop and bring in');
      expect(tester.widget<TuiButton>(yes).variant, TuiButtonVariant.danger);
      await press(tester, find.text('Cancel'));
      await _end(tester);
    });

    test('the same folder by another path is the same project', () async {
      final (:h, :model) = bare([row()], cwd: '/private/srv/svc');
      h.host.realPaths = {'/srv/svc': '/private/srv/svc'};
      final seen = await check(model);
      expect(seen.project, 'svc');
      expect(seen.addsProject, isFalse);
      expect(
        h.host.commands.singleWhere((c) => c.contains(' import list')),
        contains("--folder '/srv/svc'"),
      );
    });

    testWidgets('an older helper is asked to be updated, and nothing is read '
        'or stopped', (tester) async {
      final h = await start(tester, [row(live: true)]);
      h.host.features = ['history', 'tail'];
      await view(tester);
      expect(_k('peer-bring'), findsNothing);
      expect(
        find.textContaining('helper on this host is older'),
        findsOneWidget,
      );
      expect(h.host.commands.where((c) => c.contains(' import ')), isEmpty);
      await _end(tester);
    });

    testWidgets('a name alone brings nothing in: a sub-agent can have it', (
      tester,
    ) async {
      final h = await start(tester, [row()]);
      h.host.provenPeers = [];
      await view(tester);
      expect(_k('peer-bring'), findsNothing);
      expect(
        find.textContaining('cannot tell which session this is'),
        findsOneWidget,
      );
      expect(
        h.host.commands.where((c) => c.contains(' import list')).last,
        contains("--ws 'blur' --tab 'svc-main' --peer 'reviewer'"),
      );
      await _end(tester);
    });

    test(
      'of two sessions of one name, the one the agent talked with',
      () async {
        const other = '22222222-2222-4222-8222-222222222222';
        final (:h, :model) = bare([row(), row(session: other)]);
        h.host.provenPeers = [other];
        final seen = await check(model);
        expect(seen.state, BringState.ready);
        expect(seen.session!.sessionId, other);
      },
    );

    /// An agent the host keeps for [session], listed in no workspace.
    void holds(_Harness h, String key, String state, [String session = id]) {
      h.host.states[key] = state;
      h.host.agentSessions[key] = session;
    }

    test(
      'one an agent sleeps on while a terminal runs it is not joined',
      () async {
        final (:h, :model) = bare([row(), row(live: true, bg: '')]);
        holds(h, 'blur/svc-lost', 'sleeping');
        final seen = await check(model);
        expect(seen.state, BringState.terminal);
        expect(seen.why, contains('End it there first.'));
      },
    );

    test(
      'one an agent sleeps on while it runs in the background is asked about, '
      'and taken over into that agent',
      () async {
        final (:h, :model) = bare([row(live: true)]);
        holds(h, 'blur/svc-lost', 'sleeping');
        final seen = await check(model);
        expect(seen.state, BringState.ready);
        expect(seen.stops && seen.asks, isTrue);
        expect(
          await model.bringIn('blur', 'svc-main', 'reviewer', seen, stop: true),
          (ws: 'blur', tab: 'svc-lost'),
        );
        expect(adopts(h).single, contains("--tab 'svc-lost'"));
        expect(adopts(h).single, contains('--stop'));
        expect(sessionsOf(h, 'svc'), ['s1', id]);
      },
    );

    test(
      'one a sleeping agent of a gone workspace holds, running elsewhere, is '
      'taken over as any',
      () async {
        final (:h, :model) = bare([row(live: true)]);
        holds(h, 'gone/t', 'sleeping');
        final seen = await check(model);
        expect(seen.state, BringState.ready);
        expect(seen.held, isNull);
        expect(seen.stops, isTrue);
      },
    );

    test('an agent that sleeps on another session keeps its id', () async {
      final (:h, :model) = bare([row()]);
      holds(h, 'blur/svc-reviewer', 'sleeping', 'another');
      final seen = await check(model);
      expect(await model.bringIn('blur', 'svc-main', 'reviewer', seen), (
        ws: 'blur',
        tab: 'svc-reviewer-2',
      ));
    });

    test(
      'Import keeps off the id of an agent that sleeps on another session',
      () async {
        final (:h, :model) = bare([row()]);
        holds(h, 'blur/svc-reviewer', 'sleeping', 'another');
        final groups = await model.cli.importList();
        final out = await model.importSessions(
          groups.single.sessions,
          wsId: 'blur',
        );
        expect(out.failures, isEmpty);
        expect(adopts(h).single, contains("--tab 'svc-reviewer-2'"));
      },
    );

    Future<ImportOutcome> imports(AgentWorkspaces model) async {
      final groups = await model.cli.importList();
      return model.importSessions(groups.single.sessions, wsId: 'blur');
    }

    test('Import takes a session an agent of a gone workspace runs', () async {
      final (:h, :model) = bare([row(live: true, bg: '')]);
      holds(h, 'gone/t', 'running');
      final out = await imports(model);
      expect(out.failures, isEmpty);
      expect(out.keptRunning, 0);
      expect(adopts(h), hasLength(1));
      expect(h.host.states.containsKey('gone/t'), isFalse);
      expect(sessionsOf(h, 'svc'), ['s1', id]);
    });

    test('Import says why where that agent is in a turn', () async {
      final (:h, :model) = bare([row(live: true, bg: '')]);
      holds(h, 'gone/t', 'running');
      h.host.busy.add('gone/t');
      final out = await imports(model);
      expect(out.imported, 0);
      expect(out.failures.single.reason, contains('workspace that is gone'));
      expect(sessionsOf(h, 'svc'), ['s1']);
    });

    test('Import keeps one that also runs elsewhere as running', () async {
      final (:h, :model) = bare([row(live: true)]);
      holds(h, 'gone/t', 'sleeping');
      final out = await imports(model);
      expect(out.failures, isEmpty);
      expect(out.keptRunning, 1);
      expect(sessionsOf(h, 'svc'), ['s1', id]);
    });

    test(
      'a write whose answer is lost, the list then unreadable, stops nothing',
      () async {
        final (:h, :model) = bare([row()]);
        final seen = await check(model);
        h.host.losePutAnswer = true;
        await expectLater(
          model.bringIn('blur', 'svc-main', 'reviewer', seen),
          throwsA(isA<AgentCliException>()),
        );
        expect(sessionsOf(h, 'svc'), ['s1', id]);
        expect(stops(h), isEmpty);
      },
    );

    for (final state in ['running', 'sleeping']) {
      test(
        'an agent no workspace lists is $state the moment it is added',
        () async {
          final (:h, :model) = bare([row()]);
          holds(h, 'blur/svc-lost', state);
          final seen = await check(model);
          await model.bringIn('blur', 'svc-main', 'reviewer', seen);
          expect(model.stateOf('blur', 'svc-lost'), state);
        },
      );
    }

    test('two copies the host cannot tell apart are several', () async {
      const fork = '22222222-2222-4222-8222-222222222222';
      final (:h, :model) = bare([row(), row(session: fork, live: true)]);
      h.host.peerCopies = true;
      expect((await check(model)).state, BringState.several);
      // One the host does tell is taken.
      h.host.provenPeers = [id];
      expect((await check(model)).session!.sessionId, id);
    });

    testWidgets('one Claude Code calls otherwise is named in a question', (
      tester,
    ) async {
      final h = await start(tester, [row()..['name'] = 'Review the diff']);
      h.host.provenPeers = [id];
      await view(tester);
      await press(tester, _k('peer-bring'));
      expect(
        dialog('Claude Code lists this session as "Review the diff".'),
        findsOneWidget,
      );
      await press(tester, find.text('Cancel'));
      expect(adopts(h), isEmpty);
      await _end(tester);
    });
  });

  group('a phone (D10p)', () {
    const phone = Size(400, 800);

    Future<void> details(WidgetTester tester) async {
      await tester.tap(_k('agent-details-button'));
      await _frames(tester, 12);
      expect(_k('right-panel-page'), findsOneWidget);
    }

    String status(WidgetTester tester) =>
        tester.widget<TuiText>(_k('agent-phone-status')).data;

    testWidgets('the page lists running sub-agents only, and an ended one '
        'opens from its row in the conversation, its failure in red', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h, size: phone);
      h.wire.subAgent('a1', 'Explore', 'Looking', asked: 'Review PR 1172');
      await _frames(tester);
      await details(tester);
      expect(_in('sub-a1', 'Review PR 1172'), findsOneWidget);
      expect(_k('sub-stop-a1'), findsOneWidget);
      h.wire.ev({
        'type': 'system',
        'subtype': 'task_notification',
        'task_id': 't-a1',
        'tool_use_id': 'a1',
        'status': 'failed',
        'summary': 'API Error: overloaded',
      });
      await _frames(tester);
      expect(_k('sub-a1'), findsNothing);
      expect(find.text('No sub-agents running'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester, 12);
      expect(_k('right-panel-page'), findsNothing);

      await tester.tap(_k('sub-card-a1'));
      await _frames(tester, 12);
      expect(find.byType(SubAgentScreen), findsOneWidget);
      expect(find.text('main › Review PR 1172'), findsOneWidget);
      final footer = tester.widget<TuiText>(
        find.descendant(of: _k('sub-footer'), matching: find.byType(TuiText)),
      );
      expect(footer.data, startsWith('failed'));
      expect(footer.data, endsWith('API Error: overloaded'));
      expect(footer.tone, TuiTextTone.red);
      await _end(tester);
    });

    testWidgets('has the name, a status line and Details over the '
        'conversation, and no panel button, dock or tab strip', (tester) async {
      final h = _Harness()..gitRepo(status: '1 .M N... 1 1 1 a b src/a.go');
      h.host.states['blur/svc-main'] = 'running';
      await _pump(tester, h, size: phone);
      expect(status(tester), 'Idle · svc');
      expect(_k('agent-details-button'), findsOneWidget);
      expect(_k('agent-files-button'), findsNothing);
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

    testWidgets('the page lists files used, sub-agents and changed files; a '
        'file opens as the editor’s page, a change as its diff and a sub-agent '
        'as a screen with its own box, each coming back to the page', (
      tester,
    ) async {
      final h = _Harness();
      h.host.states['blur/svc-main'] = 'running';
      h.files.files['/srv/svc/b.go'] = 'b';
      await _pump(tester, h, size: phone);
      h.wire
        ..call('r1', 'Read', {'file_path': '/srv/svc/b.go'})
        ..edit('e1', '/srv/svc/c.go', 'x', 'y')
        ..subAgent('a1', 'Explore', 'Looking around');
      await _frames(tester);

      await details(tester);
      for (final title in [
        'Used by this agent (1)',
        'Sub-agents (1)',
        'Changed files (1)',
      ]) {
        expect(find.text(title), findsOneWidget, reason: title);
      }
      // Nothing runs behind and nothing is scheduled: neither is listed.
      expect(find.text('BACKGROUND'), findsNothing);
      expect(find.text('SCHEDULES'), findsNothing);

      await _pick(tester, _k('used-/srv/svc/b.go'));
      await _frames(tester, 12);
      expect(find.text('EDITOR /srv/svc/b.go'), findsOneWidget);
      await tester.tap(find.text('close editor'));
      await _frames(tester, 12);
      expect(_k('right-panel-page'), findsOneWidget);

      await _pick(tester, _k('changed-/srv/svc/c.go'));
      await _frames(tester, 12);
      expect(find.byType(GitDiffPage), findsOneWidget);
      await tester.binding.handlePopRoute();
      await _frames(tester, 12);
      expect(find.byType(GitDiffPage), findsNothing);
      expect(_k('right-panel-page'), findsOneWidget);

      await _pick(tester, _k('sub-a1'));
      await _frames(tester, 12);
      expect(find.text('main › Explore'), findsOneWidget);
      expect(find.textContaining('Looking around'), findsWidgets);
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
      await tester.enterText(find.byType(TextField).hitTestable(), 'and docs');
      await tester.tap(_k('sub-send'));
      await _frames(tester);
      expect(
        parseSubMessage(_contentOf(await _echo(tester, h)))?.words,
        'and docs',
      );
      expect(find.text('and docs'), findsOneWidget);
      await tester.tap(find.byTooltip('Back'));
      await _frames(tester, 12);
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
      expect(
        find.descendant(
          of: _k('details-process-bg1'),
          matching: find.byIcon(Icons.bolt),
        ),
        findsOneWidget,
      );
      await _pick(tester, _k('details-process-bg1'));
      expect(_k('right-panel-page').hitTestable(), findsNothing);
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

    testWidgets('another of the agents here, picked on the page, is the one '
        'on screen', (tester) async {
      final h = _Harness();
      final two = _ws();
      (((two['projects'] as List).first as Map)['tabs'] as List).add({
        'id': 'svc-reviewer',
        'name': 'reviewer',
        'session': 's2',
      });
      h.host.files['blur'] = two;
      h.host.states['blur/svc-main'] = 'running';
      await _pump(tester, h, size: phone);
      h.wire.ev({
        'relay': 'peers',
        'peers': [
          {'name': 'reviewer', 'direction': 'out', 'count': 1},
        ],
      });
      await _frames(tester);
      await details(tester);
      await _pick(tester, _k('peer-reviewer'));
      await _frames(tester, 12);
      expect(_k('right-panel-page'), findsNothing);
      expect(
        find.descendant(
          of: _k('agent-header'),
          matching: find.text('reviewer'),
        ),
        findsOneWidget,
      );
      await _end(tester);
    });

    testWidgets('a run of a schedule, picked on the page, is shown in the '
        'conversation', (tester) async {
      final h = _Harness();
      h.host.states['blur/svc-main'] = 'running';
      await _pump(tester, h, size: phone);
      final first = h.wire.seq + 1;
      h.wire.say('deploy is green');
      for (var i = 0; i < 40; i++) {
        h.wire.say('later $i\n\nand more\n\nand more');
      }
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
            'runs': [
              {
                'at': DateTime.now().millisecondsSinceEpoch,
                'seq': first,
                'result': 'all well',
              },
            ],
          },
        ],
        'past': <Map<String, dynamic>>[],
      });
      await _frames(tester, 8);
      expect(find.textContaining('deploy is green'), findsNothing);
      await details(tester);
      await _pick(tester, _k('schedule-run-0'));
      await _frames(tester, 40);
      expect(_k('right-panel-page'), findsNothing);
      expect(find.textContaining('deploy is green'), findsOneWidget);
      await _end(tester);
    });

    testWidgets(
      'schedules are at the end of the Agent tab, cancelled by asking the agent',
      (tester) async {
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
        await _pick(tester, _k('schedule-cancel-s1'));
        expect(find.text('Cancelling…'), findsOneWidget);
        expect(h.wire.written.join(), contains('CronDelete'));
        await _end(tester);
      },
    );
  });

  group('Antigravity (agy) sub-agents', () {
    testWidgets(
      'invoke_subagent appears in Sub-agents inspector, opens metadata card '
      'in SubAgentView without transcript error, and sends follow-up via '
      'send_message',
      (tester) async {
        final h = _Harness();
        await _pumpCard(tester, h);
        h.wire.ev({
          'relay': 'backend_info',
          'backend': 'agy',
          'modes': ['default', 'accept-edits', 'auto', 'plan'],
          'supports_bypass': true,
          'supports_ultracode': false,
          'supports_effort': true,
        });
        h.wire.call('sub-call-1', 'invoke_subagent', {
          'TypeName': 'research',
          'Role': 'Codebase Researcher',
          'Prompt': 'Find all ACP handlers',
          'Model': 'flash',
          'Workspace': 'inherit',
        }, result: '{"conversationId":"sub-conv-1"}');
        h.wire.ev({
          'type': 'system',
          'subtype': 'task_started',
          'task_id': 'sub-conv-1',
          'tool_use_id': 'sub-call-1',
          'task_type': 'local_agent',
          'subagent_type': 'research',
          'description': 'Codebase Researcher',
          'accepts_messages': true,
        });
        await _frames(tester);

        // Listed in the right-panel Sub-agents inspector.
        expect(_k('sub-sub-call-1'), findsOneWidget);
        expect(
          find.descendant(
            of: _k('sub-sub-call-1'),
            matching: find.text('Codebase Researcher'),
          ),
          findsOneWidget,
        );

        // Opens cleanly in SubAgentView with official metadata card.
        await tester.tap(_k('sub-sub-call-1'));
        await _frames(tester);
        expect(_k('agy-sub-meta'), findsOneWidget);
        expect(_k('agy-sub-id'), findsOneWidget);
        expect(find.text('sub-conv-1'), findsOneWidget);
        expect(
          find.descendant(
            of: _k('agy-sub-meta'),
            matching: find.text('research'),
          ),
          findsOneWidget,
        );
        expect(find.text('flash'), findsOneWidget);
        expect(find.text('inherit'), findsOneWidget);
        expect(find.text('Find all ACP handlers'), findsOneWidget);
        expect(find.textContaining('No transcript'), findsNothing);

        // Follow-up message uses agy send_message with Recipient.
        await tester.enterText(_k('sub-field'), 'Focus on acp_subagents.go');
        await tester.tap(_k('sub-send'));
        await _frames(tester);
        final sentLine = h.wire.written.lastWhere(
          (l) => l.contains('Focus on acp_subagents.go'),
        );
        expect(sentLine, contains('send_message'));
        expect(sentLine, contains('Recipient'));
        expect(sentLine, contains('sub-conv-1'));
        expect(sentLine, isNot(contains('SendMessage')));

        // Completion updates metadata and renders result summary card.
        h.wire.ev({
          'type': 'system',
          'subtype': 'task_notification',
          'task_id': 'sub-conv-1',
          'tool_use_id': 'sub-call-1',
          'status': 'completed',
          'summary': 'Found 3 ACP files',
        });
        await _frames(tester);
        expect(_k('agy-sub-result'), findsOneWidget);
        expect(find.text('Found 3 ACP files'), findsOneWidget);
        await _end(tester);
      },
    );
  });
}
