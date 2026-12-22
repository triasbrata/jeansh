import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/known_host_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/isolate_transport.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// A refused host key is explained from the pins of the host's own profile,
/// across the session isolate, against a private sshd of the test's own on a
/// free port. Skips where there is no sshd or ssh-keygen.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const sshd = '/usr/sbin/sshd';
  final skip = File(sshd).existsSync() ? false : 'no sshd here';

  late Directory dir;
  late Process server;
  late int port;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = Directory.systemTemp.createTempSync('jeansh-profile');
    final holder = await ServerSocket.bind('127.0.0.1', 0);
    port = holder.port;
    await holder.close();
    final made = await Process.run('ssh-keygen', [
      '-q',
      '-t',
      'ed25519',
      '-N',
      '',
      '-f',
      '${dir.path}/hostkey',
    ]);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    // Nobody signs in: the key check comes first.
    File('${dir.path}/conf').writeAsStringSync('''
Port $port
ListenAddress 127.0.0.1
HostKey ${dir.path}/hostkey
PidFile ${dir.path}/sshd.pid
AuthorizedKeysFile ${dir.path}/none
PasswordAuthentication no
UsePAM no
''');
    server = await Process.start(sshd, ['-D', '-e', '-f', '${dir.path}/conf']);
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
    // The one this test started, by its own handle.
    server.kill();
    await server.exitCode;
    dir.deleteSync(recursive: true);
  });

  /// What a Work host is told when its key is refused.
  Future<String> refused() async {
    final host = HostProfile(
      id: 'w',
      label: 'w',
      host: '127.0.0.1',
      port: port,
      username: 'nobody',
      profileId: 'work',
    );
    try {
      await IsolateTransport(confirmHostKey: (_) async => false).connect(
        host: host,
        secrets: InMemorySecretStore()
          ..write(SecretKeys.password('w'), 'unused'),
        columns: 80,
        rows: 24,
      );
    } on SshSessionException catch (error) {
      return error.message;
    }
    return 'connected';
  }

  test(
    "Personal's pin says nothing about a Work host",
    () async {
      await KnownHostStore().importKnownHosts(
        '[127.0.0.1]:$port '
        '${File('${dir.path}/hostkey.pub').readAsStringSync()}',
      );
      expect(await KnownHostStore().pins(), hasLength(1));
      expect(await refused(), contains('was not trusted'));
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 1)),
  );

  test(
    "a key other than Work's own pin is a changed one",
    () async {
      await KnownHostStore('work').importKnownHosts(
        '[127.0.0.1]:$port ssh-ed25519 '
        'AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
      );
      expect(await KnownHostStore('work').pins(), hasLength(1));
      expect(await refused(), contains('Host key changed'));
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
