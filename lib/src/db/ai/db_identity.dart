/// Which database a connection is, as the agent's host knows it (#548): the
/// fingerprint two devices agree on, and the grants kept on the host.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../db_session.dart';
import '../safety/safety_gate.dart';

/// The protocol's word for an engine, also the one beside a connection's name.
String engineName(DbKind kind) => switch (kind) {
  DbKind.mongo => 'mongodb',
  _ => kind.name,
};

/// The host of [address] as it is compared: lowercased, without brackets or a
/// trailing dot.
String _hostOf(String address) {
  var host = address.trim().toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  return host;
}

/// Whether [address] only means something on the SSH host the connection goes
/// through. Anything that is not plainly public counts: loopback, private and
/// link-local addresses, and names that host resolves for itself. Wrongly
/// saying yes only costs one more question; wrongly saying no would make two
/// servers' `localhost` one database.
bool addressIsRelative(String address) {
  final host = _hostOf(address);
  final ip = InternetAddress.tryParse(host);
  if (ip == null) {
    return !host.contains('.') ||
        const [
          '.local',
          '.localhost',
          '.internal',
          '.lan',
          '.home.arpa',
        ].any(host.endsWith);
  }
  var b = ip.rawAddress;
  // ::ffff:10.0.0.1 is 10.0.0.1.
  if (b.length == 16 &&
      b.take(10).every((x) => x == 0) &&
      b[10] == 0xff &&
      b[11] == 0xff) {
    b = b.sublist(12);
  }
  if (b.length == 4) {
    return b[0] == 0 ||
        b[0] == 10 ||
        b[0] == 127 ||
        (b[0] == 100 && b[1] >= 64 && b[1] < 128) ||
        (b[0] == 169 && b[1] == 254) ||
        (b[0] == 172 && b[1] >= 16 && b[1] < 32) ||
        (b[0] == 192 && b[1] == 168);
  }
  return ip.isLoopback ||
      ip.isLinkLocal ||
      (b[0] & 0xfe) == 0xfc ||
      b.every((x) => x == 0);
}

/// Whether [db]'s fingerprint needs its SSH host's pinned key.
bool needsHostPin(DbConnection db) =>
    db.kind == DbKind.sqlite || addressIsRelative(db.address);

/// [db]'s fingerprint, the same on every device that has the same database,
/// and holding no secret. [hostPin] is the pinned key fingerprint of the SSH
/// host's primary address; null when that host was never connected, and then a
/// connection that [needsHostPin] has no fingerprint yet. With no host, an
/// address or file that means something only here is this connection's own:
/// no other device's is taken for it.
String? dbFingerprint(DbConnection db, {required String? hostPin}) {
  final relative = needsHostPin(db);
  final pin = db.direct ? 'direct:${db.id}' : hostPin;
  if (relative && (pin == null || pin.isEmpty)) return null;
  final file = db.kind == DbKind.sqlite;
  final database = db.database.trim();
  final lines = [
    engineName(db.kind),
    file ? '' : _hostOf(db.address),
    file ? '' : '${db.port}',
    db.kind == DbKind.redis && database.isEmpty ? '0' : database,
    db.user,
    relative ? pin! : '',
  ];
  return sha256.convert(utf8.encode(lines.join('\n'))).toString();
}

/// How an environment is written for the host: `STAGING`, or nothing.
String envWord(DbEnvironment env) =>
    env == DbEnvironment.none ? '' : env.label.toUpperCase();

/// The environment a label from the host names; none for any other.
DbEnvironment envOfLabel(Object? label) => DbEnvironment.values.firstWhere(
  (e) => e.label.toLowerCase() == '$label'.toLowerCase(),
  orElse: () => DbEnvironment.none,
);

/// One connection an agent may use, as the host's grants file keeps it.
class DbGrant {
  const DbGrant({
    required this.fp,
    required this.name,
    required this.engine,
    required this.env,
    this.host = '',
    this.port,
    this.database = '',
    this.user = '',
    this.via = '',
    this.mask = const [],
  });

  final String fp;
  final String name;
  final String engine;
  final DbEnvironment env;
  final String host;
  final int? port;
  final String database;
  final String user;

  /// The SSH host's pinned key, where the address only means something there.
  final String via;
  final List<String> mask;

  /// `orders · postgres`.
  String get label => '$name · $engine';

  /// What is told of [db] once it is allowed; no secret is in it.
  static DbGrant of(
    DbConnection db, {
    required String fp,
    required String name,
    String? hostPin,
  }) => DbGrant(
    fp: fp,
    name: name,
    engine: engineName(db.kind),
    env: db.safety.env,
    host: db.kind == DbKind.sqlite ? '' : _hostOf(db.address),
    port: db.kind == DbKind.sqlite ? null : db.port,
    database: db.database.trim(),
    user: db.user,
    via: needsHostPin(db) ? hostPin ?? '' : '',
    mask: db.maskedColumns,
  );

  Map<String, dynamic> toJson() => {
    'fp': fp,
    'name': name,
    'engine': engine,
    'env': envWord(env),
    'host': host,
    'port': ?port,
    'database': database,
    'user': user,
    'via': via,
    'mask': mask,
  };

  /// Null for anything that is not a grant: the file is on a host, and is
  /// read as untrusted.
  static DbGrant? parse(Object? json) {
    if (json is! Map) return null;
    final fp = json['fp'];
    if (fp is! String || fp.isEmpty) return null;
    String text(String key) => json[key] is String ? json[key] as String : '';
    final port = json['port'];
    return DbGrant(
      fp: fp,
      name: text('name'),
      engine: text('engine'),
      env: envOfLabel(json['env']),
      host: text('host'),
      port: port is int ? port : null,
      database: text('database'),
      user: text('user'),
      via: text('via'),
      mask: [
        if (json['mask'] case final List list) ...list.whereType<String>(),
      ],
    );
  }
}

/// A workspace's grants: for every agent, and for one agent's tab.
class DbGrants {
  const DbGrants({
    this.path = '',
    this.workspace = const [],
    this.agents = const {},
  });

  /// Where the host keeps them, for the line that says so.
  final String path;
  final List<DbGrant> workspace;
  final Map<String, List<DbGrant>> agents;

  /// What `jeansh-agent db grants` prints. Throws [FormatException] for
  /// anything that is not an object.
  factory DbGrants.parse(String text) {
    final json = jsonDecode(text);
    if (json is! Map) throw const FormatException('Not the grants file.');
    List<DbGrant> grants(Object? list) => [
      if (list is List) ...list.map(DbGrant.parse).nonNulls,
    ];
    return DbGrants(
      path: json['path'] is String ? json['path'] as String : '',
      workspace: grants(json['workspace']),
      agents: {
        if (json['agents'] case final Map agents)
          for (final e in agents.entries) '${e.key}': grants(e.value),
      },
    );
  }

  /// What the agent in [tab] may use, the workspace's first.
  List<DbGrant> forTab(String tab) => [...workspace, ...?agents[tab]];
}
