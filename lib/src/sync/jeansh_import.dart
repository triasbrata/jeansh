/// Import from Jeansh (#1246): Jeansh 1.x's preferences, from this Mac or from
/// a copy of its `.plist`, added to what is here. Jeansh is only read, and only
/// the keys settings sync knows are taken, checked as sync checks them.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart' show FilePicker, FileType;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:xml/xml.dart';

import '../db/db_session.dart' show DbKind;
import '../models/host_profile.dart';
import '../models/profile.dart';
import 'moved_gate.dart' show noteMoves, placesIn;
import 'sync_keys.dart';
import 'sync_local.dart';

/// Jeansh's bundle id, and so its preferences domain on a Mac.
const jeanshDomain = 'dev.triasbrata.sshbox';

/// The most a settings file, or what it converts to, may hold.
const jeanshFileLimit = 8 * 1024 * 1024;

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
  @override
  Future<Uint8List?> domain() async {
    try {
      if (await bundleId() == jeanshDomain) return null;
      // Reads through the preferences daemon, so a running Jeansh is current.
      return await run('/usr/bin/defaults', ['export', jeanshDomain, '-']);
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
  JeanshSettings._(this.items, this.invalid, this.filesElsewhere);

  final Map<ImportKind, Map<String, SyncValues>> items;
  final Map<ImportKind, int> invalid;

  /// Databases in a file that are files on the Mac it came from: they stay
  /// there. None from Jeansh on this Mac, where their paths hold.
  final int filesElsewhere;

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
    if (values.isEmpty) {
      throw const JeanshRefusal('There are no Jeansh settings in that file.');
    }
    final items = {
      for (final kind in ImportKind.values) kind: <String, SyncValues>{},
    };
    final invalid = {for (final kind in ImportKind.values) kind: 0};
    var filesElsewhere = 0;
    try {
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
    final settings = JeanshSettings._(items, invalid, filesElsewhere);
    if (settings.isEmpty) {
      if (filesElsewhere > 0) {
        throw const JeanshRefusal(
          'Its databases are files on the other Mac, so they stay there.',
        );
      }
      throw const JeanshRefusal('Nothing in that file can be imported.');
    }
    return settings;
  }

  static Future<JeanshSettings> fromFile(String path) async {
    final Uint8List bytes;
    try {
      final file = File(path);
      // Both at once: a dialog's own frames are all this holds up.
      if (file.lengthSync() > jeanshFileLimit) throw _tooLarge;
      bytes = file.readAsBytesSync();
    } on FileSystemException {
      throw _unreadable;
    }
    return fromBytes(bytes);
  }

  /// Jeansh's on this Mac, or null where it is not there to offer.
  static Future<JeanshSettings?> onThisMac() async {
    try {
      final bytes = await jeanshSource.domain();
      return bytes == null ? null : await fromBytes(bytes, thisMac: true);
    } on JeanshRefusal {
      return null;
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

/// The values of the `flutter.` keys of an XML plist that sync has a kind for,
/// as the app stores them. Every other key, a secret-looking one too, is never
/// taken.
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
      if (syncKeys[key] == null) continue;
      final value = _value(entries[i + 1]);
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

  /// Whether machine [id] is, or will be, here, with every jump host of it.
  bool machine(String id, Set<String> seen) {
    if (isHere(ImportKind.machines, id)) return true;
    if (add[ImportKind.machines]!.containsKey(id)) return true;
    final fields = from.items[ImportKind.machines]![id];
    if (fields == null) return false;
    if (!seen.add(id)) return true;
    final jump = fields['jumpHostId'] as String? ?? '';
    if (jump.isNotEmpty && !machine(jump, seen)) return false;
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
  void write(SyncKind kind, Map<String, SyncValues> alive) {
    final written = writeLocal(kind, here, alive, const {});
    result.keys.addAll(written.keys);
    writes.add(written.done);
  }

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
  // A machine sync once removed may have left its password here: the gate
  // asks before that goes anywhere else.
  if (noteMoves(here, places) case final noted?) writes.add(noted);
  await Future.wait(writes);

  for (final kind in ImportKind.values) {
    result.added[kind] = add[kind]!.length;
    if (!picked.contains(kind)) result.brought[kind] = add[kind]!.length;
  }
  result.askMachines = add[ImportKind.machines]!.values
      .where((m) => m['authMethod'] != SshAuthMethod.tailscale.name)
      .length;
  result.askDatabases = add[ImportKind.databases]!.values
      .where((db) => db['kind'] != DbKind.sqlite.name)
      .length;
  return result;
}
