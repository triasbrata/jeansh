import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/app.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/ai/ade_databases.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/models/forward_setting.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/dartssh2_transport.dart';
import 'package:sshbox/src/session/isolate_transport.dart';
import 'package:sshbox/src/session/port_forwards.dart';
import 'package:sshbox/src/session/secret_ask.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/sync/moved_gate.dart';
import 'package:sshbox/src/sync/sync_local.dart';

/// A store that notes every secret read, and any read before the question was
/// answered with Use it.
class _Secrets extends InMemorySecretStore {
  var allowed = false;
  final reads = <String>[];
  final early = <String>[];

  @override
  Future<String?> read(String key) {
    reads.add(key);
    if (!allowed) early.add(key);
    return super.read(key);
  }
}

/// A connection that is up at once, counting each connect.
class _Transport implements SessionTransport, TerminalSession, ForwardCapable {
  var connects = 0;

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
    connects++;
    status.value = SessionStatus.connected;
    return this;
  }

  @override
  final ValueNotifier<SessionStatus> status = ValueNotifier(
    SessionStatus.connected,
  );

  @override
  Future<Tunnel> forward(String host, int port) async =>
      throw const SshSessionException('Nothing there.');

  @override
  Future<RemotePort> listen(String host, int port) async =>
      (port: port, connections: const Stream<Tunnel>.empty(), close: () {});

  @override
  Stream<String> get output => const Stream.empty();

  @override
  String? get failure => null;

  @override
  void send(String data) {}

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {}

  @override
  Future<void> dispose() async {}
}

/// A port nothing listens on.
Future<int> _closedPort() async {
  final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = probe.port;
  await probe.close();
  return port;
}

Future<SharedSyncPrefs> _prefs() async =>
    SharedSyncPrefs(await SharedPreferences.getInstance());

Future<void> _save(
  List<HostProfile> hosts, [
  List<DbConnection> databases = const [],
]) async {
  final prefs = await _prefs();
  await prefs.set(
    'sshbox.hosts.v1',
    jsonEncode([for (final h in hosts) h.toJson()]),
  );
  await prefs.set(
    databasesKey,
    jsonEncode([for (final d in databases) d.toJson()]),
  );
}

/// What settings sync does: writes the records and notes what moved.
Future<void> _sync(
  List<HostProfile> hosts, [
  List<DbConnection> databases = const [],
]) async {
  final prefs = await _prefs();
  final before = placesIn(prefs);
  await _save(hosts, databases);
  await noteMoves(prefs, before);
}

Future<Map<String, dynamic>> _notes() async =>
    jsonDecode((await _prefs()).get(movedKey) as String? ?? '{}')
        as Map<String, dynamic>;

HostProfile _host({
  String id = 'm',
  String label = 'Box',
  String address = '127.0.0.1',
  int port = 22,
  String jump = '',
  SshAuthMethod auth = SshAuthMethod.password,
}) => HostProfile(
  id: id,
  label: label,
  host: address,
  port: port,
  username: 'me',
  jumpHostId: jump,
  authMethod: auth,
);

DbConnection _database({
  String hostId = '',
  String address = '127.0.0.1',
  int port = 5432,
}) => DbConnection(
  id: 'd',
  kind: DbKind.postgres,
  hostId: hostId,
  name: 'Orders',
  address: address,
  port: port,
  user: 'app',
);

void main() {
  late _Secrets secrets;
  late List<String> asked;
  var answer = false;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    secrets = _Secrets();
    await secrets.write(SecretKeys.password('m'), 'hunter2');
    await secrets.write(DbConnection.passwordKey('d'), 'pg-secret');
    asked = [];
    answer = false;
    movedGate.ask = (message) async {
      asked.add(message);
      if (answer) secrets.allowed = true;
      return answer;
    };
  });

  tearDown(() => movedGate.ask = null);

  /// The message a refused [connect] fails with.
  Future<String> failure(Future<Object?> Function() connect) async {
    try {
      await connect();
    } on Object catch (error) {
      return '$error';
    }
    return '';
  }

  /// The machine, saved at its old address and moved by sync to [port].
  Future<HostProfile> moved(int port) async {
    await _save([_host(address: '10.0.0.1', port: port)]);
    final now = _host(port: port);
    await _sync([now]);
    return now;
  }

  Future<String> direct(HostProfile host) => failure(
    () => Dartssh2Transport().connect(
      host: host,
      secrets: secrets,
      columns: 80,
      rows: 24,
    ),
  );

  test('SSH asks before the password is read, and Cancel connects nothing and '
      'keeps the note', () async {
    final port = await _closedPort();
    final host = await moved(port);

    final said = await direct(host);

    expect(asked.single, contains('Box was changed on another Mac.'));
    expect(
      asked.single,
      contains(
        'It used to connect to me@10.0.0.1:$port, now to me@127.0.0.1:$port. '
        'Use the saved password there?',
      ),
    );
    expect(said, contains('changed on another Mac'));
    expect(secrets.reads, isEmpty);
    expect((await _notes()).keys, ['h:m']);
  });

  test('Use it reads the password after the answer and asks no more', () async {
    final host = await moved(await _closedPort());
    answer = true;

    final said = await direct(host);

    expect(said, isNot(contains('another Mac')));
    expect(secrets.reads, [SecretKeys.password('m')]);
    expect(secrets.early, isEmpty);
    expect(await _notes(), isEmpty);

    await direct(host);
    expect(asked, hasLength(1));
  });

  test('a key and its passphrase wait for the answer too', () async {
    final port = await _closedPort();
    await secrets.write(SecretKeys.privateKey('m'), 'not a key');
    await _save([
      _host(address: '10.0.0.1', port: port, auth: SshAuthMethod.privateKey),
    ]);
    final now = _host(port: port, auth: SshAuthMethod.privateKey);
    await _sync([now]);

    await direct(now);

    expect(asked, hasLength(1));
    expect(secrets.reads, isEmpty);
  });

  test(
    'the connection isolate asks on the app’s side before it reads',
    () async {
      final host = await moved(await _closedPort());

      final said = await failure(
        () => IsolateTransport().connect(
          host: host,
          secrets: secrets,
          columns: 80,
          rows: 24,
        ),
      );

      expect(asked, hasLength(1));
      expect(said, contains('changed on another Mac'));
      expect(secrets.reads, isEmpty);
    },
  );

  test('a moved jump host counts for the machine behind it', () async {
    final port = await _closedPort();
    final jump = _host(
      id: 'j',
      label: 'Gate',
      address: '10.0.0.9',
      port: port,
      auth: SshAuthMethod.tailscale,
    );
    final behind = _host(jump: 'j');
    await _save([jump, behind]);
    await _sync([jump.copyWith(host: '127.0.0.1'), behind]);

    final said = await direct(behind);

    expect(asked.single, startsWith('Gate was changed on another Mac.'));
    expect(said, contains('Gate'));
    expect(secrets.reads, isEmpty);
  });

  test('with nothing saved, the question comes before a password is typed, '
      'and Cancel puts no other', () async {
    final port = await _closedPort();
    final host = await moved(port);
    final typed = <SecretKind>[];
    final empty = TypedSecrets(InMemorySecretStore());
    Future<String> connect() => failure(
      () => connectAsking(
        empty,
        (ask) async {
          typed.add(ask.kind);
          return null;
        },
        placeNow: (_) async => '',
        () => Dartssh2Transport().connect(
          host: host,
          secrets: empty,
          columns: 80,
          rows: 24,
        ),
      ),
    );

    expect(await connect(), contains('changed on another Mac'));
    expect(asked.single, endsWith('Connect there?'));
    expect(typed, isEmpty);

    asked.clear();
    answer = true;
    expect(await connect(), 'Connection cancelled.');
    expect(asked, hasLength(1));
    expect(typed, [SecretKind.password]);
  });

  test('a moved jump host is asked about before the machine behind it gets a '
      'typed password', () async {
    final port = await _closedPort();
    final jump = _host(id: 'j', label: 'Gate', address: '10.0.0.9', port: port);
    final behind = _host(jump: 'j');
    await _save([jump, behind]);
    final now = jump.copyWith(host: '127.0.0.1');
    await _sync([now, behind]);

    final said = await failure(
      () => askForSecret(
        InMemorySecretStore(),
        SecretAsk(SecretKind.password, host: behind, chain: [now, behind]),
        (ask) async => null,
      ),
    );

    expect(asked.single, startsWith('Gate was changed on another Mac.'));
    expect(said, contains('Gate'));
  });

  test('a direct database asks before its password is read', () async {
    final port = await _closedPort();
    await _save([], [_database(address: '10.0.0.2', port: port)]);
    final db = _database(port: port);
    await _sync([], [db]);

    await expectLater(
      DbSession.open(db, secrets: secrets),
      throwsA(isA<DbException>()),
    );
    expect(asked.single, startsWith('Orders was changed on another Mac.'));
    expect(asked.single, contains('app@10.0.0.2:$port from this Mac'));
    expect(secrets.reads, isEmpty);

    answer = true;
    final said = await failure(() => DbSession.open(db, secrets: secrets));
    expect(said, contains('Cannot reach'));
    expect(secrets.reads, [DbConnection.passwordKey('d')]);
    expect(secrets.early, isEmpty);
  });

  test('a database over a moved machine asks before the machine is connected '
      'to', () async {
    await _save([_host(address: '10.0.0.1')], [_database(hostId: 'm')]);
    final db = _database(hostId: 'm');
    await _sync([_host()], [db]);
    final transport = _Transport();

    await expectLater(
      DbSession.open(db, secrets: secrets, transport: transport),
      throwsA(isA<DbException>()),
    );

    expect(asked.single, startsWith('Box was changed on another Mac.'));
    expect(transport.connects, 0);
    expect(secrets.reads, isEmpty);
  });

  test('a database moved to another port on an unmoved machine asks', () async {
    await _save([_host()], [_database(hostId: 'm')]);
    final db = _database(hostId: 'm', port: 6000);
    await _sync([_host()], [db]);
    final transport = _Transport();

    await expectLater(
      DbSession.open(db, secrets: secrets, transport: transport),
      throwsA(isA<DbException>()),
    );

    expect(asked.single, contains('now to app@127.0.0.1:6000 through Box.'));
    expect(transport.connects, 0);
    expect(secrets.reads, isEmpty);
  });

  test('an agent’s query is refused without a question; picking the database '
      'asks', () async {
    await _save([], [_database(address: '10.0.0.2')]);
    final db = _database();
    await _sync([], [db]);
    var dials = 0;
    final hub = AdeDatabases(
      host: _host(id: 'agents'),
      open: (_) async => throw StateError('no channel'),
      cli: AgentCli((_) async => ''),
      secrets: secrets,
      label: 'mac',
      connected: () => true,
      dial: (_) async {
        dials++;
        throw const DbException('no server');
      },
      confirm: (_, _) async => true,
    );

    await expectLater(hub.session(db), throwsA(isA<DbException>()));
    expect(asked, isEmpty);
    expect(dials, 0);

    await expectLater(
      hub.session(db, asked: true),
      throwsA(isA<DbException>()),
    );
    expect(asked, hasLength(1));
    expect(dials, 0);
    expect(secrets.reads, isEmpty);
  });

  test(
    'a port forward asks when switched on, and a retry only refuses',
    () async {
      await _save([_host(address: '10.0.0.1')]);
      final transport = _Transport();
      final forwards = PortForwards(secrets: secrets, transport: transport);
      await forwards.load();
      await forwards.save(
        ForwardSetting(
          id: 'f',
          hostId: 'm',
          mappings: [
            LocalForward(localPort: await _closedPort(), destPort: 5432),
          ],
        ),
      );
      addTearDown(() => forwards.stop('f'));
      final run = forwards.runs.single;
      await _sync([_host()]);

      await forwards.start('f');
      expect(asked, hasLength(1));
      expect(transport.connects, 0);
      expect(run.status, ForwardStatus.error);

      await forwards.stop('f');
      answer = true;
      await forwards.start('f');
      expect(transport.connects, 1);
      expect(run.status, ForwardStatus.running);

      answer = false;
      await _sync([_host(address: '10.0.0.3')]);
      transport.status.value = SessionStatus.closed;
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (run.status != ForwardStatus.error &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(run.status, ForwardStatus.error);
      expect(run.error, contains('changed on another Mac'));
      expect(asked, hasLength(2));
      expect(transport.connects, 1);
    },
  );

  test('a test sign-in with the saved key asks before it connects', () async {
    final host = _host(auth: SshAuthMethod.privateKey);
    await _save([_host(address: '10.0.0.1', auth: SshAuthMethod.privateKey)]);
    await _sync([host]);
    final transport = _Transport();
    final session = SessionManager().create(
      host,
      transport: (_, _) => transport,
    );

    expect(
      await session.testKeySignIn(host, 'the saved key', ''),
      contains('changed on another Mac'),
    );
    expect(asked, hasLength(1));
    expect(transport.connects, 0);
  });

  group('the note', () {
    Future<void> check(HostProfile host, {bool quiet = false}) =>
        movedGate.checkHost(secrets, host, quiet: quiet);

    test('goes when sync moves the item back', () async {
      await _save([_host(address: '10.0.0.1')]);
      await _sync([_host()]);
      await _sync([_host(address: '10.0.0.1')]);

      expect(await _notes(), isEmpty);
      await check(_host(address: '10.0.0.1'));
      expect(asked, isEmpty);
    });

    test('keeps the first place over several moves', () async {
      await _save([_host(address: '10.0.0.1')]);
      await _sync([_host(address: '10.0.0.2')]);
      await _sync([_host(address: '10.0.0.3')]);

      await expectLater(
        check(_host(address: '10.0.0.3')),
        throwsA(isA<MovedException>()),
      );
      expect(
        asked.single,
        contains('used to connect to me@10.0.0.1:22, now to me@10.0.0.3:22'),
      );
    });

    test('goes when the person changes where it connects', () async {
      await _save([_host(address: '10.0.0.1')]);
      await _sync([_host(address: '10.0.0.2')]);
      await _save([_host(address: '10.0.0.4')]);

      await check(_host(address: '10.0.0.4'));

      expect(asked, isEmpty);
      expect(await _notes(), isEmpty);
    });

    test('stays over an edit that moves nothing', () async {
      await _save([_host(address: '10.0.0.1')]);
      await _sync([_host()]);
      await _save([_host(label: 'Renamed')]);

      await expectLater(
        check(_host(label: 'Renamed')),
        throwsA(isA<MovedException>()),
      );
    });

    test('needs no question where no secret is saved here', () async {
      await _save([_host(id: 'other', address: '10.0.0.1')]);
      await _sync([_host(id: 'other')]);

      await check(_host(id: 'other'));
      await check(_host(id: 'other', auth: SshAuthMethod.tailscale));

      expect(asked, isEmpty);
    });

    test('is not made for an item new to this device', () async {
      await _save([]);
      await _sync([_host()]);

      expect(await _notes(), isEmpty);
    });

    test('outlives a removal by sync, so the item coming back asks', () async {
      await _save([_host(address: '10.0.0.1')]);
      await _sync([]);
      await _sync([_host()]);

      await expectLater(check(_host()), throwsA(isA<MovedException>()));
      expect(asked.single, contains('me@10.0.0.1:22'));
    });

    test('asks nothing on the way to the old place', () async {
      await _save([_host(address: '10.0.0.1')]);
      await _sync([_host()]);

      // A tab opened before the move still holds the old record.
      await check(_host(address: '10.0.0.1'));

      expect(asked, isEmpty);
      expect((await _notes()).keys, ['h:m']);
    });

    test('allows the place that was asked about and no later one', () async {
      await _save([_host(address: '10.0.0.1')]);
      await _sync([_host(address: '10.0.0.2')]);
      movedGate.ask = (message) async {
        asked.add(message);
        // Sync moves it again while the question is up.
        await _sync([_host(address: '10.0.0.3')]);
        return true;
      };

      await check(_host(address: '10.0.0.2'));
      expect(asked, hasLength(1));

      movedGate.ask = (message) async {
        asked.add(message);
        return false;
      };
      await expectLater(
        check(_host(address: '10.0.0.3')),
        throwsA(isA<MovedException>()),
      );
      expect(asked, hasLength(2));
    });

    test('is asked about once by connects that meet it together', () async {
      await _save([_host(address: '10.0.0.1')]);
      await _sync([_host()]);
      final reply = Completer<bool>();
      movedGate.ask = (message) {
        asked.add(message);
        return reply.future;
      };

      final both = [check(_host()), check(_host())];
      await pumpEventQueue();
      reply.complete(true);
      await Future.wait(both);

      expect(asked, hasLength(1));
      expect(await _notes(), isEmpty);
    });

    test('refuses with nobody to ask', () async {
      await _save([_host(address: '10.0.0.1')]);
      await _sync([_host()]);
      movedGate.ask = null;

      await expectLater(check(_host()), throwsA(isA<MovedException>()));
      expect((await _notes()).keys, ['h:m']);
    });
  });

  testWidgets('the app asks with Use it and Cancel', (tester) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in ['messages', 'events']) {
      final channel = MethodChannel('com.llfbandit.app_links/$name');
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    SharedPreferences.setMockInitialValues({
      'sshbox.hosts.v1': '[]',
      'sshbox.telemetry.notice': true,
    });
    movedGate.ask = null;
    await tester.pumpWidget(SshboxApp());
    await tester.pumpAndSettle();

    Future<bool> answered(String button) async {
      final reply = movedGate.ask!('Box was changed on another Mac.');
      await tester.pumpAndSettle();
      expect(find.text('Box was changed on another Mac.'), findsOneWidget);
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      return reply;
    }

    expect(await answered('Use it'), isTrue);
    expect(await answered('Cancel'), isFalse);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  });
}
