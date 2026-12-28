import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/toast.dart';

/// A tab of this machine brought back after its tmux session has gone starts a
/// new one by itself (#1043); any other tab asks, and says so once.

/// A machine that is up the moment it is asked for, says whether a tmux
/// session is there with [tmuxThere], and speaks enough of control mode for a
/// tab to run in tmux, its one pane in [folder]. With [startsTmux] false it
/// cannot start tmux, so a tab falls back to a plain shell.
class _Machine
    implements
        SessionTransport,
        TerminalSession,
        CommandCapable,
        ChannelCapable {
  _Machine({this.tmuxThere = true, this.startsTmux = true});

  bool tmuxThere;
  final bool startsTmux;
  String folder = '/work/api/sub';

  /// Every tmux attach asked for, as the whole command.
  final opened = <String>[];
  var _number = 0;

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
    status.value = SessionStatus.connected;
    return this;
  }

  @override
  Stream<String> run(String command, {bool pty = false}) =>
      command.contains('has-session')
      ? Stream.value(tmuxThere ? 'yes' : 'no')
      : const Stream.empty();

  @override
  Future<CommandChannel> open(String command) async {
    opened.add(command);
    if (!startsTmux) {
      throw const SshSessionException('tmux will not start here');
    }
    final output = StreamController<Uint8List>();
    void say(String line) =>
        output.add(Uint8List.fromList(utf8.encode('$line\n')));
    say('%session-changed \$1 test');
    return (
      output: output.stream,
      write: (Uint8List data) {
        for (final command in utf8.decode(data).trim().split('\n')) {
          final number = ++_number;
          say('%begin 1789000000 $number 1');
          if (command.startsWith('display -p "#{window_id}')) {
            say('@1\tb25d,80x24,0,0,1\t%1');
          } else if (command.contains('pane_current_path') &&
              command.startsWith('display -p -t')) {
            say('/bin/sh\tsh\t$folder');
          }
          say('%end 1789000000 $number 1');
        }
      },
      close: () {},
    );
  }

  @override
  final ValueNotifier<SessionStatus> status = ValueNotifier(
    SessionStatus.connected,
  );

  // A stream of its own each time, whose cancel ends in the test's zone.
  @override
  Stream<String> get output =>
      StreamController<String>(onCancel: () async {}).stream;

  @override
  String? get failure => null;

  @override
  void send(String data) {}

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {}

  @override
  Future<void> dispose() async {}
}

const _box = HostProfile(
  id: 'h1',
  label: 'box',
  host: 'box',
  username: 'me',
  useTmux: true,
);

const _said =
    'The earlier session ended, and what ran in it is not running any more. '
    'This is a new one.';

int _notices() => shownToasts.where((m) => m == _said).length;

Map<String, Object> _saved({
  String hostId = localHostId,
  String tmux = 'sshbox-abc',
  String? folder = '/work/api',
}) => {
  'sshbox.hosts.v1': jsonEncode([_box.toJson()]),
  'sshbox.telemetry.notice': true,
  'sshbox.tabs.v1': jsonEncode({
    'sessions': [
      {
        'hostId': hostId,
        'tmux': tmux,
        'folder': ?folder,
        'files': [],
        'web': [],
      },
    ],
    'databases': [],
  }),
};

Future<Map<String, dynamic>> _savedTab() async {
  final prefs = await SharedPreferences.getInstance();
  final saved = jsonDecode(
    prefs.getString(SessionManager.defaultSavedKey)!,
  ) as Map<String, dynamic>;
  return (saved['sessions'] as List).single as Map<String, dynamic>;
}

void _quietPlatform(WidgetTester tester) {
  final messenger = tester.binding.defaultBinaryMessenger;
  AndroidFlutterLocalNotificationsPlugin.registerWith();
  messenger.setMockMethodCallHandler(
    const MethodChannel('dexterous.com/flutter/local_notifications'),
    (call) async => switch (call.method) {
      'initialize' || 'requestNotificationsPermission' => true,
      'getActiveNotifications' => const <Object>[],
      _ => null,
    },
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('sshbox/share'),
    (_) async => null,
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('com.llfbandit.app_links/messages'),
    (_) async => null,
  );
  messenger.setMockStreamHandler(
    const EventChannel('com.llfbandit.app_links/events'),
    MockStreamHandler.inline(onListen: (_, _) {}),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The app started over what was saved, and the tab named [tab] shown, which
/// is what connects it.
Future<void> _show(WidgetTester tester, _Machine machine, String tab) async {
  _quietPlatform(tester);
  shownToasts.clear();
  await tester.pumpWidget(
    SshboxApp(key: UniqueKey(), transport: (_, _) => machine),
  );
  await _settle(tester);
  await tester.tap(
    find.descendant(of: find.byType(TabStrip), matching: find.text(tab)),
  );
  await _settle(tester);
}

/// The tab closed, which ends what it keeps running, and its toasts gone.
Future<void> _close(WidgetTester tester, String tab) async {
  await tester.pump(const Duration(seconds: 10));
  await tester.tap(find.byTooltip('Close $tab'));
  await _settle(tester);
  await tester.pump(const Duration(seconds: 10));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final linux = TargetPlatformVariant.only(TargetPlatform.linux);

  testWidgets('a Local tab whose session is gone starts a new one where it '
      'was, and says so once', (tester) async {
    SharedPreferences.setMockInitialValues(_saved());
    final machine = _Machine(tmuxThere: false);
    await _show(tester, machine, 'Local shell');

    expect(machine.opened, hasLength(1));
    expect(
      machine.opened.single,
      startsWith("cd -- '/work/api' 2>/dev/null; sh -c '"),
    );
    expect(machine.opened.single, endsWith("sh 'sshbox-abc'"));
    expect(machine.opened.single, contains('new-session -A'));
    expect(find.textContaining('has ended'), findsNothing);
    expect(find.bySemanticsLabel('Start a new session'), findsNothing);
    expect(_notices(), 1);

    // The folder follows the pane, and is saved with the tab.
    await tester.pump(LiveSession.folderEvery);
    await _settle(tester);
    expect((await _savedTab())['folder'], '/work/api/sub');
    expect((await _savedTab())['tmux'], 'sshbox-abc');
    machine.folder = '/other';
    await tester.pump(LiveSession.folderEvery);
    await _settle(tester);
    expect((await _savedTab())['folder'], '/other');

    // Its connection dropped and made again: the session is joined, with
    // nothing more to say.
    machine.tmuxThere = true;
    machine.status.value = SessionStatus.closed;
    await _settle(tester);
    machine.status.value = SessionStatus.connected;
    await tester.tap(find.byTooltip('Reconnect'));
    await _settle(tester);
    expect(machine.opened, hasLength(2));
    expect(machine.opened.last, startsWith("sh -c '"));
    expect(_notices(), 1);
    await _close(tester, 'Local shell');
  }, variant: linux);

  testWidgets('a session still there is joined, with no notice', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(_saved());
    final machine = _Machine();
    await _show(tester, machine, 'Local shell');

    expect(machine.opened.single, startsWith("sh -c '"));
    expect(_notices(), 0);
    await _close(tester, 'Local shell');
  }, variant: linux);

  testWidgets('with tmux not starting, the plain shell says it once and is not '
      'asked about again', (tester) async {
    SharedPreferences.setMockInitialValues(_saved());
    final machine = _Machine(tmuxThere: false, startsTmux: false);
    await _show(tester, machine, 'Local shell');

    expect(find.textContaining('has ended'), findsNothing);
    expect(_notices(), 1);
    expect((await _savedTab())['plain'], isTrue);
    await _close(tester, 'Local shell');
  }, variant: linux);

  for (final (what, saved, tab, message) in [
    (
      'a session joined by name',
      _saved(tmux: 'work'),
      'Local shell',
      'work has ended',
    ),
    (
      'a host over SSH',
      _saved(hostId: _box.id),
      'box',
      'sshbox-abc is no longer on',
    ),
  ]) {
    testWidgets('$what that is gone is asked about, on the sheet or on the '
        'page, never both', (tester) async {
      SharedPreferences.setMockInitialValues(saved);
      final machine = _Machine(tmuxThere: false);
      await _show(tester, machine, tab);

      expect(machine.opened, isEmpty);
      expect(_notices(), 0);
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.textContaining(message), findsOneWidget);
      expect(find.bySemanticsLabel('Start a new session'), findsOneWidget);

      await tester.tap(find.text('CLOSE'));
      await _settle(tester);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.textContaining(message), findsOneWidget);
      expect(find.bySemanticsLabel('Start a new session'), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
    }, variant: linux);
  }

  group('with a real tmux, on a server of its own', () {
    final hasTmux =
        Process.runSync('sh', ['-c', 'command -v tmux']).exitCode == 0;
    final skip = hasTmux ? false : 'tmux is not installed here';

    for (final (what, name, there) in [
      // tmux reads a `#` as a format where it is given a folder itself.
      ('in the folder the tab was in', r"a#Sb #(c) it's", true),
      ('in the home where that folder is gone', 'gone', false),
    ]) {
      test('a new session starts $what, and its folder is saved', () async {
        final temp = await Directory.systemTemp.createTemp('wren');
        final dir = Directory(temp.resolveSymbolicLinksSync());
        final env = {
          'HOME': dir.path,
          'PATH': '/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin',
          'SHELL': '/bin/sh',
          'TMUX_TMPDIR': dir.path,
        };
        Future<String> tmux(List<String> args) async =>
            '${(await Process.run('tmux', args, environment: env, includeParentEnvironment: false)).stdout}'
                .trim();
        final every = LiveSession.folderEvery;
        LiveSession.folderEvery = const Duration(milliseconds: 100);
        addTearDown(() async {
          LiveSession.folderEvery = every;
          await tmux(['kill-server']);
          await dir.delete(recursive: true);
        });
        final folder = '${dir.path}/$name';
        if (there) await Directory(folder).create();
        final other = await Directory('${dir.path}/other').create();
        SharedPreferences.setMockInitialValues(_saved(folder: folder));

        final manager = SessionManager();
        await manager.restoreTabs(
          hosts: const [],
          databases: const [],
          localShell: (_) => (
            host: localHost().copyWith(useTmux: true, recordPanes: false),
            transport: (_, _) =>
                LocalTransport(windows: false, environment: env),
          ),
        );
        final session = manager.sessions.single;
        addTearDown(() => manager.close(session.id));
        await session.connect(secrets: InMemorySecretStore());
        expect(session.error, isNull);
        expect(session.tmux, isNotNull);
        expect(session.takeStartedAgain(), isTrue);
        expect(session.takeStartedAgain(), isFalse);
        expect(
          await tmux([
            'display',
            '-p',
            '-t',
            '=sshbox-abc:',
            '#{pane_current_path}',
          ]),
          there ? folder : dir.path,
        );

        session.sendRaw('cd ${other.path}\r');
        final until = DateTime.now().add(const Duration(seconds: 10));
        while ((await _savedTab())['folder'] != other.path) {
          expect(
            DateTime.now().isBefore(until),
            isTrue,
            reason: 'saved ${(await _savedTab())['folder']}',
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }, skip: skip);
    }
  });
}
