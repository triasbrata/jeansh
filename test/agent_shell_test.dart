import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show
        defaultTargetPlatform,
        TargetPlatform,
        debugDefaultTargetPlatformOverride;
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
import 'package:sshbox/src/session/local_transport.dart' show localHostId;
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/ui/agent/agent_dialogs.dart';
import 'package:sshbox/src/ui/agent/agent_launcher.dart' show LaunchNew;
import 'package:sshbox/src/ui/agent/agent_palette.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/agent/agent_terminal.dart' show AgentTerminalDock;
import 'package:sshbox/src/ui/agent/agent_tab_view.dart'
    show AgentTabContext, AgentTabView;
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/title_bar.dart' show titleBar;
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/phone_tabs.dart';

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
    AgentChrome chrome = AgentChrome.window,
    bool active = true,
    FileBrowser? browser,
  }) => MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: AgentWorkspaceView(
      focus: focus,
      chrome: chrome,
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

Finder _tab(String id) => find.byKey(ValueKey('agent-tab-$id'));

/// The view as a tab of the main window shows it, asked for [first].
Future<ValueNotifier<AgentFocus?>> _pumpCard(
  WidgetTester tester,
  _Harness h, {
  String project = 'media',
  String tab = 'media-tests',
  AgentChrome chrome = AgentChrome.card,
  Size size = const Size(1280, 800),
}) async {
  SharedPreferences.setMockInitialValues({});
  agentLayout.reset();
  final focus = ValueNotifier<AgentFocus?>(
    AgentFocus(workspace: 'blur', project: project, tab: tab),
  );
  addTearDown(focus.dispose);
  _size(tester, size);
  await tester.pumpWidget(
    h.app(focus: focus, chrome: chrome, browser: FakeFileBrowser()),
  );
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
    await _pump(tester, h);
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
    await _pump(tester, h);
    await tester.longPress(row);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Database access…'));
    await tester.pumpAndSettle();
    expect(find.text('Database access · blurface'), findsOneWidget);
    expect(commands.single, endsWith(" db grants --ws 'blur'"));
    await _end(tester);
  });

  testWidgets('in the side list an old helper is explained under the name, '
      'which stays, and nothing runs out of the row', (tester) async {
    SharedPreferences.setMockInitialValues({});
    agentLayout.reset();
    addTearDown(agentLayout.reset);
    unawaited(agentLayout.choose(AgentTabsPlace.side));
    final h = _Harness();
    h.host.states['blur/media-tests'] = 'sleeping';
    h.host.states['blur/media-ui'] = 'running';
    h.host.oldRelays.add('blur/media-tests');
    h.host.holds['blur/media-ui'] = {'bg': 2, 'restart_pending': 'idle'};
    await _pump(tester, h);
    // An overflow would have failed the test by now.
    final row = tester.getRect(_tab('media-tests'));
    Rect inRow(String tab, Finder what) =>
        tester.getRect(find.descendant(of: _tab(tab), matching: what));
    final name = inRow('media-tests', find.textContaining('tests'));
    final note = inRow('media-tests', find.text(oldHelperNote));
    final word = inRow('media-tests', find.text('sleeping'));
    expect(name.width, greaterThan(20));
    expect(note.top, greaterThanOrEqualTo(name.bottom));
    expect(word.left - name.left, greaterThan(20));
    expect(note.right, lessThanOrEqualTo(word.left));
    expect(word.right, lessThanOrEqualTo(row.right));
    // A long note beside a name is cut before the name is gone.
    final busy = inRow('media-ui', find.textContaining('Idle · 2 running'));
    expect(
      inRow('media-ui', find.textContaining('· ui')).width,
      greaterThan(10),
    );
    expect(
      busy.right,
      lessThanOrEqualTo(tester.getRect(_tab('media-ui')).right),
    );
    await _end(tester);
  });

  testWidgets('removing an agent, a project or a workspace says how many '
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
      AgentMenuAction.removeAgent,
      tab: 'media-ui',
      equals('Its conversation leaves this list. 1 running job will stop.'),
      keep: 'Cancel',
    );
    await asks(
      AgentMenuAction.removeAgent,
      tab: 'media-tests',
      equals('Its conversation leaves this list. 2 running jobs will stop.'),
      keep: 'Cancel',
    );
    await asks(
      AgentMenuAction.removeAgent,
      tab: 'media-old',
      endsWith('every device.'),
    );
    await asks(
      AgentMenuAction.removeProject,
      endsWith('its files stay.\n\n3 running jobs will stop.'),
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

    testWidgets('a running agent\'s row says when it sleeps, what holds it, '
        'or that it never does', (tester) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'running';
      h.host.holds['blur/svc-auth-backend'] = {
        'sleep_at': DateTime.now()
            .add(const Duration(minutes: 11, seconds: 30))
            .millisecondsSinceEpoch,
      };
      h.host.idleSet['blur/media-tests'] = 'never';
      await _pump(tester, h);
      expect(find.text('Idle · sleeps in 12 min'), findsWidgets);
      expect(find.text('Never sleeps'), findsWidgets);
      // A sleeping agent has its own word and no countdown.
      expect(find.text('sleeping'), findsWidgets);
      await _end(tester);
    });

    testWidgets('a restart that waits for tasks says so on the row', (
      tester,
    ) async {
      final h = _Harness();
      h.host.holds['blur/svc-auth-backend'] = {
        'bg': 1,
        'cron': 1,
        'restart_pending': 'plan',
      };
      await _pump(tester, h);
      expect(
        find.text(
          'Idle · 1 running · 1 schedule · applies after 2 tasks finish',
        ),
        findsWidgets,
      );
      await _end(tester);
    });

    testWidgets('Sleep when idle… in the agent\'s menu sets its own time on the '
        'host, and Same as the host takes it back', (tester) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'running';
      await _pump(tester, h);
      await tester.longPress(_tab('media-tests'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sleep when idle…'));
      await tester.pumpAndSettle();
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
      expect(find.text('Never sleeps'), findsWidgets);

      // Open again: it shows what is set, and the host's follows on request.
      await tester.longPress(_tab('media-tests'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sleep when idle…'));
      await tester.pumpAndSettle();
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
      await _pump(tester, h);
      await tester.longPress(_tab('media-tests'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sleep when idle…'));
      await tester.pumpAndSettle();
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
      await tester.longPress(_tab('media-tests'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sleep when idle…'));
      await tester.pumpAndSettle();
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
      await _pump(tester, h);
      expect(find.byTooltip(oldHelperNote), findsWidgets);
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
      expect(find.byTooltip(oldHelperNote), findsNothing);
      expect(find.text('Never sleeps'), findsWidgets);
      await _end(tester);
    });

    testWidgets('a sleeping agent with an old helper says why, in '
        'the strip and in the side list', (tester) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'sleeping';
      h.host.oldRelays.add('blur/media-tests');
      await _pump(tester, h);
      // The strip has a mark that says it, the side list the words.
      expect(find.byTooltip(oldHelperNote), findsOneWidget);
      expect(find.text('sleeping'), findsWidgets);
      unawaited(agentLayout.choose(AgentTabsPlace.side));
      await tester.pumpAndSettle();
      expect(find.text(oldHelperNote), findsOneWidget);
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
      await _pump(tester, h);
      await tester.tap(_tab('media-tests'));
      await tester.pumpAndSettle();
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

    testWidgets('a time kept for an old helper says it takes effect after a '
        'reload, and Later stops nothing', (tester) async {
      final h = _Harness();
      h.host.states['blur/media-tests'] = 'sleeping';
      h.host.oldRelays.add('blur/media-tests');
      h.host.idleSaved = true;
      await _pump(tester, h);
      // Said while it sleeps too: that is when it is looked for.
      expect(find.byTooltip(oldHelperNote), findsWidgets);
      expect(find.text('sleeping'), findsWidgets);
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
      await _pump(tester, h);
      await tester.tap(_tab('media-tests'));
      await tester.pumpAndSettle();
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
      await _pump(tester, h);
      await tester.longPress(_tab('media-tests'));
      await tester.pumpAndSettle();
      expect(find.text('Sleep when idle…'), findsOneWidget);
      expect(find.text('Reload agent…'), findsNothing);
      await _end(tester);

      final old = _Harness();
      old.host.states['blur/media-tests'] = 'running';
      old.host.oldRelays.add('blur/media-tests');
      await _pump(tester, old);
      await tester.longPress(_tab('media-tests'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reload agent…'));
      await tester.pumpAndSettle();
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

  testWidgets('on This machine the rail and the top bar say so, and one agent '
      'is "1 agent"', (tester) async {
    final h = _Harness(
      profile: const HostProfile(
        id: localHostId,
        label: 'This machine',
        host: 'localhost',
        username: 'me',
        agentMode: true,
      ),
    );
    await _pump(tester, h);
    expect(find.text('WORKSPACES · on this machine'), findsOneWidget);
    expect(find.text('WORKSPACES · on the server'), findsNothing);
    expect(find.text('This machine · 4 agents'), findsOneWidget);
    expect(find.textContaining('SSH connection'), findsNothing);
    // The info icon beside the chip: a tap shows the steps, in a list.
    final info = find.byKey(const ValueKey('other-devices-info'));
    expect(info, findsOneWidget);
    expect(find.textContaining('Remote Login'), findsNothing);
    await tester.tap(info);
    await tester.pumpAndSettle();
    expect(find.textContaining('Open from other devices'), findsOneWidget);
    expect(find.textContaining('1. Turn on Remote Login'), findsOneWidget);
    expect(
      find.textContaining('3. Open it from the other device'),
      findsOneWidget,
    );
    expect(find.textContaining('Wren does not turn it on'), findsOneWidget);
    await _end(tester);
  });

  testWidgets('the top bar: a search field-button with its shortcut, the '
      'status chip at the far right, and no close button', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    final search = find.byKey(const ValueKey('agent-search'));
    expect(search, findsOneWidget);
    expect(find.text('Search agents and conversations…'), findsOneWidget);
    expect(
      find.text(
        defaultTargetPlatform == TargetPlatform.macOS ? '⌘P' : 'Ctrl+P',
      ),
      findsOneWidget,
    );
    final chip = find.byKey(const ValueKey('agent-status-chip'));
    expect(chip, findsOneWidget);
    expect(
      find.descendant(
        of: chip,
        matching: find.textContaining('dev box · SSH · '),
      ),
      findsOneWidget,
      reason: 'the host, SSH and the count',
    );
    // The chip is the last thing on the bar; there is no ✕.
    expect(
      tester.getRect(chip).right,
      greaterThan(tester.getRect(search).right),
    );
    expect(find.byTooltip('Close'), findsNothing);
    expect(find.byIcon(Icons.close), findsNothing);
    expect(
      find.byKey(const ValueKey('other-devices-info')),
      findsNothing,
      reason: 'an SSH host has no such icon',
    );
    await tester.tap(search);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('palette-field')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await _end(tester);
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

  testWidgets('the + for a new agent sits right of the last tab, and at the '
      'end of the agent list in the rail, with the shortcut in its tooltip', (
    tester,
  ) async {
    final h = _Harness();
    await _pump(tester, h);
    await tester.tap(find.byKey(const ValueKey('workspace-blur')));
    await tester.pumpAndSettle();
    final plus = find.byKey(const ValueKey('agent-new'));
    expect(
      tester.widget<IconButton>(plus).tooltip,
      'New agent (Ctrl+T)',
      reason: 'the test platform is not a Mac',
    );
    final tabs = [
      'svc-auth-backend',
      'media-ui',
      'media-tests',
    ].map((t) => tester.getRect(_tab(t))).toList();
    final last = tabs.reduce((a, b) => a.right > b.right ? a : b);
    expect(tester.getRect(plus).left, greaterThanOrEqualTo(last.right - 1));
    unawaited(tabPosition.choose(TabPosition.left));
    await tester.pumpAndSettle();
    final lastRow = ['svc-auth-backend', 'media-ui', 'media-tests']
        .map((t) => tester.getRect(_tab(t)).bottom)
        .reduce((a, b) => a > b ? a : b);
    expect(tester.getRect(plus).top, greaterThanOrEqualTo(lastRow - 1));
    unawaited(tabPosition.choose(TabPosition.top));
    await tester.pumpAndSettle();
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

  testWidgets('a workspace is an accordion: its name toggles it once picked, '
      'the chevron always does, another one picks and opens, several stay '
      'open, and the state is kept per host', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final h = _Harness();
    await _pump(tester, h);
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

  testWidgets('a narrow window on a Linux desktop keeps the header inside '
      'itself: the actions go under ⋮, then the name and the badge', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final h = _Harness();
    final header = find.byKey(const ValueKey('agent-header'));
    Finder inHeader(Finder what) => find.descendant(of: header, matching: what);
    final name = inHeader(find.text('Wren'));
    final more = find.byKey(const ValueKey('agent-header-more'));
    // An overflow of the row fails the test by itself.
    _size(tester, const Size(420, 800));
    await tester.pumpWidget(h.app(onOpenTerminal: () {}));
    await tester.pumpAndSettle();
    expect(name, findsNothing);
    expect(inHeader(find.byType(TuiBadge)), findsNothing);
    for (final what in ['Workspaces', 'Files']) {
      expect(inHeader(find.byTooltip(what)), findsOneWidget, reason: what);
    }
    expect(more, findsOneWidget);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('Wake sleeping agents…'), findsOneWidget);
    expect(find.text('SSH terminal'), findsOneWidget);
    await tester.tapAt(const Offset(5, 700));
    await tester.pumpAndSettle();

    // With no buttons of its own to clear there is room for the name, and,
    // wider still, for the actions.
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    _size(tester, const Size(480, 800));
    await tester.pumpWidget(h.app(onOpenTerminal: () {}));
    await tester.pumpAndSettle();
    expect(more, findsOneWidget);
    expect(name, findsOneWidget);
    expect(inHeader(find.byTooltip('SSH terminal')), findsNothing);
    _size(tester, const Size(599, 800));
    await tester.pumpAndSettle();
    expect(more, findsNothing);
    expect(name, findsOneWidget);
    expect(inHeader(find.byTooltip('SSH terminal')), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
    await _end(tester);
  });

  testWidgets('the top bar is the title row on a desktop: no room kept above '
      'it, the Mac\'s buttons cleared, a compact height', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    titleBar.value = (inset: 78, height: 28);
    addTearDown(() => titleBar.value = (inset: 0, height: 0));
    final h = _Harness();
    _size(tester, const Size(1400, 800));
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: const Size(1400, 800),
          padding: const EdgeInsets.only(top: 28),
        ),
        child: h.app(),
      ),
    );
    await tester.pumpAndSettle();
    final header = tester.getRect(find.byKey(const ValueKey('agent-header')));
    expect(header.top, 0, reason: 'in the title row, not under it');
    expect(header.height, lessThanOrEqualTo(40));
    expect(
      tester.getRect(find.text('Wren')).left,
      greaterThanOrEqualTo(78),
      reason: 'past the traffic lights',
    );
    debugDefaultTargetPlatformOverride = null;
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
    tabPosition.value = TabPosition.top;
  });

  testWidgets('the rail lists the workspace, its projects with their agent '
      'and sleeping counts, and a project shows only its agents', (
    tester,
  ) async {
    final h = _Harness();
    await _pump(tester, h);
    expect(find.text('blurface'), findsOneWidget);
    expect(find.text('2 projects · 4 agents'), findsOneWidget);
    expect(find.text('/srv/svc-auth · 1 agent'), findsOneWidget);
    expect(
      find.text('/home/me/dev/media · 3 agents · 1 sleeping'),
      findsOneWidget,
    );

    // The workspace itself is picked at first: all its agents are on show.
    expect(_tab('svc-auth-backend'), findsOneWidget);
    expect(_tab('media-ui'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('project-blur-svc-auth')));
    await tester.pumpAndSettle();
    expect(find.text('VIEW svc-auth/backend'), findsOneWidget);
    expect(_tab('svc-auth-backend'), findsOneWidget);
    expect(_tab('media-ui'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('project-blur-media')));
    await tester.pumpAndSettle();
    expect(_tab('media-ui'), findsOneWidget);
    expect(_tab('media-tests'), findsOneWidget);
    expect(_tab('svc-auth-backend'), findsNothing);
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

  testWidgets('the workspace name shows every agent, each labelled with its '
      'project, and + asks which project', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    await tester.tap(find.byKey(const ValueKey('workspace-blur')));
    await tester.pumpAndSettle();
    expect(find.text('svc-auth · backend'), findsOneWidget);
    expect(find.text('media · ui'), findsOneWidget);
    expect(find.text('media · tests'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('agent-new')));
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

  testWidgets('a tab\'s dot says running, sleeping and the rest, and the '
      'agent opens attached', (tester) async {
    final handle = tester.ensureSemantics();
    final h = _Harness();
    await _pump(tester, h);
    await tester.tap(find.byKey(const ValueKey('project-blur-media')));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel(RegExp(r'ui, sleeping')), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp(r'tests, not started')),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel(RegExp(r'sleeping.*backend')), findsNothing);
    // Selected: started and attached once.
    expect(
      h.chats.keys,
      containsAll(['blur/svc-auth-backend', 'blur/media-ui']),
    );
    expect(
      h.host.commands.where(
        (c) => c.contains("--tab 'media-ui'") && c.contains(' start '),
      ),
      hasLength(1),
    );
    handle.dispose();
    await _end(tester);
  });

  testWidgets('New workspace makes a project of the picked folder and its '
      'first agent, main', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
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
    await _pump(tester, h);
    await tester.tap(find.byKey(const ValueKey('new-project-blur')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '/opt/elsewhere/api');
    await tester.tap(find.bySemanticsLabel('Add project'));
    await tester.pumpAndSettle();
    expect(find.text('/opt/elsewhere/api · 0 agents'), findsOneWidget);
    expect(h.ws.selectedProjectId, 'api');
    await _end(tester);
  });

  testWidgets('a Windows folder is a path on the host too', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    await tester.tap(find.byKey(const ValueKey('new-project-blur')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, r'C:\Users\me\dev\api');
    await tester.tap(find.bySemanticsLabel('Add project'));
    await tester.pumpAndSettle();
    expect(find.text(r'C:\Users\me\dev\api · 0 agents'), findsOneWidget);
    expect(h.ws.selectedProjectId, 'api');
    await _end(tester);
  });

  testWidgets('a rejected folder says so and keeps the dialog', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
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

  testWidgets('both layouts show the same agents and selecting works in '
      'either; the choice and the split persist', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    await tester.tap(find.byKey(const ValueKey('workspace-blur')));
    await tester.pumpAndSettle();
    List<String> shown() => [
      for (final id in ['svc-auth-backend', 'media-ui', 'media-tests'])
        if (_tab(id).evaluate().isNotEmpty) id,
    ];
    expect(shown(), ['svc-auth-backend', 'media-ui', 'media-tests']);
    expect(find.text('AGENTS'), findsNothing);

    // The strip's own menu has no way to move the tabs: that is Settings'.
    await tester.longPress(_tab('media-ui'));
    await tester.pumpAndSettle();
    expect(find.text('Remove agent…'), findsOneWidget);
    expect(find.textContaining('Move tabs'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    // The app's Tab position is what moves them (there is no second switch).
    unawaited(agentLayout.choose(AgentTabsPlace.side));
    await tester.pumpAndSettle();
    expect(agentLayout.place, AgentTabsPlace.side);
    expect(find.text('AGENTS'), findsOneWidget);
    expect(find.text('WORKSPACES · on the server'), findsOneWidget);
    expect(shown(), ['svc-auth-backend', 'media-ui', 'media-tests']);

    await tester.tap(_tab('media-tests'));
    await tester.pumpAndSettle();
    expect(find.text('VIEW media/tests'), findsOneWidget);

    // The divider drags and the split is remembered.
    final before = agentLayout.split;
    await tester.drag(
      find.byKey(const ValueKey('agent-split-handle')),
      const Offset(0, 100),
    );
    await tester.pumpAndSettle();
    expect(agentLayout.split, greaterThan(before));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('sshbox.tabs.position'), 'left');
    expect(prefs.getDouble('sshbox.agent.tabs.split'), agentLayout.split);

    // A fresh start reads both back.
    final kept = agentLayout.split;
    agentLayout.reset();
    await tabPosition.load();
    await agentLayout.load();
    expect(agentLayout.place, AgentTabsPlace.side);
    expect(agentLayout.split, kept);

    // The side list's menus have no way back either.
    await tester.longPress(_tab('media-ui'));
    await tester.pumpAndSettle();
    expect(find.text('Remove agent…'), findsOneWidget);
    expect(find.textContaining('Move tabs'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('AGENTS'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Move tabs'), findsNothing);
    unawaited(agentLayout.choose(AgentTabsPlace.top));
    await tester.pumpAndSettle();
    expect(find.text('AGENTS'), findsNothing);
    expect(shown(), ['svc-auth-backend', 'media-ui', 'media-tests']);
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

  group('renaming an agent (#565)', () {
    Future<void> doubleTap(WidgetTester tester, Finder f) async {
      await tester.tap(f);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    String stored(_Harness h, String tab) {
      final w = h.host.files['blur'] as Map<String, dynamic>;
      for (final p in w['projects'] as List) {
        for (final t in (p as Map)['tabs'] as List) {
          if ((t as Map)['id'] == tab) return t['name'] as String;
        }
      }
      return '';
    }

    testWidgets('Rename… in the tab\'s menu asks for a name and keeps it on '
        'the host', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.longPress(_tab('media-tests'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename…'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Flaky suite');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('media · Flaky suite'), findsOneWidget);
      expect(stored(h, 'media-tests'), 'Flaky suite');
      await _end(tester);
    });

    testWidgets('a double-click edits the name in place; Enter saves', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      await doubleTap(tester, _tab('media-tests'));
      final field = find.byKey(const ValueKey('agent-rename-field'));
      expect(field, findsOneWidget);
      expect(
        tester.widget<TextField>(field).controller!.text,
        'tests',
        reason: 'it starts from the name, not the project · name label',
      );
      await tester.enterText(field, 'Flaky suite');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(find.text('media · Flaky suite'), findsOneWidget);
      expect(stored(h, 'media-tests'), 'Flaky suite');
      await _end(tester);
    });

    testWidgets('Escape cancels the in-place edit and an empty name does too', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      final field = find.byKey(const ValueKey('agent-rename-field'));
      await doubleTap(tester, _tab('media-tests'));
      await tester.enterText(field, 'Something else');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(stored(h, 'media-tests'), 'tests');
      expect(find.text('media · tests'), findsOneWidget);

      await doubleTap(tester, _tab('media-tests'));
      await tester.enterText(field, '   ');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(stored(h, 'media-tests'), 'tests');
      expect(find.text('media · tests'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('the side list renames too: a double-click on the row', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      unawaited(tabPosition.choose(TabPosition.left));
      await tester.pumpAndSettle();
      await doubleTap(tester, _tab('media-tests'));
      final field = find.byKey(const ValueKey('agent-rename-field'));
      expect(field, findsOneWidget);
      await tester.enterText(field, 'Side name');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(stored(h, 'media-tests'), 'Side name');
      unawaited(tabPosition.choose(TabPosition.top));
      await tester.pumpAndSettle();
      await _end(tester);
    });

    testWidgets('Reset to automatic name takes a renamed agent back to '
        'Agent N, to be titled by its first prompt', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.longPress(_tab('media-tests'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename…'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Mine');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(stored(h, 'media-tests'), 'Mine');
      await tester.longPress(_tab('media-tests'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reset to automatic name'));
      await tester.pumpAndSettle();
      expect(stored(h, 'media-tests'), 'Agent 1');
      expect(find.text('media · Agent 1'), findsOneWidget);
      await _end(tester);
    });
  });

  testWidgets('the window follows the app\'s Tab position live: left puts the '
      'agents in the rail under the workspaces with + last, right too, top '
      'puts them back', (tester) async {
    final h = _Harness();
    await _pump(tester, h);
    expect(find.text('AGENTS'), findsNothing);
    for (final side in [TabPosition.left, TabPosition.right]) {
      unawaited(tabPosition.choose(side));
      await tester.pumpAndSettle();
      expect(find.text('AGENTS'), findsOneWidget, reason: side.name);
      final plus = tester.getRect(find.byKey(const ValueKey('agent-new')));
      expect(
        plus.top,
        greaterThan(tester.getRect(_tab('media-tests')).top),
        reason: 'last in the list',
      );
      expect(
        tester.getRect(find.text('WORKSPACES · on the server')).top,
        lessThan(tester.getRect(find.text('AGENTS')).top),
      );
    }
    unawaited(tabPosition.choose(TabPosition.top));
    await tester.pumpAndSettle();
    expect(find.text('AGENTS'), findsNothing);
    await _end(tester);
  });

  testWidgets('a phone has no tabs row whatever the choice: Workspaces is a '
      'sheet', (tester) async {
    tabPosition.value = TabPosition.left;
    final h = _Harness();
    _size(tester, const Size(400, 800));
    await tester.pumpWidget(h.app());
    await tester.pumpAndSettle();
    expect(agentLayout.place, AgentTabsPlace.side);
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

  group('Ctrl+P', () {
    Future<void> palette(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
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

    testWidgets('the rail has an Import Claude sessions… button that opens '
        'the launcher on the sessions (#538)', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.tap(find.byKey(const ValueKey('import-sessions')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('launcher-field')), findsOneWidget);
      // No sessions, but the way to the several-at-once import stays.
      expect(find.text('Import several…'), findsOneWidget);
      await tester.tap(find.text('Import several…'));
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

    testWidgets('Shift or Alt with it is not the chord', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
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
        'Rename…',
        'Reset to automatic name',
        'Remove agent…',
      ];
      final tops = [for (final l in labels) tester.getTopLeft(item(l)).dy];
      expect(tops, [...tops]..sort());
      expect(item('Reload agent…'), findsNothing);
      await tester.tap(item('SSH terminal'));
      await tester.pumpAndSettle();
      expect(ssh, 1);

      await tester.tap(more);
      await tester.pumpAndSettle();
      await tester.tap(item('Remove agent…'));
      await tester.pumpAndSettle();
      expect(find.text('Remove ui?'), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget);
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
      await tester.tap(find.byKey(const ValueKey('agent-new')));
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
      await _pump(tester, h);
      await tester.tap(find.byKey(const ValueKey('project-blur-media')));
      await tester.pumpAndSettle();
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
      await _pump(tester, h);
      await tester.tap(find.byKey(const ValueKey('project-blur-media')));
      await tester.pumpAndSettle();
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
      await _pump(tester, h);
      await tester.tap(find.byKey(const ValueKey('project-blur-media')));
      await tester.pumpAndSettle();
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

    testWidgets('a folder the host said is not one is marked in the rail, '
        'where the project can change it', (tester) async {
      // The window's rail: opened in it, not in the card.
      final h = refusing();
      await _pump(tester, h);
      await tester.tap(find.byKey(const ValueKey('project-blur-media')));
      await tester.pumpAndSettle();
      h.host.failNextStart = notAFolder;
      await tester.tap(_tab('media-tests'));
      await tester.pumpAndSettle();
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

      h = _Harness();
      done = await ask(
        tester,
        h,
        AgentMenuAction.removeAgent,
        project: 'media',
        tab: 'media-tests',
      );
      expect(find.text('Remove tests?'), findsOneWidget);
      await confirm(tester, done, 'Remove');
      expect(h.host.files['blur']!.toString(), isNot(contains('media-tests')));
      expect(starts(h), isEmpty);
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
        AgentMenuAction.removeAgent,
        workspace: 'zeta',
        project: 'z',
        tab: 'z-one',
      );
      expect(h.ws.selectedId, 'zeta');
      await confirm(tester, done, 'Keep it');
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
        action: AgentMenuAction.removeAgent,
        done: () => done.add(1),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('That is gone.'), findsOneWidget);
      expect(find.textContaining('Remove '), findsNothing);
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

  group('card chrome', () {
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
      expect(find.byKey(const ValueKey('agent-panel')), findsOneWidget);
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

    testWidgets('no agent is made for a terminal, nor by the window', (
      tester,
    ) async {
      var h = _Harness();
      addEmptyProject(h);
      var focus = await _pumpCard(tester, h);
      focus.value = AgentFocus(workspace: 'blur', project: 'docs', terminal: 1);
      await tester.pumpAndSettle();
      expect(docsTabs(h), isEmpty);
      await _end(tester);
      await tester.pumpAndSettle();

      h = _Harness();
      addEmptyProject(h);
      focus = await _pumpCard(tester, h, chrome: AgentChrome.window);
      focus.value = pick('docs');
      await tester.pumpAndSettle();
      expect(docsTabs(h), isEmpty);
      expect(find.text('+ New agent'), findsOneWidget);
      await _end(tester);
    });

    testWidgets('a closed panel comes back from the button on the '
        'conversation', (tester) async {
      final reopen = find.byKey(const ValueKey('panel-reopen'));
      await _pumpCard(tester, _Harness());
      expect(reopen, findsNothing);
      await tester.tap(find.byKey(const ValueKey('panel-close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('agent-panel')), findsNothing);
      final corner = tester.getRect(reopen);
      expect(corner.size, const Size(32, 30));
      expect(corner.right, 1280 - 12);
      await tester.tap(reopen);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('agent-panel')), findsOneWidget);
      expect(reopen, findsNothing);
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
        await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      final h = _Harness();
      _size(tester, const Size(1280, 800));
      await tester.pumpWidget(h.app(chrome: AgentChrome.card, active: false));
      await tester.pumpAndSettle();
      await search();
      expect(find.byType(AgentPalette), findsNothing);
      await tester.pumpWidget(h.app(chrome: AgentChrome.card));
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

    testWidgets('window chrome is unchanged', (tester) async {
      final h = _Harness();
      await _pumpCard(tester, h, chrome: AgentChrome.window);
      expect(find.byKey(const ValueKey('agent-header')), findsOneWidget);
      expect(find.byKey(const ValueKey('workspace-blur')), findsOneWidget);
      expect(_tab('media-ui'), findsOneWidget);
      // The window still starts the one it opens on by itself.
      expect(
        h.chats.keys,
        containsAll(['blur/svc-auth-backend', 'blur/media-tests']),
      );
      await tester.tap(find.byKey(const ValueKey('panel-close')));
      await tester.pumpAndSettle();
      // The header's button alone, none on the conversation.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('agent-header')),
          matching: find.byKey(const ValueKey('panel-reopen')),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('panel-reopen')), findsOneWidget);
      await _end(tester);
    });
  });
}
