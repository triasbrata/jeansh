import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/sync/sync_keys.dart';

/// Keys named by a variable the scan cannot follow to its text, with what
/// every key they can hold starts with.
const _indirect = {
  // The saved tabs of a window: `SessionManager.savedKey`.
  'savedKey': 'sshbox.tabs.v1',
  // A getter that builds `sshbox.agent.scroll.…`.
  '_scrollKey': 'sshbox.agent.scroll.',
};

/// What a stored key starts with.
final _namespace = RegExp(r'^(sshbox|editor|gitDiff)\.');

void main() {
  final sources = {
    for (final file in Directory('lib').listSync(recursive: true))
      if (file is File &&
          file.path.endsWith('.dart') &&
          !file.path.endsWith('sync_keys.dart'))
        file.path: file.readAsStringSync(),
  };

  test('every key named in the app is in the table', () {
    final missing = <String>{};
    var found = 0;
    for (final MapEntry(key: path, value: source) in sources.entries) {
      for (final match in RegExp(
        '[\'"]((?:sshbox|editor|gitDiff)\\.[^\'"]*)',
      ).allMatches(source)) {
        // Up to an interpolation: the rest differs by host, window and so on.
        final key = match[1]!.split(r'$').first;
        if (key == 'sshbox.') continue;
        found++;
        if (!syncKeyListed(key)) missing.add('$key ($path)');
      }
    }
    expect(found, greaterThan(80));
    expect(missing, isEmpty, reason: 'add each to lib/src/sync/sync_keys.dart');
  });

  test('every write to the preferences uses a key of a known namespace', () {
    // So that a key of a new shape cannot slip past the scan above.
    final write = RegExp(
      r'(?:prefs|getInstance\(\)\)|\bp)\s*'
      r'\.set(?:String|Bool|Int|Double|StringList)\(\s*([^,]+),',
    );
    String? declared(String name, String source) =>
        RegExp('\\b$name\\b(?:\\([^)]*\\))?\\s*(?:=>|=)\\s*[\'"]([^\'"]*)')
            .firstMatch(source)?[1];

    final unknown = <String>{};
    var found = 0;
    for (final MapEntry(key: path, value: source) in sources.entries) {
      // The sync's own writer takes whatever key it is handed.
      if (path.endsWith('sync_local.dart')) continue;
      for (final match in write.allMatches(source)) {
        found++;
        var key = match[1]!.trim();
        final literal = RegExp('^[\'"](.*)').firstMatch(key)?[1];
        if (literal != null && !literal.startsWith(r'$')) {
          key = literal;
        } else {
          // `_key`, `Class.key`, `key(id)` or `'$_prefix$id'`.
          final name = (literal ?? key)
              .replaceFirst(r'$', '')
              .split(RegExp(r'[($]'))
              .first
              .split('.')
              .last;
          key =
              _indirect[name] ??
              declared(name, source) ??
              sources.values
                  .map((other) => declared(name, other))
                  .nonNulls
                  .firstOrNull ??
              name;
        }
        final head = key.split(r'$').first;
        if (!_namespace.hasMatch(head) || !syncKeyListed(head)) {
          unknown.add('${match[1]!.trim()} -> $head ($path)');
        }
      }
    }
    expect(found, greaterThan(60));
    expect(unknown, isEmpty);
  });

  test('a key in neither a kind nor never synced is not listed', () {
    expect(syncKeyListed('sshbox.something.new'), isFalse);
    expect(syncKeyListed('sshbox.password.42'), isTrue);
    expect(syncKeys['sshbox.password.*'], isNull);
  });

  test('a sign-in to a tracker is never synced', () {
    expect(syncKeyListed('sshbox.tickets.github'), isTrue);
    expect(syncKeys.containsKey('sshbox.tickets.*'), isTrue);
    expect(syncKeys['sshbox.tickets.*'], isNull);
  });
}
