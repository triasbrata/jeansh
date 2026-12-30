/// Import from Jeansh (#1246): Jeansh 1.x's preferences, from this Mac or from
/// a copy of its `.plist`, added to what is here. Jeansh is only read, and only
/// the keys settings sync knows are taken, checked as sync checks them.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart' show FilePicker, FileType;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:xml/xml.dart';

import '../db/db_session.dart' show DbKind;
import '../models/host_profile.dart';
import '../models/profile.dart';
import 'moved_gate.dart' show noteMoves, placesIn;
import 'settings_sync.dart' show SettingsSync;
import 'sync_doc.dart' show SyncItem;
import 'sync_keys.dart';
import 'sync_local.dart';

/// Jeansh's bundle id, and so its preferences domain on a Mac.
const jeanshDomain = 'dev.triasbrata.sshbox';

/// The most a settings file, or what it converts to, may hold.
const jeanshFileLimit = 8 * 1024 * 1024;

/// The most of one kind it may hold.
const jeanshItemLimit = 2000;

/// Why nothing was imported, in one plain sentence.
class JeanshRefusal implements Exception {
  const JeanshRefusal(this.message);
  final String message;
}

const _tooLarge = JeanshRefusal(
  'That file is too large to be a Jeansh settings file.',
);
const _unreadable = JeanshRefusal(
  'That file is not a settings file this app can read.',
);
const _damaged = JeanshRefusal(
  'Part of those settings is damaged, so nothing was imported.',
);
const _tooMany = JeanshRefusal(
  'That file holds more than 2,000 of one kind of item, so nothing was '
  'imported.',
);
const _empty = JeanshRefusal('There are no Jeansh settings in that file.');

/// A write that did not get through: some of the import may be stored.
class JeanshWriteFailure implements Exception {
  const JeanshWriteFailure();
}

/// What the import asks of the machine. This one reads nothing, so no test
/// reaches a real preference by chance: `main` puts [MacJeanshSource] in.
class JeanshSource {
  const JeanshSource();

  /// Jeansh's preferences on this Mac as a plist, or null when not offered.
  Future<Uint8List?> domain() async => null;

  /// The path of a file the person picks, or null.
  Future<String?> pickFile() async => null;

  /// A binary plist as XML.
  Future<Uint8List> toXml(Uint8List binary) async => throw _unreadable;
}

JeanshSource jeanshSource = const JeanshSource();

/// Runs [executable] with [input], and gives what it printed.
typedef JeanshRun = Future<Uint8List> Function(
  String executable,
  List<String> arguments, [
  Uint8List? input,
]);

class MacJeanshSource extends JeanshSource {
  const MacJeanshSource({this.bundleId = _bundleId, this.run = _run});

  final Future<String> Function() bundleId;
  final JeanshRun run;

  static Future<String> _bundleId() async =>
      (await PackageInfo.fromPlatform()).packageName;

  static Future<Uint8List> _run(
    String executable,
    List<String> arguments, [
    Uint8List? input,
  ]) async {
    final process = await Process.start(executable, arguments);
    if (input != null) process.stdin.add(input);
    // A program that stops early breaks the pipe: its exit code says enough.
    unawaited(process.stdin.close().then((_) {}, onError: (_) {}));
    unawaited(process.stderr.drain<void>());
    final out = BytesBuilder(copy: false);
    try {
      await for (final chunk in process.stdout.timeout(
        const Duration(seconds: 20),
      )) {
        out.add(chunk);
        if (out.length > jeanshFileLimit) throw _tooLarge;
      }
      if (await process.exitCode != 0) throw _unreadable;
    } finally {
      process.kill();
    }
    return out.takeBytes();
  }

  /// Never the running app's own domain, nor any while that cannot be told.
  /// Throws where it is there and too large.
  @override
  Future<Uint8List?> domain() async {
    try {
      if (await bundleId() == jeanshDomain) return null;
      // Reads through the preferences daemon, so a running Jeansh is current.
      return await run('/usr/bin/defaults', ['export', jeanshDomain, '-']);
    } on JeanshRefusal catch (refusal) {
      if (identical(refusal, _tooLarge)) rethrow;
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> pickFile() async => (await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: ['plist'],
  ))?.path;

  @override
  Future<Uint8List> toXml(Uint8List binary) =>
      run('/usr/bin/plutil', ['-convert', 'xml1', '-o', '-', '-'], binary);
}

/// What the person picks from. Favorite queries are sync's `databases` kind
/// with the databases, offered apart.
enum ImportKind {
  profiles,
  machines,
  databases,
  queries,
  appearance,
  shortcuts,
}

class _Values implements SyncPrefs {
  _Values(this.values);
  final Map<String, Object> values;

  @override
  Object? get(String key) => values[key];

  @override
  Future<void> set(String key, Object? value) async =>
      throw StateError('What is imported from is only read.');
}

/// What a Jeansh plist holds that can come over: for each kind, item id to
/// checked fields, and how many items failed the check.
class JeanshSettings {
  JeanshSettings._(this.items, this.invalid, this.filesElsewhere, this.guards);

  final Map<ImportKind, Map<String, SyncValues>> items;
  final Map<ImportKind, int> invalid;

  /// Databases in a file that are files on the Mac it came from: they stay
  /// there. None from Jeansh on this Mac, where their paths hold.
  final int filesElsewhere;

  /// By database id, what agents may not do with it and see of it: sync does
  /// not carry that, an import does.
  final Map<String, SyncValues> guards;

  int count(ImportKind kind) => items[kind]!.length;

  bool get isEmpty => items.values.every((m) => m.isEmpty);

  /// [thisMac] for Jeansh's own domain, rather than a file from anywhere.
  static Future<JeanshSettings> fromBytes(
    Uint8List bytes, {
    bool thisMac = false,
  }) async {
    if (bytes.length > jeanshFileLimit) throw _tooLarge;
    var xml = bytes;
    if (latin1.decode(bytes.take(6).toList()) == 'bplist') {
      try {
        xml = await jeanshSource.toXml(bytes);
      } on JeanshRefusal {
        rethrow;
      } catch (_) {
        throw _unreadable;
      }
      if (xml.length > jeanshFileLimit) throw _tooLarge;
    }
    final values = _readPlist(xml);
    final closed = _takeAgentSettings(values);
    if (values.isEmpty) throw _empty;
    final items = {
      for (final kind in ImportKind.values) kind: <String, SyncValues>{},
    };
    final invalid = {for (final kind in ImportKind.values) kind: 0};
    var filesElsewhere = 0;
    final Map<String, SyncValues> guards;
    try {
      guards = _takeGuards(values, closed);
      final source = _Values(values);
      for (final kind in SyncKind.values) {
        for (final MapEntry(key: id, value: fields) in readLocal(
          kind,
          source,
          localFiles: true,
        ).entries) {
          // The order of profiles is this Mac's to keep, and a profile
          // nobody changed is not one to bring.
          if (kind == SyncKind.profiles &&
              (id == '#order' ||
                  fields != null && untouched(kind, id, fields))) {
            continue;
          }
          final of = _kindOf(kind, id);
          if (!thisMac &&
              of == ImportKind.databases &&
              fields?['kind'] == DbKind.sqlite.name &&
              fields?['hostId'] == '') {
            filesElsewhere++;
            continue;
          }
          fields == null
              ? invalid[of] = invalid[of]! + 1
              : items[of]![id] = fields;
        }
      }
    } catch (_) {
      throw _damaged;
    }
    for (final kind in ImportKind.values) {
      final held =
          items[kind]!.length +
          invalid[kind]! +
          (kind == ImportKind.databases ? filesElsewhere : 0);
      if (held > jeanshItemLimit) throw _tooMany;
    }
    final settings = JeanshSettings._(items, invalid, filesElsewhere, guards);
    if (settings.isEmpty) {
      if (filesElsewhere > 0) {
        throw const JeanshRefusal(
          'Its databases are files on the other Mac, so they stay there.',
        );
      }
      if (invalid.values.every((n) => n == 0)) throw _empty;
      throw const JeanshRefusal('Nothing in that file can be imported.');
    }
    return settings;
  }

  static Future<JeanshSettings> fromFile(String path) async {
    final Uint8List bytes;
    try {
      // A pipe or a device would hang the read.
      if (FileStat.statSync(path).type != FileSystemEntityType.file) {
        throw _unreadable;
      }
      final file = File(path);
      // Both at once: a dialog's own frames are all this holds up.
      if (file.lengthSync() > jeanshFileLimit) throw _tooLarge;
      bytes = file.readAsBytesSync();
    } on FileSystemException {
      throw _unreadable;
    }
    return fromBytes(bytes);
  }

  /// Jeansh's on this Mac, or null where it is not there to offer. Throws
  /// [JeanshRefusal] where it is there and cannot be imported.
  static Future<JeanshSettings?> onThisMac() async {
    try {
      final bytes = await jeanshSource.domain();
      return bytes == null ? null : await fromBytes(bytes, thisMac: true);
    } on JeanshRefusal catch (refusal) {
      if (identical(refusal, _empty)) return null;
      rethrow;
    }
  }
}

ImportKind _kindOf(SyncKind kind, String id) => switch (kind) {
  SyncKind.profiles => ImportKind.profiles,
  SyncKind.machines => ImportKind.machines,
  SyncKind.databases =>
    id.startsWith('c:') ? ImportKind.databases : ImportKind.queries,
  SyncKind.appearance => ImportKind.appearance,
  SyncKind.shortcuts => ImportKind.shortcuts,
};

final _control = RegExp(r'[\x00-\x1f\x7f]');

/// Settings › Database's answers in Jeansh, general and by machine. Sync has no
/// kind for them: an import reads them to keep a closed database closed, and
/// never writes them.
const _aiDefault = 'sshbox.db.aiDefault';
const _aiHosts = 'sshbox.db.aiHosts';

/// Takes those two out of [values]: whether they closed to agents the databases
/// reached through a machine. One that is there and not valid counts as never.
bool Function(Object? hostId) _takeAgentSettings(Map<String, Object> values) {
  final general = values.remove(_aiDefault);
  final saved = values.remove(_aiHosts);
  var hosts = const <String, dynamic>{};
  var broken = false;
  if (saved != null) {
    try {
      hosts = jsonDecode(saved as String) as Map<String, dynamic>;
    } catch (_) {
      broken = true;
    }
  }
  return (hostId) {
    if (broken) return true;
    final answer = hosts.containsKey(hostId) ? hosts[hostId] : general ?? 'ask';
    return answer != 'ask';
  };
}

/// Takes each database's answer to agents and its masked columns out of
/// [values], by id. A database closed by its own answer, or by Jeansh's
/// settings ([closed]), arrives closed. An answer or a mask that is there and
/// not valid is taken for the careful one: never.
Map<String, SyncValues> _takeGuards(
  Map<String, Object> values,
  bool Function(Object? hostId) closed,
) {
  final raw = values[databasesKey];
  if (raw == null) return {};
  final list = jsonDecode(raw as String) as List;
  final out = <String, SyncValues>{};
  for (final db in list.cast<Map<String, dynamic>>()) {
    final ai = db.remove('ai');
    final mask = db.remove('mask');
    final masks =
        mask is List &&
        mask.length <= 200 &&
        mask.every(
          (c) => c is String && c.length <= 128 && !_control.hasMatch(c),
        );
    final guard = out.putIfAbsent(db['id'] as String, () => {});
    if (ai != null && ai != 'ask' ||
        mask != null && !masks ||
        // None is this computer, as [DbConnection.fromJson] reads it.
        closed(db['hostId'] ?? '')) {
      guard['ai'] = 'never';
    }
    if (masks) guard['mask'] = mask;
  }
  values[databasesKey] = jsonEncode(list);
  return out;
}

/// Adds [guards] to the databases as they are written, in the one write: none
/// is stored without them.
class _Guarded implements SyncPrefs {
  _Guarded(this.here, this.guards);

  final SyncPrefs here;
  final Map<String, SyncValues> guards;

  @override
  Object? get(String key) => here.get(key);

  @override
  Future<void> set(String key, Object? value) {
    if (key != databasesKey || value is! String) return here.set(key, value);
    return here.set(
      key,
      jsonEncode([
        for (final db in jsonDecode(value) as List)
          {...db as Map<String, dynamic>, ...?guards[db['id']]},
      ]),
    );
  }
}

/// Whether database [db] can ever ask for a password: a SQLite one is a file,
/// and MongoDB with no user does not sign in. Any other may need none too,
/// which only its server can say.
bool _signsIn(SyncValues db) =>
    db['kind'] != DbKind.sqlite.name &&
    !(db['kind'] == DbKind.mongo.name && (db['user'] ?? '') == '');

/// Machines settings sync saw deleted: an import brings such a one back.
Set<String> _deletedMachines(SyncPrefs here) {
  try {
    final state = jsonDecode(here.get(SettingsSync.stateKey) as String) as Map;
    const prefix = 'machines/';
    return {
      for (final MapEntry(:key, :value) in (state['items'] as Map).entries)
        if ('$key'.startsWith(prefix))
          if (SyncItem.fromJson(value) case final item
              when item.gone != null && !item.alive)
            '$key'.substring(prefix.length),
    };
  } catch (_) {
    return {};
  }
}

/// The values of the `flutter.` keys of an XML plist that sync has a kind for,
/// as the app stores them, and the two answers to agents. Every other key, a
/// secret-looking one too, is never taken.
Map<String, Object> _readPlist(Uint8List bytes) {
  try {
    final plist = XmlDocument.parse(utf8.decode(bytes)).rootElement;
    if (plist.name.local != 'plist') throw _unreadable;
    final entries = plist.childElements.single.childElements.toList();
    final out = <String, Object>{};
    for (var i = 0; i + 1 < entries.length; i += 2) {
      final name = entries[i].innerText;
      if (!name.startsWith('flutter.')) continue;
      final key = name.substring('flutter.'.length);
      final answer = key == _aiDefault || key == _aiHosts;
      if (syncKeys[key] == null && !answer) continue;
      // An answer of a type the app never stores is kept, to count as never.
      final value = _value(entries[i + 1]) ?? (answer ? false : null);
      if (value != null) out[key] = value;
    }
    return out;
  } on JeanshRefusal {
    rethrow;
  } catch (_) {
    throw _unreadable;
  }
}

Object? _value(XmlElement e) => switch (e.name.local) {
  'string' => e.innerText,
  'integer' => int.tryParse(e.innerText),
  'real' => double.tryParse(e.innerText),
  'true' => true,
  'false' => false,
  'array' when e.childElements.every((c) => c.name.local == 'string') => [
    for (final c in e.childElements) c.innerText,
  ],
  _ => null,
};

/// What an import did.
class ImportResult {
  ImportResult._();

  /// What was added, or for appearance and shortcuts, replaced.
  final added = {for (final kind in ImportKind.values) kind: 0};

  /// Of [added], those of a kind not picked: what was picked needs them.
  final brought = {for (final kind in ImportKind.values) kind: 0};
  var alreadyHere = 0;

  /// Items that failed the check, or need one that is nowhere.
  var leftOut = 0;

  /// [JeanshSettings.filesElsewhere], unless databases were turned off.
  var filesElsewhere = 0;

  /// What needs its password or key entered again.
  var askMachines = 0;
  var askDatabases = 0;

  /// Of the machines added, those sync saw deleted.
  var back = 0;

  /// How many times a machine was looked at, along jump hosts too.
  @visibleForTesting
  var steps = 0;

  /// The stored keys written, for `reloadSynced`.
  final keys = <String>{};
}

/// Adds the [picked] kinds of [from] to [here]. An item here already is kept as
/// it is; only appearance and shortcuts, one value each, are replaced.
Future<ImportResult> importJeansh(
  JeanshSettings from,
  Set<ImportKind> picked,
  SyncPrefs here,
) async {
  final Map<String, SyncValues?> profiles, machines, databases;
  try {
    profiles = readLocal(SyncKind.profiles, here)..remove('#order');
    machines = readLocal(SyncKind.machines, here);
    databases = readLocal(SyncKind.databases, here);
  } catch (_) {
    throw const JeanshRefusal(
      'The settings here cannot be read, so nothing was imported.',
    );
  }
  // None saved is the one every install has; as it comes, nobody chose it, so
  // Jeansh's takes its place.
  if (profiles.isEmpty) profiles[defaultProfileId] = null;
  final mine = profiles[defaultProfileId];
  final fresh =
      mine == null && here.get('sshbox.profiles.v1') == null ||
      mine != null && untouched(SyncKind.profiles, defaultProfileId, mine);

  final result = ImportResult._();
  if (picked.contains(ImportKind.databases) ||
      from.count(ImportKind.databases) == 0) {
    result.filesElsewhere = from.filesElsewhere;
  }
  final add = {
    for (final kind in ImportKind.values) kind: <String, SyncValues>{},
  };

  bool isHere(ImportKind kind, String id) => switch (kind) {
    ImportKind.profiles =>
      profiles.containsKey(id) && !(fresh && id == defaultProfileId),
    ImportKind.machines => machines.containsKey(id),
    ImportKind.databases || ImportKind.queries => databases.containsKey(id),
    _ => false,
  };

  /// The fields under a profile that is there: theirs, brought along when
  /// need be, else one of this Mac's.
  SyncValues inProfile(SyncValues fields) {
    final id = fields['profileId'] as String? ?? defaultProfileId;
    if (profiles.containsKey(id)) return fields;
    final theirs = from.items[ImportKind.profiles]![id];
    if (theirs != null) {
      add[ImportKind.profiles]![id] = theirs;
      return fields;
    }
    final other = profiles.keys.first;
    return {...fields, 'profileId': other == defaultProfileId ? null : other};
  }

  // Those found to hang from a machine that is nowhere, so that no chain is
  // walked twice.
  final nowhere = <String>{};

  /// Whether machine [id] is, or will be, here, with every jump host of it.
  bool machine(String id, Set<String> seen) {
    result.steps++;
    if (isHere(ImportKind.machines, id)) return true;
    if (add[ImportKind.machines]!.containsKey(id)) return true;
    if (nowhere.contains(id)) return false;
    final fields = from.items[ImportKind.machines]![id];
    if (fields == null) return false;
    if (!seen.add(id)) return true;
    final jump = fields['jumpHostId'] as String? ?? '';
    if (jump.isNotEmpty && !machine(jump, seen)) {
      nowhere.add(id);
      return false;
    }
    add[ImportKind.machines]![id] = inProfile(fields);
    return true;
  }

  bool database(String id) {
    if (isHere(ImportKind.databases, id)) return true;
    if (add[ImportKind.databases]!.containsKey(id)) return true;
    final fields = from.items[ImportKind.databases]![id];
    if (fields == null) return false;
    final host = fields['hostId'] as String;
    if (host.isNotEmpty && !machine(host, {})) return false;
    add[ImportKind.databases]![id] = inProfile(fields);
    return true;
  }

  bool query(String id) {
    // `s:` or `m:`, then the place and the query's own id; MongoDB's place
    // starts with the connection.
    final place = (jsonDecode(id.substring(2)) as List).first as String;
    if (!database('c:${place.split('\u0001').first}')) return false;
    add[ImportKind.queries]![id] = from.items[ImportKind.queries]![id]!;
    return true;
  }

  for (final kind in ImportKind.values.where(picked.contains)) {
    result.leftOut += from.invalid[kind]!;
    for (final MapEntry(key: id, value: fields) in from.items[kind]!.entries) {
      if (isHere(kind, id)) {
        result.alreadyHere++;
        continue;
      }
      final ok = switch (kind) {
        ImportKind.machines => machine(id, {}),
        ImportKind.databases => database(id),
        ImportKind.queries => query(id),
        _ => true,
      };
      if (!ok) result.leftOut++;
      if (kind
          case ImportKind.profiles ||
              ImportKind.appearance ||
              ImportKind.shortcuts) {
        add[kind]![id] = fields;
      }
    }
  }

  final places = placesIn(here);
  final writes = <Future<void>>[];
  final into = _Guarded(here, {
    for (final key in add[ImportKind.databases]!.keys)
      key.substring(2): ?from.guards[key.substring(2)],
  });
  void write(SyncKind kind, Map<String, SyncValues> alive) {
    final written = writeLocal(kind, into, alive, const {});
    result.keys.addAll(written.keys);
    writes.add(written.done);
  }

  try {
    try {
      write(SyncKind.profiles, add[ImportKind.profiles]!);
      write(SyncKind.machines, add[ImportKind.machines]!);
      write(SyncKind.databases, {
        ...add[ImportKind.databases]!,
        ...add[ImportKind.queries]!,
      });
      for (final (kind, of) in const [
        (SyncKind.appearance, ImportKind.appearance),
        (SyncKind.shortcuts, ImportKind.shortcuts),
      ]) {
        final before = readLocal(kind, here);
        // Only what differs counts, so a second import changes nothing.
        add[of]!.removeWhere(
          (key, value) => jsonEncode(before[key]) == jsonEncode(value),
        );
        write(kind, add[of]!);
      }
    } finally {
      // A machine sync once removed may have left its password here: the gate
      // asks before that goes anywhere else.
      if (noteMoves(here, places) case final noted?) writes.add(noted);
    }
    await Future.wait(writes);
  } catch (_) {
    for (final write in writes) {
      write.ignore();
    }
    throw const JeanshWriteFailure();
  }

  for (final kind in ImportKind.values) {
    result.added[kind] = add[kind]!.length;
    if (!picked.contains(kind)) result.brought[kind] = add[kind]!.length;
  }
  result.askMachines = add[ImportKind.machines]!.values
      .where((m) => m['authMethod'] != SshAuthMethod.tailscale.name)
      .length;
  result.askDatabases = add[ImportKind.databases]!.values
      .where(_signsIn)
      .length;
  final deleted = _deletedMachines(here);
  result.back = add[ImportKind.machines]!.keys.where(deleted.contains).length;
  return result;
}
