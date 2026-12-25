// A connection with no host is dialled from this machine, with no SSH (#958).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/ai/db_identity.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// SSH that must not be opened.
class _NoSsh implements SessionTransport {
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
    throw const SshSessionException('SSH was opened');
  }
}

DbConnection _redis(int port, {String hostId = ''}) => DbConnection(
  id: 'r',
  kind: DbKind.redis,
  hostId: hostId,
  address: '127.0.0.1',
  port: port,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a direct connection dials address:port without opening SSH', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final heard = <int>[];
    server.listen((client) {
      client.listen((bytes) {
        heard.addAll(bytes);
        client.add(utf8.encode('+OK\r\n'));
      });
    });
    final secrets = InMemorySecretStore();
    await secrets.write(DbConnection.passwordKey('r'), 's3cret');
    final ssh = _NoSsh();

    final session = await DbSession.open(
      _redis(server.port),
      secrets: secrets,
      transport: ssh,
    );
    addTearDown(session.close);

    expect(ssh.connects, 0);
    expect(utf8.decode(heard), contains('AUTH\r\n\$6\r\ns3cret'));
    expect(session.sshStatus, isNull);
  });

  test('one that cannot be reached names the address, not a host', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    await server.close();

    await expectLater(
      DbSession.open(_redis(port), secrets: InMemorySecretStore()),
      throwsA(
        isA<DbException>().having(
          (e) => e.message,
          'message',
          startsWith('Cannot reach 127.0.0.1:$port: '),
        ),
      ),
    );
  });

  test('one with a host still needs that host', () async {
    await expectLater(
      DbSession.open(_redis(1, hostId: 'gone'), secrets: InMemorySecretStore()),
      throwsA(
        isA<DbException>().having(
          (e) => e.message,
          'message',
          'Its host was deleted. Edit it and pick another.',
        ),
      ),
    );
  });

  test('a SQLite file with no host is this machine\'s own', () async {
    final dir = Directory.systemTemp.createTempSync('jeansh-db');
    addTearDown(() => dir.deleteSync(recursive: true));
    final ssh = _NoSsh();
    DbConnection file(String name, {bool create = false}) => DbConnection(
      id: 's',
      kind: DbKind.sqlite,
      hostId: '',
      port: 0,
      database: '${dir.path}/$name',
      createIfMissing: create,
    );

    final session = await DbSession.open(
      file('a.db', create: true),
      secrets: InMemorySecretStore(),
      transport: ssh,
    );
    addTearDown(session.close);
    await session.run('CREATE TABLE people (name text)');
    expect((await session.objects('')).values.single.single.name, 'people');
    expect(File('${dir.path}/a.db').existsSync(), isTrue);
    expect(ssh.connects, 0);

    await expectLater(
      DbSession.open(file('no.db'), secrets: InMemorySecretStore()),
      throwsA(isA<DbException>()),
    );
  }, skip: !File('/usr/bin/sqlite3').existsSync() ? 'needs sqlite3' : null);

  test('an agent may be given a direct connection, as this device\'s own', () {
    const here = DbConnection(
      id: 'a',
      kind: DbKind.postgres,
      hostId: '',
      port: 5432,
    );
    final fp = dbFingerprint(here, hostPin: null);
    expect(fp, isNotNull);
    // Another saved localhost is not taken for it.
    const other = DbConnection(
      id: 'b',
      kind: DbKind.postgres,
      hostId: '',
      port: 5432,
    );
    expect(dbFingerprint(other, hostPin: null), isNot(fp));
    // A public address is the same database from anywhere.
    const public = DbConnection(
      id: 'c',
      kind: DbKind.postgres,
      hostId: '',
      address: 'db.example.com',
      port: 5432,
    );
    const through = DbConnection(
      id: 'd',
      kind: DbKind.postgres,
      hostId: 'h',
      address: 'db.example.com',
      port: 5432,
    );
    expect(
      dbFingerprint(public, hostPin: null),
      dbFingerprint(through, hostPin: 'SHA256:x'),
    );
  });
}
