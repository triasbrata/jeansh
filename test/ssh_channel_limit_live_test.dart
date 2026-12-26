import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_ensure.dart';
import 'package:sshbox/src/data/known_host_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/dartssh2_transport.dart';
import 'package:sshbox/src/session/isolate_transport.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// A host's sshd takes only so many sessions on one connection (MaxSessions,
/// 10 as it comes): a shell, each agent's attach, each terminal and SFTP hold
/// one for as long as they live. Over the real transport against a private
/// sshd: what is opened past that works as anything before it does. Skipped
/// where there is no sshd or ssh-keygen.
const _fakeAgent = r'''#!/bin/sh
case "$1" in
  attach) echo attached; exec cat >/dev/null ;;
  picture) echo '{"data":"aGVsbG8="}' ;;
  transcript) echo '{"type":"user","message":{"content":"kept"}}' ;;
esac
''';

void main() {
  final sshd = _which('sshd');
  final keygen = _which('ssh-keygen');
  final skip = sshd == null || keygen == null
      ? 'no sshd or ssh-keygen here'
      : false;

  late Directory dir;
  late Process server;
  late int port;
  late String userKey;

  setUp(() async {
    if (skip != false) return;
    dir = Directory.systemTemp.createTempSync('jeansh-sshd');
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
        '${dir.path}/$name',
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');
    }
    userKey = File('${dir.path}/userkey').readAsStringSync();
    File('${dir.path}/userkey.pub').copySync('${dir.path}/authorized_keys');
    Process.runSync('chmod', ['600', '${dir.path}/authorized_keys']);
    final agent = File('${dir.path}/home/.local/share/jeansh/jeansh-agent')
      ..createSync(recursive: true)
      ..writeAsStringSync(_fakeAgent);
    Process.runSync('chmod', ['755', agent.path]);
    File('${dir.path}/wrap.sh').writeAsStringSync('''#!/bin/sh
export HOME="${dir.path}/home"
cd "\$HOME"
if [ -n "\$SSH_ORIGINAL_COMMAND" ]; then exec sh -c "\$SSH_ORIGINAL_COMMAND"; fi
exec sh
''');
    Process.runSync('chmod', ['755', '${dir.path}/wrap.sh']);
    File('${dir.path}/conf').writeAsStringSync('''
Port $port
ListenAddress 127.0.0.1
HostKey ${dir.path}/hostkey
PidFile ${dir.path}/sshd.pid
AuthorizedKeysFile ${dir.path}/authorized_keys
PasswordAuthentication no
UsePAM no
StrictModes no
MaxSessions 10
ForceCommand ${dir.path}/wrap.sh
Subsystem sftp ${_sftpServer()}
''');
    server = await Process.start(sshd!, ['-D', '-e', '-f', '${dir.path}/conf']);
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
    // The one this test started, by its own handle.
    server.kill();
    await server.exitCode;
    dir.deleteSync(recursive: true);
  });

  /// For each time a host key was judged, whether the user could be asked.
  final asked = <bool>[];

  Future<LiveSession> connect() async {
    final session = SessionManager().create(
      HostProfile(
        id: 'live',
        label: 'live',
        host: '127.0.0.1',
        port: port,
        username: Platform.environment['USER'] ?? 'claude',
        authMethod: SshAuthMethod.privateKey,
        installOpenCommand: false,
      ),
      transport: (confirm, banner) => IsolateTransport(
        knownHosts: _TrustAll(asked),
        confirmHostKey: confirm,
        onAuthBanner: banner,
      ),
    );
    addTearDown(session.dispose);
    asked.clear();
    await session.connect(
      secrets: InMemorySecretStore()
        ..write(SecretKeys.privateKey('live'), userKey),
      confirmHostKey: (_) async => true,
    );
    expect(session.isConnected, isTrue);
    return session;
  }

  /// An agent's attach, open until the test ends; its first line has come.
  Future<CommandChannel> attach(LiveSession session) async {
    final channel = await session.openChannel(
      '"\$HOME"/.local/share/jeansh/jeansh-agent attach',
    );
    addTearDown(channel.close);
    final first = await utf8.decoder.bind(channel.output).first;
    expect(first, startsWith('attached'));
    return channel;
  }

  test(
    'history, a picture, the files and a terminal still open with the '
    'host\'s sessions all taken, and past a second connection\'s too',
    () async {
      final session = await connect();
      final cli = AgentCli(LiveAgentRemote(session).exec);
      // With the shell, the ten the host gives this connection.
      for (var i = 0; i < 9; i++) {
        await attach(session);
      }

      expect((await cli.transcript('s')).single, contains('kept'));
      expect(utf8.decode(await cli.picture('r')), 'hello');
      expect(await session.fileBrowser.resolveHome(), endsWith('/home'));
      expect(await session.fileBrowser.list('.local'), isNotEmpty);

      // More long-lived ones than two connections hold.
      for (var i = 0; i < 14; i++) {
        await attach(session);
      }
      expect((await cli.transcript('s')).single, contains('kept'));
      expect(utf8.decode(await cli.picture('r')), 'hello');
      final pty = await session.openPty('echo in-a-terminal');
      addTearDown(pty.close);
      expect(
        await utf8.decoder.bind(pty.output).join(),
        contains('in-a-terminal'),
      );
      // Two spares signed in, and neither could have asked the user a thing.
      expect(asked, [true, false, false]);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'a channel still being asked for when the connection closes fails with '
    'the session\'s own error',
    () async {
      final session =
          await Dartssh2Transport(
            knownHosts: _TrustAll(asked),
            confirmHostKey: (_) async => true,
          ).connect(
            host: HostProfile(
              id: 'live',
              label: 'live',
              host: '127.0.0.1',
              port: port,
              username: Platform.environment['USER'] ?? 'claude',
              authMethod: SshAuthMethod.privateKey,
              installOpenCommand: false,
            ),
            secrets: InMemorySecretStore()
              ..write(SecretKeys.privateKey('live'), userKey),
            columns: 80,
            rows: 24,
            shell: false,
          );
      final refused = expectLater(
        (session as ChannelCapable).open('true'),
        throwsA(isA<SshSessionException>()),
      );
      await session.dispose();
      await refused;
    },
    skip: skip,
  );
}

class _TrustAll extends KnownHostStore {
  _TrustAll(this.asked);
  final List<bool> asked;

  @override
  Future<bool> trust(
    HostProfile host,
    String address,
    String fingerprint,
    Future<bool> Function(HostKeyCheck check)? confirm, {
    String keyType = KnownHostStore.legacyType,
  }) async {
    asked.add(confirm != null);
    return true;
  }

  @override
  Future<String?> pinnedKey(String host, int port, {String? keyType}) async =>
      null;
}

String _sftpServer() {
  for (final path in [
    '/usr/libexec/sftp-server',
    '/usr/lib/openssh/sftp-server',
    '/usr/lib/ssh/sftp-server',
    '/usr/libexec/openssh/sftp-server',
  ]) {
    if (File(path).existsSync()) return path;
  }
  return 'internal-sftp';
}

String? _which(String name) {
  for (final dir in ['/usr/sbin', '/usr/bin', '/sbin', '/bin']) {
    if (File('$dir/$name').existsSync()) return '$dir/$name';
  }
  return null;
}
