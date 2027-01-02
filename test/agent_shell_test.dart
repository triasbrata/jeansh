import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_focus.dart';
import 'package:sshbox/src/agent/agent_idle.dart';
import 'package:sshbox/src/agent/agent_layout.dart';
import 'package:sshbox/src/agent/agent_search.dart';
import 'package:sshbox/src/db/ai/ade_databases.dart';
import 'package:sshbox/src/agent/agent_wake_hooks.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/workspace.dart' show agentsLabel;
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/ui/agent/agent_dialogs.dart';
import 'package:sshbox/src/ui/agent/agent_launcher.dart' show LaunchNew;
import 'package:sshbox/src/ui/agent/agent_palette.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/agent/agent_terminal.dart'
    show AgentTerminalDock, AgentTerminalView;
import 'package:sshbox/src/ui/agent/agent_tab_view.dart'
    show AgentTabContext, AgentTabView;
import 'package:sshbox/src/ui/agent/close_agent.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/phone_tabs.dart';
import 'package:xterm2/xterm.dart' show TerminalView;

import 'fake_agent_host.dart';
import 'fake_file_browser.dart';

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
      'id': 'svc-auth',
      'name': 'svc-auth',
      'path': '/srv/svc-auth',
      'tabs': [
        {'id': 'svc-auth-backend', 'name': 'backend', 'session': 'sa'},
      ],
    },
    {
      'id': 'media',
      'name': 'media',
      'path': '/home/me/dev/media',
      'tabs': [
        {'id': 'media-ui', 'name': 'ui', 'session': 'sb'},
        {'id': 'media-tests', 'name': 'tests', 'session': 'sc'},
        {'id': 'media-old', 'name': 'old', 'session': 'sd'},
      ],
    },
  ],
  'updated': 'u0',
  'by': 'x',
};

class _Harness {
  final host = FakeAgentHost();
  late final AgentWorkspaces ws;
  late final LiveSession session;
  final chats = <String, AgentChat>{};
  final closed = <int>[];

  _Harness({HostProfile profile = _host}) {
    host.files['blur'] = _ws();
    host.states['blur/media-ui'] = 'sleeping';
    host.states['blur/svc-auth-backend'] = 'running';
    ws = AgentWorkspaces(AgentCli(host.run));
    session = SessionManager().create(profile);
  }

  /// How a tab's chat reaches its relay: never, unless a test says.
  Future<CommandChannel> Function(String)? open;

  /// What a test draws for a tab instead of the plain text, to reach the
  /// tab's context.
  Widget Function(BuildContext, AgentTabContext)? view;

  /// The shell makes its tabs' chats itself, not the test.
  bool ownChats = false;

  /// Counts the Reconnect presses when given.
  Future<bool> Function()? reconnect;

  /// The window's databases, where a test has them.
  AdeDatabases? databases;

  /// What the search palette's runs are asked, when a test wants them.
  final searches = <String>[];
  final recent = AgentRecent('box-test');
  final reveals = <String?>[];

  Widget app({
    PickFolder? pick,
    Widget? Function(PhoneTab pill)? phoneBar,
    VoidCallback? onOpenTerminal,
    ValueNotifier<AgentFocus?>? focus,
    bool active = true,
    FileBrowser? browser,
  }) => MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: AgentWorkspaceView(
      focus: focus,
      active: active,
      browser: browser,
      gitRun: browser == null ? null : (_) async => 'NOGIT\n',
      session: session,
      databases: databases,
      phoneBar: phoneBar,
      onOpenTerminal: onOpenTerminal,
      onClose: () => closed.add(1),
      onReconnect: reconnect,
      recent: recent,
      searchOpen: (command) async {
        searches.add(command);
        final out = StreamController<Uint8List>();
        scheduleMicrotask(() {
          out.add(
            utf8.encode(
              '${jsonEncode({
                'ws': 'blur',
                'ws_name': 'blurface',
                'project': 'media',
                'project_name': 'media',
                'tab': 'media-ui',
                'tab_name': 'ui',
                'uuid': 'u-77',
                'role': 'assistant',
                'snippet': 'the export plan',
                'match': [
                  [4, 10],
                ],
                'time': DateTime.now().toUtc().toIso8601String(),
              })}\n',
            ),
          );
          out.add(
            utf8.encode(
              '${jsonEncode({
                'ws': 'blur',
                'ws_name': 'blurface',
                'project': 'media',
                'project_name': 'media',
                'tab': 'media-old',
                'tab_name': 'old',
                'uuid': 'u-88',
                'role': 'user',
                'snippet': 'old export question',
                'match': [
                  [4, 10],
                ],
                'time': DateTime.now().toUtc().toIso8601String(),
              })}\n',
            ),
          );
          out.add(utf8.encode('{"done":true,"scanned":2,"truncated":false}\n'));
        });
        return (output: out.stream, write: (_) {}, close: () {});
      },
      workspaces: ws,
      pickFolder: pick ?? (start) async => '/picked/folder',
      pollEvery: const Duration(days: 1),
      chatFor: ownChats
          ? null
          : (wsId, tab, sid) => chats['$wsId/${tab.id}'] = AgentChat(
              open: open ?? (_) => Completer<Never>().future,
              ws: wsId,
              tab: tab.id,
              device: 'test',
              sessionId: sid,
              reconnectDelay: const Duration(days: 1),
            ),
      tabView: (context, t) {
        final custom = view;
        if (custom != null) return custom(context, t);
        if (t.revealUuid != null) reveals.add(t.revealUuid);
        return Text(
          'VIEW ${t.project.name}/${t.tab.name}'
          '${t.dormant ? ' (not running)' : ''}',
        );
      },
    ),
  );
}

/// Makes [h]'s chats attach, and gives back what [tab]'s is told of the
/// agent: `effort <level>` for a settings request and `message` for the
/// user's own, in the order they were written.
List<String> _record(_Harness h, String tab) {
  final sent = <String>[];
  h.open = (command) async {
    final out = StreamController<Uint8List>();
    scheduleMicrotask(() {
      for (final kind in [
        {'relay': 'attached', 'protocol': 1},
        {'relay': 'live', 'upto': 0},
      ]) {
        out.add(utf8.encode('${jsonEncode({'seq': 0, 'ev': kind})}\n'));
      }
    });
    return (
      output: out.stream,
      write: (Uint8List data) {
        if (!command.contains(tab)) return;
        for (final line in utf8.decode(data).split('\n')) {
          if (line.isEmpty) continue;
          final json = jsonDecode(line) as Map<String, dynamic>;
          if (json['type'] == 'user') {
            sent.add('message');
          } else if (json['request']?['subtype'] == 'apply_flag_settings') {
            sent.add('effort ${json['request']['settings']['effortLevel']}');
          }
        }
      },
      close: () {},
    );
  };
  return sent;
}

void _size(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

Future<void> _pump(WidgetTester tester, _Harness h) async {
  _size(tester, const Size(1280, 800));
  await tester.pumpWidget(h.app());
  await tester.pumpAndSettle();
}

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
}

/// Opens the phone's sheet of workspaces and their projects.
Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('agent-header-more')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Workspaces'));
  await tester.pumpAndSettle();
}

/// A phone with that sheet open.
Future<void> _pumpSheet(WidgetTester tester, _Harness h) async {
  _size(tester, const Size(400, 800));
  await tester.pumpWidget(h.app());
  await tester.pumpAndSettle();
  await _openSheet(tester);
}

/// A phone on the agent [tab], which has its menu and its status line.
Future<ValueNotifier<AgentFocus?>> _pumpPhone(
  WidgetTester tester,
  _Harness h, {
  String project = 'media',
  String tab = 'media-tests',
}) => _pumpCard(
  tester,
  h,
  project: project,
  tab: tab,
  size: const Size(400, 800),
);

/// Picks [item] from the menu of the phone's agent.
Future<void> _menu(WidgetTester tester, String item) async {
  await tester.tap(find.byKey(const ValueKey('agent-header-more')));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

Finder _tab(String id) => find.byKey(ValueKey('agent-tab-$id'));

/// The view as a tab of the main window shows it, asked for [first].
Future<ValueNotifier<AgentFocus?>> _pumpCard(
  WidgetTester tester,
  _Harness h, {
  String project = 'media',
  String tab = 'media-tests',
  Size size = const Size(1280, 800),
}) async {
  SharedPreferences.setMockInitialValues({});
  agentLayout.reset();
  final focus = ValueNotifier<AgentFocus?>(
    AgentFocus(workspace: 'blur', project: project, tab: tab),
  );
  addTearDown(focus.dispose);
  _size(tester, size);
  await tester.pumpWidget(h.app(focus: focus, browser: FakeFileBrowser()));
  await tester.pumpAndSettle();
  return focus;
}

Future<void> _ask(
  WidgetTester tester,
  ValueNotifier<AgentFocus?> focus,
  String? project,
  String? tab, {
  AgentMenuAction? action,
}) async {
  focus.value = AgentFocus(
    workspace: 'blur',
    project: project,
    tab: tab,
    action: action,
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets("the shell's own chats ask the helper whether it pages the "
      'conversation', (tester) async {
    final h = _Harness()..ownChats = true;
    await _pump(tester, h);
    expect(h.host.commands.where((c) => c.endsWith(' version')), isNotEmpty);
    await _end(tester);
  });

  testWidgets('a workspace\'s menu opens its database access, where there '
      'are databases to give', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final row = find.byKey(const ValueKey('workspace-blur'));
    var h = _Harness();
    await _pumpSheet(tester, h);
    await tester.longPress(row);
    await tester.pumpAndSettle();
    expect(find.text('Rename…'), findsOneWidget);
    expect(find.text('Database access…'), findsNothing);
    await _end(tester);
    await tester.pumpAndSettle();

    h = _Harness();
    final commands = <String>[];
    h.databases = AdeDatabases(
      host: _host,
      open: (_) async => throw StateError('no bridge here'),
      cli: AgentCli((command) async {
        commands.add(command);
        return '{"path":"p","workspace":[],"agents":{}}';
      }),
      secrets: InMemorySecretStore(),
      label: 'test',
      connected: () => false,
      dial: (_) async => throw StateError('no database here'),
      confirm: (_, _) async => false,
    );
    await _pumpSheet(tester, h);
    await tester.longPress(row);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Database access…'));
    await tester.pumpAndSettle();
    expect(find.text('Database access · blurface'), findsOneWidget);
    expect(commands.single, endsWith(" db grants --ws 'blur'"));
    await _end(tester);
  });

  testWidgets('removing a project or a workspace says how many '
      'running jobs stop with it', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final h = _Harness();
    h.host.states['blur/media-tests'] = 'sleeping';
    h.host.states['blur/media-old'] = 'sleeping';
    h.host.holds['blur/svc-auth-backend'] = {'jobs': 1};
    h.host.holds['blur/media-ui'] = {'jobs': 1};
    h.host.holds['blur/media-tests'] = {'jobs': 2};
    final focus = await _pumpCard(tester, h, tab: 'media-ui');

    Future<void> asks(
      AgentMenuAction action,
      Matcher says, {
      String? project = 'media',
      String? tab,
      String keep = 'Keep it',
    }) async {
      await _ask(tester, focus, project, tab, action: action);
      final asked = find.textContaining(RegExp('stopped|leaves this list'));
      expect(tester.widgetList<Text>(asked).map((t) => t.data).join(), says);
      await tester.tap(find.text(keep));
      await tester.pumpAndSettle();
    }

    await asks(
      AgentMenuAction.removeProject,
      allOf(
        contains('Its terminals stay open, without a project.'),
        endsWith('its files stay.\n\n3 running jobs will stop.'),
      ),
    );
    await asks(
      AgentMenuAction.deleteWorkspace,
      project: null,
      endsWith('their files stay.\n\n4 running jobs will stop.'),
    );
    expect(h.host.commands.where((c) => c.contains(' stop ')), isEmpty);
    await _end(tester);
  });

  group('sleep when idle', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await agentDefaults.load();
    });
    tearDown(() => agentDefaults.setIdle('15m'));

    testWidgets('a running agent\'s status says when it sleeps, what holds it, '
        'or that it never does', (tester) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'running';
      h.host.holds['blur/svc-auth-backend'] = {
        'sleep_at': DateTime.now()
            .add(const Duration(minutes: 11, seconds: 30))
            .millisecondsSinceEpoch,
      };
      h.host.idleSet['blur/media-tests'] = 'never';
      final focus = await _pumpPhone(
        tester,
        h,
        project: 'svc-auth',
        tab: 'svc-auth-backend',
      );
      expect(find.text('Idle · sleeps in 12 min · svc-auth'), findsOneWidget);
      await _ask(tester, focus, 'media', 'media-tests');
      expect(find.text('Never sleeps · media'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('a restart that waits for tasks says so in the status', (
      tester,
    ) async {
      final h = _Harness();
      h.host.holds['blur/svc-auth-backend'] = {
        'bg': 1,
        'cron': 1,
        'restart_pending': 'plan',
      };
      await _pumpPhone(tester, h, project: 'svc-auth', tab: 'svc-auth-backend');
      expect(
        find.textContaining(
          'Idle · 1 running · 1 schedule · applies after 2 tasks finish',
        ),
        findsOneWidget,
      );
      await _end(tester);
    });

    testWidgets('Sleep when idle… in the agent\'s menu sets its own time on the '
        'host, and Same as the host takes it back', (tester) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'running';
      await _pumpPhone(tester, h);
      await _menu(tester, 'Sleep when idle…');
      expect(find.text('Same as the host'), findsOneWidget);
      await tester.tap(find.text('Same as the host'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Never').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(h.host.idleSet, {'blur/media-tests': 'never'});
      expect(
        h.host.commands,
        contains(
          "${AgentCommands.program} idle --ws 'blur' --tab 'media-tests' --set 'never'",
        ),
      );
      expect(find.textContaining('Never sleeps'), findsOneWidget);

      // Open again: it shows what is set, and the host's follows on request.
      await _menu(tester, 'Sleep when idle…');
      expect(find.text('Never'), findsWidgets);
      await tester.tap(find.text('Never').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Same as the host').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(h.host.idleSet, isEmpty);
      await _end(tester);
    });

    testWidgets('Cancel in that dialog changes nothing', (tester) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'running';
      await _pumpPhone(tester, h);
      await _menu(tester, 'Sleep when idle…');
      await tester.tap(find.text('Same as the host'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('5 min').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.host.idleSet, isEmpty);
      expect(h.host.commands.where((c) => c.contains(' idle --ws')), isEmpty);
      await _end(tester);
    });

    Future<void> pickNever(WidgetTester tester) async {
      await _menu(tester, 'Sleep when idle…');
      await tester.tap(find.text('Same as the host'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Never').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
    }

    List<String> stopsAndStarts(_Harness h) => [
      for (final c in h.host.commands)
        if (c.contains("--tab 'media-tests'"))
          if (c.contains(' stop --ws'))
            'stop'
          else if (c.contains(' start --ws'))
            'start',
    ];

    testWidgets('an agent whose helper is too old says Update needed, and '
        'Reload agent stops it, starts it and applies the setting', (
      tester,
    ) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'running';
      h.host.oldRelays.add('blur/media-tests');
      h.host.holds['blur/media-tests'] = {'bg': 2, 'cron': 1, 'jobs': 1};
      await _pumpPhone(tester, h);
      expect(find.textContaining(oldHelperNote), findsOneWidget);
      final before = stopsAndStarts(h).length;
      await pickNever(tester);
      expect(
        find.text('This agent runs an older helper. Reload agent.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Reload agent'));
      await tester.pumpAndSettle();
      // What the reload stops is listed before anything is stopped.
      expect(find.text('Reload tests?'), findsOneWidget);
      expect(find.textContaining('These stop.'), findsOneWidget);
      expect(find.text('1 running job keeps running.'), findsOneWidget);
      expect(find.text('• 2 background tasks'), findsOneWidget);
      expect(find.text('• 1 scheduled job'), findsOneWidget);
      expect(stopsAndStarts(h), hasLength(before));
      expect(h.host.idleSet, isEmpty);

      h.host.holds.clear();
      await tester.tap(find.text('Reload'));
      await tester.pumpAndSettle();
      expect(stopsAndStarts(h).skip(before).take(2), ['stop', 'start']);
      // The helper is told it is a reload, to keep the jobs and write down
      // what else stops.
      expect(
        h.host.commands,
        contains(
          allOf(
            contains(" stop --ws "),
            contains("--tab 'media-tests' --reload"),
          ),
        ),
      );
      expect(h.host.idleSet, {'blur/media-tests': 'never'});
      expect(find.textContaining(oldHelperNote), findsNothing);
      expect(find.textContaining('Never sleeps'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('Reload agent keeps the conversation on show and follows it '
        'on from the last event seen', (tester) async {
      final h = _Harness();
      final attaches = <String>[];
      final relay = <StreamController<Uint8List>>[];
      h.open = (command) async {
        attaches.add(command);
        relay.add(StreamController<Uint8List>());
        return (output: relay.last.stream, write: (_) {}, close: () {});
      };
      void say(int seq, String text) => relay.last.add(
        utf8.encode(
          '${jsonEncode({
            'seq': seq,
            'ev': {
              'type': 'assistant',
              'message': {
                'role': 'assistant',
                'content': [
                  {'type': 'text', 'text': text},
                ],
              },
            },
          })}\n',
        ),
      );
      h.host.states['blur/media-tests'] = 'running';
      h.host.oldRelays.add('blur/media-tests');
      await _pumpPhone(tester, h);
      final chat = h.chats['blur/media-tests']!;
      say(41, 'said before the reload');
      await tester.pumpAndSettle();

      await pickNever(tester);
      await tester.tap(find.text('Reload agent'));
      await tester.pumpAndSettle();
      // Says what stops with it, and asks.
      await tester.tap(find.text('Reload'));
      await tester.pumpAndSettle();
      expect(identical(h.chats['blur/media-tests'], chat), isTrue);
      expect(attaches.last, contains(' --from 42 '));
      say(42, 'said after it');
      await tester.pumpAndSettle();
      expect(
        [
          for (final e in chat.entries)
            if (e is ChatSaid) e.text,
        ],
        ['said before the reload', 'said after it'],
      );
      await _end(tester);
    });

    testWidgets('the restart after Not logged in is a reload, so what was '
        'allowed for the agent stays', (tester) async {
      final h = _Harness();
      final relay = <StreamController<Uint8List>>[];
      h.open = (command) async {
        relay.add(StreamController<Uint8List>());
        return (output: relay.last.stream, write: (_) {}, close: () {});
      };
      h.host.states['blur/media-tests'] = 'running';
      await _pumpPhone(tester, h);
      final before = h.host.commands.length;
      relay.last.add(
        utf8.encode(
          '${jsonEncode({
            'seq': 1,
            'ev': {'type': 'result', 'subtype': 'success', 'is_error': true, 'result': 'Not logged in · Please run /login'},
          })}\n${jsonEncode({
            'seq': 0,
            'ev': {'relay': 'live', 'upto': 1},
          })}\n',
        ),
      );
      await tester.pumpAndSettle();
      final after = h.host.commands.skip(before);
      expect(after.where((c) => c.contains(' stop --ws')), [
        endsWith("--tab 'media-tests' --reload"),
      ]);
      expect(
        after.where((c) => c.contains(' start --ws')),
        contains(contains("--via 'tmux'")),
      );
      await _end(tester);
    });

    testWidgets('a time kept for an old helper says it takes effect after a '
        'reload, and Later stops nothing', (tester) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'sleeping';
      h.host.oldRelays.add('blur/media-tests');
      h.host.idleSaved = true;
      await _pumpPhone(tester, h);
      // Said while it sleeps too: that is when it is looked for.
      expect(find.textContaining(oldHelperNote), findsOneWidget);
      await pickNever(tester);
      expect(find.text('Takes effect after a reload'), findsOneWidget);
      expect(
        find.textContaining('Saved. This agent runs an older helper'),
        findsOneWidget,
      );
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      expect(h.host.commands.where((c) => c.contains(' stop --ws')), isEmpty);
      await _end(tester);
    });

    testWidgets('a time picked with no window open reaches a host that has one '
        'at the next opening, and only once', (tester) async {
      final h = _Harness();
      h.host.idleDefault = '15m';
      await _pump(tester, h);
      expect(h.host.idleDefault, '15m');
      await _end(tester);

      await agentDefaults.setIdle('5m');
      await _pump(tester, h);
      expect(h.host.idleDefault, '5m');
      await _end(tester);

      // Picked again with the window shut: owed again.
      await agentDefaults.setIdle('30m');
      await _pump(tester, h);
      expect(h.host.idleDefault, '30m');
      await _end(tester);

      // Another device's later pick is not written over by this old one.
      h.host.idleDefault = '1h';
      await _pump(tester, h);
      expect(h.host.idleDefault, '1h');
      await _end(tester);
    });

    testWidgets('a Never picked before picks were counted reaches a host that '
        'has a time', (tester) async {
      SharedPreferences.setMockInitialValues({
        'sshbox.agent.defaultIdle': 'never',
      });
      await agentDefaults.load();
      final h = _Harness();
      h.host.idleDefault = '15m';
      await _pump(tester, h);
      expect(h.host.idleDefault, 'never');
      await _end(tester);
    });

    testWidgets('any other time picked before then leaves the host\'s alone', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'sshbox.agent.defaultIdle': '30m',
      });
      await agentDefaults.load();
      final h = _Harness();
      h.host.idleDefault = '15m';
      await _pump(tester, h);
      expect(h.host.idleDefault, '15m');
      await _end(tester);
    });

    testWidgets('a Stop an old helper refused offers the same reload', (
      tester,
    ) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'running';
      h.view = (context, t) => TextButton(
        onPressed: t.onUpdateNeeded,
        child: Text('refused ${t.tab.name}'),
      );
      await _pumpPhone(tester, h);
      await tester.tap(find.text('refused tests'));
      await tester.pumpAndSettle();
      expect(
        find.text('This agent runs an older helper. Reload agent.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Reload agent'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reload'));
      await tester.pumpAndSettle();
      expect(stopsAndStarts(h).where((c) => c == 'stop'), hasLength(1));
      await _end(tester);
    });

    testWidgets('Cancel on Update needed stops nothing, and the menu offers '
        'the reload only for such an agent', (tester) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'running';
      await _pumpPhone(tester, h);
      await tester.tap(find.byKey(const ValueKey('agent-header-more')));
      await tester.pumpAndSettle();
      expect(find.text('Sleep when idle…'), findsOneWidget);
      expect(find.text('Reload agent…'), findsNothing);
      await _end(tester);

      final old = _Harness();
      old.host.states['blur/media-tests'] = 'running';
      old.host.oldRelays.add('blur/media-tests');
      await _pumpPhone(tester, old);
      await _menu(tester, 'Reload agent…');
      expect(
        find.text('Nothing listed. An older helper may not report everything.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(old.host.commands.where((c) => c.contains(' stop --ws')), isEmpty);
      expect(old.host.oldRelays, {'blur/media-tests'});
      await _end(tester);
    });

    testWidgets('a host with no idle time is given this device\'s; one that '
        'has one keeps it', (tester) async {
      await agentDefaults.setIdle('30m');
      final fresh = _Harness();
      await _pump(tester, fresh);
      expect(fresh.host.idleDefault, '30m');
      await _end(tester);

      final set = _Harness();
      set.host.idleDefault = '1h';
      await _pump(tester, set);
      expect(set.host.idleDefault, '1h');
      await _end(tester);
    });

    testWidgets('a device where no time was picked leaves the host to its '
        'own', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      expect(h.host.idleDefault, isNull);
      expect(h.host.commands.where((c) => c.contains(' idle')), isEmpty);
      await _end(tester);
    });

    testWidgets('a time picked in an earlier run is still handed over', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'sshbox.agent.defaultIdle': '1h',
      });
      await agentDefaults.load();
      final h = _Harness();
      await _pump(tester, h);
      expect(h.host.idleDefault, '1h');
      await _end(tester);
    });

    testWidgets('a change in Settings reaches the open host at once', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      await agentDefaults.setIdle('5m');
      await tester.pumpAndSettle();
      expect(h.host.idleDefault, '5m');
      await agentDefaults.setIdle('never');
      await tester.pumpAndSettle();
      expect(h.host.idleDefault, 'never');
      await _end(tester);
    });
  });

  testWidgets('on a phone the header has no search or chip: the search is '
      'under More', (tester) async {
    final h = _Harness();
    _size(tester, const Size(400, 800));
    await tester.pumpWidget(h.app());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agent-search')), findsNothing);
    expect(find.byKey(const ValueKey('agent-status-chip')), findsNothing);
    expect(find.byKey(const ValueKey('agent-details-button')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('agent-header-more')));
    await tester.pumpAndSettle();
    expect(find.text('Search'), findsOneWidget);
    expect(find.text('Wake sleeping agents…'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('Ctrl+T opens the launcher, once, and not with Shift', (
    tester,
  ) async {
    final h = _Harness();
    await _pump(tester, h);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('launcher-field')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('launcher-field')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await _end(tester);
  });

  testWidgets('the agent lists say an agent waits for the usage limit', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    chatNow = () => DateTime(2026, 6, 10, 20);
    addTearDown(() => chatNow = DateTime.now);
    final h = _Harness();
    h.host.holds['blur/media-ui'] = {
      'limit': 'waiting',
      'limit_at': DateTime(2026, 6, 10, 23, 10).millisecondsSinceEpoch,
    };
    await _pump(tester, h);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.textContaining('Waiting for limit · 23:10'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await _end(tester);
  });

  testWidgets('a workspace is an accordion: its name toggles it once picked, '
      'the chevron always does, another one picks and opens, several stay '
      'open, and the state is kept per host', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final h = _Harness();
    await _pumpSheet(tester, h);
    final project = find.byKey(const ValueKey('project-blur-svc-auth'));
    Finder chevron(String id) => find.byKey(ValueKey('chevron-$id'));
    double turns(String id) =>
        tester.widget<AnimatedRotation>(chevron(id)).turns;
    // Nothing kept yet: the picked workspace is open.
    expect(project, findsOneWidget);
    expect(turns('blur'), 0.25);
    // It is the picked one, so its name shuts it.
    await tester.tap(find.byKey(const ValueKey('workspace-blur')));
    await tester.pumpAndSettle();
    expect(project, findsNothing);
    expect(turns('blur'), 0);
    await tester.tap(chevron('blur'));
    await tester.pumpAndSettle();
    expect(project, findsOneWidget);
    // Left and Right shut and open it from the keyboard.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(project, findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(project, findsOneWidget);
    // Kept for a fresh start of this host's window.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('sshbox.agent.rail.open.box'), contains('blur'));
    await tester.tap(chevron('blur'));
    await tester.pumpAndSettle();
    expect(prefs.getStringList('sshbox.agent.rail.open.box'), isEmpty);
    await _end(tester);
  });

  test('agentsLabel keeps the singular', () {
    expect(agentsLabel(0), '0 agents');
    expect(agentsLabel(1), '1 agent');
    expect(agentsLabel(2), '2 agents');
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    agentLayout.reset();
    tabLayout.value = TabLayout.horizontal;
  });

  testWidgets('the sheet lists the workspace and its projects with their '
      'agent and sleeping counts, and a project shows its agent', (
    tester,
  ) async {
    final h = _Harness();
    await _pumpSheet(tester, h);
    expect(find.text('blurface'), findsOneWidget);
    expect(find.text('2 projects · 4 agents'), findsOneWidget);
    expect(find.text('/srv/svc-auth · 1 agent'), findsOneWidget);
    expect(
      find.text('/home/me/dev/media · 3 agents · 1 sleeping'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('project-blur-svc-auth')));
    await tester.pumpAndSettle();
    expect(find.text('VIEW svc-auth/backend'), findsOneWidget);
    await _openSheet(tester);
    await tester.tap(find.byKey(const ValueKey('project-blur-media')));
    await tester.pumpAndSettle();
    expect(find.text('VIEW media/ui'), findsOneWidget);
    await _end(tester);
  });

  for (final windows in [false, true]) {
    testWidgets('a project has its terminal dock; on this Windows machine it '
        'is shells of the window\'s own and says they end with it '
        '($windows)', (tester) async {
      final h = _Harness();
      if (windows) h.session.agentExe = r'C:\L\jeansh\jeansh-agent.exe';
      await _pumpCard(tester, h, tab: 'media-ui');
      expect(find.text('VIEW media/ui'), findsOneWidget);
      expect(find.byType(AgentTerminalDock), findsWidgets);
      expect(
        find.byKey(const ValueKey('terminal-ends-note')),
        windows ? findsWidgets : findsNothing,
      );
      await _end(tester);
    });
  }

  testWidgets('with the workspace itself picked, a new agent asks which '
      'project, the first preselected', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('launcher-field')),
      'docs',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('launcher-chip-project')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    // The first project of the list is the preselected one.
    final start = h.host.commands.lastWhere((c) => c.contains(' start '));
    expect(start, contains("--cwd '/srv/svc-auth'"));
    expect(start, contains("--tab 'svc-auth-agent-1'"));
    await _end(tester);
  });

  testWidgets('New workspace makes a project of the picked folder and its '
      'first agent, main', (tester) async {
    final h = _Harness();
    await _pumpSheet(tester, h);
    await tester.tap(find.byKey(const ValueKey('new-workspace')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'ootd');
    await tester.tap(find.bySemanticsLabel('Choose folder…'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Create'));
    await tester.pumpAndSettle();
    final file = h.host.files['ootd']!;
    final project = (file['projects'] as List).single as Map;
    expect(project['path'], '/picked/folder');
    expect(project['name'], 'folder');
    expect(find.text('VIEW folder/main'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('+ Project adds a project from any folder under its workspace', (
    tester,
  ) async {
    final h = _Harness();
    await _pumpSheet(tester, h);
    await tester.tap(find.byKey(const ValueKey('new-project-blur')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '/opt/elsewhere/api');
    await tester.tap(find.bySemanticsLabel('Add project'));
    await tester.pumpAndSettle();
    await _openSheet(tester);
    expect(find.text('/opt/elsewhere/api · 0 agents'), findsOneWidget);
    expect(h.ws.selectedProjectId, 'api');
    await _end(tester);
  });

  testWidgets('a Windows folder is a path on the host too', (tester) async {
    final h = _Harness();
    await _pumpSheet(tester, h);
    await tester.tap(find.byKey(const ValueKey('new-project-blur')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, r'C:\Users\me\dev\api');
    await tester.tap(find.bySemanticsLabel('Add project'));
    await tester.pumpAndSettle();
    await _openSheet(tester);
    expect(find.text(r'C:\Users\me\dev\api · 0 agents'), findsOneWidget);
    expect(h.ws.selectedProjectId, 'api');
    await _end(tester);
  });

  testWidgets('a rejected folder says so and keeps the dialog', (tester) async {
    final h = _Harness();
    await _pumpSheet(tester, h);
    await tester.tap(find.byKey(const ValueKey('new-project-blur')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'relative/dir');
    await tester.tap(find.bySemanticsLabel('Add project'));
    await tester.pumpAndSettle();
    expect(find.text('The folder is a path on the host.'), findsOneWidget);
    expect(h.host.files['blur']!['projects'], hasLength(2));
    await tester.tap(find.bySemanticsLabel('Cancel'));
    await tester.pumpAndSettle();
    await _end(tester);
  });

  group('the wake hooks (#569)', () {
    Future<void> opens(WidgetTester tester, _Harness h) async {
      SharedPreferences.setMockInitialValues({});
      await _pump(tester, h);
      await tester.pumpAndSettle();
    }

    Future<String?> answer() => AgentWakeHooks.answer('box');

    testWidgets('the first time Agent mode opens on a host it asks, and '
        'Install adds the hooks and is remembered', (tester) async {
      final h = _Harness();
      h.host.hooksInstalled = false;
      await opens(tester, h);
      expect(
        find.textContaining('Add a hook to ~/.claude/settings.json'),
        findsOneWidget,
      );
      expect(
        h.host.commands.where((c) => c.endsWith('hook install')),
        isEmpty,
        reason: 'nothing is written before the answer',
      );
      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();
      expect(h.host.hooksInstalled, isTrue);
      expect(await answer(), 'installed');
      // Opened again: not asked again.
      await _end(tester);
      final again = _Harness();
      again.host.hooksInstalled = false;
      await _pump(tester, again);
      expect(find.textContaining('Add a hook'), findsNothing);
      expect(again.host.hooksInstalled, isFalse);
      await _end(tester);
    });

    testWidgets('Not now writes nothing and is not asked again', (
      tester,
    ) async {
      final h = _Harness();
      h.host.hooksInstalled = false;
      await opens(tester, h);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(h.host.hooksInstalled, isFalse);
      expect(
        h.host.commands.where((c) => c.contains(' hook install')),
        isEmpty,
      );
      expect(await answer(), 'declined');
      await _end(tester);
    });

    testWidgets('a host whose jeansh-agent has no hooks, or that has them '
        'already, is not asked', (tester) async {
      final none = _Harness(); // hooksInstalled stays null: unknown command
      await opens(tester, none);
      expect(find.textContaining('Add a hook'), findsNothing);
      expect(await answer(), isNull);
      await _end(tester);
      final have = _Harness();
      have.host.hooksInstalled = true;
      await opens(tester, have);
      expect(find.textContaining('Add a hook'), findsNothing);
      expect(await answer(), 'installed');
      await _end(tester);
    });

    testWidgets('the alarm installs after Not now, and removes later', (
      tester,
    ) async {
      final h = _Harness();
      h.host.hooksInstalled = false;
      final focus = await _pumpCard(tester, h);
      Future<void> alarm() =>
          _ask(tester, focus, null, null, action: AgentMenuAction.wakeHooks);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      await alarm();
      expect(find.textContaining('Add a hook'), findsOneWidget);
      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();
      expect(h.host.hooksInstalled, isTrue);
      expect(await answer(), 'installed');
      await alarm();
      expect(find.textContaining('Remove it?'), findsOneWidget);
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(h.host.hooksInstalled, isFalse);
      expect(await answer(), 'declined');
      await _end(tester);
    });

    testWidgets('the page lends its connection to Settings while it is open', (
      tester,
    ) async {
      int lent() => AgentWakeHooks.linked.where((h) => h.id == 'box').length;
      final before = lent();
      await opens(tester, _Harness());
      expect(lent(), before + 1);
      await _end(tester);
      expect(lent(), before);
    });

    testWidgets('a settings.json that is not JSON is said, not forced', (
      tester,
    ) async {
      final h = _Harness();
      h.host.hooksInstalled = false;
      h.host.hookInstallError =
          'hook install: settings.json is not valid JSON: it was not touched';
      await opens(tester, h);
      await tester.tap(find.text('Install'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('not valid JSON'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 10));
      expect(h.host.hooksInstalled, isFalse);
      expect(await answer(), isNull, reason: 'asked again next time');
      await _end(tester);
    });
  });

  testWidgets('a phone has no tabs row whatever the choice: Workspaces is a '
      'sheet', (tester) async {
    tabLayout.value = TabLayout.vertical;
    addTearDown(() => tabLayout.value = TabLayout.horizontal);
    final h = _Harness();
    _size(tester, const Size(400, 800));
    await tester.pumpWidget(h.app());
    await tester.pumpAndSettle();
    expect(find.text('AGENTS'), findsNothing);
    expect(find.text('WORKSPACES · on the server'), findsNothing);
    expect(find.byKey(const ValueKey('agent-new')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('agent-header-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Workspaces'));
    await tester.pumpAndSettle();
    expect(find.text('WORKSPACES · on the server'), findsOneWidget);
    // A switcher: picking a project shuts it.
    expect(
      find.byKey(const ValueKey('project-blur-media')).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('project-blur-media')));
    await tester.pumpAndSettle();
    expect(find.text('WORKSPACES · on the server'), findsNothing);
    await _end(tester);
  });

  testWidgets('a phone’s tab bar is under the agent, and gone while the '
      'keyboard is up', (tester) async {
    final h = _Harness();
    _size(tester, const Size(400, 800));
    final pills = <String>[];
    await tester.pumpWidget(
      h.app(
        phoneBar: (pill) {
          pills.add(pill.title);
          return const Material(
            key: ValueKey('phone-bar'),
            child: SizedBox(height: 50, width: double.infinity),
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('phone-bar')), findsOneWidget);
    expect(pills.last, 'backend');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('phone-bar')), findsNothing);
    await _end(tester);
  });

  testWidgets('a write that lost the race reloads and says so', (tester) async {
    final h = _Harness();
    final focus = await _pumpCard(tester, h);
    h.host.beforePut = () => h.host.otherDeviceWrites('blur', (d) {
      (d['projects'] as List).removeLast();
    });
    await _ask(
      tester,
      focus,
      null,
      null,
      action: AgentMenuAction.renameWorkspace,
    );
    await tester.enterText(find.byType(TextField).last, 'Store');
    await tester.tap(find.text('Save'));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.textContaining('changed from another device'), findsOneWidget);
    // The other device's version is what is held; ours was not written.
    expect(h.ws.selected!.projects.map((p) => p.id), ['svc-auth']);
    expect(h.ws.selected!.name, 'blurface');
    expect(h.host.files['blur']!['name'], 'blurface');
    await tester.pump(const Duration(seconds: 10));
    await _end(tester);
  });

  testWidgets('a dropped connection says so and Reconnect asks to connect '
      'again; with nothing to reconnect with there is no bar', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    expect(find.byKey(const ValueKey('agent-reconnect-bar')), findsNothing);
    await _end(tester);

    var presses = 0;
    h.reconnect = () async {
      presses++;
      return true;
    };
    await tester.pumpWidget(h.app());
    await tester.pumpAndSettle();
    // The harness's session is not connected: that is the dropped case.
    expect(find.byKey(const ValueKey('agent-reconnect-bar')), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Reconnect'));
    await tester.pumpAndSettle();
    expect(presses, 1);
    await _end(tester);
  });

  group('Ctrl+K', () {
    Future<void> palette(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    testWidgets('opens the palette on recent agents, newest first, and a row '
        'selects its workspace, project and tab', (tester) async {
      final h = _Harness();
      final focus = await _pumpCard(tester, h, tab: 'media-ui');
      await _ask(tester, focus, 'media', 'media-tests');
      await _ask(tester, focus, 'svc-auth', 'svc-auth-backend');
      await palette(tester);
      expect(find.byKey(const ValueKey('palette-field')), findsOneWidget);
      expect(find.text('RECENT'), findsOneWidget);
      // Newest first: svc-auth's agent, then the tests agent.
      final first = tester.getTopLeft(
        find.text('blurface › svc-auth › backend'),
      );
      final second = tester.getTopLeft(find.text('blurface › media › tests'));
      expect(first.dy, lessThan(second.dy));
      expect(h.searches, isEmpty);
      await tester.tap(find.text('blurface › media › tests'));
      await tester.pumpAndSettle();
      expect(h.ws.selectedProjectId, 'media');
      expect(h.ws.selectedTabId, 'media-tests');
      expect(find.text('VIEW media/tests'), findsOneWidget);
      await _end(tester);
    });

    testWidgets(
      'the palette offers Import Claude sessions… once "import" is typed, '
      'and it opens the launcher on the sessions (#538)',
      (tester) async {
        final h = _Harness();
        h.host.importGroups = [
          {
            'cwd': '/srv/x',
            'sessions': [
              {
                'id': '',
                'sessionId': 'dddddddd-0000-4000-8000-000000000004',
                'name': 'old work',
                'startedAt': 1700000000000,
                'state': 'done',
                'live': false,
                'busy': false,
              },
            ],
          },
        ];
        await _pump(tester, h);
        await palette(tester);
        // Nothing typed: the agents only, so Enter still opens the first.
        expect(find.byKey(const ValueKey('palette-import')), findsNothing);
        await tester.enterText(
          find.byKey(const ValueKey('palette-field')),
          'import',
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byKey(const ValueKey('palette-import')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('palette-import')));
        await tester.pumpAndSettle();
        expect(find.text('old work'), findsOneWidget);
        expect(find.text('Import & resume'), findsOneWidget);
        await _end(tester);
      },
    );

    testWidgets('the sheet has an Import Claude sessions… button that opens '
        'the launcher on the sessions (#538)', (tester) async {
      final h = _Harness();
      await _pumpSheet(tester, h);
      await tester.tap(find.byKey(const ValueKey('import-sessions')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('launcher-field')), findsOneWidget);
      // No sessions, but the way to the several-at-once import stays.
      await tester.tap(find.byKey(const ValueKey('launcher-import-several')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('import-next')), findsOneWidget);
      await _end(tester);
    });

    testWidgets('a hit opens a sleeping agent without waking it, and tells '
        'the tab which message to go to', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await palette(tester);
      await tester.enterText(
        find.byKey(const ValueKey('palette-field')),
        'export',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 50));
      expect(h.searches.single, contains("-- 'export'"));
      await tester.tap(find.byKey(const ValueKey('palette-row-0')));
      await tester.pumpAndSettle();
      expect(h.ws.selectedProjectId, 'media');
      expect(h.ws.selectedTabId, 'media-ui');
      expect(h.reveals, ['u-77']);
      // Still asleep on the host, and nothing was sent to it.
      expect(h.host.states['blur/media-ui'], 'sleeping');
      expect(h.chats['blur/media-ui']!.sleep, isNull);
      await _end(tester);
    });

    testWidgets('a hit in an agent that is not running does not start it; '
        'Start does', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      bool started() => h.host.commands.any(
        (c) => c.contains(' start ') && c.contains("--tab 'media-old'"),
      );
      await palette(tester);
      await tester.enterText(
        find.byKey(const ValueKey('palette-field')),
        'export',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const ValueKey('palette-row-1')));
      await tester.pumpAndSettle();
      expect(h.ws.selectedTabId, 'media-old');
      expect(find.text('VIEW media/old (not running)'), findsOneWidget);
      expect(started(), isFalse);
      expect(h.chats.containsKey('blur/media-old'), isFalse);
      // Reading it from the transcript is what is left; Start resumes it.
      h.ws.selectTab('media-old');
      await tester.pumpAndSettle();
      expect(started(), isFalse);
      final state = tester.state(find.byType(AgentWorkspaceView));
      (state as dynamic).startDormantForTest('blur', 'media-old');
      await tester.pumpAndSettle();
      expect(started(), isTrue);
      final start = h.host.commands.lastWhere(
        (c) => c.contains(' start ') && c.contains("--tab 'media-old'"),
      );
      expect(start, contains("--resume 'sd'"));
      await _end(tester);
    });

    testWidgets('with a sub-agent showing, picking another stopped agent from '
        'search starts nothing and does not leave the other agent\'s sub-tab', (
      tester,
    ) async {
      final h = _Harness();
      final sessions = SessionManager();
      final sub = sessions.openAgent(
        _host,
        workspaceId: 'blur',
        agentTabId: 'media-tests',
        title: 'tests',
        chain: ['s1'],
      );
      final focus = ValueNotifier<AgentFocus?>(
        AgentFocus(workspace: 'blur', project: 'media', tab: 'media-tests'),
      );
      addTearDown(focus.dispose);
      final leftSub = <String>[];
      SharedPreferences.setMockInitialValues({});
      agentLayout.reset();
      _size(tester, const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(TermulPalette.paper),
          home: AgentWorkspaceView(
            focus: focus,
            session: h.session,
            workspaces: h.ws,
            onClose: () {},
            recent: h.recent,
            pollEvery: const Duration(days: 1),
            subTabs: (open: [sub], shown: sub),
            onOpenSubTab: (ws, tab, chain, title) {
              leftSub.add('$ws/$tab');
              // Mirror AgentCard._follow() waking when a different tab becomes
              // active via onOpenSubTab before _shown matches it.
              if (ws != sub.workspaceId || tab != sub.agentTabId) {
                focus.value = AgentFocus(workspace: ws, tab: tab, wake: true);
              }
            },
            chatFor: (wsId, tab, sid) => h.chats['$wsId/${tab.id}'] = AgentChat(
              open: (_) => Completer<Never>().future,
              ws: wsId,
              tab: tab.id,
              device: 'test',
              sessionId: sid,
              reconnectDelay: const Duration(days: 1),
            ),
            tabView: (context, t) => Text(
              'VIEW ${t.project.name}/${t.tab.name}'
              '${t.dormant ? ' (not running)' : ''}',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final before = h.host.commands.length;
      final state = tester.state(find.byType(AgentWorkspaceView));
      (state as dynamic).openAgent('blur', 'media-old', 'u-88');
      await tester.pumpAndSettle();
      expect(leftSub, isEmpty);
      expect(
        h.host.commands.skip(before).where((c) => c.contains(' start ')),
        isEmpty,
      );
      expect(h.ws.selectedTabId, 'media-old');
      expect(h.chats.containsKey('blur/media-old'), isFalse);
      await _end(tester);
    });

    testWidgets('works when nothing inside the window holds the focus, as when '
        'the agent in front stops and its composer goes', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      // The focused widget goes: the focus falls to the route's own scope.
      FocusManager.instance.primaryFocus?.unfocus(
        disposition: UnfocusDisposition.scope,
      );
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, isA<FocusScopeNode>());
      await palette(tester);
      expect(find.byKey(const ValueKey('palette-field')), findsOneWidget);
      await _end(tester);
    });

    testWidgets('is one palette at a time, and none over a dialog', (
      tester,
    ) async {
      final h = _Harness();
      final focus = await _pumpCard(tester, h);
      await palette(tester);
      await palette(tester);
      expect(find.byKey(const ValueKey('palette-field')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('palette-field')), findsNothing);

      await _ask(
        tester,
        focus,
        null,
        null,
        action: AgentMenuAction.renameWorkspace,
      );
      await palette(tester);
      expect(find.byKey(const ValueKey('palette-field')), findsNothing);
      expect(find.text('Rename workspace'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('Ctrl+P is the app\'s picker, not this view\'s', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('palette-field')), findsNothing);
      await _end(tester);
    });

    testWidgets(
      'is left to a focused terminal on Linux, as a shell\'s own key',
      (tester) async {
        final typed = <String>[];
        final output = StreamController<Uint8List>();
        addTearDown(output.close);
        final h = _Harness()
          ..view = (context, t) => AgentTerminalView(
            name: 'ade_blur_media_1',
            folder: '/srv/media',
            open: (command, cols, rows) async => (
              output: output.stream,
              write: (Uint8List data) => typed.add(utf8.decode(data)),
              close: () {},
            ),
          );
        await _pumpCard(tester, h);
        await tester.tap(find.byType(TerminalView));
        await tester.pumpAndSettle();
        typed.clear();
        await palette(tester);
        expect(find.byKey(const ValueKey('palette-field')), findsNothing);
        expect(typed, ['\x0b']);
        await _end(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('Shift or Alt with it is not the chord', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('palette-field')), findsNothing);
      await _end(tester);
    });

    testWidgets('Escape closes it with nothing chosen and no search runs', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      final before = h.ws.selectedTabId;
      await palette(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('palette-field')), findsNothing);
      expect(h.searches, isEmpty);
      expect(h.ws.selectedTabId, before);
      await _end(tester);
    });

    testWidgets('a phone’s Search finds every agent’s hits, the one on show '
        'first, each group under its heading', (tester) async {
      final h = _Harness();
      _size(tester, const Size(400, 800));
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      // The helper sends this one's hit after the other's.
      h.ws
        ..selectProject('blur', 'media')
        ..selectTab('media-old');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('agent-header-more')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Search'));
      await tester.pumpAndSettle();
      // A screen of its own, with what was opened lately before typing.
      expect(find.byType(Dialog), findsNothing);
      expect(tester.getSize(find.byType(AgentPalette)), const Size(400, 800));
      expect(find.text('RECENT'), findsOneWidget);
      // ‹ goes back to the agent.
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(AgentPalette), findsNothing);
      expect(find.byKey(const ValueKey('agent-header')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('agent-header-more')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Search'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('palette-field')),
        'export',
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(h.searches.single, contains('search --limit 1000 -- '));
      double top(String text) =>
          tester.getTopLeft(find.textContaining(text, findRichText: true)).dy;
      final order = [
        top('THIS AGENT'),
        top('old export question'),
        top('OTHER AGENTS'),
        top('the export plan'),
      ];
      expect(order, [...order]..sort());
      // Each hit is headed by its agent's name.
      for (final (name, line) in [
        ('old', 'old export question'),
        ('ui', 'the export plan'),
      ]) {
        final title = find.descendant(
          of: find.byType(AgentPalette),
          matching: find.text(name),
        );
        expect(tester.getTopLeft(title).dy, lessThan(top(line)));
      }
      // The other agent's hit opens that agent at that message.
      await tester.tap(
        find.textContaining('the export plan', findRichText: true),
      );
      await tester.pumpAndSettle();
      expect(h.ws.selectedTabId, 'media-ui');
      expect(h.reveals, contains('u-77'));
      await _end(tester);
    });

    testWidgets('the tab is handed the host\'s terminal, for its card about '
        'a missing Claude Code', (tester) async {
      var ssh = 0;
      AgentTabContext? seen;
      final h = _Harness()
        ..view = (_, t) {
          seen = t;
          return const SizedBox();
        };
      h.host.states['blur/media-ui'] = 'running';
      await tester.pumpWidget(h.app(onOpenTerminal: () => ssh++));
      await tester.pumpAndSettle();
      h.ws
        ..selectProject('blur', 'media')
        ..selectTab('media-ui');
      await tester.pumpAndSettle();
      seen!.onOpenTerminal!();
      expect(ssh, 1);
      await _end(tester);
    });

    testWidgets('a phone’s ⋯ is a sheet headed by the agent, its items in '
        'order, Reload only for an old helper and Remove asking first', (
      tester,
    ) async {
      var ssh = 0;
      final h = _Harness();
      h.host.states['blur/media-ui'] = 'running';
      _size(tester, const Size(400, 900));
      await tester.pumpWidget(h.app(onOpenTerminal: () => ssh++));
      await tester.pumpAndSettle();
      h.ws
        ..selectProject('blur', 'media')
        ..selectTab('media-ui');
      await tester.pumpAndSettle();
      final more = find.byKey(const ValueKey('agent-header-more'));
      Finder item(String label) => find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text(label),
      );
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(item('ui'), findsOneWidget);
      final labels = [
        'Workspaces',
        'New agent',
        'Search',
        'Show the terminal',
        'SSH terminal',
        'Wake sleeping agents…',
        'Sleep when idle…',
        'Restart agent',
        'Rename…',
        'Reset to automatic name',
        'Close agent',
      ];
      final tops = [for (final l in labels) tester.getTopLeft(item(l)).dy];
      expect(tops, [...tops]..sort());
      expect(item('Reload agent…'), findsNothing);
      await tester.tap(item('SSH terminal'));
      await tester.pumpAndSettle();
      expect(ssh, 1);

      await tester.tap(more);
      await tester.pumpAndSettle();
      h.host.holds['blur/media-ui'] = {'jobs': 1};
      await tester.tap(item('Close agent'));
      await tester.pumpAndSettle();
      expect(find.text('Close ui?'), findsOneWidget);
      expect(find.textContaining('has 1 job running.'), findsOneWidget);
      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(h.ws.selectedTabId, 'media-ui');
      await _end(tester);

      final old = _Harness();
      old.host.states['blur/media-ui'] = 'running';
      old.host.oldRelays.add('blur/media-ui');
      await tester.pumpWidget(old.app());
      await tester.pumpAndSettle();
      old.ws
        ..selectProject('blur', 'media')
        ..selectTab('media-ui');
      await tester.pumpAndSettle();
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(item('Reload agent…')).dy,
        greaterThan(tester.getTopLeft(item('Reset to automatic name')).dy),
      );
      await tester.tap(item('Reload agent…'));
      await tester.pumpAndSettle();
      expect(find.text('Reload ui?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await _end(tester);
    });
  });

  group('a new agent', () {
    Future<void> add(WidgetTester tester, String name) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('launcher-field')),
        name,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      // The composer, and Enter sends.
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    }

    testWidgets('is started and attached once, though the add and the '
        'selection both ask for it', (tester) async {
      final h = _Harness();
      h.host.startDelay = const Duration(milliseconds: 30);
      await _pumpCard(tester, h, tab: 'media-ui');
      await add(tester, 'second');
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      final starts = h.host.commands.where(
        (c) => c.contains(' start ') && c.contains("--tab 'media-agent-1'"),
      );
      expect(starts, hasLength(1));
      expect(
        h.chats.keys.where((k) => k.endsWith('media-agent-1')),
        hasLength(1),
      );
      expect(find.text('VIEW media/Agent 1'), findsOneWidget);
      // The agent's session was saved once.
      expect(h.host.files['blur'].toString(), contains('sess-'));
      await _end(tester);
    });

    /// Makes the agent `media-agent-1` with a first message typed, and gives
    /// back what it was written.
    Future<List<String>> typed(WidgetTester tester) async {
      final h = _Harness();
      final sent = _record(h, 'media-agent-1');
      await _pumpCard(tester, h, tab: 'media-ui');
      await add(tester, 'second');
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      await _end(tester);
      return sent;
    }

    testWidgets('a new agent is sent the default effort before its first '
        'message', (tester) async {
      await agentDefaults.setEffort('high');
      addTearDown(() => agentDefaults.setEffort(null));
      expect(await typed(tester), ['effort high', 'message']);
    });

    testWidgets('Default sends nothing', (tester) async {
      expect(agentDefaults.effort.value, isNull);
      expect(await typed(tester), ['message']);
    });

    testWidgets('an agent that was there before keeps its own effort', (
      tester,
    ) async {
      await agentDefaults.setEffort('high');
      addTearDown(() => agentDefaults.setEffort(null));
      final h = _Harness();
      final sent = _record(h, 'media-ui');
      await _pumpCard(tester, h, tab: 'media-ui');
      expect(h.chats['blur/media-ui']!.caughtUp, isTrue);
      expect(sent, isEmpty);
      await _end(tester);
    });

    testWidgets('a start the host refuses is said in a toast, not thrown', (
      tester,
    ) async {
      final h = _Harness();
      final focus = await _pumpCard(tester, h, tab: 'media-ui');
      h.host.failNextStart = 'start: no such folder';
      // What the app's launcher hands the card for a new agent.
      focus.value = AgentFocus(
        workspace: 'blur',
        project: 'media',
        launch: LaunchNew(
          projectId: 'media',
          text: 'broken',
          model: agentDefaults.value.model,
          permission: 'default',
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
      expect(find.textContaining('no such folder'), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
      await _end(tester);
    });
  });

  group('an agent the host would not start', () {
    const notAFolder = 'start: --cwd "/home/me/dev/media" is not a folder';

    /// The tab's context drawn as its words and the two ways out.
    Widget error(BuildContext context, AgentTabContext t) => Column(
      children: [
        Text('ERR ${t.startError}'),
        TextButton(onPressed: t.onRetry, child: const Text('RETRY')),
        TextButton(
          onPressed: t.onChangeFolder,
          child: const Text('CHANGE FOLDER'),
        ),
      ],
    );

    _Harness refusing() =>
        _Harness()
          ..view = (context, t) => t.chat == null && t.startError != null
              ? error(context, t)
              : Text('VIEW ${t.project.name}/${t.tab.name}');

    Future<_Harness> failing(WidgetTester tester) async {
      final h = refusing();
      final focus = await _pumpCard(tester, h, tab: 'media-ui');
      // The first agent's own start is over: the next one is refused.
      h.host.failNextStart = notAFolder;
      await _ask(tester, focus, 'media', 'media-tests');
      return h;
    }

    testWidgets('leaves "Starting" for the reason, and Retry starts it', (
      tester,
    ) async {
      final h = await failing(tester);
      expect(find.text('ERR $notAFolder'), findsOneWidget);
      expect(h.chats.containsKey('blur/media-tests'), isFalse);
      await tester.tap(find.text('RETRY'));
      await tester.pumpAndSettle();
      expect(find.textContaining('ERR '), findsNothing);
      expect(find.text('VIEW media/tests'), findsOneWidget);
      expect(h.chats.containsKey('blur/media-tests'), isTrue);
      await _end(tester);
    });

    testWidgets('Change project folder points the project elsewhere for '
        'every device, and the agent starts there', (tester) async {
      final h = await failing(tester);
      await tester.tap(find.text('CHANGE FOLDER'));
      await tester.pumpAndSettle();
      // The harness's picker gives /picked/folder.
      final project = ((h.host.files['blur']!['projects'] as List)[1] as Map);
      expect(project['path'], '/picked/folder');
      final start = h.host.commands.lastWhere((c) => c.contains(' start '));
      expect(start, contains("--cwd '/picked/folder'"));
      expect(find.textContaining('ERR '), findsNothing);
      expect(h.chats.containsKey('blur/media-tests'), isTrue);
      await _end(tester);
    });

    testWidgets('a folder the host said is not one is marked in the '
        'sheet, where the project can change it', (tester) async {
      // No file browser, so no probe of the folders: only the refusal marks.
      final h = refusing();
      final focus = ValueNotifier<AgentFocus?>(
        AgentFocus(workspace: 'blur', project: 'media', tab: 'media-ui'),
      );
      addTearDown(focus.dispose);
      _size(tester, const Size(400, 800));
      await tester.pumpWidget(h.app(focus: focus));
      await tester.pumpAndSettle();
      h.host.failNextStart = notAFolder;
      await _ask(tester, focus, 'media', 'media-tests');
      await _openSheet(tester);
      expect(
        find.byKey(const ValueKey('project-missing-media')),
        findsOneWidget,
      );
      expect(find.text('⚠ media'), findsOneWidget);
      // Not the project that started fine.
      expect(
        find.byKey(const ValueKey('project-missing-svc-auth')),
        findsNothing,
      );
      await _end(tester);
    });
  });

  group("what the sidebar's menus ask", () {
    /// Asks the window for [action] and returns how often it said it was
    /// done.
    Future<List<int>> ask(
      WidgetTester tester,
      _Harness h,
      AgentMenuAction action, {
      String workspace = 'blur',
      String? project,
      String? tab,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final focus = ValueNotifier<AgentFocus?>(null);
      addTearDown(focus.dispose);
      _size(tester, const Size(1280, 800));
      await tester.pumpWidget(h.app(focus: focus));
      await tester.pumpAndSettle();
      final done = <int>[];
      focus.value = AgentFocus(
        workspace: workspace,
        project: project,
        tab: tab,
        action: action,
        done: () => done.add(1),
      );
      await tester.pumpAndSettle();
      return done;
    }

    /// The starts of the agent the question is about. The window starts the
    /// one it opens on by itself, another.
    List<String> starts(_Harness h) => [
      for (final c in h.host.commands)
        if (c.contains(' start ') && c.contains('media-tests')) c,
    ];

    Future<void> confirm(
      WidgetTester tester,
      List<int> done,
      String button,
    ) async {
      expect(done, isEmpty, reason: 'still asking');
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      expect(done, [1]);
      await _end(tester);
    }

    testWidgets('rename, then done', (tester) async {
      final h = _Harness();
      final done = await ask(tester, h, AgentMenuAction.renameWorkspace);
      await tester.enterText(find.byType(TextField).last, 'Store');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(h.host.files['blur']!['name'], 'Store');
      expect(done, [1]);
      await _end(tester);
    });

    testWidgets('delete asks first', (tester) async {
      final h = _Harness();
      final done = await ask(tester, h, AgentMenuAction.deleteWorkspace);
      expect(find.text('Delete blurface?'), findsOneWidget);
      await confirm(tester, done, 'Keep it');
      expect(h.host.files, contains('blur'));
    });

    testWidgets('database access, and nothing without databases', (
      tester,
    ) async {
      final h = _Harness();
      final commands = <String>[];
      h.databases = AdeDatabases(
        host: _host,
        open: (_) async => throw StateError('no bridge here'),
        cli: AgentCli((command) async {
          commands.add(command);
          return '{"path":"p","workspace":[],"agents":{}}';
        }),
        secrets: InMemorySecretStore(),
        label: 'test',
        connected: () => false,
        dial: (_) async => throw StateError('no database here'),
        confirm: (_, _) async => false,
      );
      await ask(tester, h, AgentMenuAction.databaseAccess);
      expect(find.text('Database access · blurface'), findsOneWidget);
      expect(commands.single, endsWith(" db grants --ws 'blur'"));
      await _end(tester);
      await tester.pumpAndSettle();

      final none = _Harness();
      final done = await ask(tester, none, AgentMenuAction.databaseAccess);
      expect(find.textContaining('Database access'), findsNothing);
      expect(done, [1]);
      await _end(tester);
    });

    testWidgets('import opens the sessions, the alarm the wake hooks', (
      tester,
    ) async {
      final h = _Harness();
      await ask(tester, h, AgentMenuAction.importSessions);
      expect(
        h.host.commands.where((c) => c.endsWith(' import list')),
        isNotEmpty,
      );
      await _end(tester);
      await tester.pumpAndSettle();

      final hooks = _Harness()..host.hooksInstalled = true;
      await AgentWakeHooks.remember(_host.id, 'installed');
      final done = await ask(tester, hooks, AgentMenuAction.wakeHooks);
      expect(find.textContaining('Remove it?'), findsOneWidget);
      await confirm(tester, done, 'Keep it');
      expect(hooks.host.hooksInstalled, isTrue);
    });

    testWidgets('change folder and remove project are of the project named', (
      tester,
    ) async {
      final h = _Harness();
      final done = await ask(
        tester,
        h,
        AgentMenuAction.changeFolder,
        project: 'svc-auth',
      );
      expect(done, [1]);
      final projects = h.host.files['blur']!['projects'] as List;
      expect((projects[0] as Map)['path'], '/picked/folder');
      expect((projects[1] as Map)['path'], '/home/me/dev/media');
      await _end(tester);
      await tester.pumpAndSettle();

      final other = _Harness();
      final asked = await ask(
        tester,
        other,
        AgentMenuAction.removeProject,
        project: 'media',
      );
      expect(find.text('Remove media?'), findsOneWidget);
      await confirm(tester, asked, 'Remove');
      expect(
        [
          for (final p in other.host.files['blur']!['projects'] as List)
            (p as Map)['id'],
        ],
        ['svc-auth'],
      );
    });

    testWidgets("an agent's rename, reset, idle time, reload and removal, "
        'none of which starts a stopped agent', (tester) async {
      String name(_Harness h) =>
          ((((h.host.files['blur']!['projects'] as List)[1] as Map)['tabs']
                      as List)[1]
                  as Map)['name']
              as String;

      var h = _Harness();
      var done = await ask(
        tester,
        h,
        AgentMenuAction.renameAgent,
        project: 'media',
        tab: 'media-tests',
      );
      await tester.enterText(find.byType(TextField).last, 'checks');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(name(h), 'checks');
      expect(done, [1]);
      expect(starts(h), isEmpty);
      await _end(tester);
      await tester.pumpAndSettle();

      h = _Harness();
      done = await ask(
        tester,
        h,
        AgentMenuAction.resetAgentName,
        project: 'media',
        tab: 'media-tests',
      );
      expect(done, [1]);
      expect(name(h), isNot('tests'));
      expect(starts(h), isEmpty);
      await _end(tester);
      await tester.pumpAndSettle();

      h = _Harness();
      done = await ask(
        tester,
        h,
        AgentMenuAction.sleepWhenIdle,
        project: 'media',
        tab: 'media-tests',
      );
      expect(find.text('Same as the host'), findsOneWidget);
      await confirm(tester, done, 'Cancel');
      expect(starts(h), isEmpty);
      await tester.pumpAndSettle();

      h = _Harness()..host.states['blur/media-tests'] = 'sleeping';
      h.host.oldRelays.add('blur/media-tests');
      done = await ask(
        tester,
        h,
        AgentMenuAction.reloadAgent,
        project: 'media',
        tab: 'media-tests',
      );
      expect(find.textContaining('These stop.'), findsOneWidget);
      expect(starts(h), isEmpty);
      await _end(tester);
      await tester.pumpAndSettle();
    });

    testWidgets("asked about another workspace's first agent, the window "
        'goes there and does not start it', (tester) async {
      final h = _Harness();
      h.host.files['zeta'] = {
        ..._ws(),
        'id': 'zeta',
        'name': 'zeta',
        'projects': [
          {
            'id': 'z',
            'name': 'z',
            'path': '/srv/z',
            'tabs': [
              {'id': 'z-one', 'name': 'one', 'session': 'sz'},
            ],
          },
        ],
      };
      final done = await ask(
        tester,
        h,
        AgentMenuAction.renameAgent,
        workspace: 'zeta',
        project: 'z',
        tab: 'z-one',
      );
      expect(h.ws.selectedId, 'zeta');
      await confirm(tester, done, 'Cancel');
      expect(
        h.host.commands.where((c) => c.contains(' start ')),
        everyElement(isNot(contains('z-one'))),
      );
    });

    testWidgets('one that is gone is said, and nothing is done', (
      tester,
    ) async {
      final h = _Harness();
      final focus = ValueNotifier<AgentFocus?>(null);
      addTearDown(focus.dispose);
      SharedPreferences.setMockInitialValues({});
      _size(tester, const Size(1280, 800));
      await tester.pumpWidget(h.app(focus: focus));
      await tester.pumpAndSettle();
      final done = <int>[];
      focus.value = AgentFocus(
        workspace: 'blur',
        project: 'media',
        tab: 'nobody',
        action: AgentMenuAction.renameAgent,
        done: () => done.add(1),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('That is gone.'), findsOneWidget);
      expect(find.textContaining('Rename'), findsNothing);
      expect(done, isEmpty);
      await tester.pumpAndSettle(const Duration(seconds: 10));
      await _end(tester);
    });

    testWidgets('a workspace with no project is shown whole', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final h = _Harness();
      final focus = ValueNotifier<AgentFocus?>(null);
      addTearDown(focus.dispose);
      _size(tester, const Size(1280, 800));
      await tester.pumpWidget(h.app(focus: focus));
      await tester.pumpAndSettle();
      h.ws.selectProject('blur', 'svc-auth');
      await tester.pumpAndSettle();
      expect(h.ws.selectedProjectId, 'svc-auth');
      focus.value = AgentFocus(workspace: 'blur');
      await tester.pumpAndSettle();
      expect(h.ws.selectedProjectId, isNull);
      await _end(tester);
    });
  });

  group('closing an agent from its window', () {
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    /// Whether [chat] was let go of.
    Matcher dropped() => throwsFlutterError;

    /// The offer of an Undo, waited out.
    Future<void> end(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 7));
      await settle(tester);
      await _end(tester);
    }

    testWidgets('a phone shows the next agent, and drops the closed one’s '
        'chat', (tester) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'running';
      h.host.holds['blur/media-tests'] = {'turn': false};
      await _pumpPhone(tester, h);
      final chat = h.chats['blur/media-tests']!;
      await _menu(tester, 'Close agent');
      // The next in the list, not the first.
      expect(h.ws.selectedTabId, 'media-old');
      expect(find.text('VIEW media/old'), findsOneWidget);
      expect(() => chat.addListener(() {}), dropped());
      await end(tester);
    });

    testWidgets('closed from the sidebar: this window forgets it, drops its '
        'chat and starts nothing', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      final chat = h.chats['blur/media-tests']!;
      int starts() =>
          h.host.commands.where((c) => c.contains(' start ')).length;
      final started = starts();
      Iterable<String> listed() =>
          h.ws.workspaces.single.allTabs.map((t) => t.id);

      // Another host's agent of the same id is not this window's.
      closedAgent.value = ClosedAgent('other', 'blur', 'media-tests');
      await settle(tester);
      expect(listed(), contains('media-tests'));

      closedAgent.value = ClosedAgent(_host.id, 'blur', 'media-tests');
      await settle(tester);
      expect(listed(), isNot(contains('media-tests')));
      expect(() => chat.addListener(() {}), dropped());
      expect(starts(), started);
      await end(tester);
    });

    testWidgets('a message not sent is asked about, and Undo gives its words '
        'back', (tester) async {
      final h = _Harness()..view = (_, t) => AgentTabView(tabContext: t);
      // Nothing to lose on the host.
      h.host.states['blur/media-tests'] = 'sleeping';
      await _pumpPhone(tester, h);
      await settle(tester);
      await tester.enterText(find.byType(EditableText), 'half a thought');
      await tester.pump();

      Future<void> close() async {
        await tester.tap(find.byKey(const ValueKey('agent-header-more')));
        await settle(tester);
        await tester.tap(find.text('Close agent'));
        await settle(tester);
      }

      await close();
      expect(
        find.text(
          'It has a message you have not sent. Closing stops it. Its '
          'conversation is kept.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Keep it'));
      await settle(tester);
      expect(h.ws.selectedTabId, 'media-tests');

      await close();
      await tester.tap(find.text('Close'));
      await settle(tester);
      expect(h.ws.selectedTabId, 'media-old');
      await tester.tap(find.text('Undo'));
      await settle(tester);
      h.ws.selectTab('media-tests');
      await settle(tester);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        'half a thought',
      );
      await end(tester);
    });
  });

  group('a tab of a window', () {
    final conversation = find.textContaining('VIEW ');

    void expectNoWindowParts(WidgetTester tester) {
      expect(find.byKey(const ValueKey('agent-header')), findsNothing);
      expect(find.byKey(const ValueKey('workspace-blur')), findsNothing);
      expect(_tab('media-ui'), findsNothing);
      expect(_tab('media-tests'), findsNothing);
      expect(tester.widget<Scaffold>(find.byType(Scaffold)).drawer, isNull);
    }

    testWidgets('card chrome draws no rail, header or strip', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h);
      expectNoWindowParts(tester);
      expect(find.text('VIEW media/tests'), findsOneWidget);
      expect(find.byType(AgentTerminalDock), findsOneWidget);
      await _end(tester);
    });

    testWidgets('nor in a narrow desktop window, and a phone keeps its own '
        'screen', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        await _pumpCard(tester, _Harness(), size: const Size(500, 800));
        expectNoWindowParts(tester);
        expect(find.text('VIEW media/tests'), findsOneWidget);
        await _end(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
      await tester.pumpAndSettle();
      await _pumpCard(tester, _Harness(), size: const Size(390, 800));
      expect(
        find.byKey(const ValueKey('agent-details-button')),
        findsOneWidget,
      );
      await _end(tester);
    });

    testWidgets('card chrome shows the focused agent', (tester) async {
      final h = _Harness();
      final focus = await _pumpCard(tester, h);
      expect(find.text('VIEW media/tests'), findsOneWidget);
      // Not the one the first read of the host picks on the way.
      expect(h.chats.keys, ['blur/media-tests']);
      final first = h.chats['blur/media-tests'];
      await _ask(tester, focus, 'svc-auth', 'svc-auth-backend');
      expect(find.text('VIEW svc-auth/backend'), findsOneWidget);
      expect(conversation, findsOneWidget);
      await _ask(tester, focus, 'media', 'media-tests');
      expect(find.text('VIEW media/tests'), findsOneWidget);
      expect(h.chats['blur/media-tests'], same(first));
      expect(
        h.host.commands.where(
          (c) => c.contains(' start ') && c.contains('media-tests'),
        ),
        hasLength(1),
      );
      await _end(tester);
    });

    testWidgets('a focus change does not wake the other agent', (tester) async {
      final h = _Harness();
      final focus = await _pumpCard(
        tester,
        h,
        project: 'svc-auth',
        tab: 'svc-auth-backend',
      );
      // Its project's first agent, media-ui, is picked on the way there.
      await _ask(tester, focus, 'media', 'media-tests');
      expect(h.chats.keys, ['blur/svc-auth-backend', 'blur/media-tests']);
      await _ask(
        tester,
        focus,
        'media',
        'media-old',
        action: AgentMenuAction.resetAgentName,
      );
      expect(h.chats.keys, ['blur/svc-auth-backend', 'blur/media-tests']);
      expect(
        h.host.commands.where(
          (c) =>
              c.contains(' start ') &&
              (c.contains('media-ui') || c.contains('media-old')),
        ),
        isEmpty,
      );
      await _end(tester);
    });

    testWidgets('no other agent starts for one that is gone', (tester) async {
      final h = _Harness()..host.states.remove('blur/svc-auth-backend');
      await _pumpCard(tester, h, tab: 'nobody');
      expect(h.chats, isEmpty);
      expect(find.text('VIEW svc-auth/backend (not running)'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 10));
      await _end(tester);
    });

    /// A project picked in the sidebar: the focus names it and no agent.
    AgentFocus pick(String project) =>
        AgentFocus(workspace: 'blur', project: project);

    void addEmptyProject(_Harness h) {
      final doc = h.host.files['blur']!;
      doc['projects'] = <dynamic>[
        ...doc['projects'] as List,
        <String, dynamic>{
          'id': 'docs',
          'name': 'docs',
          'path': '/srv/docs',
          'tabs': <dynamic>[],
        },
      ];
    }

    List<dynamic> docsTabs(_Harness h) =>
        ((h.host.files['blur']!['projects'] as List).last as Map)['tabs']
            as List<dynamic>;

    testWidgets('picking another project shows its first agent', (
      tester,
    ) async {
      final h = _Harness();
      final focus = await _pumpCard(
        tester,
        h,
        project: 'svc-auth',
        tab: 'svc-auth-backend',
      );
      focus.value = pick('media');
      await tester.pumpAndSettle();
      expect(find.text('VIEW media/ui'), findsOneWidget);
      expect(h.chats.keys, ['blur/svc-auth-backend', 'blur/media-ui']);
      await _end(tester);
    });

    testWidgets('switching back restores the last agent tab', (tester) async {
      final h = _Harness();
      final focus = await _pumpCard(tester, h);
      focus.value = pick('svc-auth');
      await tester.pumpAndSettle();
      expect(find.text('VIEW svc-auth/backend'), findsOneWidget);
      focus.value = pick('media');
      await tester.pumpAndSettle();
      expect(find.text('VIEW media/tests'), findsOneWidget);
      // The project's first agent was never woken on the way.
      expect(h.chats.keys, ['blur/media-tests', 'blur/svc-auth-backend']);
      await _end(tester);
    });

    testWidgets('a project with no agent starts one', (tester) async {
      final h = _Harness();
      final sent = _record(h, 'docs-agent-1');
      addEmptyProject(h);
      final focus = await _pumpCard(tester, h);
      await agentDefaults.setEffort('low');
      addTearDown(() => agentDefaults.setEffort(null));
      final before = agentDefaults.value;
      addTearDown(() => agentDefaults.value = before);
      agentDefaults.value = (model: before.model, permission: 'acceptEdits');
      // Picked twice before the host has answered: still one agent.
      focus.value = pick('docs');
      focus.value = pick('docs');
      await tester.pumpAndSettle();
      expect(docsTabs(h), hasLength(1));
      expect(find.text('VIEW docs/Agent 1'), findsOneWidget);
      // The add and its session: no second add lost the race to the first.
      expect(
        h.host.commands.where((c) => c.contains(' ws put ')),
        hasLength(2),
      );
      final started = h.host.commands.where(
        (c) => c.contains(' start ') && c.contains('/srv/docs'),
      );
      expect(started, hasLength(1));
      expect(started.single, contains('acceptEdits'));
      // With nothing typed, the default effort is all it is told.
      expect(sent, ['effort low']);
      await _end(tester);
    });

    testWidgets('a project left while its agent is made does not take the '
        'card', (tester) async {
      final h = _Harness();
      addEmptyProject(h);
      final focus = await _pumpCard(tester, h);
      focus.value = pick('docs');
      focus.value = pick('svc-auth');
      await tester.pumpAndSettle();
      expect(docsTabs(h), hasLength(1));
      expect(find.text('VIEW svc-auth/backend'), findsOneWidget);
      focus.value = pick('docs');
      await tester.pumpAndSettle();
      expect(find.text('VIEW docs/Agent 1'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('no agent is made for a terminal', (tester) async {
      final h = _Harness();
      addEmptyProject(h);
      final focus = await _pumpCard(tester, h);
      focus.value = AgentFocus(workspace: 'blur', project: 'docs', terminal: 1);
      await tester.pumpAndSettle();
      expect(docsTabs(h), isEmpty);
      await _end(tester);
    });

    testWidgets('a disconnected host is said, with Reconnect', (tester) async {
      var pressed = 0;
      final h = _Harness()
        ..reconnect = () async {
          pressed++;
          return false;
        };
      await _pumpCard(tester, h);
      expect(find.byKey(const ValueKey('agent-reconnect-bar')), findsOneWidget);
      await tester.tap(find.text('Reconnect'));
      await tester.pumpAndSettle();
      expect(pressed, 1);
      await _end(tester);
    });

    testWidgets('its chords are left alone while it is not on show', (
      tester,
    ) async {
      Future<void> search() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      final h = _Harness();
      _size(tester, const Size(1280, 800));
      await tester.pumpWidget(h.app(active: false));
      await tester.pumpAndSettle();
      await search();
      expect(find.byType(AgentPalette), findsNothing);
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      await search();
      expect(find.byType(AgentPalette), findsOneWidget);
      await _end(tester);
    });

    /// The card view with its real conversation, and each attach's relay, by
    /// the agent it is for, to say events through.
    Future<
      ({
        ValueNotifier<AgentFocus?> focus,
        List<String> written,
        void Function(String tab, int seq, Map<String, dynamic> ev) say,
      })
    >
    pumpRelayCard(WidgetTester tester, _Harness h) async {
      final relays = <String, StreamController<Uint8List>>{};
      final written = <String>[];
      h.open = (command) async {
        final tab = command.contains('media-ui') ? 'media-ui' : 'media-tests';
        return (
          output: (relays[tab] = StreamController()).stream,
          write: (Uint8List data) => written.add(utf8.decode(data)),
          close: () {},
        );
      };
      h.view = (context, t) =>
          AgentTabView(key: ValueKey(t.tab.id), tabContext: t);
      final focus = await _pumpCard(tester, h);
      void say(String tab, int seq, Map<String, dynamic> ev) => relays[tab]!
          .add(utf8.encode('${jsonEncode({'seq': seq, 'ev': ev})}\n'));
      say('media-tests', 0, {'relay': 'attached', 'protocol': 1});
      say('media-tests', 0, {'relay': 'live', 'upto': 0});
      return (focus: focus, written: written, say: say);
    }

    Map<String, dynamic> restore(
      String phase,
      List<String> states, {
      int? left,
      String? asked,
    }) => {
      'relay': 'restore',
      'id': 'r',
      'phase': phase,
      'left_ms': ?left,
      'asked': ?asked,
      'items': [
        for (final (i, state) in states.indexed)
          {
            'id': 'r${i + 1}',
            'kind': i == 0 ? 'shell' : 'cron',
            'label': 'item ${i + 1}',
            'state': state,
            if (state == 'skipped') 'reason': 'you skipped it',
          },
      ],
    };

    /// A few frames: a counting card never settles, its clock runs.
    Future<void> frames(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('the restore card shows in card chrome', (tester) async {
      final h = _Harness();
      final r = await pumpRelayCard(tester, h);
      expectNoWindowParts(tester);
      r.say(
        'media-tests',
        1,
        restore('counting', ['pending', 'pending'], left: 8000),
      );
      await frames(tester);
      final card = find.byKey(const ValueKey('restore-r'));
      expect(card.hitTestable(), findsOneWidget);
      expect(find.textContaining('Restarting after reload in'), findsOneWidget);
      expect(find.text("Don't restart"), findsNWidgets(2));
      await tester.tap(find.text("Don't restart").last);
      await tester.tap(find.text("Don't restart any"));
      expect(
        r.written.join(),
        allOf(
          contains('{"type":"jeansh_restore_cancel","item":"r2"}'),
          contains('{"type":"jeansh_restore_cancel"}'),
        ),
      );
      r.say('media-tests', 2, restore('asking', ['starting', 'skipped']));
      await frames(tester);
      expect(find.text('Starting'), findsOneWidget);
      expect(find.text("Won't restart"), findsOneWidget);
      r.say(
        'media-tests',
        3,
        restore('done', [
          'restarted',
          'skipped',
        ], asked: '$restoreAskPrefix.\n1. Bash {"command":"build"}'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Restarted after reload'), findsOneWidget);
      expect(find.text('Restarted'), findsOneWidget);
      expect(find.text('Not restarted'), findsOneWidget);
      expect(find.text('you skipped it'), findsOneWidget);
      await tester.tap(find.textContaining('Asked Claude to restart 1 item'));
      await tester.pumpAndSettle();
      expect(find.textContaining('"command":"build"'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('a hidden agent tab is marked while the card waits', (
      tester,
    ) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'running';
      final r = await pumpRelayCard(tester, h);
      // More than a screen of it, so the card is below what was first shown.
      r.say('media-tests', 1, {
        'type': 'assistant',
        'message': {
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'line\n\n' * 60},
          ],
        },
      });
      await tester.pumpAndSettle();
      final chat = h.chats['blur/media-tests']!;
      await _ask(tester, r.focus, 'media', 'media-ui');
      r.say(
        'media-tests',
        2,
        restore('counting', ['pending', 'pending'], left: 8000),
      );
      // Another device called one off meanwhile.
      r.say(
        'media-tests',
        3,
        restore('counting', ['pending', 'skipped'], left: 6000),
      );
      await frames(tester);
      final card = find.byKey(const ValueKey('restore-r'));
      expect(card, findsNothing);
      // The mark the boards draw is the agent's ordinary state: counting is
      // no turn and asks nothing.
      expect(chat.working, isFalse);
      expect(h.ws.infoOf('blur', 'media-tests')?.asking ?? 0, 0);
      await _ask(tester, r.focus, 'media', 'media-tests');
      await frames(tester);
      expect(h.chats['blur/media-tests'], same(chat));
      expect(card.hitTestable(), findsOneWidget);
      expect(find.textContaining('Restarting after reload in'), findsOneWidget);
      expect(find.text("Won't restart"), findsOneWidget);
      await _end(tester);
    });
  });

  group('restart agent', () {
    List<Map<String, dynamic>> recordWrites(_Harness h) {
      final written = <Map<String, dynamic>>[];
      h.open = (command) async {
        final out = StreamController<Uint8List>();
        scheduleMicrotask(() {
          for (final kind in [
            {'relay': 'attached', 'protocol': 1},
            {'relay': 'live', 'upto': 0},
          ]) {
            out.add(utf8.encode('${jsonEncode({'seq': 0, 'ev': kind})}\n'));
          }
        });
        return (
          output: out.stream,
          write: (Uint8List data) {
            for (final line in utf8.decode(data).split('\n')) {
              if (line.isEmpty) continue;
              written.add(jsonDecode(line) as Map<String, dynamic>);
            }
          },
          close: () {},
        );
      };
      return written;
    }

    testWidgets('Restart agent appears in the shell menu and tab pill menu and '
        'sends jeansh_restart for a live running agent', (tester) async {
      final h = _Harness();
      h.host.states['blur/media-ui'] = 'running';
      final written = recordWrites(h);
      List<(String, VoidCallback)> pillMenu = const [];
      _size(tester, const Size(400, 900));
      await tester.pumpWidget(
        h.app(
          phoneBar: (pill) {
            pillMenu = pill.menu;
            return const SizedBox.shrink();
          },
        ),
      );
      await tester.pumpAndSettle();
      h.ws
        ..selectProject('blur', 'media')
        ..selectTab('media-ui');
      await tester.pumpAndSettle();

      expect(
        pillMenu.map((e) => e.$1),
        containsAllInOrder(['Rename…', 'Restart agent', 'Reload agent…']),
      );

      await tester.tap(find.byKey(const ValueKey('agent-header-more')));
      await tester.pumpAndSettle();
      final restartItem = find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('Restart agent'),
      );
      expect(restartItem, findsOneWidget);
      expect(
        tester.getTopLeft(restartItem).dy,
        greaterThan(
          tester
              .getTopLeft(
                find.descendant(
                  of: find.byType(BottomSheet),
                  matching: find.text('Sleep when idle…'),
                ),
              )
              .dy,
        ),
      );

      h.host.commands.clear();
      await tester.tap(restartItem);
      await tester.pumpAndSettle();
      expect(written, contains(equals({'type': 'jeansh_restart'})));
      expect(h.host.commands.where((c) => c.contains(' stop --ws')), isEmpty);
      await _end(tester);
    });

    testWidgets('AgentMenuAction.restartAgent restarts a sleeping, stopped, or '
        'background running agent with --resume across backends', (
      tester,
    ) async {
      final h = _Harness();
      h.host.files['blur'] = {
        'v': 2,
        'id': 'blur',
        'name': 'blurface',
        'projects': [
          {
            'id': 'svc-auth',
            'name': 'svc-auth',
            'path': '/srv/svc-auth',
            'tabs': [
              {'id': 'svc-auth-backend', 'name': 'backend', 'session': 'sa'},
            ],
          },
          {
            'id': 'media',
            'name': 'media',
            'path': '/home/me/dev/media',
            'tabs': [
              {
                'id': 'media-ui',
                'name': 'ui',
                'session': 'sb',
                'backend': 'agy',
              },
              {
                'id': 'media-tests',
                'name': 'tests',
                'session': 'sc',
                'backend': 'openai-http:local',
              },
              {'id': 'media-old', 'name': 'old', 'session': 'sd'},
            ],
          },
        ],
        'updated': 'u0',
        'by': 'x',
      };
      h.host.states['blur/media-ui'] = 'sleeping';
      h.host.states['blur/media-tests'] = 'running';
      // media-old has no entry in states (stopped / not started).
      recordWrites(h);

      final focus = ValueNotifier<AgentFocus?>(null);
      addTearDown(focus.dispose);
      SharedPreferences.setMockInitialValues({});
      _size(tester, const Size(1280, 800));
      await tester.pumpWidget(h.app(focus: focus));
      await tester.pumpAndSettle();

      // 1. Sleeping agy agent (not currently selected in front).
      h.host.commands.clear();
      focus.value = AgentFocus(
        workspace: 'blur',
        project: 'media',
        tab: 'media-ui',
        action: AgentMenuAction.restartAgent,
      );
      await tester.pumpAndSettle();
      expect(
        h.host.commands.any(
          (c) =>
              c.contains("stop --ws 'blur' --tab 'media-ui'") &&
              c.contains('--reload'),
        ),
        isTrue,
      );
      expect(
        h.host.commands.any(
          (c) =>
              c.contains("start --ws 'blur' --tab 'media-ui'") &&
              c.contains("--resume 'sb'") &&
              c.contains("--backend 'agy'"),
        ),
        isTrue,
      );
      expect(h.host.states['blur/media-ui'], 'running');

      // 2. Background running HTTP/API agent (not attached in _chats).
      h.host.commands.clear();
      focus.value = AgentFocus(
        workspace: 'blur',
        project: 'media',
        tab: 'media-tests',
        action: AgentMenuAction.restartAgent,
      );
      await tester.pumpAndSettle();
      expect(
        h.host.commands.any(
          (c) =>
              c.contains("stop --ws 'blur' --tab 'media-tests'") &&
              c.contains('--reload') &&
              c.contains('--if-idle'),
        ),
        isTrue,
      );
      expect(
        h.host.commands.any(
          (c) =>
              c.contains("start --ws 'blur' --tab 'media-tests'") &&
              c.contains("--resume 'sc'") &&
              c.contains("--backend 'openai-http:local'"),
        ),
        isTrue,
      );

      // 3. Stopped agent (exited / not started) restarts with --resume.
      h.host.commands.clear();
      focus.value = AgentFocus(
        workspace: 'blur',
        project: 'media',
        tab: 'media-old',
        action: AgentMenuAction.restartAgent,
      );
      await tester.pumpAndSettle();
      expect(
        h.host.commands.any(
          (c) =>
              c.contains("start --ws 'blur' --tab 'media-old'") &&
              c.contains("--resume 'sd'"),
        ),
        isTrue,
      );
      expect(h.host.states['blur/media-old'], 'running');
      await _end(tester);
    });

    testWidgets(
      'Restart agent handles disconnected host and restart failure cleanly',
      (tester) async {
        // 1. Disconnected host: disabled in menu and shows clear feedback if called.
        final h = _Harness()..reconnect = () async => true;
        h.host.states['blur/media-ui'] = 'running';
        final focus = ValueNotifier<AgentFocus?>(null);
        addTearDown(focus.dispose);
        SharedPreferences.setMockInitialValues({});
        _size(tester, const Size(400, 900));
        await tester.pumpWidget(h.app(focus: focus));
        await tester.pumpAndSettle();
        h.ws
          ..selectProject('blur', 'media')
          ..selectTab('media-ui');
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('agent-header-more')));
        await tester.pumpAndSettle();
        h.host.commands.clear();
        // Tapping disabled menu item does not dismiss the sheet or restart.
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('Restart agent'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsOneWidget);
        expect(h.host.commands, isEmpty);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // Triggering via action while disconnected shows clear feedback.
        focus.value = AgentFocus(
          workspace: 'blur',
          project: 'media',
          tab: 'media-ui',
          action: AgentMenuAction.restartAgent,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.text('Host is disconnected. Reconnect to restart the agent.'),
          findsOneWidget,
        );
        expect(h.host.commands, isEmpty);
        await tester.pumpAndSettle(const Duration(seconds: 6));
        await _end(tester);

        // 2. Restart failure when start fails does not crash or stick the tab.
        final failing = _Harness();
        failing.host.states['blur/media-ui'] = 'sleeping';
        final failFocus = ValueNotifier<AgentFocus?>(null);
        addTearDown(failFocus.dispose);
        _size(tester, const Size(1280, 800));
        await tester.pumpWidget(failing.app(focus: failFocus));
        await tester.pumpAndSettle();
        failing.host.failNextStart = 'could not start agent';
        failFocus.value = AgentFocus(
          workspace: 'blur',
          project: 'media',
          tab: 'media-ui',
          action: AgentMenuAction.restartAgent,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('could not start agent'), findsOneWidget);
        await tester.pumpAndSettle(const Duration(seconds: 6));
        await _end(tester);
      },
    );
  });
}
