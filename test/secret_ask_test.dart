// A connect that lacks a saved secret asks for it (#1253): over the real
// transport and an sshd of the test's own, and each database's sign-in.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/mongo.dart';
import 'package:sshbox/src/db/mysql.dart';
import 'package:sshbox/src/db/postgres.dart';
import 'package:sshbox/src/db/wire.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/secret_ask.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// A Redis that wants `right` as its password, when [password] is set.
Future<int> _redis({bool password = true}) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(server.close);
  server.listen((client) {
    var signedIn = !password;
    client.listen((bytes) {
      final said = utf8.decode(bytes);
      String reply;
      if (said.contains('AUTH')) {
        signedIn = said.contains('right');
        reply = signedIn ? '+OK' : '-WRONGPASS invalid password';
      } else {
        reply = signedIn ? '+PONG' : '-NOAUTH Authentication required.';
      }
      client.add(utf8.encode('$reply\r\n'));
    }, onError: (_) {});
  });
  return server.port;
}

DbConnection _database(int port) => DbConnection(
  id: 'r',
  kind: DbKind.redis,
  hostId: '',
  name: 'Cache',
  address: '127.0.0.1',
  port: port,
);

/// A connection that reads [reply] whatever is written.
Tunnel _says(List<int> reply) =>
    (output: Stream.value(Uint8List.fromList(reply)), input: _Sink());

class _Sink implements StreamSink<List<int>> {
  _Sink([this.onAdd]);

  final void Function()? onAdd;

  @override
  void add(List<int> data) => onAdd?.call();

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.drain<void>();

  @override
  Future<void> close() async {}

  @override
  Future<void> get done async {}
}

List<int> _postgresError(String code) {
  final body = utf8.encode('SFATAL\x00C$code\x00Mrefused\x00\x00');
  return [
    0x45,
    ...(ByteData(4)..setInt32(0, 4 + body.length)).buffer.asUint8List(),
    ...body,
  ];
}

List<int> _mysqlPacket(int seq, List<int> payload) => [
  payload.length & 0xff,
  payload.length >> 8 & 0xff,
  0,
  seq,
  ...payload,
];

/// A greeting, then an error with [code] for whatever signs in.
List<int> _mysqlRefusal(int code) => [
  ..._mysqlPacket(0, [
    10,
    ...ascii.encode('8.0.0'),
    0,
    1, 0, 0, 0, // connection id
    ...List.filled(8, 1), // scramble
    0,
    0x00, 0x80, // capabilities: secure connection
    45,
    2, 0,
    0x08, 0x00, // capabilities: plugin auth
    21,
    ...List.filled(10, 0),
    ...List.filled(12, 1),
    0,
    ...ascii.encode('mysql_native_password'),
    0,
  ]),
  ..._mysqlPacket(2, [
    0xff,
    code & 0xff,
    code >> 8,
    ...ascii.encode('#28000Access denied'),
  ]),
];

/// A MongoDB that answers each command with the next of [replies].
Tunnel _mongo(List<Map<String, Object?>> replies) {
  final output = StreamController<Uint8List>();
  var next = 0;
  return (
    output: output.stream,
    input: _Sink(() {
      final body = bsonEncode(replies[next++]);
      final head = ByteData(21)
        ..setInt32(0, 21 + body.length, Endian.little)
        ..setInt32(12, 2013, Endian.little);
      output.add(Uint8List.fromList([...head.buffer.asUint8List(), ...body]));
    }),
  );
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

/// An sshd of the test's own, run as this user, taking keys only.
class _Sshd {
  _Sshd(this.dir, this.port, this._server);

  final Directory dir;
  final int port;
  final Process _server;

  static Future<_Sshd> start(String sshd, String keygen) async {
    final base = Platform.environment['HOME'];
    final dir = base != null && Directory(base).existsSync()
        ? Directory(base).createTempSync('.jeansh-secret')
        : Directory.systemTemp.createTempSync('jeansh-secret');
    final holder = await ServerSocket.bind('127.0.0.1', 0);
    final port = holder.port;
    await holder.close();
    for (final (name, passphrase) in [
      ('hostkey', ''),
      ('plain', ''),
      ('locked', 'open sesame'),
      ('stranger', ''),
    ]) {
      final made = await Process.run(keygen, [
        '-q',
        '-t',
        'ed25519',
        '-N',
        passphrase,
        '-f',
        '${dir.path}/$name',
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');
    }
    File('${dir.path}/authorized_keys').writeAsStringSync(
      File('${dir.path}/plain.pub').readAsStringSync() +
          File('${dir.path}/locked.pub').readAsStringSync(),
    );
    Process.runSync('chmod', ['600', '${dir.path}/authorized_keys']);
    File('${dir.path}/conf').writeAsStringSync('''
Port $port
ListenAddress 127.0.0.1
HostKey ${dir.path}/hostkey
PidFile ${dir.path}/sshd.pid
AuthorizedKeysFile ${dir.path}/authorized_keys
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
StrictModes no
''');
    final server = await Process.start(sshd, [
      '-D',
      '-e',
      '-f',
      '${dir.path}/conf',
    ]);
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
    return _Sshd(dir, port, server);
  }

  String key(String name) => File('${dir.path}/$name').readAsStringSync();

  Future<void> stop() async {
    // The one this test started, by its own handle.
    _server.kill();
    await _server.exitCode;
    dir.deleteSync(recursive: true);
  }
}

/// A TCP proxy in front of a real sshd, counting how many times the jump host
/// is dialled and when each connection from the client closes.
class _JumpProxy {
  _JumpProxy._(this._server, this._targetPort) {
    _server.listen((client) {
      connections++;
      final closed = Completer<void>();
      _closed.add(closed);
      if (!firstAccepted.isCompleted) firstAccepted.complete();
      client.done.ignore();
      Socket.connect('127.0.0.1', _targetPort).then(
        (upstream) {
          upstream.done.ignore();
          _sockets
            ..add(client)
            ..add(upstream);
          void forward(Socket to, List<int> data) {
            try {
              to.add(data);
            } on SocketException {
              // Peer closed while forwarding.
            } on StateError {
              // Sink already closed while forwarding.
            }
          }

          client.listen(
            (data) => forward(upstream, data),
            onError: (_) {},
            onDone: () {
              upstream.destroy();
              client.destroy();
              closedCount++;
              if (!closed.isCompleted) closed.complete();
              if (!firstClosed.isCompleted) firstClosed.complete();
            },
          );
          upstream.listen(
            (data) => forward(client, data),
            onError: (_) {},
            onDone: () {
              client.destroy();
              upstream.destroy();
              if (!closed.isCompleted) closed.complete();
            },
          );
        },
        onError: (_) {
          client.destroy();
          if (!closed.isCompleted) closed.complete();
        },
      );
    });
  }

  final ServerSocket _server;
  final int _targetPort;
  final _sockets = <Socket>[];
  final _closed = <Completer<void>>[];

  int get port => _server.port;
  int connections = 0;
  int closedCount = 0;
  final firstAccepted = Completer<void>();
  final firstClosed = Completer<void>();

  static Future<_JumpProxy> start(int targetPort) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    return _JumpProxy._(server, targetPort);
  }

  Future<void> stop() async {
    for (final socket in _sockets) {
      socket.destroy();
    }
    await _server.close();
  }
}

/// A keychain that holds a password and will not give it, as a Deny does, and
/// counts what is written.
class _Refusing extends InMemorySecretStore {
  final writes = <String>[];

  @override
  Future<String?> read(String key) async =>
      key.startsWith(SecretKeys.password(''))
      ? throw PlatformException(code: '-128')
      : super.read(key);

  @override
  Future<void> write(String key, String? value) async {
    writes.add(key);
    await super.write(key, value);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('over the real transport', () {
    final sshd = _which('sshd');
    final keygen = _which('ssh-keygen');
    late _Sshd server;
    late InMemorySecretStore secrets;
    late SessionManager manager;
    late List<SecretAsk> asked;

    setUp(() async {
      server = await _Sshd.start(sshd!, keygen!);
      secrets = InMemorySecretStore();
      manager = SessionManager();
      asked = [];
    });

    tearDown(() async {
      manager.closeAll();
      await server.stop();
    });

    HostProfile host(
      String id, {
      SshAuthMethod auth = SshAuthMethod.privateKey,
      String jump = '',
      int? port,
    }) => HostProfile(
      id: id,
      label: id,
      host: '127.0.0.1',
      port: port ?? server.port,
      username: Platform.environment['USER']!,
      authMethod: auth,
      jumpHostId: jump,
    );

    /// Connects [to] on a tab of its own, answering each question with the
    /// next of [answers]; with none, nobody is there to ask.
    Future<LiveSession> connect(
      HostProfile to, [
      List<SecretAnswer?>? answers,
    ]) async {
      final session = manager.create(to);
      await session.connect(
        secrets: secrets,
        confirmHostKey: (_) async => true,
        askSecret: answers == null
            ? null
            : (ask) async {
                asked.add(ask);
                return answers.removeAt(0);
              },
      );
      return session;
    }

    test('a missing key is asked for, a refused one again, and only the one '
        'that signed in is saved', () async {
      final session = await connect(host('box'), [
        SecretAnswer(server.key('stranger')),
        SecretAnswer(server.key('plain')),
      ]);

      expect(session.error, isNull);
      expect(session.isConnected, isTrue);
      expect(
        [for (final ask in asked) (ask.kind, ask.wrong)],
        [(SecretKind.privateKey, false), (SecretKind.privateKey, true)],
      );
      expect(
        await secrets.read(SecretKeys.privateKey('box')),
        server.key('plain'),
      );
    });

    test('a saved key with no passphrase saved asks for it', () async {
      await secrets.write(SecretKeys.privateKey('box'), server.key('locked'));

      final session = await connect(host('box'), [
        const SecretAnswer('open sesame'),
      ]);

      expect(session.isConnected, isTrue);
      expect(asked.single.kind, SecretKind.passphrase);
      expect(asked.single.pem, server.key('locked'));
      expect(await secrets.read(SecretKeys.passphrase('box')), 'open sesame');
    });

    test('nobody to ask: the tab says what it needs', () async {
      final session = await connect(host('box'));

      expect(session.error, 'Needs its key.');
      expect(session.needsSecret, SecretKind.privateKey);
    });

    test('a password the server refuses is asked for again, and Cancel saves '
        'nothing', () async {
      final session = await connect(host('box', auth: SshAuthMethod.password), [
        const SecretAnswer('nope'),
        null,
      ]);

      expect(session.isConnected, isFalse);
      expect(session.error, 'Connection cancelled.');
      expect(session.needsSecret, SecretKind.password);
      expect([for (final ask in asked) ask.wrong], [false, true]);
      expect(await secrets.read(SecretKeys.password('box')), isNull);
    });

    test('a saved password the server refuses is not asked about', () async {
      await secrets.write(SecretKeys.password('box'), 'stale');

      final session = await connect(
        host('box', auth: SshAuthMethod.password),
        [],
      );

      expect(session.error, contains('Authentication rejected'));
      expect(asked, isEmpty);
    });

    test('a saved password the keychain will not read is not asked about, and '
        'nothing is written over it', () async {
      final refusing = _Refusing();
      final session = manager.create(host('box', auth: SshAuthMethod.password));

      await session.connect(
        secrets: refusing,
        confirmHostKey: (_) async => true,
        askSecret: (ask) async {
          asked.add(ask);
          return const SecretAnswer('typed');
        },
      );

      expect(session.isConnected, isFalse);
      expect(session.error, isNotNull);
      expect(asked, isEmpty);
      expect(refusing.writes, isEmpty);
    });

    test('a jump host asks for its own first, named with where it leads, and '
        'what was not to be saved is not', () async {
      final jump = host('gate');
      final box = host('box', jump: 'gate');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'sshbox.hosts.v1',
        jsonEncode([jump.toJson(), box.toJson()]),
      );

      final session = await connect(box, [
        SecretAnswer(server.key('plain'), save: false),
        SecretAnswer(server.key('plain')),
      ]);

      expect(session.error, isNull);
      expect(
        [for (final ask in asked) (ask.host!.id, ask.via)],
        [('gate', 'box'), ('box', '')],
      );
      expect(await secrets.read(SecretKeys.privateKey('gate')), isNull);
      expect(await secrets.read(SecretKeys.privateKey('box')), isNotNull);
    });

    test('through a jump host, a machine with nothing saved asks while the '
        'jump host stays connected and reuses it once answered', () async {
      final proxy = await _JumpProxy.start(server.port);
      addTearDown(proxy.stop);
      final jump = host('gate', port: proxy.port);
      final box = host('box', jump: 'gate');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'sshbox.hosts.v1',
        jsonEncode([jump.toJson(), box.toJson()]),
      );
      await secrets.write(SecretKeys.privateKey('gate'), server.key('plain'));

      final session = manager.create(box);
      await session.connect(
        secrets: secrets,
        confirmHostKey: (_) async => true,
        askSecret: (ask) async {
          asked.add(ask);
          // Jump host is already open and stays open while the prompt is up.
          expect(proxy.connections, 1);
          expect(proxy.closedCount, 0);
          return SecretAnswer(server.key('plain'));
        },
      );

      expect(session.error, isNull);
      expect(session.isConnected, isTrue);
      expect(proxy.connections, 1);
      expect(
        [for (final ask in asked) (ask.host!.id, ask.via, ask.kind, ask.wrong)],
        [('box', '', SecretKind.privateKey, false)],
      );
    });

    test('through a jump host, a refused typed secret on the target reuses '
        'the same jump host connection', () async {
      final proxy = await _JumpProxy.start(server.port);
      addTearDown(proxy.stop);
      final jump = host('gate', port: proxy.port);
      final box = host('box', jump: 'gate');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'sshbox.hosts.v1',
        jsonEncode([jump.toJson(), box.toJson()]),
      );
      await secrets.write(SecretKeys.privateKey('gate'), server.key('plain'));

      final answers = [
        SecretAnswer(server.key('stranger')),
        SecretAnswer(server.key('plain')),
      ];
      final session = await connect(box, answers);

      expect(session.error, isNull);
      expect(session.isConnected, isTrue);
      expect(proxy.connections, 1);
      expect(
        [for (final ask in asked) (ask.host!.id, ask.kind, ask.wrong)],
        [
          ('box', SecretKind.privateKey, false),
          ('box', SecretKind.privateKey, true),
        ],
      );
    });

    test('cancelling at the machine\'s question closes the jump host\'s '
        'connection', () async {
      final proxy = await _JumpProxy.start(server.port);
      addTearDown(proxy.stop);
      final jump = host('gate', port: proxy.port);
      final box = host('box', auth: SshAuthMethod.password, jump: 'gate');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'sshbox.hosts.v1',
        jsonEncode([jump.toJson(), box.toJson()]),
      );
      await secrets.write(SecretKeys.privateKey('gate'), server.key('plain'));

      final session = manager.create(box);
      await session.connect(
        secrets: secrets,
        confirmHostKey: (_) async => true,
        askSecret: (ask) async {
          asked.add(ask);
          expect(proxy.connections, 1);
          expect(proxy.closedCount, 0);
          return null;
        },
      );

      expect(session.isConnected, isFalse);
      expect(session.error, 'Connection cancelled.');
      expect(session.needsSecret, SecretKind.password);
      expect(asked.single.host!.id, 'box');
      expect(asked.single.kind, SecretKind.password);
      await proxy.firstClosed.future.timeout(const Duration(seconds: 5));
      expect(proxy.connections, 1);
    });

    test('editing the target while its question is up closes the jump host '
        'and asks again for the new place', () async {
      final proxy = await _JumpProxy.start(server.port);
      addTearDown(proxy.stop);
      final jump = host('gate', port: proxy.port);
      final box = host('box', jump: 'gate');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'sshbox.hosts.v1',
        jsonEncode([jump.toJson(), box.toJson()]),
      );
      await secrets.write(SecretKeys.privateKey('gate'), server.key('plain'));

      final session = manager.create(box);
      await session.connect(
        secrets: secrets,
        confirmHostKey: (_) async => true,
        askSecret: (ask) async {
          asked.add(ask);
          if (asked.length == 1) {
            final moved = box.copyWith(altHost: 'alt.example');
            session.host = moved;
            await prefs.setString(
              'sshbox.hosts.v1',
              jsonEncode([jump.toJson(), moved.toJson()]),
            );
          }
          return SecretAnswer(server.key('plain'));
        },
      );

      expect(session.error, isNull);
      expect(session.isConnected, isTrue);
      await proxy.firstClosed.future.timeout(const Duration(seconds: 5));
      expect(proxy.connections, 2);
      expect([for (final a in asked) a.host!.altHost], ['', 'alt.example']);
    });
  }, skip: _which('sshd') == null || _which('ssh-keygen') == null);

  test('a password the server asked about again is not saved', () async {
    final saved = InMemorySecretStore();
    final typed = TypedSecrets(saved);
    const box = HostProfile(id: 'h', label: 'Box', host: 'h', username: 'u');
    typed
      ..put(
        const SecretAsk(SecretKind.password, host: box),
        const SecretAnswer('typed'),
      )
      ..passwordDoubted = true;
    await typed.save();

    expect(await saved.read(SecretKeys.password('h')), isNull);
  });

  test('secretHandler returns retry, cancelled, moved, and stop, and '
      'connectAsking restarts on SecretMovedException', () async {
    const gate = HostProfile(
      id: 'gate',
      label: 'gate',
      host: 'gate.example',
      username: 'u',
    );
    var box = const HostProfile(
      id: 'box',
      label: 'box',
      host: 'old.example',
      username: 'u',
      jumpHostId: 'gate',
    );
    Future<String> placeNow(String id) async => placeOfChain(id, [gate, box]);

    final typed = TypedSecrets(InMemorySecretStore());
    final handler = secretHandler(
      typed,
      (ask) async => const SecretAnswer('pw'),
      placeNow: placeNow,
    )!;
    final stopped = SecretException(
      'Needs its password.',
      host: box,
      kind: SecretKind.password,
      chain: [gate, box],
    );
    expect(await handler(stopped), SecretReply.retry);
    expect(await typed.read(SecretKeys.password('box')), 'pw');

    final cancelHandler = secretHandler(
      typed,
      (ask) async => null,
      placeNow: placeNow,
    )!;
    expect(await cancelHandler(stopped), SecretReply.cancelled);

    // A saved secret refused by the server cannot be helped by asking.
    final savedTyped = TypedSecrets(InMemorySecretStore());
    final refused = SecretException(
      'Rejected.',
      host: box,
      chain: [gate, box],
    );
    final stopHandler = secretHandler(
      savedTyped,
      (ask) async => const SecretAnswer('pw'),
      placeNow: placeNow,
    )!;
    expect(await stopHandler(refused), SecretReply.stop);

    // Editing the machine while the question is up drops the answer and
    // returns moved so connectAsking restarts cleanly.
    final movedTyped = TypedSecrets(InMemorySecretStore());
    final movedHandler = secretHandler(
      movedTyped,
      (ask) async {
        box = box.copyWith(host: 'new.example');
        return const SecretAnswer('old-pw');
      },
      placeNow: placeNow,
    )!;
    expect(await movedHandler(stopped), SecretReply.moved);
    expect(await movedTyped.read(SecretKeys.password('box')), isNull);

    // connectAsking catches SecretMovedException and runs again.
    var runs = 0;
    final out = await connectAsking(
      movedTyped,
      null,
      placeNow: placeNow,
      () async {
        if (++runs == 1) throw const SecretMovedException();
        return 'ok';
      },
    );
    expect(out, 'ok');
    expect(runs, 2);
  });

  group('a database', () {
    late InMemorySecretStore secrets;
    late List<SecretAsk> asked;

    setUp(() {
      secrets = InMemorySecretStore();
      asked = [];
    });

    Future<DbSession> open(int port, [List<SecretAnswer?>? answers]) async {
      final session = await DbSession.open(
        _database(port),
        secrets: secrets,
        askSecret: answers == null
            ? null
            : (ask) async {
                asked.add(ask);
                return answers.removeAt(0);
              },
      );
      addTearDown(session.close);
      // As whoever takes it does.
      await keepSecrets(session);
      return session;
    }

    Future<String?> saved() => secrets.read(DbConnection.passwordKey('r'));

    test('with no password saved asks when the server wants one, again when '
        'wrong, and saves the one that worked', () async {
      await open(await _redis(), [
        const SecretAnswer('wrong'),
        const SecretAnswer('right'),
      ]);

      expect([for (final ask in asked) ask.wrong], [false, true]);
      expect(await saved(), 'right');
    });

    test('that needs none connects without a question', () async {
      await open(await _redis(password: false), []);

      expect(asked, isEmpty);
    });

    test('with "Save on this device" off keeps nothing', () async {
      await open(await _redis(), [const SecretAnswer('right', save: false)]);

      expect(await saved(), isNull);
    });

    test('Cancel, or nobody to ask, leaves it needing its password', () async {
      for (final answers in [
        <SecretAnswer?>[null],
        null,
      ]) {
        await expectLater(
          open(await _redis(), answers),
          throwsA(
            isA<DbNeedsSecret>()
                .having((e) => e.message, 'message', 'Needs its password.')
                .having((e) => e.action, 'action', 'Enter password'),
          ),
        );
      }
      expect(await saved(), isNull);
    });

    test('with a saved password refused says so and asks nothing', () async {
      await secrets.write(DbConnection.passwordKey('r'), 'stale');

      await expectLater(
        open(await _redis(), []),
        throwsA(
          isA<DbException>().having(
            (e) => e.message,
            'message',
            startsWith('WRONGPASS'),
          ),
        ),
      );
      expect(asked, isEmpty);
    });

    test('each server\'s refusal of the sign-in is told apart', () async {
      Future<void> postgres(String code) => PostgresClient.connect(
        _says(_postgresError(code)),
        user: 'u',
        password: '',
        database: 'd',
      );
      await expectLater(postgres('28P01'), throwsA(isA<DbSignInException>()));
      await expectLater(
        postgres('3D000'),
        throwsA(isNot(isA<DbSignInException>())),
      );

      Future<void> mysql(int code) => MysqlClient.connect(
        _says(_mysqlRefusal(code)),
        user: 'u',
        password: '',
        database: '',
      );
      await expectLater(mysql(1045), throwsA(isA<DbSignInException>()));
      await expectLater(mysql(1049), throwsA(isNot(isA<DbSignInException>())));

      Future<void> mongo(String codeName) => MongoClient.connect(
        _mongo([
          {'ok': 1},
          {'ok': 0, 'errmsg': 'no', 'codeName': codeName},
        ]),
        user: 'u',
      );
      await expectLater(
        mongo('AuthenticationFailed'),
        throwsA(isA<DbSignInException>()),
      );
      await expectLater(
        mongo('HostUnreachable'),
        throwsA(isNot(isA<DbSignInException>())),
      );

      // Atlas names every error of its own AtlasError; its words say which.
      Future<void> atlas(String said) => MongoClient.connect(
        _mongo([
          {'ok': 1},
          {'ok': 0, 'errmsg': said, 'code': 8000, 'codeName': 'AtlasError'},
        ]),
        user: 'u',
      );
      for (final said in [
        'bad auth : authentication failed',
        'bad auth : Authentication failed.',
      ]) {
        await expectLater(atlas(said), throwsA(isA<DbSignInException>()));
      }
      await expectLater(
        atlas('you are over your space quota'),
        throwsA(isNot(isA<DbSignInException>())),
      );
    });
  });
}
