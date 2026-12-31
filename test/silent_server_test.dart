// A server that takes the connection and stops answering is given up on
// (#1289): until it asks for the password or the key it has a time limit, and
// nothing a person is asked for counts against it.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/net/wol.dart';
import 'package:sshbox/src/session/dartssh2_transport.dart';
import 'package:sshbox/src/session/secret_ask.dart';
import 'package:sshbox/src/session/terminal_session.dart';

const _noAnswer = 'The server did not answer as an SSH server.';

/// For a server that says nothing, with no work to wait for.
const _short = Duration(seconds: 1);

/// For a real sshd, whose key exchange has to fit in it on a busy machine,
/// and a wait well past it.
const _limit = Duration(seconds: 5);
const _past = Duration(seconds: 7);
const _slow = Timeout(Duration(seconds: 60));

const _box = HostProfile(
  id: 'box',
  label: 'box',
  host: '127.0.0.1',
  username: 'me',
);

/// Takes every connection, says [greeting] if given, and nothing after it.
class _Silent {
  _Silent._(this._server, String greeting) {
    _server.listen((client) {
      _clients.add(client);
      if (greeting.isNotEmpty) client.write(greeting);
      client.listen(
        (_) {},
        onDone: () {
          if (!hungUp.isCompleted) hungUp.complete();
        },
        onError: (Object _) {},
      );
    });
  }

  final ServerSocket _server;
  final _clients = <Socket>[];

  /// The app closed its side.
  final hungUp = Completer<void>();

  int get port => _server.port;
  int get taken => _clients.length;

  static Future<_Silent> start([String greeting = '']) async {
    final server = _Silent._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
      greeting,
    );
    addTearDown(() {
      for (final client in server._clients) {
        client.destroy();
      }
      return server._server.close();
    });
    return server;
  }
}

String? _which(String name) {
  for (final dir in [
    ...?Platform.environment['PATH']?.split(':'),
    '/usr/sbin',
    '/usr/bin',
  ]) {
    if (File('$dir/$name').existsSync()) return '$dir/$name';
  }
  return null;
}

/// An sshd of the test's own, run as this user, with one key of its own, made
/// as [keygen] says.
class _Sshd {
  _Sshd(this.port, this.key, this.user);

  final int port;
  final String key;
  final String user;

  static Future<_Sshd> start({
    String extra = '',
    List<String> keygen = const ['-t', 'ed25519'],
    String passphrase = '',
    bool pam = false,
  }) async {
    final base = Platform.environment['HOME'];
    final dir = base != null && Directory(base).existsSync()
        ? Directory(base).createTempSync('.jeansh-silent')
        : Directory.systemTemp.createTempSync('jeansh-silent');
    addTearDown(() => dir.deleteSync(recursive: true));
    final holder = await ServerSocket.bind('127.0.0.1', 0);
    final port = holder.port;
    await holder.close();
    for (final (name, kind, locked) in [
      ('hostkey', const ['-t', 'ed25519'], ''),
      ('key', keygen, passphrase),
    ]) {
      final made = await Process.run(_which('ssh-keygen')!, [
        '-q',
        ...kind,
        '-N',
        locked,
        '-f',
        '${dir.path}/$name',
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');
    }
    File('${dir.path}/key.pub').copySync('${dir.path}/authorized_keys');
    Process.runSync('chmod', ['600', '${dir.path}/authorized_keys']);
    File('${dir.path}/conf').writeAsStringSync('''
Port $port
ListenAddress 127.0.0.1
HostKey ${dir.path}/hostkey
PidFile ${dir.path}/sshd.pid
AuthorizedKeysFile ${dir.path}/authorized_keys
UsePAM ${pam ? 'yes' : 'no'}
StrictModes no
$extra
''');
    final server = await Process.start(_which('sshd')!, [
      '-D',
      '-e',
      '-f',
      '${dir.path}/conf',
    ]);
    unawaited(server.stdout.drain<void>());
    unawaited(server.stderr.drain<void>());
    addTearDown(() {
      // The one this test started, by its own handle.
      server.kill();
      return server.exitCode;
    });
    for (var i = 0; i < 100; i++) {
      try {
        (await Socket.connect('127.0.0.1', port)).destroy();
        break;
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    return _Sshd(
      port,
      File('${dir.path}/key').readAsStringSync(),
      Platform.environment['USER'] ??
          (await Process.run('id', ['-un'])).stdout.toString().trim(),
    );
  }

  HostProfile get host => _box.copyWith(
    port: port,
    username: user,
    authMethod: SshAuthMethod.privateKey,
  );
}

/// Stands between the app and [_Sshd], and holds the server's answers back
/// from a chosen point until [release].
class _Hold {
  _Hold._(this._server);

  final ServerSocket _server;

  /// Held from what the client sends next that is longer than anything before
  /// the sign-in's first request: its password or its signature.
  bool atSignIn = false;

  /// Held after the server's packet longer than this, once set: its banner.
  /// Needs a cipher that leaves the length readable, which AES-GCM does.
  int? afterPacketOver;

  /// This many of the server's packets still pass while holding.
  int letThrough = 0;

  bool holding = false;
  final _held = <int>[];
  Socket? _toClient;

  int get port => _server.port;

  static Future<_Hold> start(int to) async {
    final hold = _Hold._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    );
    final sockets = <Socket>[];
    hold._server.listen((client) async {
      final server = await Socket.connect('127.0.0.1', to);
      sockets.addAll([client, server]);
      hold._toClient = client;
      client.listen(
        (data) {
          if (hold.atSignIn && data.length > 150) hold.holding = true;
          server.add(data);
        },
        onDone: server.destroy,
        onError: (Object _) {},
      );
      final packets = _Packets();
      server.listen(
        (data) {
          for (final (bytes, length) in packets.split(data)) {
            if (hold.holding && hold.letThrough-- <= 0) {
              hold._held.addAll(bytes);
              continue;
            }
            client.add(bytes);
            final over = hold.afterPacketOver;
            if (over != null && length > over) hold.holding = true;
          }
        },
        onDone: client.destroy,
        onError: (Object _) {},
      );
    });
    addTearDown(() {
      for (final socket in sockets) {
        socket.destroy();
      }
      return hold._server.close();
    });
    return hold;
  }

  void release() {
    holding = false;
    atSignIn = false;
    afterPacketOver = null;
    _toClient!.add(_held);
    _held.clear();
  }
}

/// The server's stream cut into its packets: the version line, then the key
/// exchange in clear, then AES-GCM's, whose length stays readable. A server on
/// another cipher comes out as nonsense lengths, so anything that does not fit
/// is passed on as it came.
class _Packets {
  final _buffer = <int>[];
  var _versioned = false;
  var _encrypted = false;
  var _lost = false;

  Iterable<(List<int>, int)> split(Uint8List data) sync* {
    if (_lost) {
      yield (data, 0);
      return;
    }
    _buffer.addAll(data);
    while (true) {
      final int end;
      var length = 0;
      if (!_versioned) {
        end = _buffer.indexOf(10) + 1;
        if (end == 0) return;
        _versioned = true;
      } else {
        if (_buffer.length < 6) return;
        length = ByteData.sublistView(Uint8List.fromList(_buffer.sublist(0, 4)))
            .getUint32(0);
        if (length > 40000) {
          _lost = true;
          yield (List.of(_buffer), 0);
          _buffer.clear();
          return;
        }
        end = 4 + length + (_encrypted ? 16 : 0);
        if (_buffer.length < end) return;
        // NEWKEYS: everything after it is encrypted.
        if (!_encrypted && _buffer[5] == 21) _encrypted = true;
      }
      final packet = _buffer.sublist(0, end);
      _buffer.removeRange(0, end);
      yield (packet, length);
    }
  }
}

Future<InMemorySecretStore> _secrets([String? key]) async {
  final secrets = InMemorySecretStore();
  await secrets.write(SecretKeys.password('box'), 'made-up');
  if (key != null) {
    await secrets.write(SecretKeys.privateKey('box'), key);
    await secrets.write(SecretKeys.privateKey('gate'), key);
  }
  return secrets;
}

Future<TerminalSession> _connect(
  Dartssh2Transport transport,
  HostProfile host,
  SecretStore secrets,
) => transport.connect(
  host: host,
  secrets: secrets,
  columns: 80,
  rows: 24,
  shell: false,
);

Matcher _neverReached([String message = _noAnswer]) => throwsA(
  isA<UnreachedException>().having((e) => e.message, 'message', message),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('a server that stops answering', () {
    for (final (name, greeting) in [
      ('never says a word', ''),
      ('says its greeting and nothing more', 'SSH-2.0-silent\r\n'),
    ]) {
      test('$name: given up on, as never reached', () async {
        final server = await _Silent.start(greeting);

        await expectLater(
          _connect(
            Dartssh2Transport(signInLimit: _short),
            _box.copyWith(port: server.port),
            await _secrets(),
          ),
          _neverReached(),
        );

        expect(server.taken, 1);
        await server.hungUp.future.timeout(const Duration(seconds: 2));
        // It answered the connection, so there is nothing to wake.
        expect(isWakeableFailure(_noAnswer), isFalse);
      }, timeout: const Timeout(Duration(seconds: 30)));
    }

    test('a jump host that says nothing is named', () async {
      final server = await _Silent.start();
      final gate = _box.copyWith(port: server.port);
      final secrets = await _secrets();
      await secrets.write(SecretKeys.password('gate'), 'made-up');

      await expectLater(
        _connect(
          Dartssh2Transport(
            signInLimit: _short,
            loadHosts: () async => [
              HostProfile(
                id: 'gate',
                label: 'gate',
                host: gate.host,
                port: gate.port,
                username: 'me',
              ),
            ],
          ),
          _box.copyWith(jumpHostId: 'gate'),
          secrets,
        ),
        _neverReached('Through gate: $_noAnswer'),
      );
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group(
    'with a real sshd',
    () {
      test('a silent machine behind a jump host is given up on', () async {
        final sshd = await _Sshd.start();
        final server = await _Silent.start();
        final gate = HostProfile(
          id: 'gate',
          label: 'gate',
          host: '127.0.0.1',
          port: sshd.port,
          username: sshd.user,
          authMethod: SshAuthMethod.privateKey,
        );

        await expectLater(
          _connect(
            Dartssh2Transport(
              signInLimit: _limit,
              loadHosts: () async => [gate],
              confirmHostKey: (_) async => true,
            ),
            _box.copyWith(port: server.port, jumpHostId: 'gate'),
            await _secrets(sshd.key),
          ),
          _neverReached(),
        );
        expect(server.taken, 1);
      }, timeout: _slow);

      test('silence after the key exchange is given up on too', () async {
        final sshd = await _Sshd.start();
        final hold = await _Hold.start(sshd.port);

        await expectLater(
          _connect(
            Dartssh2Transport(
              signInLimit: _limit,
              confirmHostKey: (_) async {
                hold.holding = true;
                return true;
              },
            ),
            sshd.host.copyWith(port: hold.port),
            await _secrets(sshd.key),
          ),
          _neverReached(),
        );
      }, timeout: _slow);

      test('a one-time code takes as long as it takes', () async {
        // The server offers its own questions and nothing else, over PAM.
        final sshd = await _Sshd.start(
          pam: true,
          extra:
              'KbdInteractiveAuthentication yes\n'
              'PasswordAuthentication no\n'
              'AuthenticationMethods keyboard-interactive\n',
        );
        final asked = Completer<void>();
        final answer = Completer<List<String>?>();

        var over = false;
        final connect = _connect(
          Dartssh2Transport(
            signInLimit: _limit,
            confirmHostKey: (_) async => true,
            onPrompt: (_) {
              if (!asked.isCompleted) asked.complete();
              return answer.future;
            },
          ),
          sshd.host,
          await _secrets(sshd.key),
        ).whenComplete(() => over = true);
        final done = expectLater(
          connect,
          throwsA(
            isA<SshSessionException>().having(
              (e) => e.message,
              'message',
              'Sign-in cancelled.',
            ),
          ),
        );

        await asked.future.timeout(_limit);
        await Future<void>.delayed(_past);
        expect(over, isFalse);
        // Declined rather than answered: a wrong answer would be a failed
        // sign-in PAM counts against whoever runs this test.
        answer.complete(null);
        await done;
      }, timeout: _slow);

      for (final (name, keygen, passphrase) in [
        ('Ed25519', ['-t', 'ed25519'], ''),
        (
          'Ed25519 with a passphrase and a comment',
          ['-t', 'ed25519', '-C', 'me at my desk'],
          'open sesame',
        ),
        ('RSA', ['-t', 'rsa', '-b', '3072'], ''),
        ('RSA in PEM', ['-t', 'rsa', '-b', '3072', '-m', 'PEM'], ''),
        ('ECDSA 256', ['-t', 'ecdsa', '-b', '256'], ''),
        ('ECDSA 384', ['-t', 'ecdsa', '-b', '384'], ''),
        ('ECDSA 521 in PEM', ['-t', 'ecdsa', '-b', '521', '-m', 'PEM'], ''),
      ]) {
        test('a key still signs in, heard signing: $name', () async {
          final sshd = await _Sshd.start(
            keygen: keygen,
            passphrase: passphrase,
            // What a current sshd takes: no SHA-1 `ssh-rsa`.
            extra:
                'PubkeyAcceptedAlgorithms ssh-ed25519,ecdsa-sha2-nistp256,'
                'ecdsa-sha2-nistp384,ecdsa-sha2-nistp521,'
                'rsa-sha2-256,rsa-sha2-512\n',
          );
          final secrets = await _secrets(sshd.key);
          if (passphrase.isNotEmpty) {
            await secrets.write(SecretKeys.passphrase('box'), passphrase);
          }

          final session = await _connect(
            Dartssh2Transport(confirmHostKey: (_) async => true),
            sshd.host,
            secrets,
          );
          addTearDown(session.dispose);

          expect(session.status.value, SessionStatus.connected);
        }, timeout: _slow);
      }

      test('the host key question takes as long as it takes', () async {
        final sshd = await _Sshd.start();

        final session = await _connect(
          Dartssh2Transport(
            signInLimit: _limit,
            confirmHostKey: (_) => Future.delayed(_past, () => true),
          ),
          sshd.host,
          await _secrets(sshd.key),
        );
        addTearDown(session.dispose);

        expect(session.status.value, SessionStatus.connected);
      }, timeout: _slow);

      for (final auth in [SshAuthMethod.privateKey, SshAuthMethod.password]) {
        test('once the ${auth.name} is sent, a slow answer is waited '
            'for', () async {
          // A server that does not offer passwords at all is still sent one
          // first, so asking for it ends the limit there too.
          final sshd = await _Sshd.start(extra: 'PasswordAuthentication no\n');
          final hold = await _Hold.start(sshd.port);
          final secrets = await _secrets(sshd.key);
          // Long enough to be told from the small packets before it.
          await secrets.write(SecretKeys.password('box'), 'made-up' * 30);

          var over = false;
          final connect = _connect(
            Dartssh2Transport(
              signInLimit: _limit,
              confirmHostKey: (_) async {
                hold.atSignIn = true;
                return true;
              },
            ),
            sshd.host.copyWith(port: hold.port, authMethod: auth),
            secrets,
          ).whenComplete(() => over = true);
          final done = auth == SshAuthMethod.privateKey
              ? connect.then((session) {
                  addTearDown(session.dispose);
                  expect(session.status.value, SessionStatus.connected);
                })
              // The made-up password is refused, which is an answer.
              : expectLater(connect, throwsA(isNot(isA<UnreachedException>())));

          await Future<void>.delayed(_past);
          expect(hold.holding, isTrue);
          expect(over, isFalse);
          hold.release();
          await done;
        }, timeout: _slow);
      }

      // macOS's sshd does this: asked for its keyboard questions after a
      // wrong password, it says nothing until its own two minutes are up.
      test('a password turned down and then silence is a refusal', () async {
        final sshd = await _Sshd.start(
          extra: 'Ciphers aes128-gcm@openssh.com\n',
        );
        final hold = await _Hold.start(sshd.port);
        final secrets = await _secrets();
        // Long enough to be told from the small packets before it.
        await secrets.write(SecretKeys.password('box'), 'made-up' * 30);

        await expectLater(
          _connect(
            Dartssh2Transport(
              signInLimit: _limit,
              confirmHostKey: (_) async {
                // Its refusal is let through, and nothing after it.
                hold.atSignIn = true;
                hold.letThrough = 1;
                return true;
              },
              onPrompt: (_) async => null,
            ),
            sshd.host.copyWith(
              port: hold.port,
              authMethod: SshAuthMethod.password,
            ),
            secrets,
          ),
          throwsA(
            isA<SecretException>()
                .having((e) => e.kind, 'kind', isNull)
                .having(
                  (e) => e.message,
                  'message',
                  'Authentication rejected. Check the username and '
                      'credentials.',
                ),
          ),
        );
      }, timeout: _slow);

      test('a Tailscale check, told by its banner, is waited for', () async {
        final banner = File(
          '${Directory.systemTemp.createTempSync('jeansh-banner').path}/banner',
        )..writeAsStringSync('To continue, visit the check. ' * 80);
        addTearDown(() => banner.parent.deleteSync(recursive: true));
        final sshd = await _Sshd.start(
          extra: 'Banner ${banner.path}\nCiphers aes128-gcm@openssh.com\n',
        );
        final hold = await _Hold.start(sshd.port);
        var said = '';

        var over = false;
        final connect = _connect(
          Dartssh2Transport(
            signInLimit: _limit,
            onAuthBanner: (text) => said += text,
            confirmHostKey: (_) async {
              hold.afterPacketOver = 2000;
              return true;
            },
          ),
          sshd.host.copyWith(
            port: hold.port,
            authMethod: SshAuthMethod.tailscale,
          ),
          await _secrets(),
        ).whenComplete(() => over = true);
        // This sshd refuses in the end: what matters is that it is heard.
        final done = expectLater(
          connect,
          throwsA(
            isA<SshSessionException>().having(
              (e) => e.message,
              'message',
              startsWith('Authentication rejected.'),
            ),
          ),
        );

        await Future<void>.delayed(_past);
        expect(said, startsWith('To continue'));
        expect(over, isFalse);
        hold.release();
        await done;
      }, timeout: _slow);
    },
    skip: _which('sshd') == null || _which('ssh-keygen') == null
        ? 'no sshd or ssh-keygen here'
        : false,
  );
}
