import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_layout.dart';
import 'package:sshbox/src/agent/agent_focus.dart';
import 'package:sshbox/src/agent/agent_install.dart';
import 'package:sshbox/src/agent/agent_search.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/data/draft_store.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/files/transfers.dart';
import 'package:sshbox/src/poll_round.dart';
import 'package:sshbox/src/screen_poll.dart';
import 'package:sshbox/src/git/git_diff.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/secret_ask.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/agent/command_check.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/chat_page.dart';
import 'package:sshbox/src/ui/agent/agent_import.dart';
import 'package:sshbox/src/ui/agent/agent_launcher.dart';
import 'package:sshbox/src/ui/agent/agent_palette.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/agent/close_agent.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/agent/peer_view.dart';
import 'package:sshbox/src/ui/agent/agent_details.dart';
import 'package:sshbox/src/ui/agent/sub_agent_view.dart';
import 'package:sshbox/src/ui/agent_window.dart';
import 'package:sshbox/src/ui/file_editor_page.dart';
import 'package:sshbox/src/ui/markdown_rich_editor.dart';
import 'package:sshbox/src/ui/git_diff_page.dart';
import 'package:sshbox/src/ui/hosts_page.dart';
import 'package:sshbox/src/ui/v2/git_body.dart';
import 'package:sshbox/src/ui/secret_prompt.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/title_bar.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/agent_tab.dart';
import 'package:sshbox/src/ui/v2/right_panel.dart';
import 'package:sshbox/src/ui/v2/terminal_bars.dart';
import 'package:sshbox/src/ui/v2/files_body.dart';
import 'package:sshbox/src/ui/v2/files_mode.dart';
import 'package:sshbox/src/ui/v2/git_mode.dart';
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/followed_shell.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/machine_picker.dart';
import 'package:sshbox/src/ui/v2/palette.dart';
import 'package:sshbox/src/ui/v2/phone_tabs.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';
import 'package:sshbox/src/ui/v2/workspace_setup.dart';
import 'package:sshbox/src/windows/windows.dart';
import 'package:xterm2/xterm.dart';

import 'fake_agent_host.dart';
import 'fake_drop.dart';
import 'fake_file_browser.dart';
import 'fake_web_view.dart';
import 'fake_windows.dart';
import 'support/panel_tab.dart';
import 'support/tmux_pane_host.dart';

/// A shell that is up at once and keeps every byte the terminal sends it.
class _Shell implements SessionTransport, TerminalSession {
  final sent = <String>[];

  @override
  final status = ValueNotifier(SessionStatus.connected);

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async => this;

  @override
  Stream<String> get output => const Stream.empty();

  @override
  void send(String data) => sent.add(data);

  @override
  Future<void> dispose() async {}

  /// resize and failure: nothing to do, nothing to say.
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// [_Shell] with files to read.
class _FilesShell extends _Shell implements FileBrowseCapable {
  final files = FakeFileBrowser();

  @override
  FileBrowser openFileBrowser() => files;
}

/// [_FilesShell] that notes whether each connect asked for a shell, and can
/// refuse one.
class _Noting extends _FilesShell {
  final shells = <bool>[];

  ValueNotifier<SessionStatus> get state =>
      status as ValueNotifier<SessionStatus>;

  /// One whose cancel ends on the test's clock, which a reconnect waits for:
  /// [Stream.empty]'s is a future of the root zone's.
  @override
  Stream<String> get output =>
      StreamController<String>(onCancel: () async {}).stream;
  var refuse = false;

  /// Where a test holds the next connect at a sign-in of its own.
  Completer<void>? signIn;
  void Function(String banner) banner = (_) {};

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async {
    if (signIn case final signIn?) {
      banner('To authenticate, visit: https://login.tailscale.com/a/1a2b');
      await signIn.future;
    }
    if (refuse) throw const SshSessionException('No route');
    shells.add(shell);
    state.value = SessionStatus.connected;
    return this;
  }
}

/// [_Shell] whose host has a jeansh-agent with one workspace: [FakeAgentHost]
/// answers what the agent view runs, and an attach just stays open.
class _AgentShell extends _Shell implements ChannelCapable {
  final host = FakeAgentHost()..files['shop'] = _shop();

  /// The attaches left open, newest last, and what was written to them.
  final attached = <StreamController<Uint8List>>[];
  final written = StringBuffer();

  @override
  Future<CommandChannel> open(String command) async {
    final output = StreamController<Uint8List>();
    final answer = host.run(command);
    if (command.contains(' attach ')) {
      attached.add(output);
    } else {
      unawaited(
        answer.then((out) {
          output.add(utf8.encode(out));
          return output.close();
        }),
      );
    }
    return (
      output: output.stream,
      write: (Uint8List bytes) => written.write(utf8.decode(bytes)),
      close: () {},
    );
  }
}

/// [_AgentFilesShell] that runs commands beside its shell, as Git does, and
/// keeps each.
class _GitShell extends _AgentFilesShell implements CommandCapable {
  final ran = <String>[];

  @override
  Stream<String> run(String command, {bool pty = false}) {
    ran.add(command);
    return Stream.fromIterable(const []);
  }
}

/// A host of the default profile, which [theirs] is not in.
const mine = HostProfile(
  id: 'mine',
  label: 'my own box',
  host: '127.0.0.2',
  port: 1,
  username: 'me',
);

/// Another of [theirs]'s profile, the one its sidebar falls back to.
const other = HostProfile(
  id: 'other',
  label: 'other box',
  host: '127.0.0.3',
  port: 1,
  username: 'you',
  profileId: work,
);

/// [_AgentShell] whose host has a tmux that keeps what is made in it.
class _TmuxAgentShell extends _AgentShell {
  final tmux = <String>[];

  /// What was typed into a session, one command each.
  final typed = <String>[];

  /// The shell never reaches its prompt.
  bool busy = false;

  /// When set, `load-buffer` waits for this before answering.
  Completer<String>? waitToType;

  /// tmux makes no session.
  bool full = false;

  /// The sessions' `@jeansh-project`.
  final bound = <String, String>{};

  @override
  Future<CommandChannel> open(String command) async {
    final String answer;
    if (command.contains('list-sessions')) {
      answer = [for (final name in tmux) '$name/${bound[name] ?? ''} ']
          .join('\n');
    } else if (command.contains('new-session -d') && full) {
      answer = 'no space left';
    } else if (command.contains('set-option') &&
        command.contains('@jeansh-project')) {
      final m = RegExp(r"sh '([^']+)' '([^']*)'$").firstMatch(command)!;
      bound[m[1]!] = m[2]!;
      answer = 'ok';
    } else if (command.contains('new-session -d')) {
      tmux.add(RegExp(r"'(ade_[^']+)'").firstMatch(command)!.group(1)!);
      answer = 'ok';
    } else if (command.contains('jeansh-command:done')) {
      answer = 'jeansh-command:yes\njeansh-command:done';
    } else if (command.contains('load-buffer')) {
      typed.add(command.substring(command.indexOf("' sh ") + 5));
      if (waitToType case final wait?) {
        return (
          output: Stream.fromFuture(wait.future.then(utf8.encode)),
          write: (Uint8List _) {},
          close: () {},
        );
      }
      answer = busy ? 'busy' : 'ok';
    } else {
      return super.open(command);
    }
    return (
      output: Stream.value(utf8.encode(answer)),
      write: (Uint8List _) {},
      close: () {},
    );
  }
}

/// [_AgentShell] that a chat of its own reads and talks to.
class _ChatShell extends _FilesShell implements ChannelCapable {
  /// The one session `claude agents --json` lists.
  final row = <String, Object?>{};

  /// What follows the watched session's transcript, and the chat's own
  /// `claude -p`.
  StreamController<Uint8List>? transcript;
  StreamController<Uint8List>? own;

  static void say(StreamController<Uint8List>? to, Map<String, dynamic> e) =>
      to!.add(utf8.encode('${jsonEncode(e)}\n'));

  @override
  Future<CommandChannel> open(String command) async {
    Stream<Uint8List> once(String text) => Stream.value(utf8.encode(text));
    final Stream<Uint8List> output;
    if (command.contains('control_request')) {
      output = once('');
    } else if (command.contains('--resume')) {
      output = (own = StreamController<Uint8List>()).stream;
    } else if (command.contains('agents --json')) {
      output = once(jsonEncode([if (row.isNotEmpty) row]));
    } else if (command.contains(' -f ')) {
      output = (transcript = StreamController<Uint8List>()).stream;
    } else if (command.contains('.jsonl')) {
      output = once('0\n');
    } else {
      output = once('');
    }
    return (output: output, write: (Uint8List _) {}, close: () {});
  }
}

/// [_TmuxAgentShell] that keeps every command the host was asked.
class _CountingShell extends _TmuxAgentShell {
  final ran = <String>[];

  @override
  Future<CommandChannel> open(String command) {
    ran.add(command);
    return super.open(command);
  }
}

/// The frames the app draws in a minute in which the test does nothing.
Future<int> _framesInAMinute(WidgetTester tester) async {
  var frames = 0;
  var counting = true;
  tester.binding.addPersistentFrameCallback((_) {
    if (counting) frames++;
  });
  for (var i = 0; i < 600; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  counting = false;
  return frames;
}

/// [_AgentShell] with files to read, so the card has its panel.
class _AgentFilesShell extends _AgentShell implements FileBrowseCapable {
  final files = FakeFileBrowser();

  @override
  FileBrowser openFileBrowser() => files;
}

/// [_AgentShell] whose files are another browser each time, one closed or on
/// a connection that is down taking nothing.
class _FreshFilesShell extends _AgentShell implements FileBrowseCapable {
  final made = <_Closing>[];

  /// While set, an upload waits for it.
  Completer<void>? hold;

  /// Every command any connection ran.
  final ran = <String>[];

  @override
  Future<CommandChannel> open(String command) {
    ran.add(command);
    return super.open(command);
  }

  ValueNotifier<SessionStatus> get state =>
      status as ValueNotifier<SessionStatus>;

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async {
    state.value = SessionStatus.connected;
    return this;
  }

  @override
  FileBrowser openFileBrowser() {
    final files = _Closing(
      () => state.value != SessionStatus.connected,
      () => hold?.future,
    );
    made.add(files);
    return files;
  }
}

class _Closing extends FakeFileBrowser {
  _Closing(this.down, this.held);
  final bool Function() down;
  final Future<void>? Function() held;

  @override
  Future<void> upload(
    String localPath,
    String path, {
    bool replace = false,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  }) async {
    await held();
    if (closed || down()) {
      throw const FileBrowserException('Connection closed.');
    }
    await super.upload(
      localPath,
      path,
      replace: replace,
      onProgress: onProgress,
      cancel: cancel,
    );
  }
}

/// A workspace with the agents `one` and `two` in one project.
Map<String, dynamic> _shop() => {
  'v': 2,
  'id': 'shop',
  'name': 'shop',
  'projects': [
    {
      'id': 'api',
      'name': 'api',
      'path': '/srv/api',
      'tabs': [
        {'id': 'one', 'name': 'one', 'session': 'a'},
        {'id': 'two', 'name': 'two', 'session': 'b'},
      ],
    },
  ],
  'updated': 'u0',
  'by': 'x',
};

/// What the agent attached last says: it read a file and has a sub-agent.
Future<void> _readAndDelegate(WidgetTester tester, _AgentShell shell) async {
  var seq = 0;
  void ev(Map<String, dynamic> e) => shell.attached.single.add(
    utf8.encode('${jsonEncode({'seq': seq++, 'ev': e})}\n'),
  );
  ev({'relay': 'attached'});
  ev({'relay': 'live'});
  ev({
    'type': 'assistant',
    'message': {
      'content': [
        {
          'type': 'tool_use',
          'id': 'r1',
          'name': 'Read',
          'input': {'file_path': '/home/me/notes.txt'},
        },
        {
          'type': 'tool_use',
          'id': 'a1',
          'name': 'Agent',
          'input': {'subagent_type': 'Explore', 'prompt': 'look'},
        },
      ],
    },
  });
  ev({
    'type': 'user',
    'message': {
      'content': [
        {'type': 'tool_result', 'tool_use_id': 'r1', 'content': 'ok'},
      ],
    },
  });
  await _settle(tester);
}

/// The app with [theirs] in Agent mode, its workspace as last read, so the
/// sidebar lists the agents without connecting.
Future<_AgentShell> _startAgents(
  WidgetTester tester, {
  Map<String, dynamic>? workspace,
  _AgentShell? as,
  bool connect = true,
  bool read = true,
  String profile = work,
  List<HostProfile> also = const [],
  FakeWindows? windows,
}) async {
  FlutterSecureStorage.setMockInitialValues({});
  SharedPreferences.setMockInitialValues({
    ..._prefs(active: profile),
    'sshbox.hosts.v1': jsonEncode([
      for (final host in [...also, theirs])
        host.copyWith(agentMode: true).toJson(),
    ]),
    HomeStore.key: jsonEncode({
      'picked': <String, String>{},
      'hosts': {
        theirs.id: {
          'ws': 'shop',
          'open': <String, String>{},
          if (read) 'cache': [workspace ?? _shop()],
        },
      },
    }),
  });
  final shell = as ?? _AgentShell();
  if (workspace != null) shell.host.files['shop'] = workspace;
  await _start(
    tester,
    shell,
    windows: windows,
    ensure: (_, _) async =>
        const AgentInstall.installed(path: '/h/jeansh-agent', version: '1.0.1'),
  );
  // An agent's rows are drawn over the sidebar's own connection.
  final home = tester.widget<V2Shell>(find.byType(V2Shell)).home;
  if (connect) {
    unawaited(home.ensureConnected(tester.element(find.byType(V2Shell))));
    await _settle(tester);
  }
  await _onMachine(tester);
  return shell;
}

/// The sidebar on the machine picked rather than on Home.
Future<void> _onMachine(WidgetTester tester) async {
  tester.widget<V2Shell>(find.byType(V2Shell)).controller!.showPlace();
  await _settle(tester);
}

Finder _agentRow(String name) => find.byWidgetPredicate(
  (w) => w is SidebarRow && w.logName == 'Agent' && w.label == name,
);

Future<void> _openRow(WidgetTester tester, String name) async {
  await tester.tap(_agentRow(name));
  await _settle(tester);
}

AgentWorkspaceView _view(WidgetTester tester) =>
    tester.widget(find.byType(AgentWorkspaceView, skipOffstage: false));

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEh'
  'QGAhKmMIQAAAABJRU5ErkJggg==',
);

class _BareNotifications extends FlutterLocalNotificationsPlatform {}

const work = 'work';

const theirs = HostProfile(
  id: 'theirs',
  label: 'work box',
  host: '127.0.0.1',
  port: 1,
  username: 'you',
  profileId: work,
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Map<String, Object> _prefs({String active = defaultProfileId}) => {
  'sshbox.telemetry.notice': true,
  // A tablet, as a test is by default, keeps its sidebar open.
  V2Shell.dockedKey: true,
  'sshbox.hosts.v1': jsonEncode([theirs.toJson()]),
  ProfileStore.storageKey: jsonEncode({
    'active': active,
    'profiles': [
      Profile.personal.toJson(),
      const Profile(id: work, name: 'Work').toJson(),
    ],
  }),
};

Future<void> _start(
  WidgetTester tester,
  _Shell shell, {
  AgentEnsure? ensure,
  SessionTransport Function()? make,
  // Set, the app can open more windows than the one.
  FakeWindows? windows,
}) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  profileStore.reset();
  // main() does this before the app is run.
  await profileStore.load();
  FlutterLocalNotificationsPlatform.instance = _BareNotifications();
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('com.llfbandit.app_links/messages'),
    (_) async => null,
  );
  messenger.setMockStreamHandler(
    const EventChannel('com.llfbandit.app_links/events'),
    MockStreamHandler.inline(onListen: (_, _) {}),
  );
  final views = <int, ExtraView>{};
  await tester.pumpWidget(
    SshboxApp(
      key: UniqueKey(),
      agentEnsure: ensure,
      windows: windows,
      multiWindow: windows != null,
      viewOf: windows == null
          ? null
          : (id) => id == 0
                ? tester.view
                : views.putIfAbsent(
                    id,
                    () => ExtraView(tester.view, viewId: id),
                  ),
      transport: (_, banner) {
        if (shell is _Noting) shell.banner = banner;
        return make?.call() ?? shell;
      },
    ),
    wrapWithView: windows == null,
  );
  await _settle(tester);
}

/// [key] with the platform's modifiers held.
Future<void> _chord(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool shift = false,
  bool repeat = false,
}) async {
  final modifier = defaultTargetPlatform == TargetPlatform.macOS
      ? LogicalKeyboardKey.metaLeft
      : LogicalKeyboardKey.controlLeft;
  await tester.sendKeyDownEvent(modifier);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyDownEvent(key);
  if (repeat) await tester.sendKeyRepeatEvent(key);
  await tester.sendKeyUpEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(modifier);
  await _settle(tester);
}

final _palette = find.byKey(paletteKey);
final _files = find.byKey(FilesModeBody.bodyKey);

Future<void> _escape(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  await _settle(tester);
}

Future<void> _openTerminal(WidgetTester tester) async {
  await _tapMachine(tester);
  await _settle(tester);
  await tester.tap(find.byType(TerminalView));
  await _settle(tester);
}

NavigatorState _navigator(WidgetTester tester) =>
    tester.state<NavigatorState>(find.byType(Navigator).first);

SessionManager _sessions(WidgetTester tester) =>
    tester.widget<V2Shell>(find.byType(V2Shell, skipOffstage: false)).sessions;

/// The tabs open that are not shells.
List<String> _listed(WidgetTester tester) => [
  for (final tab in shellTabs(_sessions(tester)))
    if (!tab.terminal) tab.label,
];

/// The icon button the sidebar or the strip names [tooltip].
Finder _button(String tooltip) =>
    find.byWidgetPredicate((w) => w is TuiIconButton && w.tooltip == tooltip);

String _chordName(String letter) =>
    defaultTargetPlatform == TargetPlatform.macOS ? '⌘$letter' : 'Ctrl+$letter';

/// ⌘B on a Mac, Ctrl+Shift+B elsewhere.
Future<void> _sidebarChord(WidgetTester tester) => _chord(
  tester,
  LogicalKeyboardKey.keyB,
  shift: defaultTargetPlatform != TargetPlatform.macOS,
);

/// The app with its sidebar left hidden, the work profile showing.
Future<void> _startHidden(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({
    ..._prefs(active: work),
    V2Shell.collapsedKey: true,
    V2Shell.dockedKey: false,
  });
  await _start(tester, _Shell());
}

/// The sidebar's gear.
Future<void> _gear(WidgetTester tester) async {
  await tester.tap(
    find.byWidgetPredicate(
      (w) => w is TuiIconButton && w.tooltip == 'Settings',
    ),
  );
  await _settle(tester);
}

/// Home's way to this machine's own shell, scrolled to first: on a page with
/// nothing saved it is under the welcome's cards.
Future<void> _tapMachine(WidgetTester tester) async {
  final card = find.descendant(
    of: find.byType(HostsPage),
    matching: find.text('This machine'),
  );
  await tester.ensureVisible(card);
  await tester.pump();
  await tester.tap(card);
}

void main() {
  // One for the run, and shut by the right panel where a test opens it.
  setUp(agentLayout.reset);

  setUp(() => SharedPreferences.setMockInitialValues(_prefs()));
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  // The Local shell as a plain one, which [_Shell] is.
  setUp(() => localTmux.value = (on: false, path: ''));
  tearDown(() => localTmux.value = (on: true, path: ''));
  tearDown(profileStore.reset);

  testWidgets(
    '⌘K opens the palette, ⌘⇧F the files, and a page over the tabs keeps '
    'them and ⌘P',
    (tester) async {
      await _start(tester, _Shell());
      await _chord(tester, LogicalKeyboardKey.keyK, repeat: true);
      expect(_palette, findsOneWidget);
      await _escape(tester);
      // Files is beside a tab alone.
      aTabBeside(_sessions(tester), theirs);
      await _settle(tester);
      await _chord(tester, LogicalKeyboardKey.keyF, shift: true);
      expect(_files, findsOneWidget);

      // Settings is a tab, and keeps them too.
      await _chord(tester, LogicalKeyboardKey.comma);
      expect(find.byType(SettingsPage), findsOneWidget);
      await _chord(tester, LogicalKeyboardKey.keyK);
      expect(_palette, findsOneWidget);
      await _escape(tester);

      unawaited(
        _navigator(tester).push<void>(
          MaterialPageRoute(builder: (_) => const Scaffold(body: Text('over'))),
        ),
      );
      await _settle(tester);
      await _chord(tester, LogicalKeyboardKey.keyK);
      expect(_palette, findsNothing);
      await _chord(tester, LogicalKeyboardKey.keyP);
      expect(find.byKey(machinePickerKey), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'in Rich text the link chord is the editor\'s, and ⌘P still the picker\'s',
    (tester) async {
      // A store of this test's own: the shared one remembers a future of the
      // test before, which never completes under this one's clock.
      DraftStore.shared = DraftStore(InMemorySecretStore());
      final shell = _FilesShell();
      shell.files.contents['/home/me/README.md'] = 'read me\n';
      await _start(tester, shell);
      await _openTerminal(tester);
      final sessions = _sessions(tester);
      sessions.openFile(sessions.sessions.single.id, '/home/me/README.md');
      await _settle(tester);
      final rich = find.descendant(
        of: find.byType(MarkdownRichEditor),
        matching: find.byType(EditableText),
      );
      await tester.showKeyboard(rich);
      tester.widget<EditableText>(rich).controller.selection =
          const TextSelection(baseOffset: 0, extentOffset: 4);
      await _settle(tester);

      await _chord(tester, LogicalKeyboardKey.keyK);
      expect(_palette, findsNothing);
      expect(find.byType(TuiDialog), findsOneWidget, reason: 'the link');
      await _escape(tester);
      await tester.showKeyboard(rich);
      await _chord(tester, LogicalKeyboardKey.keyP);
      expect(find.byKey(machinePickerKey), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }),
  );

  testWidgets(
    'on Linux a terminal keeps Ctrl+P and Ctrl+K, and Ctrl+Shift+P opens the '
    'palette from it',
    (tester) async {
      final shell = _Shell();
      await _start(tester, shell);
      await _chord(tester, LogicalKeyboardKey.keyK);
      expect(_palette, findsOneWidget);
      await _escape(tester);

      await _openTerminal(tester);
      shell.sent.clear();
      await _chord(tester, LogicalKeyboardKey.keyP);
      await _chord(tester, LogicalKeyboardKey.keyK);
      expect(_palette, findsNothing);
      expect(find.byKey(machinePickerKey), findsNothing);
      expect(shell.sent, ['\x10', '\x0b']);
      await _chord(tester, LogicalKeyboardKey.keyP, shift: true);
      expect(_palette, findsOneWidget);
      await _escape(tester);
      await _chord(tester, LogicalKeyboardKey.keyF, shift: true);
      expect(_files, findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    '⌘O and ⌘P open the picker, once, and Esc closes it; ⌘K is the palette',
    (tester) async {
      await _start(tester, _Shell());
      final picker = find.byKey(machinePickerKey);
      await _chord(tester, LogicalKeyboardKey.keyO);
      await _chord(tester, LogicalKeyboardKey.keyO);
      expect(picker, findsOneWidget);
      expect(_palette, findsNothing);
      await _escape(tester);
      expect(picker, findsNothing);

      await _chord(tester, LogicalKeyboardKey.keyP);
      await _chord(tester, LogicalKeyboardKey.keyP, repeat: true);
      expect(picker, findsOneWidget);
      expect(_palette, findsNothing);
      await _escape(tester);
      expect(picker, findsNothing);

      // On Settings, a tab, it opens too.
      await _chord(tester, LogicalKeyboardKey.comma);
      expect(find.byType(SettingsPage), findsOneWidget);
      await _chord(tester, LogicalKeyboardKey.keyP);
      expect(picker, findsOneWidget);
      await _escape(tester);

      await _chord(tester, LogicalKeyboardKey.keyK);
      expect(_palette, findsOneWidget);
      expect(picker, findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }),
  );

  testWidgets(
    "the sidebar's search icon opens the palette",
    (tester) async {
      await _start(tester, _Shell());
      final search = _button('Search ${_chordName('K')}');
      // At the right of the sidebar's title row.
      expect(tester.getRect(search).right, lessThanOrEqualTo(V2Shell.width));
      expect(tester.getRect(search).left, greaterThan(V2Shell.width / 2));

      await tester.tap(search);
      await _settle(tester);
      expect(_palette, findsOneWidget);
      expect(tester.widget<TuiIconButton>(search).color, isNotNull);
      expect(find.byKey(machinePickerKey), findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }),
  );

  testWidgets(
    '⌘B on a Mac, Ctrl+Shift+B elsewhere, hides and shows the sidebar',
    (tester) async {
      await _start(tester, _Shell());
      expect(find.byType(PlaceField), findsOneWidget);
      await _sidebarChord(tester);
      expect(find.byType(PlaceField), findsNothing);
      await _sidebarChord(tester);
      expect(find.byType(PlaceField), findsOneWidget);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }),
  );

  testWidgets(
    'on Linux a terminal keeps Ctrl+B, and Ctrl+Shift+B hides the sidebar '
    'from it',
    (tester) async {
      final shell = _Shell();
      await _start(tester, shell);
      await _openTerminal(tester);
      shell.sent.clear();
      await _chord(tester, LogicalKeyboardKey.keyB);
      expect(find.byType(PlaceField), findsOneWidget);
      expect(shell.sent, ['\x02']);
      await _sidebarChord(tester);
      expect(find.byType(PlaceField), findsNothing);
      expect(shell.sent, ['\x02']);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'on an agent\'s tab Ctrl+Shift+B is the view\'s, not the sidebar\'s',
    (tester) async {
      await _startAgents(tester);
      await _openRow(tester, 'one');
      expect(find.byType(AgentWorkspaceView), findsOneWidget);
      await _sidebarChord(tester);
      expect(find.byType(PlaceField), findsOneWidget);
    },
    // A tablet with a keyboard takes the same chord.
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'a hidden sidebar comes over the page for ⌘O, the picker under its field',
    (tester) async {
      await _startHidden(tester);
      expect(find.byType(PlaceField), findsNothing);
      await _chord(tester, LogicalKeyboardKey.keyO);
      final picker = find.byKey(machinePickerKey);
      expect(picker, findsOneWidget);
      expect(
        tester.getTopLeft(picker).dy,
        greaterThan(tester.getRect(find.byType(PlaceField)).bottom - 1),
      );
      // Esc closes the picker, then the sidebar under it.
      await _escape(tester);
      expect(picker, findsNothing);
      expect(find.byType(PlaceField), findsOneWidget);
      await _escape(tester);
      expect(find.byType(PlaceField), findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.linux,
    }),
  );

  testWidgets('a short window, as a phone on its side, keeps the gear in the '
      'sidebar over the page', (tester) async {
    await _startHidden(tester);
    tester.view.physicalSize = const Size(800, 360);
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Show sidebar'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(_button('Settings')).bottom, lessThanOrEqualTo(360));
    expect(
      tester.getRect(find.byType(PlaceField)).top,
      greaterThanOrEqualTo(0),
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('on Linux a terminal keeps Ctrl+O', (tester) async {
    final shell = _Shell();
    await _start(tester, shell);
    await _openTerminal(tester);
    shell.sent.clear();
    await _chord(tester, LogicalKeyboardKey.keyO);
    expect(find.byKey(machinePickerKey), findsNothing);
    expect(shell.sent, ['\x0f']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets("a host picked in the palette opens in the window's tabs", (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(_prefs(active: work));
    await _start(tester, _Shell());
    await _chord(tester, LogicalKeyboardKey.keyK);
    await tester.enterText(find.byType(TextField), 'work box');
    await _settle(tester);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(find.byType(TerminalView), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets("what the sidebar opens shows in its host's agent page, a tab "
      'here, and its connection is one of its own', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(_prefs(active: work));
    await _start(tester, _Shell());
    final shell = tester.widget<V2Shell>(find.byType(V2Shell));

    // jeansh-agent cannot be looked for over this stand-in: no link.
    final made = shell.home.connect(
      tester.element(find.byType(V2Shell)),
      theirs,
    );
    await _settle(tester);
    expect(await made, isNull);
    await tester.pump(const Duration(seconds: 6));

    final focus = AgentFocus(workspace: 'shop', project: 'api');
    shell.onOpenAgent(theirs, focus);
    await _settle(tester);
    final page = tester.widget<AgentWindowPage>(find.byType(AgentWindowPage));
    expect(page.host.id, 'theirs');
    expect(page.focus!.value, same(focus));
    // A tab of this window: no page over it.
    expect(_navigator(tester).canPop(), isFalse);

    // "Open in Git" there: the sidebar's Git mode.
    page.onOpenGit!('shop', 'api', null);
    await _settle(tester);
    await tester.pump(const Duration(seconds: 6));
    expect(find.byKey(GitModeBody.bodyKey), findsOneWidget);

    // "Open in Database tab" on an agent's card: a query tab holding the
    // statement; Redis has no box to hold one, so it is copied.
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    page.onOpenDatabase!(
      const DbConnection(
        id: 'shop',
        kind: DbKind.postgres,
        hostId: 'theirs',
        port: 5432,
      ),
      'DELETE FROM carts',
      run: false,
    );
    await _settle(tester);
    final tab = _sessions(tester).activeDb!;
    expect(tab.view, isA<QueryTabView>());
    expect(tab.draft, 'DELETE FROM carts');
    expect((tab.view! as QueryTabView).runOnce, false);
    expect(tab.title, startsWith('PostgreSQL on '));
    page.onOpenDatabase!(
      const DbConnection(
        id: 'cache',
        kind: DbKind.redis,
        hostId: 'gone',
        port: 6379,
        name: 'sessions',
      ),
      'DEL a',
      run: false,
    );
    await _settle(tester);
    expect(_sessions(tester).activeDb!.title, 'sessions');
    expect(_sessions(tester).activeDb!.view, isNull);
    expect(copied, ['DEL a']);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  });

  group('what the sidebar opens where no shell is', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

    setUp(() => SharedPreferences.setMockInitialValues(_prefs(active: work)));
    setUp(() => DraftStore.shared = DraftStore(InMemorySecretStore()));

    V2Shell window(WidgetTester tester) =>
        tester.widget<V2Shell>(find.byType(V2Shell, skipOffstage: false));
    void pick(WidgetTester tester, String path) =>
        window(tester).onOpenFile(theirs, path);
    void diff(WidgetTester tester) => window(tester).onOpenDiff(
      theirs,
      GitDiff(
        key: '/srv/api:main.go',
        title: 'main.go · diff',
        subtitle: 'main.go · api',
        read: () async => '',
      ),
    );
    List<bool> terminals(WidgetTester tester) => [
      for (final tab in shellTabs(_sessions(tester))) tab.terminal,
    ];
    Future<void> end(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }

    testWidgets('a file opens in a tab of its own, with no shell, and the '
        'connection goes with the last one', (tester) async {
      final shell = _Noting();
      await _start(tester, shell);
      FileEditorPage page() =>
          tester.widget<FileEditorPage>(find.byType(FileEditorPage));

      window(
        tester,
      ).onOpenFile(theirs, '/home/me/notes.txt', line: 2, highlight: 'second');
      await _settle(tester);
      expect(page().path, '/home/me/notes.txt');
      expect(page().line, 2);
      expect(page().highlight, 'second');
      expect(terminals(tester), [false]);
      expect(find.byType(TerminalView, skipOffstage: false), findsNothing);
      final session = _sessions(tester).sessions.single;
      expect(session.filesOnly, isTrue);

      pick(tester, '/home/me/dev/main.dart');
      await _settle(tester);
      expect(page().path, '/home/me/dev/main.dart');
      expect(page().highlight, isNull);
      expect(_sessions(tester).sessions.single, same(session));
      expect(shell.shells, [false], reason: 'one connection, no shell asked');

      // Asked to show its terminal, which it has not: its last tab instead.
      _sessions(tester).select(session.id);
      await _settle(tester);
      expect(_sessions(tester).activeKind, TabKind.file);
      expect(page().path, '/home/me/dev/main.dart');

      _sessions(tester).closeFile(session.id, '/home/me/dev/main.dart');
      await _settle(tester);
      expect(_sessions(tester).sessions.single, same(session));
      expect(page().path, '/home/me/notes.txt');
      _sessions(tester).closeFile(session.id, '/home/me/notes.txt');
      await _settle(tester);
      expect(_sessions(tester).sessions, isEmpty);
      expect(find.byType(FileEditorPage, skipOffstage: false), findsNothing);
      await end(tester);
    }, variant: mac);

    testWidgets('asked for twice before the connection is up, there is one '
        'connection and one tab', (tester) async {
      final shell = _Noting();
      await _start(tester, shell);
      // A double-click whose second press lands on "Open full".
      pick(tester, '/home/me/notes.txt');
      pick(tester, '/home/me/notes.txt');
      await _settle(tester);
      expect(shell.shells, [false]);
      expect(_sessions(tester).sessions.single.openFiles, [
        '/home/me/notes.txt',
      ]);
      expect(terminals(tester), [false]);

      // Negative: the finished connection is not handed out again.
      _sessions(
        tester,
      ).closeFile(_sessions(tester).sessions.single.id, '/home/me/notes.txt');
      await _settle(tester);
      expect(_sessions(tester).sessions, isEmpty);
      pick(tester, '/home/me/notes.txt');
      await _settle(tester);
      expect(shell.shells, [false, false]);
      expect(_sessions(tester).sessions.single.openFiles, [
        '/home/me/notes.txt',
      ]);
      await end(tester);
    }, variant: mac);

    testWidgets('a diff likewise', (tester) async {
      await _start(tester, _FilesShell());
      diff(tester);
      await _settle(tester);
      expect(find.byType(GitDiffPage), findsOneWidget);
      expect(terminals(tester), [false]);
      final session = _sessions(tester).sessions.single;
      _sessions(tester).select(session.id);
      expect(_sessions(tester).activeKind, TabKind.diff);

      _sessions(tester).closeDiff(session.id, '/srv/api:main.go');
      await _settle(tester);
      expect(_sessions(tester).sessions, isEmpty);
      await end(tester);
    }, variant: mac);

    testWidgets('on a phone, ‹ under a diff goes back to the Git mode it '
        'was opened from', (tester) async {
      await _start(tester, _FilesShell());
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Git mode'));
      await _settle(tester);
      diff(tester);
      await _settle(tester);
      expect(find.byType(GitDiffPage), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Back to modes'));
      await _settle(tester);
      expect(find.byType(GitDiffPage), findsNothing);
      expect(find.byKey(GitModeBody.bodyKey), findsOneWidget);
      await end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('a card tap or a typed path opens a shell of its own', (
      tester,
    ) async {
      final shell = _Noting();
      await _start(tester, shell);
      pick(tester, '/home/me/notes.txt');
      await _settle(tester);
      expect(_sessions(tester).resume(theirs.id), isNull);

      window(tester).fileActions!.typePath(theirs, '/srv/api');
      await _settle(tester);
      expect(shell.sent, contains('/srv/api '));
      expect(shell.shells, [false, true]);
      expect(terminals(tester), [false, true]);
      await end(tester);
    }, variant: mac);

    testWidgets('Save root writes the saved host, and the sessions on it', (
      tester,
    ) async {
      await _start(tester, _Noting());
      final actions = window(tester).fileActions!;
      actions.openTerminal(theirs, '/tmp');
      await _settle(tester);

      await actions.saveRoot(theirs, '/srv/api');

      expect(_sessions(tester).sessions.single.host.fileRoot, '/srv/api');
      final saved = (await HostRepository(InMemorySecretStore()).load()).single;
      expect(saved.fileRoot, '/srv/api');
      expect(saved.label, theirs.label);
      await expectLater(
        actions.saveRoot(theirs.copyWith(id: 'gone'), '/srv'),
        throwsStateError,
      );
      await end(tester);
    }, variant: mac);

    testWidgets('a dropped connection is made again for the next file, and '
        'one that cannot be keeps its tabs', (tester) async {
      final shell = _Noting();
      await _start(tester, shell);
      pick(tester, '/home/me/notes.txt');
      await _settle(tester);
      final session = _sessions(tester).sessions.single;

      shell.state.value = SessionStatus.closed;
      await _settle(tester);
      expect(find.byType(FileEditorPage), findsOneWidget);
      pick(tester, '/home/me/dev/main.dart');
      await _settle(tester);
      expect(_sessions(tester).sessions.single, same(session));
      expect(shell.shells, [false, false]);
      expect(session.openFiles, hasLength(2));

      shell
        ..state.value = SessionStatus.closed
        ..refuse = true;
      await _settle(tester);
      pick(tester, '/home/me/notes.txt');
      await _settle(tester);
      expect(find.textContaining('No route'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await _settle(tester);
      expect(_sessions(tester).sessions.single, same(session));
      expect(session.openFiles, hasLength(2));
      expect(find.byType(FileEditorPage), findsOneWidget);
      await end(tester);
    }, variant: mac);

    testWidgets('a file tab whose connection dropped offers Reconnect, its '
        'Close tab moved to the menu', (tester) async {
      final shell = _Noting();
      await _start(tester, shell);
      pick(tester, '/home/me/notes.txt');
      await _settle(tester);
      expect(find.byTooltip('Reconnect'), findsNothing);

      shell.state.value = SessionStatus.closed;
      await _settle(tester);
      await tester.tap(
        find.text(' · notes.txt'),
        buttons: kSecondaryMouseButton,
      );
      await _settle(tester);
      expect(find.text('Close tab'), findsOneWidget);
      await tester.tapAt(const Offset(1100, 700));
      await _settle(tester);

      await tester.tap(find.byTooltip('Reconnect'));
      await _settle(tester);
      expect(shell.shells, [false, false]);
      expect(_sessions(tester).sessions.single.isConnected, isTrue);
      expect(find.byTooltip('Reconnect'), findsNothing);
      await end(tester);
    }, variant: mac);

    testWidgets('a file tab opened from the sidebar on a files-only session '
        'offers Reconnect when the connection is lost', (tester) async {
      final shell = _Noting();
      await _start(tester, shell);
      // Beside a shell, Reconnect is the shell tab's alone.
      window(tester).fileActions!.openTerminal(theirs, '/tmp');
      await _settle(tester);
      pick(tester, '/home/me/notes.txt');
      await _settle(tester);
      shell.state.value = SessionStatus.closed;
      await _settle(tester);
      expect(find.byTooltip('Reconnect'), findsOneWidget);

      _sessions(tester).close(_sessions(tester).sessions.single.id);
      await _settle(tester);
      pick(tester, '/home/me/notes.txt');
      await _settle(tester);
      expect(_sessions(tester).sessions.single.filesOnly, isTrue);
      shell.state.value = SessionStatus.closed;
      await _settle(tester);
      await tester.tap(find.byTooltip('Reconnect'));
      await _settle(tester);
      expect(shell.shells, [true, false, false]);
      expect(_sessions(tester).sessions.single.isConnected, isTrue);
      await end(tester);
    }, variant: mac);

    testWidgets('on a phone the bar under a file tab offers Reconnect, over '
        'the keyboard too', (tester) async {
      final shell = _Noting();
      await _start(tester, shell);
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      pick(tester, '/home/me/notes.txt');
      await _settle(tester);

      shell.state.value = SessionStatus.closed;
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await _settle(tester);

      await tester.tap(find.bySemanticsLabel('Reconnect'));
      await _settle(tester);
      expect(shell.shells, [false, false]);
      expect(_sessions(tester).sessions.single.isConnected, isTrue);
      await end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('Android Back closes an image tab and the "Connect" '
        'placeholder', (tester) async {
      Future<void> phone(_Noting shell) async {
        await _start(tester, shell);
        tester.view.physicalSize = const Size(400, 800);
        await _settle(tester);
      }

      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await _settle(tester);
      }

      // Android's own channel answers once real time runs, below.
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('sshbox/share'),
        (_) async => null,
      );
      await phone(_Noting()..files.binary['/home/me/pic.png'] = _png);
      pick(tester, '/home/me/pic.png');
      await _settle(tester);
      // The image's copy and decode are real file work.
      for (
        var i = 0;
        i < 100 && find.byType(InteractiveViewer).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await back();
      expect(_sessions(tester).sessions, isEmpty);

      // Brought back with no connection to be had, a file tab is Connect.
      pick(tester, '/home/me/notes.txt');
      await _settle(tester);
      await phone(_Noting()..refuse = true);
      _sessions(tester).select(_sessions(tester).sessions.single.id);
      await _settle(tester);
      // The connect sheet, which failed.
      await tester.tapAt(const Offset(10, 10));
      await _settle(tester);
      expect(find.text('Connect'), findsOneWidget);
      await back();
      expect(_sessions(tester).sessions, isEmpty);
      await end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('a file comes back after a restart with no shell, and connects '
        'when it shows', (tester) async {
      await _start(tester, _Noting());
      pick(tester, '/home/me/notes.txt');
      await _settle(tester);

      final shell = _Noting()..refuse = true;
      await _start(tester, shell);
      final session = _sessions(tester).sessions.single;
      expect(session.filesOnly, isTrue);
      expect(terminals(tester), [false]);

      _sessions(tester).select(session.id);
      await _settle(tester);
      // Its sheet, which fails; put away, the tab offers it again.
      await tester.tapAt(const Offset(10, 10));
      await _settle(tester);
      expect(find.byType(FileEditorPage), findsNothing);

      shell.refuse = false;
      await tester.tap(find.text('Connect'));
      await _settle(tester);
      expect(find.byType(FileEditorPage), findsOneWidget);
      expect(shell.shells, [false]);
      expect(terminals(tester), [false]);
      await end(tester);
    }, variant: mac);

    testWidgets('a sign-in shows in a tab of its own, then the file; one that '
        'drops back to it offers it again', (tester) async {
      WebViewPlatform.instance = FakeWebViewPlatform();
      final shell = _Noting()..signIn = Completer();
      await _start(tester, shell);
      Future<void> openLink() async {
        await tester.tap(find.bySemanticsLabel('Open link'));
        await _settle(tester);
      }

      pick(tester, '/home/me/notes.txt');
      await _settle(tester);
      await openLink();
      var session = _sessions(tester).sessions.single;
      expect(_sessions(tester).activeKind, TabKind.web);
      expect(session.openFiles, ['/home/me/notes.txt']);

      // Its file's tab says it is waiting, with nothing to press.
      _sessions(tester).openFile(session.id, '/home/me/notes.txt');
      await _settle(tester);
      expect(find.text('Connecting…'), findsOneWidget);
      _sessions(tester).openWeb(session.id, session.webTabs.single.url);
      await _settle(tester);

      shell.signIn!.complete();
      await _settle(tester);
      expect(session.webTabs, isEmpty);
      expect(_sessions(tester).activeKind, TabKind.file);
      expect(find.byType(FileEditorPage), findsOneWidget);

      // Brought back after a restart, its tab asks for the sign-in again.
      shell.signIn = Completer();
      await _start(tester, shell);
      session = _sessions(tester).sessions.single;
      _sessions(tester).select(session.id);
      await _settle(tester);
      // Its sheet put away, the tab's button asks again.
      await tester.tapAt(const Offset(10, 10));
      await _settle(tester);
      await tester.tap(find.text('Connect'));
      await _settle(tester);
      await openLink();
      expect(_sessions(tester).activeKind, TabKind.web);
      shell.signIn!.complete();
      await _settle(tester);
      expect(find.byType(FileEditorPage), findsOneWidget);

      // Dropped, then picked from Files again: the same once more.
      shell
        ..signIn = Completer()
        ..state.value = SessionStatus.closed;
      await _settle(tester);
      pick(tester, '/home/me/dev/main.dart');
      await _settle(tester);
      await openLink();
      expect(_sessions(tester).activeKind, TabKind.web);
      expect(_sessions(tester).sessions.single, same(session));
      shell.signIn!.complete();
      await _settle(tester);
      expect(session.isConnected, isTrue);
      expect(find.byType(FileEditorPage), findsOneWidget);
      await end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('a diff alone is not brought back', (tester) async {
      await _start(tester, _FilesShell());
      diff(tester);
      await _settle(tester);

      await _start(tester, _FilesShell());
      expect(_sessions(tester).sessions, isEmpty);
      await end(tester);
    }, variant: mac);

    testWidgets('one with no tab left to show has Hosts instead', (
      tester,
    ) async {
      await _start(tester, _Noting());
      final sessions = _sessions(tester);
      final session = sessions.create(theirs, filesOnly: true);
      sessions.add(session);
      sessions.select(session.id);
      expect(sessions.activeId, isNull);

      // Nor is it the neighbour a terminal closing or moving lands on.
      for (final leave in [sessions.close, sessions.release]) {
        final next = sessions.create(theirs);
        sessions.add(next);
        expect(sessions.activeId, next.id);
        leave(next.id);
        expect(sessions.activeId, isNull);
      }
      await end(tester);
    }, variant: mac);
  });

  group('this computer in the sidebar', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

    setUp(() => SharedPreferences.setMockInitialValues(_prefs(active: work)));

    V2Shell window(WidgetTester tester) =>
        tester.widget<V2Shell>(find.byType(V2Shell, skipOffstage: false));
    List<String> hosts(WidgetTester tester) => [
      for (final session in _sessions(tester).sessions) session.host.id,
    ];
    Future<void> end(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }

    testWidgets('shows once its shell is opened, and what the sidebar opens '
        'there goes to a shell of its own, not over SSH', (tester) async {
      final shell = _Noting();
      await _start(tester, shell);
      expect(window(tester).home.host!.id, theirs.id);
      await _openTerminal(tester);
      final home = window(tester).home;
      expect(home.host!.id, localHostId);
      expect(home.host!.label, 'This machine');
      expect(find.text('This machine'), findsWidgets);

      // A host asked for takes the sidebar back, and Resume session… on the
      // Local shell's card brings this computer again.
      home.opened(theirs.id);
      await _settle(tester);
      expect(home.host!.id, theirs.id);
      final page = tester.widget<HostsPage>(
        find.byType(HostsPage, skipOffstage: false),
      );
      unawaited(page.onResumeLocal!());
      await _settle(tester);
      expect(home.host!.id, localHostId);
      _navigator(tester).pop();
      await _settle(tester);
      home.opened(theirs.id);
      final mine = home.machine!(localHostId)!;

      for (final session in [..._sessions(tester).sessions]) {
        _sessions(tester).close(session.id);
      }
      await _settle(tester);
      window(tester).onOpenFile(mine, '/home/me/notes.txt');
      await _settle(tester);
      expect(hosts(tester), [localHostId]);
      expect(shell.shells.last, isTrue);

      final tab = await window(tester)
          .onOpenGitTerminal!(mine, '/srv/api', null);
      await _settle(tester);
      expect(tab, isNotNull);
      expect(hosts(tester), [localHostId, localHostId]);
      expect(shell.sent.last, contains('/srv/api'));

      // jeansh-agent cannot be looked for over this stand-in: no link, and
      // no sheet on the way.
      final made = home.connect(tester.element(find.byType(V2Shell)), mine);
      await _settle(tester);
      expect(await made, isNull);
      expect(home.machine!('wsl:Ubuntu')!.label, 'Ubuntu');
      await end(tester);
    }, variant: mac);

    testWidgets('its menu in the picker says how to reach it, and SSH '
        'terminal there is a shell of its own', (tester) async {
      await _start(tester, _Noting());
      await _onMachine(tester);
      // The ⋯ of the machine's row, which the arrows show.
      Future<void> machineMenu() async {
        await _onMachine(tester);
        await tester.tap(find.byType(PlaceField));
        await _settle(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await _settle(tester);
        await tester.tap(
          find.byTooltip(
            'Actions for ${window(tester).home.host!.displayName}',
          ),
        );
        await _settle(tester);
      }

      // A saved host has a terminal to offer, and is not this machine.
      await machineMenu();
      expect(find.text('SSH terminal'), findsOneWidget);
      expect(find.text('Reach from other devices…'), findsNothing);
      // Out of the menu, and out of the picker.
      await tester.tapAt(const Offset(1100, 700));
      await _settle(tester);
      await tester.tapAt(const Offset(1100, 700));
      await _settle(tester);
      expect(find.byKey(machinePickerKey), findsNothing);

      await _openTerminal(tester);
      await machineMenu();
      await tester.tap(find.text('Reach from other devices…'));
      await _settle(tester);
      expect(find.textContaining('Turn on Remote Login'), findsOneWidget);
      expect(find.textContaining('Wren does not turn it on.'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await _settle(tester);
      expect(find.textContaining('Turn on Remote Login'), findsNothing);

      for (final session in [..._sessions(tester).sessions]) {
        _sessions(tester).close(session.id);
      }
      await _settle(tester);
      await machineMenu();
      await tester.tap(find.text('SSH terminal'));
      await _settle(tester);
      expect(hosts(tester), [localHostId]);
      await end(tester);
    }, variant: mac);

    testWidgets('tabs carry machine tags only when two machines are open', (
      tester,
    ) async {
      await _start(tester, _Noting());
      // A shell may be named for its host too, so the tag is found by itself.
      final tags = find.descendant(
        of: find.byType(TabStrip),
        matching: find.byKey(machineTagKey),
      );
      Finder tag(String text) =>
          find.descendant(of: tags, matching: find.text(text));
      Future<int> shellOn(HostProfile host) async {
        final session = _sessions(tester)
            .open(host, transport: (_, _) => _Noting());
        await _settle(tester);
        return session.id;
      }

      // Two tabs of one machine, and the app's own, say nothing.
      await _openTerminal(tester);
      await _chord(tester, LogicalKeyboardKey.comma);
      await shellOn(localHost().copyWith(profileId: work));
      expect(tags, findsNothing);

      Future<void> rename(int id, String title) async {
        final sessions = _sessions(tester);
        final name = sessions.sessions.firstWhere((s) => s.id == id).tmuxName;
        sessions.setTabTitle('t:$name', title);
        await _settle(tester);
      }

      // A shell called by its host's name says the machine already, so two
      // machines open and no tag: 'work box [work box]' says it twice.
      final far = await shellOn(theirs);
      expect(tags, findsNothing);
      // One called something else says it in the tag.
      await rename(far, 'build');
      expect(tag('work box'), findsOneWidget);
      final here = await shellOn(localHost().copyWith(profileId: work));
      expect(tag('local'), findsNothing);
      await rename(here, 'logs');
      expect(tag('local'), findsOneWidget);

      // A long name is cut at ten characters.
      final long = await shellOn(
        theirs.copyWith(id: 'long', label: 'production-db-01'),
      );
      await rename(long, 'db');
      expect(tag('productio…'), findsOneWidget);
      expect(tag('work box'), findsOneWidget);

      // Back on one machine, the tags go.
      _sessions(tester).close(far);
      _sessions(tester).close(long);
      await _settle(tester);
      expect(tags, findsNothing);
      await end(tester);
    }, variant: mac);

    testWidgets('is not there on a phone', (tester) async {
      await _start(tester, _Shell());
      expect(window(tester).home.machine!(localHostId), isNull);
      await end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });

  group("Files' menus", () {
    SidebarFileActions actions(WidgetTester tester) => tester
        .widget<V2Shell>(find.byType(V2Shell, skipOffstage: false))
        .fileActions!;
    Future<void> end(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }

    Future<void> pick(WidgetTester tester, String path) async {
      tester
          .widget<V2Shell>(find.byType(V2Shell, skipOffstage: false))
          .onOpenFile(theirs, path);
      await _settle(tester);
    }

    List<String> open(WidgetTester tester) => [
      for (final session in _sessions(tester).sessions) ...session.openFiles,
    ];

    /// An edit not saved, in the editor of the tab opened last.
    void type(WidgetTester tester) =>
        tester
                .widgetList<CodeEditor>(
                  find.byType(CodeEditor, skipOffstage: false),
                )
                .last
                .controller!
                .text =
            'typed';
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

    setUp(() => SharedPreferences.setMockInitialValues(_prefs(active: work)));
    // The shared one waits on work of the first test that read it, which a
    // later test's clock never runs: an editor would stay at loading.
    setUp(() => DraftStore.shared = DraftStore(InMemorySecretStore()));

    testWidgets('open a terminal in a folder, and type a path at the shell '
        'showing', (tester) async {
      final shell = _Shell();
      await _start(tester, shell);
      actions(tester).openTerminal(theirs, "/srv/my app");
      await _settle(tester);
      expect(shell.sent, contains("cd '/srv/my app'\n"));
      final first = _sessions(tester).sessions.single;

      actions(tester).openTerminal(theirs, '/tmp');
      await _settle(tester);
      expect(_sessions(tester).sessions, hasLength(2));

      // The one showing, not the newest.
      _sessions(tester).select(first.id);
      await _settle(tester);
      shell.sent.clear();
      actions(tester).typePath(theirs, "/srv/it's");
      await _settle(tester);
      expect(shell.sent.join(), contains("'/srv/it'\\''s' "));
      expect(_sessions(tester).activeId, first.id);
      expect(_sessions(tester).sessions, hasLength(2));
      await end(tester);
    }, variant: mac);

    testWidgets('type a path at a new shell where the host has none', (
      tester,
    ) async {
      final shell = _Shell();
      await _start(tester, shell);
      actions(tester).typePath(theirs, '/srv/api');
      await _settle(tester);
      expect(shell.sent, contains('/srv/api '));
      expect(find.byType(TerminalView), findsOneWidget);
      await end(tester);
    }, variant: mac);

    testWidgets('type nothing that holds a control character', (tester) async {
      final shell = _Shell();
      await _start(tester, shell);
      for (final ask in [
        () => actions(tester).typePath(theirs, '/x\u0015rm'),
        () => actions(tester).openTerminal(theirs, '/x\u0015rm'),
      ]) {
        ask();
        await _settle(tester);
        expect(find.textContaining('control character'), findsOneWidget);
        await tester.pump(const Duration(seconds: 6));
      }
      expect(shell.sent, isEmpty);
      expect(_sessions(tester).sessions, isEmpty);
      await end(tester);
    }, variant: mac);

    testWidgets('Git’s terminal button types only into the tab it opened', (
      tester,
    ) async {
      final shell = _Shell();
      await _start(tester, shell);
      final open = tester
          .widget<V2Shell>(find.byType(V2Shell, skipOffstage: false))
          .onOpenGitTerminal!;
      Future<int?> press(String folder, int? tab) async {
        final answer = open(theirs, folder, tab);
        await _settle(tester);
        return answer;
      }

      final first = await press('/srv/api', null);
      expect(shell.sent, contains("cd /srv/api\n"));
      expect(_sessions(tester).sessions.single.id, first);

      // A shell of the user's own is not borrowed: another is opened.
      final second = await press('/srv/api', null);
      expect(second, isNot(first));
      expect(_sessions(tester).sessions, hasLength(2));

      // The tab it opened is shown again, and asked what it runs before
      // anything is typed; this host cannot say.
      _sessions(tester).select(second);
      await _settle(tester);
      shell.sent.clear();
      expect(await press('/srv/web', first), first);
      expect(_sessions(tester).activeId, first);
      expect(_sessions(tester).sessions, hasLength(2));
      expect(shell.sent, isEmpty);
      expect(find.textContaining('not moving it'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));

      // Closed since: a new one.
      _sessions(tester).close(first!);
      await _settle(tester);
      expect(await press('/srv/web', first), isNot(first));
      expect(shell.sent, contains("cd /srv/web\n"));

      shell.sent.clear();
      expect(await press('/x\u0015rm', null), isNull);
      expect(find.textContaining('control character'), findsOneWidget);
      expect(shell.sent, isEmpty);
      await end(tester);
    }, variant: mac);

    testWidgets('show an HTML file in a web tab', (tester) async {
      WebViewPlatform.instance = FakeWebViewPlatform();
      await _start(tester, _FilesShell());
      actions(tester).openHtml(theirs, '/home/me/dev/index.html');
      await _settle(tester);
      final session = _sessions(tester).sessions.single;
      expect(session.webTabs.single.htmlPath, '/home/me/dev/index.html');

      // Its file gone, it closes; another folder's going leaves it.
      actions(tester).removed(theirs, '/home/me/de');
      await _settle(tester);
      expect(session.webTabs, hasLength(1));
      _sessions(tester).select(session.id);
      expect(_sessions(tester).activeKind, TabKind.web);
      actions(tester).removed(theirs, '/home/me/dev');
      await _settle(tester);
      expect(session.webTabs, isEmpty);
      // It was all the connection was for.
      expect(_sessions(tester).sessions, isEmpty);
      await end(tester);
    }, variant: mac);

    testWidgets('close the tabs of what is deleted, and keep one with unsaved '
        'edits', (tester) async {
      await _start(tester, _FilesShell());
      await pick(tester, '/home/me/dev/main.dart');
      await pick(tester, '/home/me/notes.txt');

      // A name that only begins alike is another folder's.
      actions(tester).removed(theirs, '/home/me/de');
      await _settle(tester);
      expect(open(tester), hasLength(2));

      type(tester);
      await _settle(tester);
      actions(tester).removed(theirs, '/home/me');
      await _settle(tester);
      expect(open(tester), ['/home/me/notes.txt']);
      expect(
        find.text('Left open with unsaved edits: notes.txt'),
        findsOneWidget,
      );
      await end(tester);
    }, variant: mac);

    testWidgets('follow a rename, keeping the tab showing where it is', (
      tester,
    ) async {
      final shell = _FilesShell();
      // What the host has once each rename is made.
      for (final path in ['/home/me/lib/main.dart', '/home/me/a.txt']) {
        shell.files.contents[path] = 'there\n';
      }
      await _start(tester, shell);
      await pick(tester, '/home/me/dev/main.dart');
      await pick(tester, '/home/me/notes.txt');
      FileEditorPage page() =>
          tester.widget<FileEditorPage>(find.byType(FileEditorPage));

      // A folder, under a tab that is not showing.
      actions(tester).renamed(theirs, '/home/me/dev', '/home/me/lib');
      await _settle(tester);
      expect(open(tester), ['/home/me/lib/main.dart', '/home/me/notes.txt']);
      expect(page().path, '/home/me/notes.txt');

      // The file showing.
      actions(tester).renamed(theirs, '/home/me/notes.txt', '/home/me/a.txt');
      await _settle(tester);
      expect(open(tester), ['/home/me/lib/main.dart', '/home/me/a.txt']);
      expect(page().path, '/home/me/a.txt');

      // Onto a name already open: one tab, not two.
      actions(tester)
          .renamed(theirs, '/home/me/a.txt', '/home/me/lib/main.dart');
      await _settle(tester);
      expect(open(tester), ['/home/me/lib/main.dart']);
      expect(page().path, '/home/me/lib/main.dart');

      // With unsaved edits it keeps the name it was read under.
      type(tester);
      await _settle(tester);
      actions(tester).renamed(theirs, '/home/me/lib', '/home/me/src');
      await _settle(tester);
      expect(open(tester), ['/home/me/lib/main.dart']);
      expect(
        find.text('Left open with unsaved edits: main.dart'),
        findsOneWidget,
      );
      await end(tester);
    }, variant: mac);
    testWidgets('on a phone the agent’s page has the tabs’ bar, whose count '
        'and + are the shell’s own', (tester) async {
      await _start(tester, _FilesShell());
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Files mode'));
      await _settle(tester);
      await pick(tester, '/home/me/notes.txt');
      await pick(tester, '/home/me/dev/main.dart');
      Finder tabs(int n) => find.bySemanticsLabel(RegExp('^Open tabs, $n'));
      expect(tabs(2), findsOneWidget);

      Future<void> agent() async {
        tester
            .widget<V2Shell>(find.byType(V2Shell, skipOffstage: false))
            .onOpenAgent(theirs, AgentFocus(workspace: 'shop', project: 'api'));
        await _settle(tester);
        await tester.pump(const Duration(seconds: 6));
        expect(find.byType(AgentWindowPage), findsOneWidget);
      }

      await agent();
      final bar = find.descendant(
        of: find.byType(AgentWindowPage),
        matching: find.byType(PhoneTabBar),
      );
      expect(bar, findsOneWidget);
      expect(tabs(2), findsOneWidget);
      expect(find.bySemanticsLabel('Close agent screen'), findsOneWidget);

      // The count lists the shell's tabs over the page. One closed there
      // goes from the list and the count; Done keeps the page.
      await tester.tap(tabs(2));
      await _settle(tester);
      expect(find.byType(PhoneOpenTabs), findsOneWidget);
      Finder row(String name) => find.descendant(
        of: find.byType(PhoneOpenTabs),
        matching: find.text(name),
      );
      expect(row('main.dart'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(PhoneOpenTabs),
          matching: find.byTooltip('Close main.dart'),
        ),
      );
      await _settle(tester);
      expect(row('main.dart'), findsNothing);
      await tester.tap(find.bySemanticsLabel('Done'));
      await _settle(tester);
      expect(find.byType(PhoneOpenTabs), findsNothing);
      expect(find.byType(AgentWindowPage), findsOneWidget);
      expect(tabs(1), findsOneWidget);

      // A tab picked there leaves the agent for it.
      await tester.tap(tabs(1));
      await _settle(tester);
      await tester.tap(row('notes.txt'));
      await _settle(tester);
      expect(find.byType(AgentWindowPage), findsNothing);
      expect(find.byType(FileEditorPage), findsOneWidget);

      // + leaves it for Hosts, as the shell's does.
      await agent();
      await tester.tap(
        find.descendant(of: bar, matching: find.bySemanticsLabel('New tab')),
      );
      await _settle(tester);
      expect(find.byType(AgentWindowPage), findsNothing);
      expect(find.byType(FileEditorPage), findsNothing);
      expect(_sessions(tester).activeId, isNull);
      expect(open(tester), ['/home/me/notes.txt']);

      // ‹ goes to the modes.
      await agent();
      await tester.tap(
        find.descendant(
          of: bar,
          matching: find.bySemanticsLabel('Back to modes'),
        ),
      );
      await _settle(tester);
      expect(find.byType(AgentWindowPage), findsNothing);
      expect(_files, findsOneWidget);
      await end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets("on a phone, back over a file closes it and uncovers its "
        'screen; one behind a screen is left alone', (tester) async {
      await _start(tester, _FilesShell());
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await _settle(tester);
      }

      await tester.tap(find.bySemanticsLabel('Files mode'));
      await _settle(tester);
      await pick(tester, '/home/me/notes.txt');
      expect(find.byType(FileEditorPage), findsOneWidget);
      await back();
      expect(open(tester), isEmpty);
      expect(_files, findsOneWidget);

      await pick(tester, '/home/me/notes.txt');
      // A keyboard's ⌘⇧F, the one way to a mode screen over a file.
      await _chord(tester, LogicalKeyboardKey.keyF, shift: true);
      expect(find.byType(FileEditorPage), findsNothing);
      await back();
      expect(open(tester), ['/home/me/notes.txt']);
      await end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets("'Open in browser tab' on a tab-less session closes that "
        'session afterwards', (tester) async {
      await _start(tester, _FilesShell());
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        (_) async => true,
      );
      Future<void> real() => tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      Future<void> shownThenDone() async {
        actions(tester).openHtml(theirs, '/home/me/index.html');
        // The connect sheet on the test's clock, the site on the real one.
        for (var i = 0; i < 4; i++) {
          await _settle(tester);
          await real();
        }
        await _settle(tester);
        await tester.tap(find.text('Done'));
        await real();
        await _settle(tester);
      }

      await shownThenDone();
      expect(_sessions(tester).sessions, isEmpty);

      // A shell has opened no tab either, and is not the page's to close.
      actions(tester).openTerminal(theirs, '/tmp');
      await _settle(tester);
      final shell = _sessions(tester).sessions.single;
      await shownThenDone();
      expect(_sessions(tester).sessions.single, same(shell));
      await end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('show an HTML file outside, where there is no web view', (
      tester,
    ) async {
      await _start(tester, _FilesShell());
      await pick(tester, '/home/me/notes.txt');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        (_) async => true,
      );
      await tester.runAsync(() async {
        actions(tester).openHtml(theirs, '/home/me/index.html');
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await _settle(tester);
      expect(find.textContaining('is shown in your browser'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      await _settle(tester);
      // The connection the file's tab is on stays.
      expect(_sessions(tester).sessions, hasLength(1));

      // One made only to serve the page goes with its notice.
      _sessions(tester).close(_sessions(tester).sessions.single.id);
      await _settle(tester);
      actions(tester).openHtml(theirs, '/home/me/index.html');
      // The connect sheet first, on the test's clock; then the site, on the
      // real one.
      for (var i = 0; i < 4; i++) {
        await _settle(tester);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
      }
      await _settle(tester);
      expect(find.textContaining('is shown in your browser'), findsOneWidget);
      expect(_sessions(tester).sessions, hasLength(1));
      await tester.tap(find.text('Done'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      await _settle(tester);
      expect(_sessions(tester).sessions, isEmpty);
      await end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });

  testWidgets('a file picked in the sidebar connects the tab brought back from '
      'an earlier run', (tester) async {
    SharedPreferences.setMockInitialValues(_prefs(active: work));
    await _start(tester, _FilesShell());
    V2Shell window() =>
        tester.widget<V2Shell>(find.byType(V2Shell, skipOffstage: false));
    void pick() => window().onOpenFile(theirs, '/home/me/notes.txt');
    window().fileActions!.openTerminal(theirs, '/tmp');
    await _settle(tester);

    await _start(tester, _FilesShell());
    expect(_sessions(tester).sessions.single.restored, isTrue);
    pick();
    await _settle(tester);
    expect(_sessions(tester).sessions.single.isConnected, isTrue);
    expect(find.byType(FileEditorPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a share while a sidebar file shows on an Agent mode host goes '
      'into a terminal', (tester) async {
    final agent = theirs.copyWith(agentMode: true);
    SharedPreferences.setMockInitialValues({
      ..._prefs(active: work),
      'sshbox.hosts.v1': jsonEncode([agent.toJson()]),
    });
    DraftStore.shared = DraftStore(InMemorySecretStore());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('sshbox/share'),
      (_) async => null,
    );
    final shell = _Noting();
    await _start(tester, shell);
    tester
        .widget<V2Shell>(find.byType(V2Shell))
        .onOpenFile(agent, '/home/me/notes.txt');
    await _settle(tester);
    expect(shell.shells, [false], reason: 'the file opened no shell');

    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'sshbox/share',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('shared', [
          {'text': 'shared words'},
        ]),
      ),
      (_) {},
    );
    await _settle(tester);
    expect(shell.shells, [false, true]);
    expect(_sessions(tester).activeKind, TabKind.terminal);
    expect(shell.sent.join(), contains('shared words'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a share into a chat under a phone\'s mode screen brings the '
      'chat over it', (tester) async {
    SharedPreferences.setMockInitialValues(_prefs(active: work));
    DraftStore.shared = DraftStore(InMemorySecretStore());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('sshbox/share'),
      (_) async => null,
    );
    await _start(tester, _Shell());
    tester.view.physicalSize = const Size(400, 800);
    tester
        .widget<V2Shell>(find.byType(V2Shell))
        .fileActions!
        .openTerminal(theirs, '/tmp');
    await _settle(tester);
    _sessions(tester).openChat(_sessions(tester).activeId!);
    await _settle(tester);
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.byType(ChatPage).hitTestable(), findsNothing);

    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'sshbox/share',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('shared', [
          {'text': 'shared words'},
        ]),
      ),
      (_) {},
    );
    await _settle(tester);
    expect(find.byType(ChatPage).hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  group('Settings as a tab', () {
    final desk = TargetPlatformVariant.only(TargetPlatform.linux);

    testWidgets('is one tab of the window however it is asked for, listed with '
        'the open tabs, and its ✕ takes it off, with no Back of its own', (
      tester,
    ) async {
      await _start(tester, _Shell());
      await _gear(tester);
      expect(find.byType(SettingsPage), findsOneWidget);
      // A tab, not a page over the tabs.
      expect(_navigator(tester).canPop(), isFalse);
      expect(_listed(tester), ['Settings']);
      await _gear(tester);
      expect(_listed(tester), ['Settings']);

      // The tab's ✕ closes it: a tab has no Back inside it.
      expect(find.bySemanticsLabel('Back'), findsNothing);
      await tester.tap(find.byTooltip('Close Settings'));
      await _settle(tester);
      expect(find.byType(SettingsPage), findsNothing);

      // The system's Back reaches it only while it is the tab showing.
      await _gear(tester);
      _sessions(tester).select(null);
      await _settle(tester);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(_listed(tester), ['Settings']);
      _sessions(tester).showPage(AppPage.settings, select: true);
      await _settle(tester);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(_listed(tester), isEmpty);
    }, variant: desk);

    testWidgets('Ctrl+, goes to it and back to what was showing, Hosts '
        'included, whatever was pushed over it', (tester) async {
      await _start(tester, _Shell());
      await _openTerminal(tester);
      await _chord(tester, LogicalKeyboardKey.comma);
      expect(find.byType(SettingsPage), findsOneWidget);
      await _chord(tester, LogicalKeyboardKey.comma);
      expect(find.byType(SettingsPage), findsNothing);
      expect(_sessions(tester).activeId, isNotNull);

      // From Hosts, with a terminal open, back to Hosts.
      _sessions(tester).select(null);
      await _settle(tester);
      await _chord(tester, LogicalKeyboardKey.comma);
      await _chord(tester, LogicalKeyboardKey.comma);
      expect(_sessions(tester).activeId, isNull);
      expect(_sessions(tester).activePage, isNull);

      await _chord(tester, LogicalKeyboardKey.comma);
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(SettingsPage)),
          builder: (_) => const Text('asked'),
        ),
      );
      await _settle(tester);
      await _chord(tester, LogicalKeyboardKey.comma);
      expect(find.text('asked'), findsNothing);
      expect(find.byType(SettingsPage), findsNothing);
    }, variant: desk);

    testWidgets('the close chord takes it off too, and it stays when the '
        'profile changes', (tester) async {
      await _start(tester, _Shell());
      await _gear(tester);
      await profileStore.select(work);
      await _settle(tester);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(_listed(tester), ['Settings']);

      await _chord(tester, LogicalKeyboardKey.keyW, shift: true);
      expect(find.byType(SettingsPage), findsNothing);
      // The same chord with nothing open brings nothing back.
      expect(_sessions(tester).appPages, isEmpty);
    }, variant: desk);

    testWidgets('shares a split like any tab: closing the other pane focuses '
        "it, and the split's close takes both", (tester) async {
      await _start(tester, _Shell());
      await _openTerminal(tester);
      final terminal = 'terminal:${_sessions(tester).activeId}:';
      await _gear(tester);
      final groups = tester.widget<TabsShell>(find.byType(TabsShell)).groups!;
      groups.join('settings', terminal);
      _sessions(tester).select(_sessions(tester).sessions.single.id);
      await _settle(tester);
      expect(find.byType(SettingsPage), findsOneWidget);

      await _chord(tester, LogicalKeyboardKey.keyW, shift: true);
      expect(_sessions(tester).sessions, isEmpty);
      expect(_sessions(tester).activePage, AppPage.settings);

      _sessions(tester).select(null);
      await _settle(tester);
      await _openTerminal(tester);
      groups.join('settings', 'terminal:${_sessions(tester).activeId}:');
      await _settle(tester);
      await tester.tap(find.byTooltip('Close split'));
      await _settle(tester);
      expect(_sessions(tester).appPages, isEmpty);
      expect(_sessions(tester).sessions, isEmpty);
    }, variant: desk);

    testWidgets('the close chord leaves a tab under a narrow window\'s mode '
        'screen open', (tester) async {
      await _start(tester, _Shell());
      await _openTerminal(tester);
      final session = _sessions(tester).sessions.single;
      tester.view.physicalSize = const Size(700, 800);
      await _settle(tester);
      await _chord(tester, LogicalKeyboardKey.keyF, shift: true);
      expect(find.byType(TerminalView), findsNothing);

      await _chord(tester, LogicalKeyboardKey.keyW, shift: true);
      expect(_sessions(tester).sessions.single, same(session));

      _sessions(tester).select(null);
      await _settle(tester);
      _sessions(tester).select(session.id);
      await _settle(tester);
      expect(find.byType(TerminalView), findsOneWidget);
      await _chord(tester, LogicalKeyboardKey.keyW, shift: true);
      expect(_sessions(tester).sessions, isEmpty);
    }, variant: desk);

    testWidgets('a pane chord moves no pane under a narrow window\'s mode '
        'screen', (tester) async {
      await _start(tester, _Shell());
      await _openTerminal(tester);
      final first = _sessions(tester).activeId!;
      _sessions(tester).select(null);
      await _settle(tester);
      // The first shell's chip says the same name.
      await _tapMachine(tester);
      await _settle(tester);
      final second = _sessions(tester).activeId!;
      final groups = tester.widget<TabsShell>(find.byType(TabsShell)).groups!;
      groups.join('terminal:$second:', 'terminal:$first:');
      _sessions(tester).select(first);
      await _settle(tester);
      final ids = [...groups.of('terminal:$first:')!.ids];

      // Ctrl+Shift+Right, ⌘⇧ on a Mac: whether anything took it.
      final modifier = defaultTargetPlatform == TargetPlatform.macOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      Future<bool> move() async {
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        final taken = await tester.sendKeyDownEvent(
          LogicalKeyboardKey.arrowRight,
        );
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(modifier);
        await _settle(tester);
        return taken;
      }

      tester.view.physicalSize = const Size(700, 800);
      await _settle(tester);
      await _chord(tester, LogicalKeyboardKey.keyF, shift: true);
      expect(find.byType(TerminalView), findsNothing);
      // A search box on the mode screen takes the chord as its own, to
      // select with: left, so that whoever takes it now took it from nobody.
      FocusManager.instance.primaryFocus?.unfocus();
      await _settle(tester);
      expect(await move(), isFalse);
      expect(groups.of('terminal:$first:')!.ids, ids);

      _sessions(tester).select(null);
      await _settle(tester);
      _sessions(tester).select(first);
      await _settle(tester);
      expect(await move(), isTrue);
      expect(groups.of('terminal:$first:')!.ids, ids.reversed);
    }, variant: desk);

    testWidgets('with a page over the tabs, and in a narrow window, it is a '
        'page as before', (tester) async {
      await _start(tester, _Shell());
      unawaited(
        _navigator(tester).push<void>(
          MaterialPageRoute(builder: (_) => const Scaffold(body: Text('over'))),
        ),
      );
      await _settle(tester);
      await _chord(tester, LogicalKeyboardKey.comma);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(_sessions(tester).appPages, isEmpty);
      await _chord(tester, LogicalKeyboardKey.comma);
      expect(find.text('over'), findsOneWidget);
      _navigator(tester).pop();
      await _settle(tester);

      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await _chord(tester, LogicalKeyboardKey.comma);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(_navigator(tester).canPop(), isTrue);
      expect(_sessions(tester).appPages, isEmpty);
    }, variant: desk);

    testWidgets('a window made narrow keeps the tab: Back leaves a section, '
        'then the tab', (tester) async {
      await _start(tester, _Shell());
      await _gear(tester);
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await tester.tap(find.text('Keyboard'));
      await _settle(tester);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.text('Search settings'), findsOneWidget);
      expect(_sessions(tester).appPages, [AppPage.settings]);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(_sessions(tester).appPages, isEmpty);
    }, variant: desk);
  });

  testWidgets('a narrow window answers the palette and picker chords too', (
    tester,
  ) async {
    await _start(tester, _Shell());
    // No sidebar at all: the picker has no field to open under.
    tester.view.physicalSize = const Size(400, 800);
    await _settle(tester);
    await _chord(tester, LogicalKeyboardKey.keyK);
    expect(_palette, findsOneWidget);
    await _escape(tester);
    await _chord(tester, LogicalKeyboardKey.keyP);
    final picker = find.byKey(machinePickerKey);
    expect(picker, findsOneWidget);
    expect(_palette, findsNothing);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(picker).left, greaterThanOrEqualTo(0));
    expect(tester.getRect(picker).right, lessThanOrEqualTo(400));
    await _escape(tester);
    expect(picker, findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a Local shell stays with the profile it was opened in, after a '
      'restart too', (tester) async {
    SharedPreferences.setMockInitialValues(_prefs(active: work));
    final shell = _Shell();
    await _start(tester, shell);
    await _openTerminal(tester);
    await _settle(tester);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('sshbox.tabs.v1'), contains('"profile":"$work"'));

    await profileStore.select(defaultProfileId);
    await _settle(tester);
    expect(find.byType(TerminalView), findsNothing);
    // Personal's card opens its own rather than going to Work's.
    await _openTerminal(tester);
    var saved = jsonDecode(prefs.getString('sshbox.tabs.v1')!) as Map;
    expect(
      [for (final tab in saved['sessions'] as List) (tab as Map)['profile']],
      [work, defaultProfileId],
    );

    // Started again on Personal: Work's tab is still Work's.
    await _start(tester, shell);
    final strip = tester.widget<TabStrip>(find.byType(TabStrip));
    expect(
      [for (final tab in strip.tabs) tab.session.host.profile],
      [defaultProfileId],
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('deleting a profile closes its tabs and removes what it held', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      ..._prefs(active: work),
      // Work's database, its tab left open by the last run.
      'sshbox.databases.v1': jsonEncode([
        const DbConnection(
          id: 'wdb',
          kind: DbKind.redis,
          hostId: 'theirs',
          port: 6379,
          name: 'work cache',
          profileId: work,
        ).toJson(),
      ]),
      'sshbox.tabs.v1': jsonEncode({
        'sessions': [],
        'databases': ['wdb'],
      }),
    });
    await _start(tester, _Shell());
    expect(find.text('work cache'), findsWidgets);
    await _openTerminal(tester);
    await tester.tap(find.byTooltip('Home'));
    await _settle(tester);
    await tester.tap(find.text('you@127.0.0.1:1'));
    await _settle(tester);
    TabStrip strip() => tester.widget<TabStrip>(find.byType(TabStrip));
    expect(strip().tabs, hasLength(2));

    await tester.tapAt(
      tester.getCenter(find.bySemanticsLabel('Profile Work')),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await _settle(tester);
    await tester.tap(find.text('Delete'));
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('Delete'));
    // What a host kept in files goes too, and files take real time.
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await _settle(tester);

    expect(profileStore.activeId, defaultProfileId);
    expect(strip().tabs, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('sshbox.hosts.v1'), '[]');
    expect(prefs.getString('sshbox.databases.v1'), '[]');
    expect(find.text('work cache'), findsNothing);
    final saved = jsonDecode(prefs.getString('sshbox.tabs.v1')!) as Map;
    expect(saved['sessions'], isEmpty);
    expect(saved['databases'], isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  group('an agent on a desktop', () {
    final linux = TargetPlatformVariant.only(TargetPlatform.linux);

    testWidgets('an agent row opens a tab in the card', (tester) async {
      await _startAgents(tester);
      expect(find.byType(AgentWorkspaceView), findsNothing);
      await _openRow(tester, 'one');

      expect(_sessions(tester).activeAgent?.agentTabId, 'one');
      expect(_view(tester).focus!.value!.tab, 'one');
      expect(tester.widget<SidebarRow>(_agentRow('one')).selected, isTrue);
      expect(tester.widget<SidebarRow>(_agentRow('two')).selected, isFalse);
      expect(_listed(tester), ['one']);
      // Negative: no page over the window, the tabs stay where they were.
      expect(_navigator(tester).canPop(), isFalse);
      expect(find.byType(TabStrip), findsOneWidget);

      // A project picked in the sidebar is said to the card, with no agent.
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is SidebarRow && w.logName == 'Project' && w.label == 'api',
        ),
      );
      await _settle(tester);
      expect(_view(tester).focus!.value!.project, 'api');
      expect(_view(tester).focus!.value!.tab, isNull);

      // With no second window to be had the tab's menu offers none.
      final id = shellTabs(_sessions(tester)).single.id;
      final strip = tester.widget<TabsShell>(find.byType(TabsShell));
      expect(
        strip.controller!.menuOf(id).map((e) => e.$1),
        isNot(contains('Open in new window')),
      );
    }, variant: linux);

    testWidgets("an agent the view goes to by itself gets its tab", (
      tester,
    ) async {
      await _startAgents(tester);
      await AgentRecent(theirs.id).touch('shop', 'two');
      await _openRow(tester, 'one');
      await _chord(tester, LogicalKeyboardKey.keyK);
      await tester.tap(find.textContaining('shop › api › two'));
      await _settle(tester);

      expect(_sessions(tester).activeAgent?.agentTabId, 'two');
      expect(_sessions(tester).agentTabs, hasLength(2));
    }, variant: linux);

    testWidgets(
      'a project picked with no agent gets one, on a tab of its own',
      (tester) async {
        final shop = _shop();
        (shop['projects'] as List).add({
          'id': 'web',
          'name': 'web',
          'path': '/srv/web',
          'tabs': <Map<String, dynamic>>[],
        });
        await _startAgents(tester, workspace: shop);
        await _openRow(tester, 'one');

        await tester.tap(
          find.byWidgetPredicate(
            (w) =>
                w is SidebarRow && w.logName == 'Project' && w.label == 'web',
          ),
        );
        await _settle(tester);

        final tabs = _sessions(tester).agentTabs;
        expect(tabs, hasLength(2));
        expect(_sessions(tester).activeAgent, tabs.last);
        expect(tabs.last.agentTabId, isNot(anyOf('', 'one', 'two')));
      },
      variant: linux,
    );

    testWidgets('two agents of a host share one view and both stay alive', (
      tester,
    ) async {
      final shell = await _startAgents(tester);
      await _openRow(tester, 'one');
      final first = tester.state(find.byType(AgentWorkspaceView));
      await _openRow(tester, 'two');

      expect(_sessions(tester).agentTabs, hasLength(2));
      expect(tester.state(find.byType(AgentWorkspaceView)), same(first));
      expect(_view(tester).focus!.value!.tab, 'two');
      for (final tab in ['one', 'two']) {
        expect(
          shell.host.commands.where(
            (c) => c.contains(' attach ') && c.contains("--tab '$tab'"),
          ),
          hasLength(1),
        );
      }

      // Away from them the view is kept, and leaves the keys alone.
      _sessions(tester).select(null);
      await _settle(tester);
      expect(_view(tester).active, isFalse);

      // The strip's way back says which agent to the same view.
      _sessions(tester).select(null, agent: _sessions(tester).agentTabs.first);
      await _settle(tester);
      expect(_view(tester).active, isTrue);
      expect(_view(tester).focus!.value!.tab, 'one');
      expect(tester.state(find.byType(AgentWorkspaceView)), same(first));
    }, variant: linux);

    testWidgets('✕ leaves the agent running', (tester) async {
      final shell = await _startAgents(tester);
      await _openRow(tester, 'one');
      final ran = shell.host.commands.length;

      await tester.tap(
        find.descendant(
          of: find.byType(TabStrip),
          matching: find.byTooltip('Close one'),
        ),
      );
      await _settle(tester);

      expect(_sessions(tester).agentTabs, isEmpty);
      expect(
        find.byType(AgentWorkspaceView, skipOffstage: false),
        findsNothing,
      );
      // Nothing was asked of the host: not to stop it, nor to drop it.
      expect(
        shell.host.commands.skip(ran).where((c) => !c.endsWith(' list')),
        isEmpty,
      );
      expect((shell.host.files['shop']!['projects'] as List), hasLength(1));
    }, variant: linux);

    testWidgets(
      '⌘K on an agent tab searches the conversation, elsewhere opens the '
      'palette; ⌘P opens the picker on both',
      (tester) async {
        await _startAgents(tester);
        await _openRow(tester, 'one');
        final picker = find.byKey(machinePickerKey);

        await _chord(tester, LogicalKeyboardKey.keyK);
        expect(find.byType(AgentPalette), findsOneWidget);
        expect(_palette, findsNothing);
        await _escape(tester);

        await _chord(tester, LogicalKeyboardKey.keyP);
        expect(picker, findsOneWidget);
        expect(find.byType(AgentPalette), findsNothing);
        expect(_palette, findsNothing);
        await _escape(tester);

        _sessions(tester).select(null);
        await _settle(tester);
        await _chord(tester, LogicalKeyboardKey.keyK);
        expect(_palette, findsOneWidget);
        expect(find.byType(AgentPalette), findsNothing);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.macOS,
        TargetPlatform.linux,
      }),
    );

    testWidgets("a host card's Agent mode opens the agent last used there", (
      tester,
    ) async {
      await _startAgents(tester);
      await AgentRecent(theirs.id).touch('shop', 'two');
      await tester.tap(
        find.descendant(
          of: find.byType(HostsPage),
          matching: find.text('work box'),
        ),
      );
      await _settle(tester);

      expect(_sessions(tester).activeAgent?.agentTabId, 'two');
      expect(_navigator(tester).canPop(), isFalse);
    }, variant: linux);

    testWidgets("a sidebar menu's action with no tab open leaves none behind", (
      tester,
    ) async {
      final shell = await _startAgents(tester);
      await tester.tapAt(
        tester.getCenter(_agentRow('one')),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      await tester.tap(find.text('Rename…'));
      await _settle(tester);
      expect(find.byType(TextField), findsOneWidget);
      await _escape(tester);

      expect(_sessions(tester).agentTabs, isEmpty);
      // Negative: asked about, the agent was never started.
      expect(shell.host.commands.where((c) => c.contains(' attach ')), isEmpty);
    }, variant: linux);

    testWidgets('removing an agent from the sidebar closes its tab', (
      tester,
    ) async {
      final shell = await _startAgents(tester);
      await _openRow(tester, 'two');
      await _openRow(tester, 'one');

      await tester.tapAt(
        tester.getCenter(_agentRow('one')),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      await tester.tap(find.text('Close agent'));
      await _settle(tester);
      // This helper does not say whether it is mid-turn, so it is asked.
      expect(find.text('Close one?'), findsOneWidget);
      // The dialog's own ×, too, is labelled Close.
      await tester.tap(find.text('Close'));
      await _settle(tester);

      expect(
        [for (final t in _sessions(tester).agentTabs) t.agentTabId],
        ['two'],
      );
      expect(_view(tester).focus!.value!.tab, 'two');
      expect(shell.host.files['shop'].toString(), isNot(contains('id: one')));
    }, variant: linux);

    testWidgets('a card write right after a sidebar change keeps both', (
      tester,
    ) async {
      final shell = await _startAgents(tester, workspace: _shop());
      // The card is up, and has read the workspace.
      await _openRow(tester, 'one');

      await tester.tap(find.bySemanticsLabel('New project'));
      await _settle(tester);
      final fields = find.descendant(
        of: find.byType(TuiDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.first, 'late');
      await tester.enterText(fields.last, '/srv/late');
      await tester.tap(find.bySemanticsLabel('Add project'));
      await _settle(tester);
      expect(shell.host.files['shop'].toString(), contains('name: late'));

      // The card writes next, on the copy it read before that. The sidebar
      // shows the new project, so go back to the agent's.
      await tester.tap(
        find.byWidgetPredicate((w) => w is SidebarRow && w.label == 'api'),
      );
      await _settle(tester);
      await tester.tapAt(
        tester.getCenter(_agentRow('one')),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      await tester.tap(find.text('Rename…'));
      await _settle(tester);
      await tester.enterText(fields, 'renamed');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);

      final kept = shell.host.files['shop'].toString();
      expect(kept, contains('name: renamed'));
      expect(kept, contains('name: late'));
      expect(find.textContaining('changed from another device'), findsNothing);
    }, variant: linux);

    for (final several in [false, true]) {
      final how = several ? 'from Import several' : 'picked in the launcher';
      testWidgets('an imported session appears in the card at once, $how', (
        tester,
      ) async {
        const id = 'dddddddd-0000-4000-8000-000000000004';
        final shell = await _startAgents(tester);
        // A folder of no project yet, so the sidebar has to open the new one.
        shell.host.importGroups = [
          {
            'cwd': '/srv/ops',
            'sessions': [
              {
                'id': '',
                'sessionId': id,
                'name': 'billing probe',
                'startedAt': 1700000000000,
                'state': 'done',
                'live': false,
                'busy': false,
              },
            ],
          },
        ];
        await _openRow(tester, 'one');

        await tester.tapAt(
          tester.getCenter(find.byType(PlaceField)),
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await _settle(tester);
        await tester.tap(find.text('Import Claude sessions…'));
        await _settle(tester);
        if (several) {
          for (final key in [
            'launcher-import-several',
            'import-session-$id',
            'import-next',
            'import-run',
            'import-done',
          ]) {
            await tester.tap(find.byKey(ValueKey(key)));
            await _settle(tester);
          }
        } else {
          await tester.tap(find.byKey(const ValueKey('launcher-session-$id')));
          await _settle(tester);
        }

        final shown = _sessions(tester).activeAgent!;
        expect(shown.agentTabId, isNot(anyOf('', 'one', 'two')));
        expect(_sessions(tester).agentTabs, hasLength(2));
        expect(_view(tester).focus!.value!.tab, shown.agentTabId);
        expect(
          shell.host.commands.where(
            (c) =>
                c.contains(' attach ') &&
                c.contains("--tab '${shown.agentTabId}'"),
          ),
          hasLength(1),
          reason: 'its history is read into the card',
        );
        // Listed before the sidebar's next poll, under the project made.
        expect(
          tester.widget<SidebarRow>(_agentRow('billing probe')).selected,
          isTrue,
        );
      }, variant: linux);
    }

    testWidgets('an import given up leaves the card and the sidebar be', (
      tester,
    ) async {
      final shell = await _startAgents(tester, workspace: _shop());
      await _openRow(tester, 'one');

      await tester.tapAt(
        tester.getCenter(find.byType(PlaceField)),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      await tester.tap(find.text('Import Claude sessions…'));
      await _settle(tester);
      await _escape(tester);

      expect(_sessions(tester).agentTabs, hasLength(1));
      expect(_view(tester).focus!.value!.tab, 'one');
      expect(tester.widget<SidebarRow>(_agentRow('one')).selected, isTrue);
      expect(shell.host.files['shop'].toString(), isNot(contains('ops')));
    }, variant: linux);

    testWidgets("sub-agents are shown in their agent's tab, and add no chip "
        'and no row; a file is a tab of its own', (tester) async {
      addTearDown(() => tabLayout.value = TabLayout.horizontal);
      final shell = _AgentFilesShell();
      await _startAgents(tester, as: shell);
      await _openRow(tester, 'one');
      var seq = 0;
      void say(Map<String, dynamic> line) =>
          shell.attached.single.add(utf8.encode('${jsonEncode(line)}\n'));
      void ev(Map<String, dynamic> e) => say({'seq': ++seq, 'ev': e});
      for (final relay in ['attached', 'live']) {
        say({
          'seq': 0,
          'ev': {'relay': relay},
        });
      }
      ev({
        'type': 'assistant',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': 'r1',
              'name': 'Read',
              'input': {'file_path': '/home/me/notes.txt'},
            },
            for (var i = 1; i <= 5; i++)
              {
                'type': 'tool_use',
                'id': 'a$i',
                'name': 'Agent',
                'input': {'subagent_type': 'Explore', 'prompt': 'look $i'},
              },
          ],
        },
      });
      ev({
        'type': 'user',
        'message': {
          'content': [
            {'type': 'tool_result', 'tool_use_id': 'r1', 'content': 'ok'},
          ],
        },
      });
      await _settle(tester);

      // One panel, shut until asked for: an agent opens none (#1102).
      expect(find.byKey(RightPanel.panelKey), findsNothing);
      expect(find.byKey(const ValueKey('agent-files-button')), findsNothing);
      expect(_button(RightPanelButton.open), findsOneWidget);
      // The sub-agents are the right panel's to list (#1094).
      await tester.tap(_button(RightPanelButton.open));
      await _settle(tester);
      await tester.tap(
        find.descendant(
          of: find.byKey(RightPanel.panelKey),
          matching: find.byWidgetPredicate(
            (w) => w is TuiButton && w.label == 'Agent',
          ),
        ),
      );
      await _settle(tester);
      Future<void> openSub(int i) async {
        final row = find.byKey(ValueKey('sub-a$i'));
        await tester.ensureVisible(row);
        await tester.tap(row);
        await _settle(tester);
      }

      Finder chips(String name) => find.descendant(
        of: find.byType(TabStrip),
        matching: find.byTooltip('Close $name'),
      );
      for (var i = 1; i <= 5; i++) {
        await openSub(i);
        expect(_sessions(tester).activeAgent!.chain, ['a$i']);
      }
      expect(find.byType(SubAgentTabView), findsOneWidget);
      // The agent's chip and no other, and its row stays the picked one.
      expect(chips('one'), findsOneWidget);
      expect(chips('Explore'), findsNothing);
      expect([for (final t in shellTabs(_sessions(tester))) t.label], ['one']);
      expect(tester.widget<SidebarRow>(_agentRow('one')).selected, isTrue);

      // Tab layout Vertical: the agent has its row and a sub-agent none.
      tabLayout.value = TabLayout.vertical;
      await _settle(tester);
      expect(_agentRow('one'), findsOneWidget);
      // The sidebar's own rows: the right panel lists the sub-agents.
      expect(
        find.descendant(
          of: find.byType(HomeMode),
          matching: find.byWidgetPredicate(
            (w) => w is SidebarRow && w.label == 'Explore',
          ),
        ),
        findsNothing,
      );
      tabLayout.value = TabLayout.horizontal;
      await _settle(tester);

      // The way back, then the close shortcut: the sub-agent's view first.
      await tester.tap(find.byKey(const ValueKey('sub-crumb-agent')));
      await _settle(tester);
      expect(find.byType(SubAgentTabView), findsNothing);
      await openSub(2);
      await _sessions(tester).closeSmallest!();
      await _settle(tester);
      expect(_sessions(tester).agentTabs, hasLength(1));
      expect(_sessions(tester).activeAgent!.showsSubAgent, isFalse);
      expect(find.byType(SubAgentTabView), findsNothing);

      // So is a click on the agent's own chip.
      await openSub(3);
      await tester.tap(
        find.descendant(of: find.byType(TabStrip), matching: find.text('one')),
      );
      await _settle(tester);
      expect(_sessions(tester).activeAgent!.showsSubAgent, isFalse);
      expect(find.byType(SubAgentTabView), findsNothing);

      // The agent's row is the agent again, and a file it read, above the
      // right panel's tree, is the host's own file tab, on a connection of the
      // window's.
      await openSub(3);
      await _openRow(tester, 'one');
      expect(_sessions(tester).activeAgent!.showsSubAgent, isFalse);
      final open = _button(RightPanelButton.open);
      if (open.evaluate().isNotEmpty) await tester.tap(open);
      await _settle(tester);
      await tester.tap(
        find.descendant(
          of: find.byKey(RightPanel.panelKey),
          matching: find.byWidgetPredicate(
            (w) => w is TuiButton && w.label == 'Files',
          ),
        ),
      );
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('used-/home/me/notes.txt')));
      await _settle(tester);
      expect(_sessions(tester).activeAgent, isNull);
      expect(_sessions(tester).activeKind, TabKind.file);
      expect(_sessions(tester).activePath, '/home/me/notes.txt');
      expect(_sessions(tester).agentTabs, hasLength(1));
    }, variant: linux);

    testWidgets('a narrow device still opens the agent page', (tester) async {
      await _startAgents(tester);
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      tester
          .widget<V2Shell>(find.byType(V2Shell))
          .onOpenAgent(theirs, AgentFocus(workspace: 'shop', tab: 'one'));
      await _settle(tester);

      expect(find.byType(AgentWindowPage), findsOneWidget);
      expect(_navigator(tester).canPop(), isTrue);
      expect(
        tester
            .widget<V2Shell>(find.byType(V2Shell, skipOffstage: false))
            .sessions
            .agentTabs,
        isEmpty,
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('a wide tablet opens the agent as a tab in the card', (
      tester,
    ) async {
      await _startAgents(tester);
      await _openRow(tester, 'one');

      expect(_sessions(tester).activeAgent?.agentTabId, 'one');
      expect(find.byType(AgentWindowPage), findsOneWidget);
      expect(_navigator(tester).canPop(), isFalse);
      expect(find.byType(TabStrip), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });

  group('the right panel’s Agent tab (#1094)', () {
    Finder panelTab(String label) => find.descendant(
      of: find.byKey(RightPanel.panelKey),
      matching: find.byWidgetPredicate(
        (w) => w is TuiButton && w.label == label,
      ),
    );
    bool picked(WidgetTester tester, String label) =>
        tester.widget<TuiButton>(panelTab(label)).selected ?? false;
    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await _settle(tester);
    }

    testWidgets('is there only while an agent’s tab shows: the last of Files '
        'and Git stands in, and Agent comes back', (tester) async {
      await _startAgents(tester, as: _AgentFilesShell());
      await _openRow(tester, 'one');
      await tap(tester, _button(RightPanelButton.open));
      await tap(tester, panelTab('Git'));
      await tap(tester, panelTab('Agent'));
      expect(picked(tester, 'Agent'), isTrue);
      expect(find.text('Sub-agents (0)'), findsOneWidget);

      // Hosts: no tab, and no panel.
      _sessions(tester).select(null);
      await _settle(tester);
      expect(find.byKey(RightPanel.panelKey), findsNothing);
      // A file's tab: the panel, with no agent on screen.
      openLooseFile(_sessions(tester), theirs);
      await _settle(tester);
      expect(panelTab('Agent'), findsNothing);
      expect(find.byType(AgentTabBody), findsNothing);
      expect(picked(tester, 'Git'), isTrue);

      // Back on an agent by the way the sidebar goes.
      await _onMachine(tester);
      await _openRow(tester, 'two');
      expect(picked(tester, 'Agent'), isTrue);
      expect(find.byType(AgentTabBody), findsOneWidget);

      // Picked away from, it stays away.
      await tap(tester, panelTab('Files'));
      openLooseFile(_sessions(tester), theirs);
      await _settle(tester);
      await _onMachine(tester);
      await _openRow(tester, 'two');
      expect(picked(tester, 'Files'), isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    test(
      'a picked Agent tab is kept, and so is what stands in for it',
      () async {
        SharedPreferences.setMockInitialValues({});
        final first = RightPanelController()
          ..select(RightPanelTab.git)
          ..select(RightPanelTab.agent);
        expect(first.tabFor(agent: true), RightPanelTab.agent);
        expect(first.tabFor(agent: false), RightPanelTab.git);
        await pumpEventQueue();
        final next = RightPanelController();
        await next.load();
        expect(next.tab, RightPanelTab.agent);
        expect(next.tabFor(agent: false), RightPanelTab.git);
        first.dispose();
        next.dispose();
      },
    );
  });

  group('the panel’s page over a phone’s agent (#1284)', () {
    final page = find.byKey(RightPanelPage.pageKey);
    Finder onPage(Finder f) => find.descendant(of: page, matching: f);
    Finder pageTab(String label) => onPage(
      find.byWidgetPredicate((w) => w is TuiButton && w.label == label),
    );
    bool picked(WidgetTester tester, String label) =>
        tester.widget<TuiButton>(pageTab(label)).selected ?? false;
    final back = onPage(
      find.byWidgetPredicate((w) => w is TermulTextAction && w.label == 'Back'),
    );
    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await _settle(tester);
    }

    final button = find.byKey(const ValueKey('agent-details-button'));

    /// The agent `one` on a phone's screen, as from the sidebar's row.
    Future<_AgentFilesShell> phone(WidgetTester tester) async {
      final shell = _AgentFilesShell();
      await _startAgents(tester, as: shell);
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      tester
          .widget<V2Shell>(find.byType(V2Shell, skipOffstage: false))
          .onOpenAgent(
            theirs,
            AgentFocus(workspace: 'shop', project: 'api', tab: 'one'),
          );
      await _settle(tester);
      await _readAndDelegate(tester, shell);
      await tester.pump(const Duration(seconds: 6));
      return shell;
    }

    testWidgets('the header’s button opens it with the Files, Git and Agent '
        'tabs of the agent', (tester) async {
      await phone(tester);
      expect(page, findsNothing);
      await tap(tester, button);
      expect(onPage(find.widgetWithText(TuiAppBar, 'one')), findsOneWidget);
      for (final tab in ['Files', 'Git', 'Agent']) {
        expect(pageTab(tab), findsOneWidget, reason: tab);
      }

      await tap(tester, pageTab('Files'));
      expect(onPage(find.text('Used by this agent (1)')), findsOneWidget);
      expect(onPage(find.byType(FilesMode)), findsOneWidget);
      expect(onPage(find.textContaining('Sub-agents')), findsNothing);
      // The agent's project, and no way from here to another.
      expect(
        onPage(
          find.byWidgetPredicate(
            (w) => w is SidebarRow && w.logName == 'Workspace switcher',
          ),
        ),
        findsNothing,
      );

      await tap(tester, pageTab('Git'));
      expect(onPage(find.byType(GitMode)), findsOneWidget);
      expect(onPage(find.textContaining('Sub-agents')), findsNothing);

      await tap(tester, pageTab('Agent'));
      expect(onPage(find.text('Sub-agents (1)')), findsOneWidget);
      expect(onPage(find.textContaining('Changed files')), findsOneWidget);
    });

    testWidgets('Back and Esc go back to the conversation, which was kept, and '
        'the tab last shown is shown again', (tester) async {
      await phone(tester);
      final view = tester.state(find.byType(AgentWorkspaceView));
      await tap(tester, button);
      await tap(tester, pageTab('Git'));
      await tap(tester, back);
      expect(page, findsNothing);
      expect(tester.state(find.byType(AgentWorkspaceView)), same(view));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(RightPanelController.tabKey), 'git');

      await tap(tester, button);
      expect(picked(tester, 'Git'), isTrue);
      await _escape(tester);
      expect(page, findsNothing);
      expect(find.byType(AgentWindowPage), findsOneWidget);

      await tap(tester, button);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(page, findsNothing);
      expect(tester.state(find.byType(AgentWorkspaceView)), same(view));
    });

    testWidgets('a file of the Files tab and a diff of the Git tab are screens '
        'over it', (tester) async {
      await phone(tester);
      await tap(tester, button);
      await tap(tester, pageTab('Files'));
      tester
          .widget<FilesMode>(onPage(find.byType(FilesMode)))
          .onOpenFile('/home/me/notes.txt');
      await _settle(tester);
      expect(find.byType(FileEditorPage), findsOneWidget);
      expect(_sessions(tester).activeKind, isNot(TabKind.file));
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(picked(tester, 'Files'), isTrue);

      await tap(tester, pageTab('Git'));
      tester
          .widget<GitMode>(onPage(find.byType(GitMode)))
          .onOpenDiff(
            GitDiff(
              key: 'd',
              title: 'a.go',
              subtitle: 'src/a.go',
              read: () async => '',
            ),
          );
      await _settle(tester);
      expect(find.byType(GitDiffPage), findsOneWidget);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.byType(GitDiffPage), findsNothing);
      expect(picked(tester, 'Git'), isTrue);
    });

    testWidgets('a sub-agent and a session it talks to come back to it', (
      tester,
    ) async {
      final shell = await phone(tester);
      shell.host.peerMessages!['reviewer'] = {
        'messages': [
          {'direction': 'out', 'text': 'please review', 'at': 0},
        ],
      };
      shell.attached.single.add(
        utf8.encode(
          '${jsonEncode({
            'seq': 99,
            'ev': {
              'relay': 'peers',
              'peers': [
                {'name': 'reviewer', 'direction': 'out', 'count': 1},
              ],
            },
          })}\n',
        ),
      );
      await _settle(tester);
      await tap(tester, button);
      await tap(tester, pageTab('Agent'));

      await tap(tester, onPage(find.byKey(const ValueKey('sub-a1'))));
      expect(find.byType(SubAgentScreen), findsOneWidget);
      await tap(tester, find.byTooltip('Back'));
      expect(picked(tester, 'Agent'), isTrue);

      await tap(tester, onPage(find.byKey(const ValueKey('peer-reviewer'))));
      expect(find.byType(PeerView), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('peer-back')));
      expect(find.byType(PeerView), findsNothing);
      expect(picked(tester, 'Agent'), isTrue);
    });

    testWidgets('Open in Git shows its Git tab, the agent’s screen staying', (
      tester,
    ) async {
      await phone(tester);
      await tap(tester, button);
      await tap(tester, pageTab('Agent'));
      _view(tester).onOpenGit!('shop', 'api', null);
      await _settle(tester);
      expect(picked(tester, 'Git'), isTrue);
      await tap(tester, back);
      expect(find.byType(AgentWorkspaceView).hitTestable(), findsOneWidget);
    });

    testWidgets('Files and Git on it are of the agent’s own project, whatever '
        'the sidebar showed', (tester) async {
      final two = _shop();
      (two['projects'] as List).add({
        'id': 'web',
        'name': 'web',
        'path': '/srv/web',
        'tabs': <Map<String, dynamic>>[],
      });
      final shell = _AgentFilesShell();
      shell.host.files['blog'] = {
        ...two,
        'id': 'blog',
        'name': 'blog',
        'projects': <Map<String, dynamic>>[],
      };
      await _startAgents(tester, as: shell, workspace: two);
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      tester
          .widget<V2Shell>(find.byType(V2Shell, skipOffstage: false))
          .onOpenAgent(
            theirs,
            AgentFocus(workspace: 'shop', project: 'api', tab: 'one'),
          );
      await _settle(tester);
      await tester.pump(const Duration(seconds: 6));
      final home = tester
          .widget<V2Shell>(find.byType(V2Shell, skipOffstage: false))
          .home;
      // All of this workspace's projects, and then another workspace.
      home.pickAllProjects();
      home.follow(theirs.id, 'blog');
      await _settle(tester);
      expect(home.workspace!.id, 'blog');
      await tap(tester, button);
      expect(home.workspace!.id, 'shop');
      expect([for (final p in home.panelProjects) p.id], ['api']);
    });

    testWidgets('it has the tree when the screen under it is the Files mode', (
      tester,
    ) async {
      final shell = _AgentFilesShell();
      await _startAgents(tester, as: shell);
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await tester.tap(find.bySemanticsLabel('Files mode'));
      await _settle(tester);
      tester
          .widget<V2Shell>(find.byType(V2Shell, skipOffstage: false))
          .onOpenAgent(
            theirs,
            AgentFocus(workspace: 'shop', project: 'api', tab: 'one'),
          );
      await _settle(tester);
      await tester.pump(const Duration(seconds: 6));
      await tap(tester, button);
      await tap(tester, pageTab('Files'));
      expect(onPage(find.byType(FilesMode)), findsOneWidget);
      // The search box takes the keys here, and on the mode's own screen once
      // this and the agent's are gone: the two share what has the focus.
      bool typingIn<T extends Widget>() =>
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<T>() !=
          null;
      await tap(tester, onPage(find.byType(EditableText)));
      expect(typingIn<RightPanelPage>(), isTrue);
      await tap(tester, back);
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(find.byType(AgentWindowPage), findsNothing);
      await tap(tester, find.byType(EditableText).hitTestable());
      expect(typingIn<FilesMode>(), isTrue);
    });

    testWidgets('a terminal asked for on it opens in a tab, the agent’s '
        'screen left', (tester) async {
      await phone(tester);
      await tap(tester, button);
      await tap(tester, pageTab('Files'));
      tester.widget<FilesMode>(onPage(find.byType(FilesMode))).onOpenTerminal!(
        '/srv/api',
      );
      await _settle(tester);
      await tester.pump(const Duration(seconds: 6));
      expect(page, findsNothing);
      expect(find.byType(AgentWindowPage), findsNothing);
      expect(_sessions(tester).sessions, hasLength(1));
    });

    const elsewhere = 'Files and Git are not on this agent’s machine.';
    const otherWorkspace = 'Files and Git are not in this agent’s workspace.';

    HomeStore store(WidgetTester tester) =>
        tester.widget<V2Shell>(find.byType(V2Shell, skipOffstage: false)).home;

    Future<void> openAgent(WidgetTester tester) async {
      tester
          .widget<V2Shell>(find.byType(V2Shell, skipOffstage: false))
          .onOpenAgent(
            theirs,
            AgentFocus(workspace: 'shop', project: 'api', tab: 'one'),
          );
      await _settle(tester);
    }

    /// [phone], on [as].
    Future<T> phoneOn<T extends _AgentShell>(
      WidgetTester tester,
      T shell,
    ) async {
      await _startAgents(tester, as: shell);
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await openAgent(tester);
      await _readAndDelegate(tester, shell);
      await tester.pump(const Duration(seconds: 6));
      return shell;
    }

    AgentPaneSource view(WidgetTester tester) =>
        tester.state(find.byType(AgentWorkspaceView, skipOffstage: false))
            as AgentPaneSource;

    testWidgets('of another profile’s agent, Files and Git are of the '
        'agent’s machine, the profile’s own host not connected', (
      tester,
    ) async {
      final shell = _AgentFilesShell();
      await _startAgents(
        tester,
        as: shell,
        profile: defaultProfileId,
        also: [mine],
        connect: false,
      );
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await openAgent(tester);
      await _readAndDelegate(tester, shell);
      await tester.pump(const Duration(seconds: 6));
      final home = store(tester);
      expect(home.host!.id, mine.id);

      await tap(tester, button);
      for (final (tab, body) in [('Files', FilesMode), ('Git', GitMode)]) {
        await tap(tester, pageTab(tab));
        expect(home.host!.id, theirs.id);
        expect(onPage(find.textContaining('my own box')), findsNothing);
        expect(onPage(find.byType(body)), findsOneWidget, reason: tab);
      }
      expect(home.isLive(mine.id), isFalse);

      // Another machine picked under the page shows nothing of it.
      home.reveal(mine.id);
      await _settle(tester);
      expect(onPage(find.text(elsewhere)), findsOneWidget);
      expect(onPage(find.byType(GitMode)), findsNothing);
      expect(onPage(find.textContaining('my own box')), findsNothing);
      home.reveal(theirs.id);
      await _settle(tester);
      expect(onPage(find.byType(GitMode)), findsOneWidget);

      // Gone, the profile's own again.
      await tap(tester, back);
      expect(home.host!.id, mine.id);
    });

    testWidgets('beside the card on a desktop, another profile’s agent has '
        'its own machine’s', (tester) async {
      await _startAgents(
        tester,
        profile: defaultProfileId,
        also: [mine, other],
        connect: false,
      );
      await openAgent(tester);
      await tester.pump(const Duration(seconds: 6));
      final home = store(tester);
      expect(profileStore.activeId, work);
      expect(home.host!.id, theirs.id);
      expect(home.isLive(other.id), isFalse);
      final panel = find.byKey(RightPanel.panelKey);
      for (final name in ['my own box', 'other box']) {
        expect(
          find.descendant(of: panel, matching: find.textContaining(name)),
          findsNothing,
        );
      }
      expect(
        find.descendant(of: panel, matching: find.text(elsewhere)),
        findsNothing,
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('as a narrow desktop window’s page, another profile’s agent '
        'has its own machine’s', (tester) async {
      await _startAgents(
        tester,
        profile: defaultProfileId,
        also: [mine, other],
        connect: false,
      );
      tester.view.physicalSize = const Size(650, 800);
      await _settle(tester);
      await openAgent(tester);
      await tester.pump(const Duration(seconds: 6));
      final home = store(tester);
      await tap(tester, _button(RightPanelButton.open));
      expect(page, findsOneWidget);
      expect(home.host!.id, theirs.id);
      expect(home.isLive(other.id), isFalse);
      expect(onPage(find.textContaining('other box')), findsNothing);

      home.reveal(other.id);
      await _settle(tester);
      expect(onPage(find.text(elsewhere)), findsOneWidget);
      expect(onPage(find.textContaining('other box')), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    /// The phone's agent on a machine whose password is typed, not saved: it
    /// is forgotten once the agent is up.
    Future<_Locked> locked(WidgetTester tester) async {
      final shell = _Locked();
      await _startAgents(tester, as: shell, connect: false);
      // Through the app's one store, which keeps what it read for later tests
      // once a macOS one has made it.
      final secrets = KeystoreSecretStore();
      await secrets.write(SecretKeys.password(theirs.id), 'pw');
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await openAgent(tester);
      await _readAndDelegate(tester, shell);
      await tester.pump(const Duration(seconds: 6));
      await secrets.write(SecretKeys.password(theirs.id), null);
      return shell;
    }

    testWidgets('Files and Git read over the agent’s own connection where no '
        'password is saved, and leave it up', (tester) async {
      await locked(tester);
      final home = store(tester);
      expect(home.isLive(theirs.id), isFalse);
      await tap(tester, button);
      await tap(tester, pageTab('Files'));
      expect(home.isLive(theirs.id), isTrue);
      expect(onPage(find.byType(NeedsSecretNote)), findsNothing);
      expect(onPage(find.byType(FilesMode)), findsOneWidget);
      expect(find.byType(SecretPrompt, skipOffstage: false), findsNothing);

      await tap(tester, back);
      expect(home.isLive(theirs.id), isFalse);
      expect(_view(tester).session.isConnected, isTrue);
    });

    testWidgets('with the agent’s connection down and no password saved, it '
        'says so and asks for none', (tester) async {
      final shell = await locked(tester);
      (shell.status as ValueNotifier<SessionStatus>).value =
          SessionStatus.closed;
      await _settle(tester);
      await tap(tester, button);
      await tap(tester, pageTab('Files'));
      expect(find.byType(SecretPrompt, skipOffstage: false), findsNothing);
      expect(onPage(find.byType(NeedsSecretNote)), findsOneWidget);
    });

    testWidgets('a phone turned with the page up keeps the agent’s screens '
        'and lists', (tester) async {
      final shell = await phone(tester);
      shell.host.peerMessages!['reviewer'] = {
        'messages': [
          {'direction': 'out', 'text': 'please review', 'at': 0},
        ],
      };
      shell.attached.single.add(
        utf8.encode(
          '${jsonEncode({
            'seq': 99,
            'ev': {
              'relay': 'peers',
              'peers': [
                {'name': 'reviewer', 'direction': 'out', 'count': 1},
              ],
            },
          })}\n',
        ),
      );
      await _settle(tester);
      await tap(tester, button);
      await tap(tester, pageTab('Agent'));
      tester.view.physicalSize = const Size(900, 400);
      await _settle(tester);
      // Background and Schedules.
      expect(view(tester).agentPane('shop', 'one')!.tail, isNotNull);

      await tap(tester, onPage(find.byKey(const ValueKey('sub-a1'))));
      expect(find.byType(SubAgentScreen), findsOneWidget);
      await tap(tester, find.byTooltip('Back'));
      await tap(tester, onPage(find.byKey(const ValueKey('peer-reviewer'))));
      expect(find.byType(PeerView).hitTestable(), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('peer-back')));

      // Another agent is picked: the page goes, not stays over it.
      view(tester)
          .agentPane('shop', 'one')!
          .onOpenAgent((ws: 'shop', tab: 'two'));
      await _settle(tester);
      expect(page, findsNothing);
    });

    testWidgets('narrow and large, its tabs are their icons, none cut', (
      tester,
    ) async {
      await phone(tester);
      tester.view.physicalSize = const Size(320, 640);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _settle(tester);
      tester.takeException();
      await tap(tester, button);
      for (final tab in ['Files', 'Git', 'Agent']) {
        expect(tester.widget<TuiButton>(pageTab(tab)).icon, isNotNull);
        expect(tester.getRect(pageTab(tab)).right, lessThanOrEqualTo(320));
      }
      // Room again, the words are back.
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      // The Files tab's search box is wider than this in the test's font.
      tester.takeException();
      expect(tester.widget<TuiButton>(pageTab('Git')).icon, isNull);
    });

    testWidgets('it keeps the agent’s lists until it has left the screen', (
      tester,
    ) async {
      final shell = await phone(tester);
      await tap(tester, button);
      await tap(tester, pageTab('Agent'));
      await tester.tap(back);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      shell.attached.single.add(
        utf8.encode(
          '${jsonEncode({
            'seq': 99,
            'ev': {
              'relay': 'peers',
              'peers': [
                {'name': 'reviewer', 'direction': 'out', 'count': 1},
              ],
            },
          })}\n',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(pageTab('Agent'), findsOneWidget);
      await _settle(tester);
      expect(page, findsNothing);
    });

    testWidgets('the agent closed elsewhere closes it', (tester) async {
      await phone(tester);
      await tap(tester, button);
      expect(page, findsOneWidget);
      addTearDown(() => closedAgent.value = null);
      closedAgent.value = ClosedAgent(theirs.id, 'shop', 'one');
      await _settle(tester);
      expect(page, findsNothing);
    });

    testWidgets('the agent closed elsewhere takes it from under a screen '
        'it opened', (tester) async {
      await phone(tester);
      await tap(tester, button);
      await tap(tester, pageTab('Agent'));
      await tap(tester, onPage(find.byKey(const ValueKey('sub-a1'))));
      addTearDown(() => closedAgent.value = null);
      closedAgent.value = ClosedAgent(theirs.id, 'shop', 'one');
      await _settle(tester);
      expect(find.byType(SubAgentScreen), findsOneWidget);
      expect(find.byType(RightPanelPage, skipOffstage: false), findsNothing);
    });

    testWidgets('one page at a time: a second agent’s takes the first’s '
        'with it', (tester) async {
      await _startAgents(tester, also: [other]);
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      await openAgent(tester);
      await tester.pump(const Duration(seconds: 6));
      await tap(tester, button);
      // A notification's agent on another machine, over the page.
      tester
          .widget<V2Shell>(find.byType(V2Shell, skipOffstage: false))
          .onOpenAgent(
            other,
            AgentFocus(workspace: 'shop', project: 'api', tab: 'one'),
          );
      await _settle(tester);
      await tester.pump(const Duration(seconds: 6));
      await tap(tester, button);
      expect(find.byType(RightPanelPage, skipOffstage: false), findsOneWidget);
      expect(store(tester).host!.id, other.id);
      await tap(tester, back);
    });

    testWidgets('beside the card, an agent’s panel shows nothing of the '
        'machine another window took the sidebar to', (tester) async {
      final windows = FakeWindows();
      await _startAgents(tester, also: [other], windows: windows);
      await _openRow(tester, 'one');
      await tap(tester, _button(RightPanelButton.open));
      final first = find.byType(V2Shell).first;
      // The profile's first host is the sidebar's, so the agent is on it.
      expect(
        tester.widget<V2Shell>(first).sessions.activeAgent!.hostId,
        other.id,
      );
      Finder inFirst(Finder f) => find.descendant(
        of: find.descendant(
          of: first,
          matching: find.byKey(RightPanel.panelKey),
        ),
        matching: f,
      );
      await tap(tester, inFirst(find.text('Files')));
      expect(inFirst(find.byType(FilesMode)), findsOneWidget);

      await _chord(tester, LogicalKeyboardKey.keyN);
      windows.say.add(const WindowOpened(1, 1));
      await _settle(tester);
      final second = tester.widget<V2Shell>(find.byType(V2Shell).last);
      expect(second.sessions, isNot(tester.widget<V2Shell>(first).sessions));
      openLooseFile(second.sessions, theirs);
      await _settle(tester);

      expect(second.home.host!.id, theirs.id);
      expect(inFirst(find.text(elsewhere)), findsOneWidget);
      expect(inFirst(find.byType(FilesMode)), findsNothing);
      expect(inFirst(find.textContaining('work box')), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('another workspace of the machine picked under the page shows '
        'nothing of it', (tester) async {
      final shell = _AgentFilesShell();
      shell.host.files['blog'] = {
        ..._shop(),
        'id': 'blog',
        'name': 'blog',
        'projects': [
          {
            'id': 'web',
            'name': 'web',
            'path': '/srv/web',
            'tabs': <Map<String, dynamic>>[],
          },
        ],
      };
      await phoneOn(tester, shell);
      final home = store(tester);
      await tap(tester, button);
      for (final (tab, body) in [('Files', FilesMode), ('Git', GitMode)]) {
        await tap(tester, pageTab(tab));
        expect(onPage(find.byType(body)), findsOneWidget, reason: tab);
        home.pickWorkspace('blog');
        await _settle(tester);
        expect(home.workspace!.id, 'blog');
        expect(onPage(find.text(otherWorkspace)), findsOneWidget, reason: tab);
        expect(onPage(find.byType(body)), findsNothing, reason: tab);
        home.pickWorkspace('shop');
        await _settle(tester);
        expect(onPage(find.byType(body)), findsOneWidget, reason: tab);
      }
    });

    test('a host that was the pick and moved to another profile is gone to '
        'again for its agent', () async {
      SharedPreferences.setMockInitialValues({});
      final store = HomeStore(connect: (_, _) async => null);
      store.show(work, [other, theirs], [other, theirs]);
      store.follow(theirs.id, 'shop', true);
      expect(store.host!.id, theirs.id);

      final moved = theirs.copyWith(profileId: defaultProfileId);
      store.show(work, [other], [other, moved]);
      expect(store.host!.id, other.id);
      store.follow(theirs.id, 'shop', true);
      expect(store.host!.id, theirs.id);

      await pumpEventQueue();
      store.dispose();
    });

    testWidgets('a visit to another profile’s machine is nobody’s pick, and '
        'the switch to its profile makes it that one’s', (tester) async {
      SharedPreferences.setMockInitialValues({});
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      final store = HomeStore(
        connect: (_, _) async => HomeLink(
          run: FakeAgentHost().run,
          changes: ValueNotifier(0),
          isConnected: () => true,
          close: () {},
          device: 'here',
        ),
      );
      const all = [mine, other, theirs];
      store.show(defaultProfileId, [mine], all);
      // Only an agent takes the sidebar out of the profile.
      store.follow(theirs.id);
      expect(store.host!.id, mine.id);
      store.follow(theirs.id, null, true);
      expect(store.host!.id, theirs.id);
      await store.ensureConnected(context);
      expect(store.leaveVisit(theirs.id), isTrue);
      expect(store.host!.id, mine.id);
      // Connecting it did not make it one of this profile's.
      expect([for (final h in store.machines) h.id], [mine.id]);

      // Its profile comes: theirs is that one's pick, and stays it.
      store.follow(theirs.id, null, true);
      store.show(work, [other, theirs], all);
      expect(store.host!.id, theirs.id);
      store.show(defaultProfileId, [mine], all);
      expect(store.host!.id, mine.id);
      store.show(work, [other, theirs], all);
      expect(store.host!.id, theirs.id);

      // A visit ends with a switch to a profile without it.
      store.show(defaultProfileId, [mine], all);
      store.follow(theirs.id, null, true);
      store.show('third', const [], all);
      expect(store.host?.id, isNot(theirs.id));
      await tester.pumpWidget(const SizedBox());
      store.dispose();
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('Git reads again when the agent’s turn ends', (tester) async {
      final shell = await phoneOn(tester, _GitShell());
      await tap(tester, button);
      await tap(tester, pageTab('Git'));
      // Git mode's own reads, not the agent view's probe for its marks.
      int reads() => shell.ran.where((c) => !c.contains('GITSTATUS')).length;
      final before = reads();
      expect(before, greaterThan(0));
      var seq = 100;
      for (final ev in <Map<String, dynamic>>[
        {
          'relay': 'user',
          'by': 'x',
          'message': {
            'type': 'user',
            'message': {'content': 'go'},
          },
        },
        {'type': 'result', 'subtype': 'success'},
      ]) {
        shell.attached.single.add(
          utf8.encode('${jsonEncode({'seq': seq++, 'ev': ev})}\n'),
        );
        await _settle(tester);
      }
      expect(reads(), greaterThan(before));
    });
  });

  group('the panel as a page in a narrow window (#1263)', () {
    final linux = TargetPlatformVariant.only(TargetPlatform.linux);
    final page = find.byKey(RightPanelPage.pageKey);
    Finder onPage(Finder f) => find.descendant(of: page, matching: f);
    Finder pageTab(String label) => onPage(
      find.byWidgetPredicate((w) => w is TuiButton && w.label == label),
    );
    bool picked(WidgetTester tester, String label) =>
        tester.widget<TuiButton>(pageTab(label)).selected ?? false;
    final back = onPage(
      find.byWidgetPredicate((w) => w is TermulTextAction && w.label == 'Back'),
    );
    Future<void> tap(WidgetTester tester, Finder finder) async {
      await tester.tap(finder);
      await _settle(tester);
    }

    Future<void> resize(WidgetTester tester, double width) async {
      tester.view.physicalSize = Size(width, 800);
      await _settle(tester);
    }

    /// The agent `one` on screen, which read a file and has a sub-agent, in a
    /// window then made narrow.
    Future<_AgentFilesShell> narrow(WidgetTester tester) async {
      final shell = _AgentFilesShell();
      await _startAgents(tester, as: shell);
      await _openRow(tester, 'one');
      await _readAndDelegate(tester, shell);
      await resize(tester, 650);
      return shell;
    }

    testWidgets('has the panel’s tabs and lists, sub-agents in Agent alone', (
      tester,
    ) async {
      await narrow(tester);
      expect(page, findsNothing);
      expect(find.byKey(const ValueKey('agent-files-button')), findsNothing);
      await tap(tester, _button(RightPanelButton.open));

      for (final tab in ['Files', 'Git', 'Agent']) {
        expect(pageTab(tab), findsOneWidget, reason: tab);
      }
      expect(picked(tester, 'Files'), isTrue);
      expect(onPage(find.text('Used by this agent (1)')), findsOneWidget);
      // The project's tree is under them.
      expect(onPage(find.byType(FilesMode)), findsOneWidget);
      expect(onPage(find.textContaining('Sub-agents')), findsNothing);
      // The header takes the tab's name, not a section's.
      expect(onPage(find.widgetWithText(TuiAppBar, 'one')), findsOneWidget);

      await tap(tester, pageTab('Git'));
      expect(onPage(find.textContaining('Sub-agents')), findsNothing);
      await tap(tester, pageTab('Agent'));
      expect(onPage(find.text('Sub-agents (1)')), findsOneWidget);
      expect(onPage(find.textContaining('Changed files')), findsOneWidget);
    }, variant: linux);

    final panel = find.byKey(RightPanel.panelKey);
    Finder panelButton(String label) => find.descendant(
      of: panel,
      matching: find.byWidgetPredicate(
        (w) => w is TuiButton && w.label == label,
      ),
    );
    RightPanelTab panelTab(WidgetTester tester) =>
        tester.widget<RightPanel>(find.byType(RightPanel)).tab;

    testWidgets('a panel open in a wide window does not cover a window made '
        'narrow, and is back when it is wide', (tester) async {
      await narrow(tester);
      await resize(tester, 1400);
      await tap(tester, _button(RightPanelButton.open));
      await tap(tester, panelButton('Git'));

      await resize(tester, 650);
      expect(page, findsNothing);
      expect(panel, findsNothing);
      expect(find.byType(AgentWorkspaceView).hitTestable(), findsOneWidget);
      await resize(tester, 1400);
      expect(panel, findsOneWidget);
      expect(panelTab(tester), RightPanelTab.git);

      // Nor is it shut by the page being opened and shut meanwhile.
      await resize(tester, 650);
      await tap(tester, _button(RightPanelButton.open));
      expect(picked(tester, 'Git'), isTrue);
      await tap(tester, back);
      await resize(tester, 1400);
      expect(panel, findsOneWidget);
    }, variant: linux);

    testWidgets('a page left open when the window gets wide is the panel, on '
        'its tab', (tester) async {
      await narrow(tester);
      await tap(tester, _button(RightPanelButton.open));
      await tap(tester, pageTab('Git'));
      await tap(tester, back);
      expect(page, findsNothing);
      await resize(tester, 1400);
      expect(panel, findsNothing);
      await resize(tester, 650);
      await tap(tester, _button(RightPanelButton.open));
      expect(picked(tester, 'Git'), isTrue);

      await resize(tester, 1400);
      expect(page, findsNothing);
      expect(panel, findsOneWidget);
      expect(panelTab(tester), RightPanelTab.git);
      await resize(tester, 650);
      expect(page, findsNothing);
    }, variant: linux);

    testWidgets(
      'a panel over the card is over it again after a narrow window',
      (tester) async {
        await narrow(tester);
        // Beside the sidebar's rail with no room beside the page.
        await resize(tester, 740);
        await tap(tester, _button(RightPanelButton.open));
        expect(panel, findsOneWidget);
        await resize(tester, 650);
        expect(page, findsNothing);
        await resize(tester, 740);
        expect(panel, findsOneWidget);
        expect(find.byKey(TuiSidePanelFrame.scrimKey), findsOneWidget);
      },
      variant: linux,
    );

    testWidgets('Esc and Back go back to the conversation, which was kept', (
      tester,
    ) async {
      await narrow(tester);
      final view = tester.state(find.byType(AgentWorkspaceView));
      await tap(tester, _button(RightPanelButton.open));
      // Covered, it is neither read out nor on screen.
      expect(
        TickerMode.valuesOf(tester.element(find.byType(AgentWorkspaceView)))
            .enabled,
        isFalse,
      );
      await _escape(tester);
      expect(page, findsNothing);
      expect(tester.state(find.byType(AgentWorkspaceView)), same(view));

      // The panel's key opens it, and shuts it again.
      Future<void> key() async {
        await _chord(tester, LogicalKeyboardKey.keyB, shift: true);
        await _settle(tester);
      }

      await key();
      expect(page, findsOneWidget);
      await key();
      expect(page, findsNothing);

      await tap(tester, _button(RightPanelButton.open));
      await tester.binding.handlePopRoute();
      await _settle(tester);
      expect(page, findsNothing);
      expect(_sessions(tester).activeAgent?.agentTabId, 'one');
    }, variant: linux);

    testWidgets('a sub-agent opened from it comes back to it', (tester) async {
      await narrow(tester);
      await tap(tester, _button(RightPanelButton.open));
      await tap(tester, pageTab('Agent'));
      await tap(tester, onPage(find.byKey(const ValueKey('sub-a1'))));
      expect(find.byType(SubAgentScreen), findsOneWidget);
      expect(_sessions(tester).activeAgent!.showsSubAgent, isFalse);

      await tap(tester, find.byTooltip('Back'));
      expect(find.byType(SubAgentScreen), findsNothing);
      expect(picked(tester, 'Agent'), isTrue);
    }, variant: linux);

    testWidgets('a file opened from it takes its place', (tester) async {
      await narrow(tester);
      await tap(tester, _button(RightPanelButton.open));
      await tap(
        tester,
        onPage(find.byKey(const ValueKey('used-/home/me/notes.txt'))),
      );
      expect(_sessions(tester).activeKind, TabKind.file);
      expect(page, findsNothing);
      // A file's tab: the same page, with no agent in it.
      await tap(tester, _button(RightPanelButton.open));
      expect(pageTab('Files'), findsOneWidget);
      expect(pageTab('Git'), findsOneWidget);
      expect(pageTab('Agent'), findsNothing);
    }, variant: linux);

    testWidgets('Files and Git on it are of the project of the tab under it', (
      tester,
    ) async {
      final two = _shop();
      (two['projects'] as List).add({
        'id': 'web',
        'name': 'web',
        'path': '/srv/web',
        'tabs': <Map<String, dynamic>>[],
      });
      await _startAgents(tester, as: _AgentFilesShell(), workspace: two);
      await _openRow(tester, 'one');
      final home = tester.widget<V2Shell>(find.byType(V2Shell)).home;
      await resize(tester, 650);
      home.pickAllProjects();
      await _settle(tester);
      expect([for (final p in home.panelProjects) p.id], ['api', 'web']);
      await tap(tester, _button(RightPanelButton.open));
      expect([for (final p in home.panelProjects) p.id], ['api']);
    }, variant: linux);

    testWidgets('a session it talks to opens in the page’s place', (
      tester,
    ) async {
      final shell = await narrow(tester);
      shell.host.peerMessages!['reviewer'] = {
        'messages': [
          {'direction': 'out', 'text': 'please review', 'at': 0},
        ],
      };
      shell.attached.single.add(
        utf8.encode(
          '${jsonEncode({
            'seq': 99,
            'ev': {
              'relay': 'peers',
              'peers': [
                {'name': 'reviewer', 'direction': 'out', 'count': 1},
              ],
            },
          })}\n',
        ),
      );
      await _settle(tester);
      await tap(tester, _button(RightPanelButton.open));
      await tap(tester, pageTab('Agent'));
      await tap(tester, onPage(find.byKey(const ValueKey('peer-reviewer'))));
      expect(find.byType(PeerView), findsOneWidget);
      expect(page, findsNothing);
    }, variant: linux);

    /// What the relay says next, after what [narrow] told.
    var next = 100;
    Future<void> say(
      WidgetTester tester,
      _AgentShell shell,
      Map<String, dynamic> e,
    ) async {
      shell.attached.single.add(
        utf8.encode('${jsonEncode({'seq': next++, 'ev': e})}\n'),
      );
      await _settle(tester);
    }

    /// A turn on, which Esc stops.
    Future<void> atWork(WidgetTester tester, _AgentShell shell) async {
      await say(tester, shell, {'relay': 'started'});
      await say(tester, shell, {
        'type': 'system',
        'subtype': 'init',
        'session_id': 'a',
        'model': 'opus',
      });
    }

    const permission = {
      'type': 'control_request',
      'request_id': 'p1',
      'request': {
        'subtype': 'can_use_tool',
        'tool_name': 'Bash',
        'tool_use_id': 'b1',
        'input': {'command': 'ls'},
      },
    };
    final scrim = find.byKey(TuiSidePanelFrame.scrimKey);

    testWidgets('Esc on it, or on the panel over the card, shuts that alone, '
        'and the agent goes on', (tester) async {
      final shell = await narrow(tester);
      await atWork(tester, shell);
      bool stopped() => shell.written.toString().contains('interrupt');

      await tap(tester, _button(RightPanelButton.open));
      await _escape(tester);
      expect(page, findsNothing);
      expect(stopped(), isFalse);

      await resize(tester, 740);
      await tap(tester, _button(RightPanelButton.open));
      expect(scrim, findsOneWidget);
      await _escape(tester);
      expect(panel, findsNothing);
      expect(stopped(), isFalse);

      // With nothing over the conversation, Esc is the turn's.
      await _escape(tester);
      expect(stopped(), isTrue);
    }, variant: linux);

    testWidgets('a permission waiting under it, or under the panel over the '
        'card, is not answered by its keys', (tester) async {
      final shell = await narrow(tester);
      await atWork(tester, shell);
      bool answered() => shell.written.toString().contains('behavior');

      for (final width in [650.0, 740.0]) {
        await resize(tester, width);
        await tap(tester, _button(RightPanelButton.open));
        if (width == 650) await say(tester, shell, permission);
        await tester.pump(const Duration(seconds: 2));
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await _settle(tester);
        await _escape(tester);
        expect(page, findsNothing, reason: '$width');
        expect(panel, findsNothing, reason: '$width');
        expect(answered(), isFalse, reason: '$width');
      }

      // Seen again, it is Esc's to deny.
      await tester.pump(const Duration(seconds: 2));
      await _escape(tester);
      expect(shell.written.toString(), contains('deny'));
    }, variant: linux);

    testWidgets('a request that comes while it is up is marked on the way '
        'back', (tester) async {
      final shell = await narrow(tester);
      await atWork(tester, shell);
      await tap(tester, _button(RightPanelButton.open));
      final marked = onPage(
        find.byWidgetPredicate(
          (w) => w is TermulTextAction && w.label == 'Back, needs you',
        ),
      );
      final dot = onPage(find.byType(TuiDot));
      expect(back, findsOneWidget);
      expect(marked, findsNothing);
      final dots = dot.evaluate().length;

      await say(tester, shell, permission);
      expect(back, findsNothing);
      expect(marked, findsOneWidget);
      final palette = TermulThemeData.of(tester.element(page)).palette;
      expect(
        tester
            .widget<TuiDot>(
              find.descendant(of: marked, matching: find.byType(TuiDot)),
            )
            .color,
        palette.yellow,
      );
      expect(find.bySemanticsLabel('Back, needs you'), findsOneWidget);
      expect(find.byTooltip('Back, needs you'), findsOneWidget);

      await say(tester, shell, {
        'relay': 'answered',
        'request_id': 'p1',
        'by': 'tablet',
      });
      expect(marked, findsNothing);
      expect(back, findsOneWidget);
      expect(dot, findsNWidgets(dots));
    }, variant: linux);

    Future<void> closeKey(WidgetTester tester) => _chord(
      tester,
      LogicalKeyboardKey.keyW,
      shift: defaultTargetPlatform != TargetPlatform.macOS,
    );
    final desktops = TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.linux,
    });

    testWidgets('the close chord shuts it, or the panel over the card, before '
        'the agent’s tab', (tester) async {
      await narrow(tester);
      final sessions = _sessions(tester);

      await tap(tester, _button(RightPanelButton.open));
      await closeKey(tester);
      expect(page, findsNothing);
      expect(sessions.agentTabs, hasLength(1));

      await resize(tester, 740);
      await tap(tester, _button(RightPanelButton.open));
      expect(scrim, findsOneWidget);
      await closeKey(tester);
      expect(panel, findsNothing);
      expect(sessions.agentTabs, hasLength(1));

      // With nothing over it, the tab's turn.
      await closeKey(tester);
      expect(sessions.agentTabs, isEmpty);
    }, variant: desktops);

    testWidgets('the close chord shuts it before a terminal’s tab', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(_prefs(active: work));
      await _start(tester, _FilesShell());
      await _openTerminal(tester);
      await resize(tester, 650);
      final sessions = _sessions(tester);

      await tap(tester, _button(RightPanelButton.open));
      expect(page, findsOneWidget);
      await closeKey(tester);
      expect(page, findsNothing);
      expect(sessions.sessions, hasLength(1));

      await closeKey(tester);
      expect(sessions.sessions, isEmpty);
    }, variant: desktops);

    testWidgets('no pane of a group under it is moved to by its chord', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(_prefs(active: work));
      await _start(tester, _FilesShell());
      await _openTerminal(tester);
      final sessions = _sessions(tester);
      final first = sessions.sessions.single;
      await sessions
          .open(first.host, transport: (_, _) => _FilesShell())
          .connect(secrets: InMemorySecretStore());
      await _settle(tester);
      await tester.tap(
        find.textContaining(first.host.displayName).last,
        buttons: kSecondaryButton,
      );
      await _settle(tester);
      await tap(tester, find.text('Group with…'));
      await tap(tester, find.textContaining(first.host.displayName).last);
      await resize(tester, 740);
      expect(find.byType(TerminalView), findsNWidgets(2));
      // The chord moves the focused pane: up stacks the two.
      List<Rect> panes() => [
        for (final e in find.byType(TerminalView).evaluate())
          tester.getRect(find.byElementPredicate((x) => x == e)),
      ];
      final side = panes();
      expect(side.first.top, side.last.top);

      await tap(tester, _button(RightPanelButton.open));
      await _chord(tester, LogicalKeyboardKey.arrowUp, shift: true);
      await _escape(tester);
      expect(panes(), side);

      await _chord(tester, LogicalKeyboardKey.arrowUp, shift: true);
      expect(panes().first.top, isNot(panes().last.top));
    }, variant: linux);

    testWidgets('the search chord on it shows its Files tab, the box taking '
        'the keys', (tester) async {
      await narrow(tester);
      await tap(tester, _button(RightPanelButton.open));
      await tap(tester, pageTab('Git'));
      await _chord(tester, LogicalKeyboardKey.keyF, shift: true);

      expect(picked(tester, 'Files'), isTrue);
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<RightPanelPage>(),
        isNotNull,
      );
      // Not the narrow window's mode screen, left under the page.
      await tap(tester, back);
      expect(find.byType(FilesMode), findsNothing);
      expect(find.byType(AgentWorkspaceView).hitTestable(), findsOneWidget);
    }, variant: linux);

    testWidgets('a panel over the card does not come back over another tab', (
      tester,
    ) async {
      await _startAgents(tester, as: _AgentFilesShell());
      await _openRow(tester, 'two');
      await _openRow(tester, 'one');
      final sessions = _sessions(tester);
      await resize(tester, 740);
      await tap(tester, _button(RightPanelButton.open));
      expect(scrim, findsOneWidget);

      await resize(tester, 650);
      sessions.showConversation(
        sessions.agentTabs.firstWhere((tab) => tab.agentTabId == 'two'),
      );
      await _settle(tester);
      await resize(tester, 740);

      expect(panel, findsNothing);
      expect(scrim, findsNothing);
    }, variant: linux);

    testWidgets('a file dropped on the agent’s box under it is not taken', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync('covered');
      addTearDown(() {
        dir.deleteSync(recursive: true);
        transfers.clearFinished();
      });
      final notes = File('${dir.path}/notes.txt')..writeAsStringSync('x');
      final shell = await narrow(tester);
      final files = shell.files;
      final box = find.descendant(
        of: find.byType(AgentTabView),
        matching: find.byType(EditableText),
      );
      Future<void> drop() async {
        await tester.runAsync(() async {
          await dropOnTerminal(tester, [notes.path], on: box.first);
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await _settle(tester);
      }

      await tap(tester, _button(RightPanelButton.open));
      await drop();
      expect(files.uploads, isEmpty);
      await tap(tester, back);
      await drop();
      // The file is read off this disk before it goes up, and a loaded
      // machine takes longer over that than the drop's wait.
      for (var i = 0; i < 500 && files.uploads.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(files.uploads, hasLength(1));
      await tester.pump(const Duration(seconds: 10));
    }, variant: linux);

    testWidgets('a file dropped on a terminal under it is not taken', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync('covered');
      addTearDown(() {
        dir.deleteSync(recursive: true);
        transfers.clearFinished();
      });
      final notes = File('${dir.path}/notes.txt')..writeAsStringSync('x');
      SharedPreferences.setMockInitialValues(_prefs(active: work));
      final shell = _FilesShell();
      await _start(tester, shell);
      await _openTerminal(tester);
      await resize(tester, 650);
      Future<void> drop() async {
        await tester.runAsync(() async {
          await dropOnTerminal(tester, [notes.path]);
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await _settle(tester);
      }

      // This machine's own shell is given the file's path.
      await tap(tester, _button(RightPanelButton.open));
      shell.sent.clear();
      await drop();
      expect(shell.sent.join(), isNot(contains('notes.txt')));
      await tap(tester, back);
      await drop();
      expect(shell.sent.join(), contains('notes.txt'));
      await tester.pump(const Duration(seconds: 10));
    }, variant: linux);

    testWidgets('Open in Git with it up shows its Git tab', (tester) async {
      await narrow(tester);
      await tap(tester, _button(RightPanelButton.open));
      _view(tester).onOpenGit!('shop', 'api', null);
      await _settle(tester);
      await tester.pump(const Duration(seconds: 6));
      expect(picked(tester, 'Git'), isTrue);
    }, variant: linux);

    testWidgets('opening it connects the sidebar, which it reads through', (
      tester,
    ) async {
      final shell = _FreshFilesShell();
      await _startAgents(tester, as: shell);
      await _openRow(tester, 'one');
      final home = tester.widget<V2Shell>(find.byType(V2Shell)).home;
      await resize(tester, 650);
      // Left on Git, which connects nothing by itself, and the connection
      // goes while the page is shut.
      await tap(tester, _button(RightPanelButton.open));
      await tap(tester, pageTab('Git'));
      await tap(tester, back);
      shell.state.value = SessionStatus.closed;
      await _settle(tester);
      expect(home.connected, isFalse);
      await tap(tester, _button(RightPanelButton.open));
      expect(home.connected, isTrue);
    }, variant: linux);

    testWidgets('the band over its header moves a Mac’s window', (
      tester,
    ) async {
      final asked = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('sshbox/window'),
        (call) async {
          asked.add(call.method);
          return null;
        },
      );
      addTearDown(() {
        titleBar.value = (inset: 0, height: 0);
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('sshbox/window'),
          null,
        );
      });
      await narrow(tester);
      titleBar.value = (inset: 78, height: 28);
      await _settle(tester);
      await tap(tester, _button(RightPanelButton.open));
      asked.clear();

      final press = await tester.startGesture(
        const Offset(400, 10),
        kind: PointerDeviceKind.mouse,
      );
      await press.up();
      await tester.pump();
      expect(asked, contains('drag'));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('its header keeps clear of a Mac’s window buttons', (
      tester,
    ) async {
      addTearDown(() => titleBar.value = (inset: 0, height: 0));
      await narrow(tester);
      titleBar.value = (inset: 78, height: 28);
      await _settle(tester);
      await tap(tester, _button(RightPanelButton.open));
      expect(tester.getRect(back).top, greaterThanOrEqualTo(28));
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    /// A terminal's chat on screen, in a window then made narrow.
    Future<(_ChatShell, ClaudeChat)> narrowChat(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(_prefs(active: work));
      DraftStore.shared = DraftStore(InMemorySecretStore());
      final shell = _ChatShell();
      await _start(tester, shell);
      await _openTerminal(tester);
      final sessions = _sessions(tester);
      sessions.openChat(sessions.activeId!);
      await _settle(tester);
      await resize(tester, 650);
      return (shell, sessions.sessions.single.chat);
    }

    final asks = onPage(
      find.byWidgetPredicate(
        (w) => w is TermulTextAction && w.label == 'Back, needs you',
      ),
    );

    testWidgets('a request in a terminal’s chat under it is marked on the way '
        'back, the host still asked while it is covered (#1298)', (
      tester,
    ) async {
      var now = DateTime(2026, 9, 1, 10);
      chatNow = () => now;
      addTearDown(() => chatNow = DateTime.now);
      final (shell, chat) = await narrowChat(tester);
      shell.row.addAll({
        'pid': 4079548,
        'id': '81badf4a',
        'cwd': '/srv/app',
        'kind': 'background',
        'sessionId': '81badf4a-7e9f-4f01-b098-6968dbe5f070',
        'name': 'the deploy',
        'status': 'busy',
        'state': 'working',
      });
      unawaited(
        chat.continueFrom(
          const ClaudeAgent(
            sessionId: '81badf4a-7e9f-4f01-b098-6968dbe5f070',
            id: '81badf4a',
            name: 'the deploy',
            cwd: '/srv/app',
            kind: 'background',
            status: 'busy',
            state: 'working',
            pid: 4079548,
          ),
        ),
      );
      await _settle(tester);
      _ChatShell.say(shell.transcript, {
        'type': 'user',
        'message': {'role': 'user', 'content': 'deploy it'},
      });
      await _settle(tester);
      expect(chat.progress, isNotNull);

      await tap(tester, _button(RightPanelButton.open));
      expect(asks, findsNothing);
      expect(back, findsOneWidget);

      Future<void> look() async {
        now = now.add(const Duration(seconds: 6));
        await tester.pump(const Duration(seconds: 1));
        await _settle(tester);
      }

      shell.row['waitingFor'] = 'permission prompt';
      await look();
      expect(asks, findsOneWidget);

      // Answered at its terminal.
      shell.row.remove('waitingFor');
      await look();
      expect(asks, findsNothing);
      expect(back, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }, variant: linux);

    testWidgets('so is a question Claude asks that chat itself (#1298)', (
      tester,
    ) async {
      final (shell, chat) = await narrowChat(tester);
      // Finished, so the chat goes on with it in a claude of its own.
      unawaited(
        chat.continueFrom(
          const ClaudeAgent(
            sessionId: '81badf4a-7e9f-4f01-b098-6968dbe5f070',
            name: 'the deploy',
            cwd: '/srv/app',
            kind: 'background',
          ),
        ),
      );
      await _settle(tester);
      await tap(tester, _button(RightPanelButton.open));
      expect(asks, findsNothing);

      const input = {
        'questions': [
          {
            'question': 'Deploy now?',
            'header': 'Deploy',
            'multiSelect': false,
            'options': [
              {'label': 'Yes', 'description': 'Ship it.'},
              {'label': 'No', 'description': 'Wait.'},
            ],
          },
        ],
      };
      _ChatShell.say(shell.own, {
        'type': 'control_request',
        'request_id': 'req-1',
        'request': {
          'subtype': 'can_use_tool',
          'tool_name': 'AskUserQuestion',
          'tool_use_id': 'toolu_ask',
          'input': input,
        },
      });
      await _settle(tester);
      expect(asks, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }, variant: linux);

    testWidgets('opening it asks for no password: its tabs say what they need, '
        'with the button that asks (#1298)', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      agentLayout.reset();
      SharedPreferences.setMockInitialValues({
        ..._prefs(active: work),
        'sshbox.tabs.v1': jsonEncode({
          'sessions': [
            {'hostId': 'theirs', 'tmux': 'sshbox-abc'},
          ],
          'databases': <String>[],
        }),
        HomeStore.key: jsonEncode({
          'picked': {work: 'theirs'},
          'hosts': {
            'theirs': {
              'ws': 'shop',
              'open': <String, String>{},
              'cache': [_shop()],
            },
          },
        }),
      });
      await _start(
        tester,
        _Locked(),
        ensure: (_, _) async => const AgentInstall.installed(
          path: '/h/jeansh-agent',
          version: '1.0.1',
        ),
      );
      await resize(tester, 650);
      _sessions(tester).select(_sessions(tester).sessions.single.id);
      await _settle(tester);
      final prompt = find.byType(SecretPrompt, skipOffstage: false);
      expect(prompt, findsNothing);

      await tap(tester, _button(RightPanelButton.open));
      await _settle(tester);
      // Before anything is pressed: a press outside a question shuts it.
      expect(prompt, findsNothing);
      final note = onPage(find.byType(NeedsSecretNote));
      for (final tab in ['Files', 'Git']) {
        await tap(tester, pageTab(tab));
        expect(prompt, findsNothing, reason: tab);
        expect(note, findsOneWidget, reason: tab);
      }

      await tap(
        tester,
        find.descendant(
          of: note,
          matching: find.bySemanticsLabel('Enter password'),
        ),
      );
      expect(find.byType(SecretPrompt), findsOneWidget);
      await tap(tester, find.bySemanticsLabel('Cancel').last);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }, variant: linux);

    testWidgets('on a tablet made narrow, a panel that was over the card is '
        'over nothing: the pane chord moves again, and it is back when wide '
        '(#1298)', (tester) async {
      SharedPreferences.setMockInitialValues(_prefs(active: work));
      await _start(tester, _FilesShell());
      tester
          .widget<V2Shell>(find.byType(V2Shell))
          .fileActions!
          .openTerminal(theirs, '/tmp');
      await _settle(tester);
      final sessions = _sessions(tester);
      final first = sessions.sessions.single;
      await sessions
          .open(first.host, transport: (_, _) => _FilesShell())
          .connect(secrets: InMemorySecretStore());
      await _settle(tester);
      await tester.longPress(
        find
            .descendant(
              of: find.byType(TabStrip),
              matching: find.textContaining(first.host.displayName),
            )
            .last,
      );
      await _settle(tester);
      await tap(tester, find.text('Group with…'));
      await tap(tester, find.textContaining(first.host.displayName).last);
      expect(find.byType(TerminalView), findsNWidgets(2));
      List<Rect> panes() => [
        for (final e in find.byType(TerminalView).evaluate())
          tester.getRect(find.byElementPredicate((x) => x == e)),
      ];

      // 748 dp leaves a 736 dp card (< 760 dp), so the panel opens over it.
      await resize(tester, 748);
      await tap(tester, _button(RightPanelButton.open));
      expect(find.byKey(TuiSidePanelFrame.scrimKey), findsOneWidget);
      await resize(tester, 500);
      expect(find.byKey(RightPanel.panelKey), findsNothing);
      final side = panes();
      expect(side.first.top, side.last.top);
      await _chord(tester, LogicalKeyboardKey.arrowUp, shift: true);
      expect(panes().first.top, isNot(panes().last.top));

      await resize(tester, 748);
      expect(find.byKey(RightPanel.panelKey), findsOneWidget);
      expect(find.byKey(TuiSidePanelFrame.scrimKey), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });

  group('the launcher in the main window', () {
    testWidgets('Try again after a reconnect goes up over the new connection, '
        'the launcher still open', (tester) async {
      final dir = Directory.systemTemp.createTempSync('launcher');
      addTearDown(() {
        dir.deleteSync(recursive: true);
        transfers.clearFinished();
      });
      final notes = File('${dir.path}/notes.txt')..writeAsStringSync('x');
      final shell = _FreshFilesShell();
      await _startAgents(tester, as: shell);
      final home = tester.widget<V2Shell>(find.byType(V2Shell)).home;
      await _chord(tester, LogicalKeyboardKey.keyT);
      Future<void> settle() async {
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      final again = find.descendant(
        of: find.byType(AgentLauncher),
        matching: find.text('Try again'),
      );
      // The connection goes as the file does, and the sidebar makes another.
      shell.state.value = SessionStatus.closed;
      await tester.runAsync(
        () => dropOnTerminal(tester, [
          notes.path,
        ], on: find.byKey(const ValueKey('launcher-field'))),
      );
      await settle();
      expect(again, findsOneWidget);
      unawaited(home.ensureConnected(tester.element(find.byType(V2Shell))));
      await settle();
      await tester.pump(const Duration(seconds: 10));
      await _settle(tester);
      expect(find.byType(AgentLauncher), findsOneWidget);
      await tester.tap(again);
      await settle();
      expect(again, findsNothing);
      expect(shell.made.expand((files) => files.uploads).map((u) => u.from), [
        notes.path,
      ]);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets(
      'after a reconnect with New Tab open, its lists, command check, '
      'search and uploads go over the new connection',
      (tester) async {
        final dir = Directory.systemTemp.createTempSync('launcher');
        addTearDown(() {
          dir.deleteSync(recursive: true);
          transfers.clearFinished();
        });
        final notes = File('${dir.path}/notes.txt')..writeAsStringSync('x');
        final shell = _FreshFilesShell();
        await _startAgents(tester, as: shell);
        final home = tester.widget<V2Shell>(find.byType(V2Shell)).home;
        await _chord(tester, LogicalKeyboardKey.keyT);
        final field = find.byKey(const ValueKey('launcher-field'));
        Future<void> settle() async {
          for (var i = 0; i < 10; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump(const Duration(milliseconds: 100));
          }
        }

        Future<void> type(String text) async {
          await tester.enterText(field, text);
          await settle();
        }

        final asked = CommandCheck.command('htop', '~');
        final commands = ClaudeChat.slashCommandsCommand(cwd: '/srv/api');
        final files = AgentCommands.files('/srv/api');
        // All that is wanted while the host is away.
        shell.state.value = SessionStatus.closed;
        await type('htop');
        await _chord(tester, LogicalKeyboardKey.enter);
        await type('/');
        await type('@');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settle();
        unawaited(home.ensureConnected(tester.element(find.byType(V2Shell))));
        await settle();
        await tester.pump(const Duration(seconds: 10));
        await _settle(tester);
        shell.ran.clear();

        await type('htop ');
        expect(shell.ran, contains(asked), reason: 'the command check');
        expect(
          shell.ran.where((c) => c.contains(' search --limit ')),
          isNotEmpty,
          reason: 'the search',
        );
        await _chord(tester, LogicalKeyboardKey.enter);
        await type('');
        await type('/');
        expect(shell.ran, contains(commands), reason: 'the / list');
        await type('');
        await type('@');
        expect(shell.ran, contains(files), reason: 'the @ list');
        await type('');
        await tester.runAsync(
          () => dropOnTerminal(tester, [notes.path], on: field),
        );
        await settle();
        expect(
          shell.ran,
          contains(AgentCommands.exclude('/srv/api', '.jeansh/')),
          reason: 'uploads stay out of git',
        );
        await tester.pump(const Duration(seconds: 10));
        await _settle(tester);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets('a send that waited for an upload starts the agent and leaves '
        'Settings, opened meanwhile, open', (tester) async {
      final dir = Directory.systemTemp.createTempSync('launcher');
      addTearDown(() {
        dir.deleteSync(recursive: true);
        transfers.clearFinished();
      });
      final notes = File('${dir.path}/notes.txt')..writeAsStringSync('x');
      final shell = _FreshFilesShell()..hold = Completer<void>();
      await _startAgents(tester, as: shell);
      await _chord(tester, LogicalKeyboardKey.keyT);
      final field = find.byKey(const ValueKey('launcher-field'));
      Future<void> settle() async {
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      await tester.runAsync(
        () => dropOnTerminal(tester, [notes.path], on: field),
      );
      await settle();
      await tester.tap(find.byKey(const ValueKey('launcher-send')));
      await tester.pump();
      await _chord(tester, LogicalKeyboardKey.comma);
      expect(find.byType(SettingsPage), findsOneWidget);
      shell.hold!.complete();
      await settle();
      await tester.pump(const Duration(seconds: 10));
      await _settle(tester);
      expect(find.byType(SettingsPage), findsOneWidget, reason: 'still open');
      expect(find.byType(AgentLauncher, skipOffstage: false), findsNothing);
      expect(
        shell.host.files['shop']!['projects'][0]['tabs'],
        hasLength(3),
        reason: 'the new agent started',
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    final linux = TargetPlatformVariant.only(TargetPlatform.linux);
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
    final launcher = find.byType(AgentLauncher);
    Finder row(String id) => find.byKey(ValueKey('launcher-$id'));
    String? shown(WidgetTester tester) =>
        _sessions(tester).activeAgent?.agentTabId;

    /// A plain shell on the agents' host, with the keys its.
    Future<void> terminal(WidgetTester tester) async {
      tester.widget<V2Shell>(find.byType(V2Shell)).onOpenTerminal!(theirs.id);
      await _settle(tester);
      await tester.tap(find.byType(TerminalView));
      await _settle(tester);
    }

    testWidgets('the launcher chord opens the launcher in the main window', (
      tester,
    ) async {
      final shell = await _startAgents(tester);
      shell.host.states['shop/two'] = 'sleeping';
      await tester.widget<V2Shell>(find.byType(V2Shell)).home.refresh();
      await _chord(tester, LogicalKeyboardKey.keyT);

      expect(launcher, findsOneWidget);
      expect(
        find.descendant(
          of: row('agent-shop-two'),
          matching: find.textContaining('sleeping'),
        ),
        findsOneWidget,
      );
      expect(row('agent-shop-one'), findsOneWidget);
      expect(row('agent-shop-two'), findsOneWidget);
      // Over what showed: no tab until something is picked.
      expect(_sessions(tester).agentTabs, isEmpty);

      await tester.tap(row('agent-shop-two'));
      await _settle(tester);
      expect(launcher, findsNothing);
      expect(shown(tester), 'two');
      expect(_sessions(tester).agentTabs, hasLength(1));
      expect(_navigator(tester).canPop(), isFalse);
      // The one picked is the one attached: none other was woken on the way.
      expect(
        [
          for (final c in shell.host.commands)
            if (c.contains(' attach ')) c.contains("--tab 'two'"),
        ],
        [true],
      );

      // With the view already there and off screen, a shell shown since, the
      // same: the picked agent takes its tab, not the shell.
      tester.widget<V2Shell>(find.byType(V2Shell)).onOpenTerminal!(theirs.id);
      await _settle(tester);
      _sessions(tester).select(null);
      await _settle(tester);
      await _chord(tester, LogicalKeyboardKey.keyT);
      await tester.tap(row('agent-shop-one'));
      await _settle(tester);
      expect(shown(tester), 'one');
      expect(_sessions(tester).agentTabs, hasLength(2));
      // Never run: shown, and left for its Start button, as in the window.
      expect(
        shell.host.commands.where((c) => c.contains("--tab 'one'")),
        isEmpty,
      );
    }, variant: linux);

    testWidgets('what is written in it starts an agent in the card', (
      tester,
    ) async {
      final shell = await _startAgents(tester);
      await _chord(tester, LogicalKeyboardKey.keyT);
      await tester.enterText(
        find.byKey(const ValueKey('launcher-field')),
        'fix the build',
      );
      await _settle(tester);
      // Nothing matches, so the composer is up, or the row that opens it is.
      if (find.byKey(const ValueKey('launcher-send')).evaluate().isEmpty) {
        await tester.tap(row('new'));
        await _settle(tester);
      }
      await tester.tap(find.byKey(const ValueKey('launcher-send')));
      await _settle(tester);

      expect(launcher, findsNothing);
      expect(shown(tester), isNot(anyOf(isNull, '', 'one', 'two')));
      expect(_sessions(tester).agentTabs, hasLength(1));
      expect(
        shell.host.commands.where(
          (c) =>
              c.contains(' start ') && c.contains("--tab '${shown(tester)}'"),
        ),
        isNotEmpty,
      );
      expect(
        shell.host.commands.where(
          (c) => c.contains(' attach ') && !c.contains("'${shown(tester)}'"),
        ),
        isEmpty,
      );
    }, variant: linux);

    /// A new agent with a first message, written in the launcher.
    Future<void> startNew(WidgetTester tester) async {
      await _chord(tester, LogicalKeyboardKey.keyT);
      await tester.enterText(
        find.byKey(const ValueKey('launcher-field')),
        'fix the build',
      );
      await _settle(tester);
      if (find.byKey(const ValueKey('launcher-send')).evaluate().isEmpty) {
        await tester.tap(row('new'));
        await _settle(tester);
      }
      await tester.tap(find.byKey(const ValueKey('launcher-send')));
      await _settle(tester);
    }

    Iterable<String> commands(_AgentShell shell, String verb, String tab) =>
        shell.host.commands.where(
          (c) => c.contains(' $verb ') && c.contains("--tab '$tab'"),
        );

    testWidgets('a new agent from the card sends one start', (tester) async {
      final shell = await _startAgents(tester);
      // The host takes a while over it, as a real one does.
      shell.host.startDelay = const Duration(milliseconds: 100);
      await startNew(tester);

      final made = shown(tester)!;
      expect(commands(shell, 'start', made), hasLength(1));
      expect(
        commands(shell, 'start', made).single,
        isNot(contains('--resume')),
      );
      expect(commands(shell, 'attach', made), hasLength(1));
      expect(_sessions(tester).agentTabs, hasLength(1));

      // What was typed still reaches it, once, when its relay is live.
      for (final ev in [
        {'relay': 'attached', 'protocol': 1},
        {'relay': 'live', 'upto': 0},
      ]) {
        shell.attached.single.add(
          utf8.encode('${jsonEncode({'seq': 0, 'ev': ev})}\n'),
        );
      }
      await _settle(tester);
      expect('fix the build'.allMatches('${shell.written}'), hasLength(1));
    }, variant: linux);

    testWidgets('a new agent the host refuses is not started a second time', (
      tester,
    ) async {
      final shell = await _startAgents(tester);
      shell.host.failNextStart = 'start: no such folder';
      await startNew(tester);

      expect(commands(shell, 'start', shown(tester)!), hasLength(1));
      // Its own tab, which says why; the one standing in for it is gone.
      expect(find.byKey(const ValueKey('start-error')), findsOneWidget);
      expect(_sessions(tester).agentTabs, hasLength(1));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    }, variant: linux);

    testWidgets('Esc returns focus', (tester) async {
      await _startAgents(tester);
      await terminal(tester);
      final had = FocusManager.instance.primaryFocus;

      await _chord(tester, LogicalKeyboardKey.keyT);
      expect(launcher, findsOneWidget);
      expect(FocusManager.instance.primaryFocus, isNot(had));
      await _escape(tester);

      expect(launcher, findsNothing);
      expect(FocusManager.instance.primaryFocus, had);
      expect(_sessions(tester).agentTabs, isEmpty);
    }, variant: mac);

    testWidgets('a terminal keeps Ctrl+T', (tester) async {
      final shell = await _startAgents(tester);
      await terminal(tester);
      shell.sent.clear();

      await _chord(tester, LogicalKeyboardKey.keyT);

      expect(launcher, findsNothing);
      expect(shell.sent, contains('\x14'));
    }, variant: linux);

    testWidgets('with no workspace the setup card shows instead', (
      tester,
    ) async {
      final shell = await _startAgents(tester);
      shell.host.files.clear();
      await tester.widget<V2Shell>(find.byType(V2Shell)).home.refresh();
      await _settle(tester);

      await _chord(tester, LogicalKeyboardKey.keyT);

      expect(find.byType(SetupCard), findsOneWidget);
      expect(launcher, findsNothing);
      expect(_sessions(tester).agentTabs, isEmpty);
    }, variant: linux);

    testWidgets('a host not connected is connected first', (tester) async {
      await _startAgents(tester, connect: false);
      final home = tester.widget<V2Shell>(find.byType(V2Shell)).home;
      expect(home.isLive(theirs.id), isFalse);

      await _chord(tester, LogicalKeyboardKey.keyT);

      expect(home.isLive(theirs.id), isTrue);
      expect(launcher, findsOneWidget);
    }, variant: linux);

    testWidgets('a host with the agent that was never read opens it at once', (
      tester,
    ) async {
      await _startAgents(
        tester,
        workspace: _shop(),
        connect: false,
        read: false,
      );
      await agentConsent.record(theirs.id, '1.0.1');
      addTearDown(() => agentConsent.record(theirs.id, null));

      await _chord(tester, LogicalKeyboardKey.keyT);

      expect(launcher, findsOneWidget);
      expect(row('agent-shop-one'), findsOneWidget);
    }, variant: linux);

    testWidgets("the sidebar's New Tab opens it, and Import several closed "
        'leaves no tab behind', (tester) async {
      await _startAgents(tester);
      await tester.tap(find.text('New Tab'));
      await _settle(tester);
      expect(launcher, findsOneWidget);
      expect(_sessions(tester).agentTabs, isEmpty);

      await tester.tap(find.byKey(const ValueKey('launcher-filter-sessions')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('launcher-import-several')));
      await _settle(tester);
      expect(find.byType(ImportSessionsDialog), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('import-cancel')));
      await _settle(tester);

      expect(_sessions(tester).agentTabs, isEmpty);
      expect(_sessions(tester).activeAgent, isNull);
      expect(find.byType(HostsPage), findsOneWidget);
    }, variant: linux);

    testWidgets('on a phone New agent is the launcher as a page, and what is '
        "picked opens in the agent's", (tester) async {
      await _startAgents(tester);
      tester.view.physicalSize = const Size(400, 800);
      await _settle(tester);
      tester
          .widget<V2Shell>(find.byType(V2Shell))
          .onOpenAgent(
            theirs,
            AgentFocus(workspace: 'shop', project: 'api', newAgent: true),
          );
      await _settle(tester);
      expect(launcher, findsOneWidget);
      expect(find.byType(AgentWindowPage), findsNothing);
      expect(tester.getSize(find.byType(Dialog)), const Size(400, 800));

      await tester.tap(row('agent-shop-two'));
      await _settle(tester);
      expect(find.byType(AgentWindowPage), findsOneWidget);
      expect(_view(tester).focus!.value!.launch, isNotNull);
      final view = tester.state(find.byType(AgentWorkspaceView)) as dynamic;
      expect(view.selectedForTest, 'shop/two');
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    List<String?> tmuxTabs(WidgetTester tester) => [
      for (final session in _sessions(tester).sessions) session.tmuxName,
    ];

    testWidgets('the strip\'s + opens it, and its New terminal makes one of no '
        'project with a tab of its own', (tester) async {
      final shell = _TmuxAgentShell();
      await _startAgents(tester, as: shell);
      // The strip has its + only in a window with no sidebar beside it.
      tester.view.physicalSize = const Size(700, 800);
      await _settle(tester);
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is TuiTooltip && w.message == 'New tab',
        ),
      );
      await _settle(tester);
      expect(launcher, findsOneWidget);
      expect(find.byType(HostsPage), findsOneWidget, reason: 'still under it');

      await tester.tap(row('terminal'));
      await _settle(tester);
      expect(launcher, findsNothing);
      expect(shell.tmux, ['ade_shop__1']);
      expect(tmuxTabs(tester), ['ade_shop__1']);

      // Its row in the sidebar is that tab's: no second one.
      tester.view.physicalSize = const Size(1200, 800);
      await _settle(tester);
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is SidebarRow && w.logName == 'Terminal',
        ),
      );
      await _settle(tester);
      expect(tmuxTabs(tester), ['ade_shop__1']);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }, variant: linux);

    testWidgets('with a project picked New terminal still starts at No '
        'project, and only a choice binds it, to a tab of its own', (
      tester,
    ) async {
      final shell = _TmuxAgentShell();
      await _startAgents(tester, as: shell);
      tester.widget<V2Shell>(find.byType(V2Shell)).home.showProject('api');
      await _settle(tester);
      await _chord(tester, LogicalKeyboardKey.keyT);
      expect(
        find.descendant(of: row('terminal'), matching: find.text('No project')),
        findsOneWidget,
      );
      await tester.tap(row('chip-terminal-project'));
      await _settle(tester);
      await tester.tap(find.text('api').last);
      await _settle(tester);
      await tester.tap(row('terminal'));
      await _settle(tester);

      expect(shell.tmux, ['ade_shop__1']);
      expect(shell.bound, {'ade_shop__1': 'api'});
      expect(tmuxTabs(tester), ['ade_shop__1']);
      expect(find.byType(AgentWindowPage), findsNothing, reason: 'no panel');
      expect(
        find.byWidgetPredicate(
          (w) => w is SidebarRow && w.label == 'Terminal 1',
        ),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }, variant: linux);

    for (final (project, session) in const [
      // A project's is a tab of its own too, bound to the project.
      (null, 'ade_shop__1'),
      ('api', 'ade_shop__1'),
    ]) {
      testWidgets('a command written in it runs in a new terminal of '
          '${project ?? 'no project'}', (tester) async {
        final shell = _TmuxAgentShell();
        await _startAgents(tester, as: shell);
        await _chord(tester, LogicalKeyboardKey.keyT);
        await tester.enterText(
          find.byKey(const ValueKey('launcher-field')),
          'htop -d 5',
        );
        await _settle(tester);
        await tester.pump(const Duration(milliseconds: 700));
        await _settle(tester);
        if (project != null) {
          await tester.tap(row('chip-run-project'));
          await _settle(tester);
          await tester.tap(find.text(project).last);
          await _settle(tester);
        }
        await tester.tap(row('run'));
        await _settle(tester);

        expect(launcher, findsNothing);
        expect(shell.tmux, [session]);
        expect(shell.bound, project == null ? isEmpty : {session: project});
        expect(shell.typed, ["'$session' 'htop -d 5' '15'"]);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      }, variant: linux);
    }

    for (final (name, said, busy, full) in const [
      (
        'a shell that never reaches its prompt',
        'did not reach its prompt',
        true,
        false,
      ),
      ('a terminal that cannot be made', 'no space left', false, true),
    ]) {
      testWidgets('$name keeps the command to copy', (tester) async {
        final shell = _TmuxAgentShell()
          ..busy = busy
          ..full = full;
        final copied = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied.add((call.arguments as Map)['text'] as String);
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        await _startAgents(tester, as: shell);
        await _chord(tester, LogicalKeyboardKey.keyT);
        await tester.enterText(
          find.byKey(const ValueKey('launcher-field')),
          'htop -d 5',
        );
        await _settle(tester);
        await tester.pump(const Duration(milliseconds: 700));
        await _settle(tester);
        await tester.tap(row('run'));
        await _settle(tester);

        expect(find.textContaining(said), findsOneWidget);
        await tester.tap(find.text('Copy command'));
        await _settle(tester);
        expect(copied, ['htop -d 5']);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 31));
      }, variant: linux);
    }

    testWidgets(
      'typing in the new terminal during a slow start aborts auto-typing '
      'and keeps the command to copy',
      (tester) async {
        final wait = Completer<String>();
        final shell = _TmuxAgentShell()..waitToType = wait;
        final copied = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied.add((call.arguments as Map)['text'] as String);
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        await _startAgents(tester, as: shell);
        await _chord(tester, LogicalKeyboardKey.keyT);
        await tester.enterText(
          find.byKey(const ValueKey('launcher-field')),
          'echo hello',
        );
        await _settle(tester);
        await tester.pump(const Duration(milliseconds: 700));
        await _settle(tester);
        await tester.tap(row('run'));
        await _settle(tester);

        // Still waiting for the shell prompt: no toast yet.
        expect(find.textContaining('did not reach its prompt'), findsNothing);
        expect(shell.tmux, ['ade_shop__1']);

        // User types into the new terminal tab while the shell is starting up.
        final sessions = tester.widget<V2Shell>(find.byType(V2Shell)).sessions;
        final tab = sessions.sessions.singleWhere(
          (s) => s.tmuxName == 'ade_shop__1',
        );
        tab.terminal.textInput('ls');
        await _settle(tester);

        expect(find.textContaining('did not reach its prompt'), findsOneWidget);
        await tester.tap(find.text('Copy command'));
        await _settle(tester);
        expect(copied, ['echo hello']);

        // Late host completion causes no error.
        wait.complete('busy');
        await _settle(tester);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 31));
      },
      variant: linux,
    );

    testWidgets(
      'Open as tab in an agent card\'s panel gives the terminal a tab '
      'and a sidebar row',
      (tester) async {
        final shell = _TmuxAgentShell();
        await _startAgents(tester, as: shell);
        await _openRow(tester, 'one');
        expect(shell.tmux, ['ade_shop_api_1']);
        // The sidebar's: the panel's column has rows of the same names.
        Finder rows(String label) => find.descendant(
          of: find.byType(HomeMode),
          matching: find.byWidgetPredicate(
            (w) => w is SidebarRow && w.label == label,
          ),
        );
        // The panel's + adds the panel's own: no sidebar row, read again too.
        await tester.tap(find.byKey(const ValueKey('terminal-add')));
        await _settle(tester);
        await tester.widget<V2Shell>(find.byType(V2Shell)).home.refresh();
        await _settle(tester);
        expect(shell.tmux, ['ade_shop_api_1', 'ade_shop_api_2']);
        expect(rows('Terminal 1'), findsNothing);
        expect(rows('Terminal 2'), findsNothing);

        // The one on show, the second.
        await tester.tap(find.byKey(const ValueKey('terminal-more')));
        await _settle(tester);
        await tester.tap(find.text('Open as tab'));
        await _settle(tester);
        expect(shell.bound, {'ade_shop_api_2': 'api'});
        expect(tmuxTabs(tester), ['ade_shop_api_2']);
        expect(rows('Terminal 2'), findsOneWidget);
        expect(rows('Terminal 1'), findsNothing);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      },
      variant: linux,
    );

    testWidgets(
      'an agent card\'s launcher opens a terminal and a database too',
      (tester) async {
        final shell = _TmuxAgentShell();
        await _startAgents(tester, as: shell);
        await _openRow(tester, 'one');
        await _chord(tester, LogicalKeyboardKey.keyT);
        await tester.tap(row('database'));
        await _settle(tester);
        // With none saved, the form for one.
        expect(find.text('Add database'), findsOneWidget);
        await tester.tap(find.text('Cancel').last);
        await _settle(tester);

        await _openRow(tester, 'one');
        await _chord(tester, LogicalKeyboardKey.keyT);
        await tester.tap(row('terminal'));
        await _settle(tester);
        // The card's own dock made the project's.
        expect(shell.tmux.last, 'ade_shop__1');
        expect(tmuxTabs(tester), ['ade_shop__1']);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      },
      variant: linux,
    );
  });

  for (final panel in ['files', 'git']) {
    testWidgets('a tab brought back asks nothing through the $panel panel: it '
        'says it needs its password, and its button asks (#1253)', (
      tester,
    ) async {
      FlutterSecureStorage.setMockInitialValues({});
      agentLayout.reset();
      SharedPreferences.setMockInitialValues({
        ..._prefs(active: work),
        'sshbox.v2.panel.open': true,
        'sshbox.v2.panel.tab': panel,
        'sshbox.tabs.v1': jsonEncode({
          'sessions': [
            {'hostId': 'theirs', 'tmux': 'sshbox-abc'},
          ],
          'databases': <String>[],
        }),
        HomeStore.key: jsonEncode({
          'picked': {work: 'theirs'},
          'hosts': {
            'theirs': {
              'ws': 'shop',
              'open': <String, String>{},
              'cache': [_shop()],
            },
          },
        }),
      });
      await _start(
        tester,
        _Locked(),
        ensure: (_, _) async => const AgentInstall.installed(
          path: '/h/jeansh-agent',
          version: '1.0.1',
        ),
      );
      _sessions(tester).select(_sessions(tester).sessions.single.id);
      await _settle(tester);
      await _settle(tester);

      expect(find.byType(SecretPrompt, skipOffstage: false), findsNothing);
      final inPanel = find.descendant(
        of: find.byKey(const ValueKey('right-panel')),
        matching: find.byType(NeedsSecretNote),
      );
      expect(inPanel, findsOneWidget);
      expect(
        find.descendant(
          of: inPanel,
          matching: find.text('Needs its password.'),
        ),
        findsOneWidget,
      );

      await tester.tap(
        find.descendant(
          of: inPanel,
          matching: find.bySemanticsLabel('Enter password'),
        ),
      );
      await _settle(tester);
      expect(find.byType(SecretPrompt), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Cancel').last);
      await _settle(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    }, variant: const TargetPlatformVariant({TargetPlatform.macOS}));
  }

  group('at rest', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

    /// The app with [count] tmux shells of [theirs] open, one of them showing.
    Future<List<TmuxPaneHost>> shells(WidgetTester tester, int count) async {
      final hosts = <TmuxPaneHost>[];
      SharedPreferences.setMockInitialValues({
        ..._prefs(active: work),
        'sshbox.hosts.v1': jsonEncode([
          theirs.copyWith(useTmux: true).toJson(),
        ]),
      });
      await _start(
        tester,
        _Shell(),
        // Connections to one host's tmux server.
        make: () => TmuxPaneHost(hosts),
      );
      final strip = tester.widget<TabsShell>(find.byType(TabsShell));
      for (var i = 0; i < count; i++) {
        unawaited(strip.onOpenHost(theirs.id));
        await _settle(tester);
      }
      expect(_sessions(tester).sessions, hasLength(count));
      await _onMachine(tester);
      return hosts;
    }

    for (final count in [1, 15]) {
      testWidgets('$count shell tabs draw no frame; a new program and folder '
          'and a lost connection show', (tester) async {
        final hosts = await shells(tester, count);
        int asked() => hosts.fold(0, (n, h) => n + h.commands.length);
        final before = asked();
        final frames = await _framesInAMinute(tester);
        debugPrint(
          'at rest, $count shells: $frames frames, '
          '${asked() - before} commands',
        );
        expect(frames, 0);
        // One command a round answers for every tab of the host, and it goes
        // on being asked as often as the tab on screen was.
        expect(asked() - before, 60 ~/ ShellFolder.every.inSeconds);

        for (final host in hosts) {
          host.folder = '/srv/moved';
          host.program = 'htop';
        }
        await tester.pump(ShellFolder.every);
        await _settle(tester);
        expect(find.textContaining('/srv/moved'), findsWidgets);
        expect(find.textContaining('htop'), findsWidgets);

        expect(find.byTooltip('Reconnect'), findsNothing);
        for (final host in hosts) {
          host.status.value = SessionStatus.failed;
        }
        await _settle(tester);
        expect(find.byTooltip('Reconnect'), findsWidgets);
      }, variant: mac);
    }

    testWidgets('shell tabs not on screen are asked rarely, and at once when '
        'one is shown', (tester) async {
      final hosts = await shells(tester, 3);
      int asked() => hosts.fold(0, (n, h) => n + h.commands.length);
      final sessions = _sessions(tester);
      final ids = [for (final s in sessions.sessions) s.id];

      // Another page is on screen, and no shell tab.
      sessions.select(null);
      await _settle(tester);
      final before = asked();
      await _framesInAMinute(tester);
      debugPrint('3 shells, none on screen: ${asked() - before} commands');
      expect(asked() - before, 60 ~/ (5 * ScreenPoll.rarely));

      // From one tab to another, before either is asked again.
      sessions.select(ids.last);
      await _settle(tester);
      for (final (i, host) in hosts.indexed) {
        host.folder = '/srv/tab$i';
        host.program = 'vim$i';
      }
      sessions.select(ids.first);
      // No time passes, so no round does: the showing alone asks.
      for (var i = 0; i < 5; i++) {
        await tester.pump();
      }
      Finder said(Type where, String text) => find.descendant(
        of: find.byType(where),
        matching: find.textContaining(text),
      );
      expect(said(TerminalHeader, 'vim0'), findsOneWidget);
      expect(said(TerminalHeader, '/srv/tab0'), findsOneWidget);
      expect(said(SidebarRow, '/srv/tab0'), findsOneWidget);

      // One round answers each tab with its own pane.
      hosts[0].folder = '/srv/again';
      await tester.pump(ShellFolder.every);
      await _settle(tester);
      expect(find.textContaining('/srv/again'), findsWidgets);
    }, variant: mac);

    Finder said(Type where, String text) => find.descendant(
      of: find.byType(where),
      matching: find.textContaining(text),
    );

    /// Two or more shells open, in folders and running programs of their own.
    Future<List<TmuxPaneHost>> named(WidgetTester tester, int count) async {
      final hosts = await shells(tester, count);
      for (final (i, host) in hosts.indexed) {
        host.folder = '/srv/t$i';
        host.program = 'prog$i';
      }
      // Long enough for those not on screen to have been asked too.
      await tester.pump(ShellFolder.every * ScreenPoll.rarely);
      await _settle(tester);
      return hosts;
    }

    /// The last two shells opened, side by side.
    Future<void> split(WidgetTester tester) async {
      final name = _sessions(tester).sessions.first.host.displayName;
      await tester.tap(
        find.textContaining(name).last,
        buttons: kSecondaryButton,
      );
      await _settle(tester);
      await tester.tap(find.text('Group with…'));
      await _settle(tester);
      await tester.tap(find.textContaining(name).last);
      await _settle(tester);
      expect(find.byType(TerminalHeader), findsNWidgets(2));
    }

    /// Looks [seconds] long, ten times a second, that [check] holds.
    Future<void> throughout(
      WidgetTester tester,
      int seconds,
      VoidCallback check,
    ) async {
      for (var i = 0; i < seconds * 10; i++) {
        check();
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('a hidden shell tab whose connection hangs changes nothing of '
        'what the others show', (tester) async {
      final hosts = await named(tester, 3);
      hosts[0].hung = true;
      await throughout(tester, 65, () {
        expect(said(TerminalHeader, 'prog2'), findsOneWidget);
        expect(said(TerminalHeader, '/srv/t2'), findsOneWidget);
        expect(said(SidebarRow, '/srv/t1'), findsOneWidget);
        expect(said(SidebarRow, '/srv/t2'), findsOneWidget);
      });
    }, variant: mac);

    for (final gone in [0, 1]) {
      testWidgets('a split pane whose connection hangs, shell $gone, changes '
          'nothing of what the other shows', (tester) async {
        final hosts = await named(tester, 2);
        await split(tester);
        hosts[gone].hung = true;
        final well = 1 - gone;
        await throughout(tester, 40, () {
          expect(said(TerminalHeader, 'prog$well'), findsOneWidget);
          expect(said(TerminalHeader, '/srv/t$well'), findsOneWidget);
          expect(said(SidebarRow, '/srv/t$well'), findsOneWidget);
        });
        // And goes on following it.
        hosts[well].folder = '/srv/on';
        await tester.pump(ShellFolder.every + const Duration(seconds: 2));
        await _settle(tester);
        expect(said(TerminalHeader, '/srv/on'), findsOneWidget);
        expect(said(SidebarRow, '/srv/on'), findsOneWidget);
      }, variant: mac);
    }

    /// What [hosts] were asked in the minute, each shell's program and
    /// folder looked for all along: [split] ones in headers of their own.
    Future<int> askedOnSlow(
      WidgetTester tester,
      List<TmuxPaneHost> hosts, {
      required bool split,
      // The sidebar's rows that showed their folder: the list builds those
      // that fit.
      required int rows,
    }) async {
      int all() => hosts.fold(0, (n, host) => n + host.commands.length);
      final before = all();
      await throughout(tester, 60, () {
        for (var i = split ? 0 : hosts.length - 1; i < hosts.length; i++) {
          expect(said(TerminalHeader, 'prog$i'), findsOneWidget);
          expect(said(TerminalHeader, '/srv/t$i'), findsOneWidget);
        }
        expect(said(SidebarRow, '/srv/t'), findsNWidgets(rows));
      });
      return all() - before;
    }

    for (final (count, side) in [(2, true), (15, false)]) {
      for (final ms in [500, 1500, 2000, 2900]) {
        testWidgets('a healthy host that takes $ms ms: ${side ? 'a split of '
                      'two' : '$count shell tabs'} show all they did, at twice '
            'the commands of one at most', (tester) async {
          final hosts = await named(tester, count);
          if (side) await split(tester);
          final rows = said(SidebarRow, '/srv/t').evaluate().length;
          expect(rows, side ? count : greaterThan(10));
          for (final host in hosts) {
            host.delay = Duration(milliseconds: ms);
          }
          // Those not on screen have been asked over it too.
          await tester.pump(ShellFolder.every * ScreenPoll.rarely);
          await tester.pump(const Duration(seconds: 4));
          final asked = await askedOnSlow(
            tester,
            hosts,
            split: side,
            rows: rows,
          );
          debugPrint(
            '$ms ms, ${side ? 'a split of two' : '$count shells'}: $asked '
            'commands a minute',
          );
          expect(asked, lessThanOrEqualTo(24));
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 10));
        }, variant: mac);
      }
    }

    testWidgets('both panes of a split are followed in the sidebar as often', (
      tester,
    ) async {
      final hosts = await named(tester, 2);
      await split(tester);
      for (var round = 0; round < 3; round++) {
        for (final (i, host) in hosts.indexed) {
          host.folder = '/srv/$round-$i';
        }
        await tester.pump(ShellFolder.every);
        await _settle(tester);
        expect(said(SidebarRow, '/srv/$round-0'), findsOneWidget);
        expect(said(SidebarRow, '/srv/$round-1'), findsOneWidget);
      }
    }, variant: mac);

    Future<_CountingShell> agent(WidgetTester tester) async {
      final shell = _CountingShell();
      await _startAgents(tester, as: shell);
      await _openRow(tester, 'one');
      await tester.pump(const Duration(seconds: 6));
      await _settle(tester);
      return shell;
    }

    HomeStore store(WidgetTester tester) =>
        tester.widget<V2Shell>(find.byType(V2Shell)).home;

    testWidgets('an idle agent tab draws no frame; an agent that starts to '
        'wait and a new terminal show', (tester) async {
      final shell = await agent(tester);
      shell.ran.clear();
      final frames = await _framesInAMinute(tester);
      debugPrint(
        'at rest, an agent tab: $frames frames, '
        '${shell.ran.length} commands',
      );
      expect(frames, 0);
      // The sidebar and the agent view ask the host in one round: each of its
      // lists once.
      const rounds = 60 ~/ 5;
      expect(shell.ran.where((c) => c.endsWith(' ws list')), hasLength(rounds));
      expect(shell.ran.where((c) => c.endsWith('" list')), hasLength(rounds));
      expect(
        shell.ran.where((c) => c == terminalListCommand()),
        hasLength(rounds),
      );

      final home = store(tester);
      final one = home.projects.single.tabs.first;
      shell.host.states['shop/one'] = 'running';
      shell.host.holds['shop/one'] = {'asking': 1, 'turn': true};
      await tester.pump(const Duration(seconds: 5));
      await _settle(tester);
      expect(home.statusOf(one), HomeAgentStatus.needsYou);

      shell.tmux.add('ade_shop_api_7');
      await tester.pump(const Duration(seconds: 5));
      await _settle(tester);
      expect(find.textContaining('Terminal 7'), findsWidgets);
    }, variant: mac);

    // [older] is a view whose poll was there before the sidebar's, as an agent
    // tab brought back after a restart may be.
    for (final older in [false, true]) {
      testWidgets('an agent view whose connection hangs, '
          '${older ? 'polling before the sidebar' : 'opened from it'}: needs '
          'you is told as soon as before', (tester) async {
        final shell = _HangShell();
        var hung = false;
        final view = Object();
        final end = older
            ? PollRound.every(const Duration(seconds: 5), (_) {
                if (!hung) return;
                unawaited(
                  PollRound.shared(
                    theirs.id,
                    AgentCommands.list(null),
                    () => Completer<String>().future,
                    over: view,
                  ),
                );
              })
            : null;
        await _startAgents(tester, as: shell);
        await _openRow(tester, 'one');
        await tester.pump(const Duration(seconds: 6));
        await _settle(tester);
        final home = store(tester);
        final one = home.projects.single.tabs.first;
        for (var turn = 0; turn < 2; turn++) {
          shell.host.states['shop/one'] = 'running';
          shell.host.holds['shop/one'] = {'asking': 0, 'turn': true};
          await tester.pump(const Duration(seconds: 10));
          expect(home.statusOf(one), isNot(HomeAgentStatus.needsYou));
          // Right after a tick, the longest there is to wait: the hang starts
          // and the agent asks at once.
          final before = shell.lists;
          while (shell.lists == before) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          await tester.pump(const Duration(milliseconds: 100));
          older ? hung = true : shell.hung = true;
          shell.host.holds['shop/one'] = {'asking': 1, 'turn': true};
          var waited = 0;
          while (home.statusOf(one) != HomeAgentStatus.needsYou &&
              waited < 300) {
            await tester.pump(const Duration(milliseconds: 100));
            waited++;
          }
          expect(waited, lessThanOrEqualTo(50), reason: 'turn $turn');
        }
        end?.call();
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 5));
      }, variant: mac);
    }

    testWidgets('a usage limit line at rest draws no frame; its words change '
        'when the reset comes', (tester) async {
      var now = DateTime(2026, 6, 10, 20);
      chatNow = () => now;
      addTearDown(() => chatNow = DateTime.now);
      final shell = await agent(tester);
      final at = now.add(const Duration(minutes: 5)).millisecondsSinceEpoch;
      shell.host.states['shop/one'] = 'sleeping';
      shell.host.holds['shop/one'] = {'limit': 'waiting', 'limit_at': at};
      for (final ev in [
        {'relay': 'attached', 'protocol': 1, 'limit': true},
        {'relay': 'live'},
        {'relay': 'limit', 'state': 'waiting', 'at': at},
      ]) {
        shell.attached.last.add(
          utf8.encode('${jsonEncode({'seq': 0, 'ev': ev})}\n'),
        );
      }
      await tester.pump(const Duration(seconds: 6));
      await _settle(tester);
      expect(find.textContaining('Continues by itself at'), findsOneWidget);
      expect(find.textContaining('Waiting for limit · '), findsWidgets);
      final frames = await _framesInAMinute(tester);
      debugPrint('at rest, a limit line: $frames frames');
      expect(frames, 0);

      // The reset has come and the host's row still says the same: the line
      // and the sidebar drop the time.
      now = now.add(const Duration(minutes: 6));
      await tester.pump(const Duration(minutes: 6));
      await _settle(tester);
      expect(find.textContaining('Continuing now'), findsOneWidget);
      expect(find.textContaining('Waiting for limit · '), findsNothing);
      expect(find.textContaining('Waiting for limit'), findsWidgets);
      expect(await _framesInAMinute(tester), 0);
    }, variant: mac);

    testWidgets('a hidden window asks for the screen alone no more, and once '
        'when it is back', (tester) async {
      final shell = await agent(tester);
      // The panel's and the sidebar's lists of terminals.
      int lists() => shell.ran.where((c) => c == terminalListCommand()).length;
      void life(AppLifecycleState state) =>
          tester.binding.handleAppLifecycleStateChanged(state);
      addTearDown(() => life(AppLifecycleState.resumed));

      // Only out of focus, it is still looked at.
      life(AppLifecycleState.inactive);
      shell.ran.clear();
      await tester.pump(const Duration(seconds: 6));
      expect(lists(), greaterThan(0));

      life(AppLifecycleState.hidden);
      shell.ran.clear();
      await tester.pump(const Duration(minutes: 1));
      debugPrint('hidden, an agent tab: ${shell.ran.length} commands');
      expect(lists(), 0);
      // The agents are still read: a wait is told of by a notification.
      expect(shell.ran, isNotEmpty);

      // With nobody to tell, nothing is asked at all.
      agentDefaults.notify.value = false;
      addTearDown(() => agentDefaults.notify.value = true);
      shell.ran.clear();
      await tester.pump(const Duration(minutes: 1));
      debugPrint('hidden, notices off: ${shell.ran.length} commands');
      // But for the channel names are pushed over, which this fake hangs up
      // on: it is opened again, and is no poll.
      expect(shell.ran.where((c) => !c.contains('jeansh-names')), isEmpty);

      shell.ran.clear();
      life(AppLifecycleState.inactive);
      await tester.pump();
      // At once, not at the next tick.
      expect(lists(), greaterThan(0));
    }, variant: mac);
  });
}

/// A machine whose password is saved nowhere.
class _Locked extends _AgentFilesShell {
  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async {
    if (await secrets.read(SecretKeys.password(host.id)) == null) {
      throw SecretException(
        'Needs its password.',
        host: host,
        kind: SecretKind.password,
        chain: [host],
      );
    }
    return this;
  }
}

/// Hangs the agent view's asking for the agents, and no other: the sidebar and
/// the view share this shell, so the caller is told apart by the stack.
class _HangShell extends _TmuxAgentShell {
  var hung = false;

  /// How often the agents were asked for.
  var lists = 0;

  @override
  Future<CommandChannel> open(String command) {
    if (command.endsWith('" list')) {
      lists++;
      if (hung && StackTrace.current.toString().contains('refreshStates')) {
        return Future.value((
          output: StreamController<Uint8List>().stream,
          write: (Uint8List _) {},
          close: () {},
        ));
      }
    }
    return super.open(command);
  }
}
