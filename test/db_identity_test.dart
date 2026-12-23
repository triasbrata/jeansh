import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/ai/db_identity.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/safety/safety_gate.dart';

DbConnection _db({
  DbKind kind = DbKind.postgres,
  String address = 'db.example.com',
  int port = 5432,
  String database = 'shop',
  String user = 'app',
  String id = 'a',
  String name = '',
}) => DbConnection(
  id: id,
  kind: kind,
  hostId: 'h',
  address: address,
  port: port,
  database: database,
  user: user,
  name: name,
);

void main() {
  test('only a public name or address means the same from anywhere', () {
    for (final public in [
      'db.example.com',
      'DB.Example.COM.',
      '8.8.8.8',
      '172.15.0.1',
      '172.32.0.1',
      '192.169.0.1',
      '100.63.0.1',
      '100.128.0.1',
      '2606:4700::1111',
      '::ffff:8.8.8.8',
    ]) {
      expect(addressIsRelative(public), isFalse, reason: public);
    }
    for (final relative in [
      'localhost',
      'db',
      'db.local',
      'db.internal',
      'db.lan',
      'db.home.arpa',
      'x.localhost',
      '127.0.0.1',
      '0.0.0.0',
      '10.1.2.3',
      '172.16.0.1',
      '172.31.255.255',
      '192.168.1.1',
      '169.254.1.1',
      '100.64.0.1',
      '::1',
      '[::1]',
      '::',
      'fe80::1',
      'fc00::1',
      'fd12::1',
      '::ffff:10.0.0.1',
    ]) {
      expect(addressIsRelative(relative), isTrue, reason: relative);
    }
  });

  test('a fingerprint is the protocol\'s lines, hashed', () {
    String hash(List<String> lines) =>
        sha256.convert(utf8.encode(lines.join('\n'))).toString();
    expect(
      dbFingerprint(_db(address: 'DB.Example.com.'), hostPin: 'SHA256:x'),
      hash(['postgres', 'db.example.com', '5432', 'shop', 'app', '']),
    );
    expect(
      dbFingerprint(_db(address: 'localhost'), hostPin: 'SHA256:x'),
      hash(['postgres', 'localhost', '5432', 'shop', 'app', 'SHA256:x']),
    );
    expect(
      dbFingerprint(
        _db(kind: DbKind.sqlite, database: '/srv/a.db', port: 0, user: ''),
        hostPin: 'SHA256:x',
      ),
      hash(['sqlite', '', '', '/srv/a.db', '', 'SHA256:x']),
    );
    // Redis's first database is 0, named or not.
    expect(
      dbFingerprint(_db(kind: DbKind.redis, database: ''), hostPin: null),
      dbFingerprint(_db(kind: DbKind.redis, database: '0'), hostPin: null),
    );
    expect(engineName(DbKind.mongo), 'mongodb');
  });

  test('the name and the id are not the database; the rest is', () {
    final base = dbFingerprint(_db(), hostPin: null);
    expect(base, isNotNull);
    expect(dbFingerprint(_db(id: 'b', name: 'other'), hostPin: null), base);
    for (final other in [
      _db(kind: DbKind.mysql),
      _db(address: 'other.example.com'),
      _db(port: 5433),
      _db(database: 'other'),
      _db(user: 'other'),
    ]) {
      expect(dbFingerprint(other, hostPin: null), isNot(base));
    }
  });

  test('an address of the SSH host has no fingerprint until it is pinned, '
      'and one per host', () {
    final db = _db(address: '10.0.0.5');
    expect(dbFingerprint(db, hostPin: null), isNull);
    expect(dbFingerprint(db, hostPin: ''), isNull);
    expect(
      dbFingerprint(db, hostPin: 'SHA256:one'),
      isNot(dbFingerprint(db, hostPin: 'SHA256:two')),
    );
    expect(needsHostPin(_db()), isFalse);
    expect(needsHostPin(_db(kind: DbKind.sqlite)), isTrue);
  });

  test('grants are read as the host prints them, junk left out', () {
    final grants = DbGrants.parse(
      jsonEncode({
        'path': '/home/x/.local/share/jeansh/db/w.json',
        'workspace': [
          {
            'fp': 'aa',
            'name': 'auth',
            'engine': 'postgres',
            'env': 'Development',
            'host': 'localhost',
            'port': 5432,
            'database': 'auth',
            'user': 'app',
            'mask': ['token', 3],
          },
          {'name': 'no fingerprint'},
          {'fp': ''},
          'junk',
        ],
        'agents': {
          't1': [
            {'fp': 'bb', 'name': 'orders', 'env': 'STAGING', 'port': 'x'},
          ],
          't2': 'junk',
        },
      }),
    );
    expect(grants.path, endsWith('w.json'));
    final auth = grants.workspace.single;
    expect(auth.label, 'auth · postgres');
    expect(auth.env, DbEnvironment.development);
    expect(
      (auth.host, auth.port, auth.database, auth.user),
      ('localhost', 5432, 'auth', 'app'),
    );
    expect(auth.mask, ['token']);
    expect(grants.agents['t1']!.single.env, DbEnvironment.staging);
    expect(grants.agents['t1']!.single.port, isNull);
    expect(grants.agents['t2'], isEmpty);
    expect([for (final g in grants.forTab('t1')) g.fp], ['aa', 'bb']);
    expect([for (final g in grants.forTab('t9')) g.fp], ['aa']);
    expect(envOfLabel(null), DbEnvironment.none);
    expect(DbGrants.parse('{}').workspace, isEmpty);
    expect(() => DbGrants.parse('[]'), throwsFormatException);
    expect(() => DbGrants.parse('nope'), throwsFormatException);
  });
}
