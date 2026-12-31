// #1342: every session of the Resume list given a tab, against a private sshd
// that takes ten channels on a connection and a tmux server of the test's own.
// Skipped where there is no sshd, ssh-keygen or tmux.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/data/known_host_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/isolate_transport.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/tmux.dart';

import 'support/test_tmux.dart';

void main() {
  final sshd = _which('sshd');
  final keygen = _which('ssh-keygen');
  final skip = sshd == null || keygen == null || realTmux == null
      ? 'no sshd, ssh-keygen or tmux here'
      : false;

  late Directory dir;
  late TestTmux tmux;
  late Process server;
  late int port;
  late String userKey;

  setUp(() async {
    if (skip != false) return;
    dir = Directory.systemTemp.createTempSync('jr');
    tmux = TestTmux(dir);
    final home = tmux.folder;
    final holder = await ServerSocket.bind('127.0.0.1', 0);
    port = holder.port;
    await holder.close();
    for (final name in ['hostkey', 'userkey']) {
      final made = await Process.run(keygen!, [
        '-q',
        '-t',
        'ed25519',
        '-N',
        '',
        '-f',
        '$home/$name',
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');
    }
    userKey = File('$home/userkey').readAsStringSync();
    File('$home/userkey.pub').copySync('$home/authorized_keys');
    Process.runSync('chmod', ['600', '$home/authorized_keys']);
    // Everything asked of the host runs with the test's tmux and no other.
    File('$home/wrap.sh').writeAsStringSync(
      [
        '#!/bin/sh',
        'unset TMUX TMUX_PANE',
        for (final MapEntry(:key, :value) in tmux.env.entries)
          "export $key='$value'",
        r'cd "$HOME"',
        r'if [ -n "$SSH_ORIGINAL_COMMAND" ]; then '
            r'exec sh -c "$SSH_ORIGINAL_COMMAND"; fi',
        'exec sh',
        '',
      ].join('\n'),
    );
    Process.runSync('chmod', ['755', '$home/wrap.sh']);
    File('$home/conf').writeAsStringSync('''
Port $port
ListenAddress 127.0.0.1
HostKey $home/hostkey
PidFile $home/sshd.pid
AuthorizedKeysFile $home/authorized_keys
PasswordAuthentication no
UsePAM no
StrictModes no
MaxSessions 10
ForceCommand $home/wrap.sh
''');
    server = await Process.start(sshd!, ['-D', '-e', '-f', '$home/conf']);
    unawaited(server.stdout.drain<void>());
    unawaited(server.stderr.drain<void>());
    for (var i = 0; i < 100; i++) {
      try {
        (await Socket.connect('127.0.0.1', port)).destroy();
        break;
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  tearDown(() async {
    if (skip != false) return;
    await tmux.killServer();
    // The one this test started, by its own handle.
    server.kill();
    await server.exitCode;
    for (var tries = 0; ; tries++) {
      try {
        return dir.deleteSync(recursive: true);
      } on FileSystemException {
        if (tries == 20) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  HostProfile profile() => HostProfile(
    id: 'live',
    label: 'live',
    host: '127.0.0.1',
    port: port,
    username: Platform.environment['USER'] ?? 'claude',
    authMethod: SshAuthMethod.privateKey,
    installOpenCommand: false,
    useTmux: true,
  );

  LiveSession make(
    SessionManager manager, {
    bool pickTmux = false,
    String? name,
    String? waitingAs,
  }) => manager.create(
    profile(),
    tmuxName: name,
    pickTmux: pickTmux,
    waitingAs: waitingAs,
    transport: (confirm, banner) => IsolateTransport(
      knownHosts: _TrustAll(),
      confirmHostKey: confirm,
      onAuthBanner: banner,
    ),
  );

  Future<void> until(FutureOr<bool> Function() met, String what) async {
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (!await met()) {
      if (DateTime.now().isAfter(deadline)) fail('timed out: $what');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<void> connect(
    LiveSession session, {
    Future<String?> Function(List<TmuxSessionInfo>)? pick,
  }) async {
    await session.connect(
      secrets: InMemorySecretStore()
        ..write(SecretKeys.privateKey('live'), userKey),
      confirmHostKey: (_) async => true,
      pickTmux: pick,
    );
    expect(session.error, isNull, reason: session.tmuxName);
    await until(
      () => session.tmux?.panes.isNotEmpty ?? false,
      'a pane of ${session.tmuxName}',
    );
  }

  Future<List<String>> names() async =>
      (await tmux.out(['-u', 'list-sessions', '-F', '#{session_name}']))
          .split('\n');

  Future<int> clients(String name) async =>
      (await tmux.out(['list-clients', '-t', '=$name', '-F', 'x']))
          .split('\n')
          .where((line) => line.isNotEmpty)
          .length;

  test(
    'twenty sessions all open and take typing, their names and what runs in '
    'each read by one command',
    () async {
      final odd = ['my build', 'café ☕ 日本', "it's a \$(touch pwned) `x` |y|"];
      final all = [...odd, for (var i = odd.length; i < 20; i++) 'sshbox-s$i'];
      final folder = Directory('${tmux.folder}/dev/my app é|2')
        ..createSync(recursive: true);
      for (final name in all) {
        final made = await tmux.run([
          '-u',
          'new-session',
          '-d',
          '-s',
          name,
          '-c',
          name == 'my build' ? folder.path : tmux.folder,
        ]);
        expect(made.exitCode, 0, reason: '${made.stderr}');
      }

      final manager = SessionManager();
      var found = <TmuxSessionInfo>[];
      final first = make(manager, pickTmux: true);
      await connect(
        first,
        pick: (listed) async {
          found = listed;
          return 'my build';
        },
      );
      manager.add(first);

      expect(found.map((s) => s.name), unorderedEquals(all));
      final byName = {for (final s in found) s.name: s};
      expect(byName['my build']!.folder, '~/dev/my app é_2');
      expect(byName['café ☕ 日本']!.folder, '~');
      expect(byName['my build']!.program, anyOf('sh', 'bash', 'dash'));

      for (final info in found) {
        if (info.name == 'my build') continue;
        final tab = make(manager, name: info.name, waitingAs: info.running);
        manager.add(tab, show: false);
      }
      expect(manager.active, first);
      expect(manager.sessions.where((s) => s.isConnected), [first]);

      var i = 0;
      for (final tab in manager.sessions) {
        if (tab != first) await connect(tab);
        final said = 'used-${i++}';
        final half = said.length ~/ 2;
        tab.tmux!.send(
          "echo ${said.substring(0, half)}''${said.substring(half)}\r",
        );
        await until(
          () => tab.tmux!.panes.first.terminal.buffer.getText().contains(said),
          '$said in ${tab.tmuxName}',
        );
      }
      expect(manager.sessions.where((s) => s.isConnected), hasLength(20));
      // None was made beside them, and none of a name's text ran.
      expect(await names(), unorderedEquals(all));
      expect(File('${tmux.folder}/pwned').existsSync(), isFalse);

      for (final tab in [...manager.sessions]) {
        await manager.close(tab.id);
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'the list is read under a csh login shell too, a folder with a line break '
    'in its name staying one row',
    () async {
      final folder = Directory('${tmux.folder}/a\nb|c')..createSync();
      final made = await tmux.run([
        '-u',
        'new-session',
        '-d',
        '-s',
        'odd',
        '-c',
        folder.path,
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');
      for (final shell in ['/bin/sh', '/bin/tcsh']) {
        if (!File(shell).existsSync()) continue;
        final listed = await Process.run(
          shell,
          ['-c', TmuxSession.list],
          environment: tmux.env,
          includeParentEnvironment: false,
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        final found = TmuxSession.parseList(
          const LineSplitter().convert(listed.stdout as String),
        );
        expect(found.map((s) => s.name), [
          'odd',
        ], reason: '$shell: ${listed.stdout}${listed.stderr}');
        expect(found.single.folder, '~/a_b_c', reason: shell);
      }
    },
    skip: skip,
  );

  test(
    'closing a joined tab never ends a session another device is using; alone, '
    'it ends the app\'s own as before',
    () async {
      const name = 'sshbox-shared';
      final made = await tmux.run(['new-session', '-d', '-s', name]);
      expect(made.exitCode, 0, reason: '${made.stderr}');
      final manager = SessionManager();
      final here = make(manager, name: name, waitingAs: 'here');
      manager.add(here);
      await connect(here);
      // The same session, joined as another device would.
      final there = SessionManager();
      final other = make(there, name: name, waitingAs: 'there');
      there.add(other);
      await connect(other);
      await until(() async => await clients(name) == 2, 'two clients');
      // tmux itself says another is on it.
      expect(await here.endsShellOnClose(), isFalse);
      var keptHere = false;
      unawaited(here.keptForOthers.then((_) => keptHere = true));

      await manager.close(here.id);
      await until(() async => await clients(name) == 1, 'one client left');
      expect(await names(), [name]);
      expect(other.tmux!.panes, isNotEmpty);
      await until(() => keptHere, 'the tab to say it was left');

      expect(await other.endsShellOnClose(), isTrue);
      var keptThere = false;
      unawaited(other.keptForOthers.then((_) => keptThere = true));
      await there.close(other.id);
      await until(() async => !(await names()).contains(name), 'it to end');
      expect(keptThere, isFalse);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

class _TrustAll extends KnownHostStore {
  @override
  Future<bool> trust(
    HostProfile host,
    String address,
    String fingerprint,
    Future<bool> Function(HostKeyCheck check)? confirm, {
    String keyType = KnownHostStore.legacyType,
  }) async => true;

  @override
  Future<String?> pinnedKey(String host, int port, {String? keyType}) async =>
      null;
}

String? _which(String name) {
  for (final dir in ['/usr/sbin', '/usr/bin', '/sbin', '/bin']) {
    if (File('$dir/$name').existsSync()) return '$dir/$name';
  }
  return null;
}
