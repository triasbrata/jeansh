/// Settings kept the same on every device that shares a folder, one file a
/// device: see docs/settings-sync.md.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../telemetry/app_log.dart';
import 'icloud_folder.dart';
import 'moved_gate.dart';
import 'sync_doc.dart';
import 'sync_keys.dart';
import 'sync_local.dart';

export 'icloud_folder.dart' show SyncFolder;
export 'sync_keys.dart' show SyncKind;

/// A device that has a file in the folder. [at] is when it last wrote it, by
/// its own clock.
typedef SyncDevice = ({String id, String name, DateTime? at, bool self});

/// How long a deletion stays marked in the folder.
const _keepGone = Duration(days: 90);
const _maxFile = 4 * 1024 * 1024;
const _maxFiles = 64;

/// What removals need in place: hosts and databases go before the profiles
/// that held them.
const _inOrder = [
  SyncKind.machines,
  SyncKind.databases,
  SyncKind.profiles,
  SyncKind.appearance,
  SyncKind.shortcuts,
];

/// Settings sync. Off until turned on. Each device writes only its own file,
/// reads them all, and merges them item by item, the newest change winning.
///
/// What it logs never holds a value, a name or a path.
class SettingsSync extends ChangeNotifier {
  SettingsSync({
    SyncFolder Function()? folder,
    Future<SyncPrefs> Function()? prefs,
    Future<Directory> Function()? backups,
    DateTime Function()? now,
    this._name,
    this.tick = const Duration(seconds: 2),
  }) : _folder = folder ?? iCloudFolder,
       _openPrefs =
           prefs ??
           (() async => SharedSyncPrefs(await SharedPreferences.getInstance())),
       _backups =
           backups ??
           (() async => Directory(
             '${(await getApplicationSupportDirectory()).path}/settings_backups',
           )),
       _now = now ?? DateTime.now;

  static const onKey = 'sshbox.sync.on';
  static const offKindsKey = 'sshbox.sync.off';
  static const deviceKey = 'sshbox.sync.device';
  static const stateKey = 'sshbox.sync.state';

  /// The files' format. A folder holding a newer one is only read.
  static const format = 1;

  final SyncFolder Function() _folder;
  final Future<SyncPrefs> Function() _openPrefs;
  final Future<Directory> Function() _backups;
  final DateTime Function() _now;
  final String? _name;

  /// Changes are sent once nothing has changed for this long.
  final Duration tick;

  /// Told which stored keys arriving changes wrote, to read them again.
  Future<void> Function(Set<String> keys)? onApplied;

  SyncPrefs? _prefs;
  Timer? _timer;
  Timer? _soon;
  StreamSubscription<FileSystemEvent>? _watching;
  Future<void>? _running;
  var _again = false;
  var _disposed = false;

  /// The settings as of the last tick, and as of the last pass that sent them.
  String _seen = '';
  String? _sent;

  /// The last pass left something undone: it is tried again now and then.
  var _retry = false;
  var _ticks = 0;

  /// Why sync cannot be used on this device, or null when it can.
  String? get unavailable => _folder().why;
  bool get available => unavailable == null;

  bool get on => _prefs?.get(onKey) == true;

  /// The kinds turned on; all of them until one is turned off.
  Set<SyncKind> get kinds {
    final off = _prefs?.get(offKindsKey);
    return {
      for (final kind in SyncKind.values)
        if (off is! List || !off.contains(kind.name)) kind,
    };
  }

  DateTime? lastSync;
  String? lastError;
  List<SyncDevice> devices = const [];

  Future<SyncPrefs> _load() async => _prefs ??= await _openPrefs();

  /// Picks up where it was left: nothing at all while off.
  Future<void> start() async {
    await _load();
    if (!on) return;
    _tick();
    await syncNow();
  }

  /// Turning it on merges with what the folder holds; turning it off leaves
  /// this device as it is, and the folder too.
  Future<void> setOn(bool value) async {
    final prefs = await _load();
    if (value == on) return;
    if (value) {
      if (unavailable case final why?) {
        lastError = why;
        notifyListeners();
        return;
      }
      await prefs.set(onKey, true);
      _tick();
      notifyListeners();
      await syncNow();
    } else {
      await prefs.set(onKey, false);
      _stop();
      await _leave(SyncKind.values);
      lastError = null;
      notifyListeners();
    }
  }

  /// A kind turned off stops here, and nothing changes on other devices.
  Future<void> setKind(SyncKind kind, bool value) async {
    final prefs = await _load();
    final off = [
      for (final k in SyncKind.values)
        if (k == kind ? !value : !kinds.contains(k)) k.name,
    ];
    await prefs.set(offKindsKey, off);
    if (!value) await _leave([kind]);
    notifyListeners();
    await syncNow();
  }

  /// Forgets that [kinds] were ever synced, so that syncing them again adds
  /// and merges, and takes nothing missing here for deleted.
  Future<void> _leave(List<SyncKind> kinds) async {
    final state = _state();
    (state['joined'] as List).removeWhere(
      (name) => kinds.any((k) => k.name == name),
    );
    await _prefs!.set(stateKey, jsonEncode(state));
  }

  Map<String, dynamic> _state() {
    try {
      final state =
          jsonDecode(_prefs!.get(stateKey) as String) as Map<String, dynamic>;
      if (state['joined'] is List && state['items'] is Map) return state;
    } catch (_) {
      // None yet, or unreadable: joined again, which deletes nothing.
    }
    return {'joined': <dynamic>[], 'items': <String, dynamic>{}};
  }

  /// Reads the folder and writes to it, now. Calls made while one is running
  /// share one more after it.
  Future<void> syncNow() {
    if (_running case final running?) {
      _again = true;
      return running;
    }
    return _running = () async {
      do {
        _again = false;
        await _pass();
      } while (_again && !_disposed);
    }().whenComplete(() => _running = null);
  }

  /// Whether the folder already holds a readable settings file from another
  /// device, without turning sync on or writing anything.
  Future<bool> hasRemoteSettings() async {
    final folder = _folder().folder;
    if (folder == null || !await folder.exists()) return false;
    try {
      final prefs = await _load();
      final self = prefs.get(deviceKey) as String?;
      final (:files, unread: _) = await _read(folder);
      return files.entries.any(
        (e) =>
            e.key != self &&
            e.value['items'] is Map &&
            (e.value['items'] as Map).isNotEmpty,
      );
    } on FileSystemException {
      return false;
    }
  }

  /// Takes another device's file out of the folder. Its changes stay; it comes
  /// back if that device syncs again.
  Future<void> forgetDevice(String id) async {
    final folder = _folder().folder;
    if (folder == null || !devices.any((d) => d.id == id && !d.self)) return;
    try {
      final file = File('${folder.path}/$id.json');
      if (await file.exists()) await file.delete();
      devices = [
        for (final d in devices)
          if (d.id != id) d,
      ];
    } on FileSystemException catch (error) {
      lastError = 'That device could not be forgotten.';
      appLog.add('sync forget failed ${error.runtimeType}');
    }
    notifyListeners();
  }

  Future<void> _pass() async {
    final prefs = await _load();
    if (!on || _disposed) return;
    final (:folder, :why) = _folder();
    if (folder == null) {
      lastError = why;
      _sent = _fingerprint();
      _retry = true;
      notifyListeners();
      return;
    }
    try {
      await _private(folder);
      final (:files, :unread) = await _read(folder);
      final backups = await _backups();
      if (!on || _disposed) return;

      // From here to the writes nothing is awaited, so no edit in the app
      // falls between reading the settings and writing them.
      final state = _state();
      final joined = {...(state['joined'] as List).whereType<String>()};
      final enabled = kinds;
      var broken = false;
      final here = <SyncKind, Map<String, SyncValues?>>{};
      for (final kind in _inOrder) {
        if (!enabled.contains(kind)) continue;
        try {
          here[kind] = readLocal(kind, prefs);
        } catch (_) {
          broken = true;
        }
      }
      // Not for a kind that could not be read: it would be copied again every
      // pass, and the copy from before the merge pushed out.
      if (here.keys.any((k) => !joined.contains(k.name))) {
        _backUp(prefs, backups);
      }

      var device = prefs.get(deviceKey) as String?;
      final own = files[device];
      final writes = <Future<void>>[];
      // Another writer of this file is a copy of this device, made with its
      // settings: from here on they are two. `writing` is a write that may or
      // may not have got there.
      if (device == null ||
          own != null &&
              own['format'] == format &&
              (state['wrote'] ?? state['writing']) != null &&
              own['wrote'] != state['wrote'] &&
              own['wrote'] != state['writing']) {
        device = _random();
        writes.add(prefs.set(deviceKey, device));
      }

      final clock = SyncClock(device, _now);
      if (state['clock'] case [final int ms, final int count]) {
        clock
          ..ms = ms
          ..count = count;
      }
      final items = {
        for (final e in (state['items'] as Map).entries)
          '${e.key}': SyncItem.fromJson(e.value),
      };
      final remote = _parse(files.values);
      final changed = <String>{};
      // Where everything connects before the writes, to note what moves.
      final places = placesIn(prefs);

      try {
        for (final MapEntry(key: kind, value: local) in here.entries) {
          final join = !joined.contains(kind.name);
          final prefix = '${kind.name}/';
          final theirs = {
            for (final e in remote.entries)
              if (e.key.startsWith(prefix)) e.key: e.value,
          };
          void observe() {
            for (final item in theirs.values) {
              item.stamps.forEach(clock.observe);
            }
          }

          // What this device holds wins when it first joins. After that a
          // change made here is newer only than what this device had seen.
          if (join) observe();
          _changes(kind, local, items, clock, join: join);
          observe();
          for (final e in theirs.entries) {
            (items[e.key] ??= SyncItem()).merge(e.value);
          }
          // Joining drops nothing here, not even what was deleted elsewhere.
          if (join) {
            for (final MapEntry(key: id, value: values) in local.entries) {
              final item = items['$prefix$id'];
              if (values != null &&
                  item != null &&
                  !item.alive &&
                  !untouched(kind, id, values)) {
                _stamp(item, values, clock.next());
              }
            }
          }

          final alive = <String, SyncValues>{};
          final dead = <String>{};
          for (final e in items.entries) {
            if (!e.key.startsWith(prefix)) continue;
            final id = e.key.substring(prefix.length);
            if (local.containsKey(id) && local[id] == null) continue;
            if (e.value.alive) {
              alive[id] = e.value.values;
            } else {
              dead.add(id);
            }
          }
          // A write that fails ends the pass with nothing kept: the next one
          // starts over.
          final written = writeLocal(kind, prefs, alive, dead);
          changed.addAll(written.keys);
          writes.add(written.done);
          // A deletion that was carried out is its mark alone. What is still
          // here keeps its fields, to tell a later change from what was left.
          if (dead.isNotEmpty) {
            final left = readLocal(kind, prefs);
            for (final id in dead) {
              if (!left.containsKey(id)) items['$prefix$id']!.fields.clear();
            }
          }
          joined.add(kind.name);
        }
      } finally {
        // In the same breath as the writes, and after a failed one too: no
        // connect sees a new place without its note.
        if (noteMoves(prefs, places) case final noted?) writes.add(noted);
      }

      final newer = files.values.any((f) => (f['format'] as int) > format);
      final expired = _now().subtract(_keepGone).millisecondsSinceEpoch;
      final publish = {
        for (final e in items.entries)
          if (enabled.any((k) => e.key.startsWith('${k.name}/')) &&
              (e.value.alive || (e.value.gone?.ms ?? 0) > expired))
            e.key: e.value.toJson(),
      };
      final write =
          !newer &&
          (files[device] == null ||
              canonical(files[device]!['items']) != canonical(publish));
      final token = write ? _random() : null;
      writes.add(
        prefs.set(
          stateKey,
          jsonEncode({
            'clock': [clock.ms, clock.count],
            'joined': joined.toList(),
            'wrote': files[device]?['wrote'] ?? state['wrote'],
            'writing': token,
            'items': {
              for (final e in items.entries) e.key: e.value.toJson(whole: true),
            },
          }),
        ),
      );
      _sent = _fingerprint();
      await Future.wait(writes);

      final name = _name ?? Platform.localHostname;
      final at = _now().millisecondsSinceEpoch;
      if (write) {
        await _write(folder, device, {
          'format': format,
          'device': device,
          'name': name,
          'at': at,
          'wrote': token,
          'items': publish,
        });
      }

      _retry = unread > 0;
      lastSync = _now();
      lastError = newer
          ? 'A newer Wren writes this folder. This one only reads it: update '
                'it to send its changes.'
          : broken
          ? 'Some settings here could not be read, and were left out.'
          : unread > 0
          ? 'A file in the folder could not be read yet. Trying again.'
          : null;
      devices = [
        (
          id: device,
          name: name,
          at: write || files[device] == null
              ? DateTime.fromMillisecondsSinceEpoch(at)
              : _date(files[device]!['at']),
          self: true,
        ),
        for (final e in files.entries)
          if (e.key != device)
            (
              id: e.key,
              name: switch (e.value['name']) {
                final String n when n.length <= 100 => n,
                _ => 'A device',
              },
              at: _date(e.value['at']),
              self: false,
            ),
      ];
      if (write || changed.isNotEmpty) {
        appLog.add(
          'sync ${write ? 'wrote' : 'read'}, ${changed.length} keys changed, '
          '$unread unread',
        );
      }
      if (on && !_disposed) _watch(folder);
      if (changed.isNotEmpty) await onApplied?.call(changed);
    } catch (error) {
      lastError = 'Sync failed. It is tried again.';
      _sent = _fingerprint();
      _retry = true;
      appLog.add('sync failed ${error.runtimeType}');
    }
    if (!_disposed) notifyListeners();
  }

  /// Turns what changed here since the last pass into stamped changes.
  void _changes(
    SyncKind kind,
    Map<String, SyncValues?> local,
    Map<String, SyncItem> items,
    SyncClock clock, {
    required bool join,
  }) {
    final prefix = '${kind.name}/';
    for (final MapEntry(key: id, value: values) in local.entries) {
      if (values == null) continue;
      var item = items['$prefix$id'];
      if (item == null) {
        final at = join && untouched(kind, id, values)
            ? Stamp.zero
            : clock.next();
        _stamp(items['$prefix$id'] = SyncItem(), values, at);
        continue;
      }
      final changed = {
        for (final e in values.entries)
          if (item.fields[e.key] == null ||
              canonical(item.fields[e.key]!.value) != canonical(e.value))
            e.key: e.value,
      };
      // Deleted elsewhere and left here, a profile still in use say: it goes
      // back only once it is changed, and whole.
      if (changed.isNotEmpty) {
        _stamp(item, item.alive ? changed : values, clock.next());
      }
    }
    final missing = [
      for (final e in items.entries)
        if (e.key.startsWith(prefix) &&
            e.value.alive &&
            !local.containsKey(e.key.substring(prefix.length)))
          e.key,
    ];
    for (final key in missing) {
      // Joining, what is missing here is not deleted: it comes back.
      join ? items.remove(key) : items[key]!.gone = clock.next();
    }
  }

  static void _stamp(SyncItem item, SyncValues values, Stamp at) {
    for (final e in values.entries) {
      item.fields[e.key] = (at: at, value: e.value);
    }
  }

  /// The items of every file, merged, each past [checkItem].
  Map<String, SyncItem> _parse(Iterable<Map<String, dynamic>> files) {
    final out = <String, SyncItem>{};
    for (final file in files) {
      final items = file['items'];
      if (items is! Map) continue;
      for (final e in items.entries) {
        final key = '${e.key}';
        final slash = key.indexOf('/');
        if (slash < 0) continue;
        final kind = SyncKind.values.asNameMap()[key.substring(0, slash)];
        if (kind == null) continue;
        try {
          final item = SyncItem.fromJson(e.value);
          final checked = checkItem(
            kind,
            key.substring(slash + 1),
            item.values,
          );
          item.fields.removeWhere(
            (name, _) => checked == null || !checked.containsKey(name),
          );
          for (final name in item.fields.keys.toList()) {
            item.fields[name] = (
              at: item.fields[name]!.at,
              value: checked![name],
            );
          }
          if (item.fields.isEmpty && item.gone == null) continue;
          (out[key] ??= SyncItem()).merge(item);
        } catch (_) {
          // One item nobody can read costs only itself.
        }
      }
    }
    return out;
  }

  /// Every readable file, by its name without `.json`, and how many were not:
  /// not downloaded yet, half written or not ours. Nothing is removed.
  Future<({Map<String, Map<String, dynamic>> files, int unread})> _read(
    Directory folder,
  ) async {
    final files = <String, Map<String, dynamic>>{};
    var unread = 0;
    await for (final entry in folder.list(followLinks: false)) {
      final name = entry.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
      // iCloud's stand-in for a file it has not downloaded.
      if (name.endsWith('.json.icloud')) unread++;
      if (entry is! File ||
          name.startsWith('.') ||
          !name.endsWith('.json') ||
          files.length >= _maxFiles) {
        continue;
      }
      try {
        if (await entry.length() > _maxFile) throw const FormatException();
        final json = jsonDecode(await entry.readAsString());
        if (json is Map<String, dynamic> && json['format'] is int) {
          files[name.substring(0, name.length - 5)] = json;
        } else {
          unread++;
        }
      } catch (_) {
        unread++;
      }
    }
    return (files: files, unread: unread);
  }

  /// Whole or not at all: written beside, then renamed over.
  Future<void> _write(
    Directory folder,
    String device,
    Map<String, Object?> json,
  ) async {
    final beside = File('${folder.path}/.$device.tmp');
    if (await beside.exists()) await beside.delete();
    await beside.create(exclusive: true);
    await _chmod('600', beside.path);
    await beside.writeAsString(jsonEncode(json), flush: true);
    await beside.rename('${folder.path}/$device.json');
  }

  /// The folder, the user's alone.
  Future<void> _private(Directory folder) async {
    await folder.create(recursive: true);
    // Only when it is not: a change of mode is a change the watch reports.
    if ((await folder.stat()).mode & 0x3f != 0) {
      await _chmod('700', folder.path);
    }
  }

  static Future<void> _chmod(String mode, String path) async {
    if (!Platform.isWindows) await Process.run('chmod', [mode, path]);
  }

  /// The settings as they are, before a first merge: the newest three kept.
  /// Throws when it cannot be written, and then nothing is merged.
  void _backUp(SyncPrefs prefs, Directory folder) {
    folder.createSync(recursive: true);
    final file = File(
      '${folder.path}/settings-${_now().millisecondsSinceEpoch}.json',
    )..createSync();
    if (!Platform.isWindows) Process.runSync('chmod', ['600', file.path]);
    file.writeAsStringSync(
      jsonEncode({
        for (final e in syncKeys.entries)
          if (e.value != null) e.key: ?prefs.get(e.key),
      }),
      flush: true,
    );
    final kept = [
      for (final f in folder.listSync())
        if (f is File && f.path.endsWith('.json')) f,
    ]..sort((a, b) => b.path.compareTo(a.path));
    for (final old in kept.skip(3)) {
      old.deleteSync();
    }
  }

  /// The synced settings as they are stored, to see that one changed.
  String _fingerprint() {
    final on = kinds;
    return jsonEncode([
      for (final e in syncKeys.entries)
        if (on.contains(e.value)) _prefs!.get(e.key),
    ]);
  }

  /// Looks for changes every [tick] rather than being told by each store: a
  /// setting can be written from anywhere, and one missed would not be sent.
  void _tick() {
    _timer ??= Timer.periodic(tick, (_) {
      final now = _fingerprint();
      final still = now == _seen;
      _seen = now;
      _ticks++;
      if (still && now != _sent || _retry && _ticks % 15 == 0) {
        unawaited(syncNow());
      }
    });
  }

  void _watch(Directory folder) {
    if (_watching != null) return;
    try {
      _watching = folder.watch().listen(
        (_) {
          _soon?.cancel();
          _soon = Timer(tick ~/ 2, () => unawaited(syncNow()));
        },
        onError: (Object _) {},
        onDone: () => _watching = null,
      );
    } on FileSystemException {
      // No watching here: the start and the window's focus still read.
    }
  }

  void _stop() {
    _timer?.cancel();
    _soon?.cancel();
    unawaited(_watching?.cancel());
    _timer = _soon = null;
    _watching = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _stop();
    super.dispose();
  }

  static DateTime? _date(Object? ms) =>
      ms is int && ms >= 0 && ms < 253402300800000
      ? DateTime.fromMillisecondsSinceEpoch(ms)
      : null;

  static String _random() {
    final random = Random.secure();
    return [for (var i = 0; i < 16; i++) random.nextInt(16).toRadixString(16)]
        .join();
  }
}

/// The app's one.
final settingsSync = SettingsSync();
