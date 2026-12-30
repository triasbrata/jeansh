// Made-up Jeansh preferences for the import's tests (#1246): no test reads a
// real Mac's.

import 'dart:convert';
import 'dart:typed_data';

import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/sync/jeansh_import.dart';
import 'package:sshbox/src/sync/sync_local.dart';

/// [values] as the XML `defaults export` prints.
String plistXml(Map<String, Object> values) {
  String text(Object v) =>
      const HtmlEscape(HtmlEscapeMode.element).convert('$v');
  String value(Object v) => switch (v) {
    final bool b => b ? '<true/>' : '<false/>',
    final int i => '<integer>$i</integer>',
    final double d => '<real>$d</real>',
    final List<String> l => '<array>${l.map(value).join()}</array>',
    _ => '<string>${text(v)}</string>',
  };
  return '<?xml version="1.0" encoding="UTF-8"?>\n'
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
      '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
      '<plist version="1.0"><dict>'
      '${values.entries.map((e) => '<key>${text(e.key)}</key>${value(e.value)}').join()}'
      '</dict></plist>';
}

Uint8List plistBytes(Map<String, Object> values) =>
    utf8.encode(plistXml(values));

Map<String, Object?> machine(
  String id, {
  String label = '',
  String host = 'box.example',
  SshAuthMethod auth = SshAuthMethod.password,
  String jump = '',
  String? profileId,
}) => {
  ...HostProfile(
    id: id,
    label: label.isEmpty ? id : label,
    host: host,
    username: 'sam',
    authMethod: auth,
    jumpHostId: jump,
    profileId: profileId,
    forwardPorts: true,
    recordPanes: true,
    installOpenCommand: true,
  ).toJson(),
};

Map<String, Object?> database(
  String id,
  String hostId, {
  String kind = 'postgres',
}) => {
  'id': id,
  'kind': kind,
  'hostId': hostId,
  'name': id,
  'address': 'localhost',
  'port': 5432,
  'user': 'app',
  'database': 'shop',
};

/// A SQLite database that is a file on the Mac Jeansh is on, no machine
/// between.
Map<String, Object?> localFile(String id) => {
  ...database(id, '', kind: 'sqlite'),
  'address': '',
  'port': 0,
  'user': '',
  'database': '/Users/sam/$id.db',
};

Map<String, Object?> profile(
  String id,
  String name, [
  String colour = 'rose',
]) => {'id': id, 'name': name, 'colour': colour};

/// Every kind: two profiles, three machines (one behind a jump host), two
/// databases, a saved query for each, appearance and shortcuts.
Map<String, Object> jeanshValues() => {
  'flutter.sshbox.profiles.v1': jsonEncode({
    'active': 'personal',
    'profiles': [profile('personal', 'Mine'), profile('p1', 'Work', 'violet')],
  }),
  'flutter.sshbox.hosts.v1': jsonEncode([
    machine('gate', auth: SshAuthMethod.tailscale),
    machine('inner', jump: 'gate', profileId: 'p1'),
    machine('plain', auth: SshAuthMethod.privateKey),
  ]),
  'flutter.sshbox.databases.v1': jsonEncode([
    database('shop', 'inner'),
    database('cache', 'plain', kind: 'redis'),
  ]),
  'flutter.sshbox.db.favorites': jsonEncode({
    'shop': [
      {'id': 'f1', 'name': 'all', 'sql': 'select 1', 'at': '2026-01-01'},
    ],
  }),
  'flutter.sshbox.db.mongo.queries': jsonEncode({
    'cache\u0001admin\u0001things': {
      'recents': <Object>[],
      'favorites': [
        {
          'id': 'm1',
          'name': 'new ones',
          'at': '2026-01-01',
          'q': {'filter': '{}'},
        },
      ],
    },
  }),
  'flutter.sshbox.theme.mode': 'dark',
  'flutter.sshbox.terminal.fontSize': 15.0,
  'flutter.sshbox.tabs.position': 'vertical',
  'flutter.sshbox.chat.enterSends': true,
  'flutter.sshbox.keyBar.layout': 'pc',
};

/// The Mac's preferences, in memory.
class MemoryPrefs implements SyncPrefs {
  MemoryPrefs([Map<String, Object>? values]) : values = values ?? {};

  final Map<String, Object> values;

  @override
  Object? get(String key) => values[key];

  @override
  Future<void> set(String key, Object? value) async =>
      value == null ? values.remove(key) : values[key] = value;

  List<String> ids(String key) => [
    for (final e in jsonDecode(values[key] as String? ?? '[]') as List)
      (e as Map)['id'] as String,
  ];
}

/// A store where writing [key] fails, at once or later.
class FailingPrefs extends MemoryPrefs {
  FailingPrefs(this.key, {this.atOnce = false});

  final String key;
  final bool atOnce;

  @override
  Future<void> set(String key, Object? value) {
    if (key != this.key) return super.set(key, value);
    if (atOnce) throw StateError('disk');
    return Future.error(StateError('disk'));
  }
}

/// Stands for the Mac: [bytes] as Jeansh's domain, [path] as the file picked.
class FakeJeansh extends JeanshSource {
  const FakeJeansh({this.bytes, this.path});

  final Uint8List? bytes;
  final String? path;

  @override
  Future<Uint8List?> domain() async => bytes;

  @override
  Future<String?> pickFile() async => path;
}
