// Import from Jeansh (#1246), on made-up plists in a temporary folder.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/sync/jeansh_import.dart';
import 'package:sshbox/src/sync/moved_gate.dart' show movedKey, placeOfHost;
import 'package:sshbox/src/sync/sync_keys.dart';
import 'package:sshbox/src/sync/sync_local.dart' show readLocal;

import 'support/jeansh_plist.dart';

const _hosts = 'sshbox.hosts.v1';
const _databases = 'sshbox.databases.v1';
const _profiles = 'sshbox.profiles.v1';
const _all = {...ImportKind.values};

Future<JeanshSettings> _read(Map<String, Object> values) =>
    JeanshSettings.fromBytes(plistBytes(values));

Future<ImportResult> _import(
  MemoryPrefs here, {
  Map<String, Object>? from,
  Set<ImportKind> picked = _all,
}) async => importJeansh(await _read(from ?? jeanshValues()), picked, here);

List<dynamic> _profileList(MemoryPrefs prefs) =>
    (jsonDecode(prefs.values[_profiles] as String) as Map)['profiles'] as List;

Map<String, dynamic> _host(MemoryPrefs prefs, String id) =>
    (jsonDecode(prefs.values[_hosts] as String) as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((h) => h['id'] == id);

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('jeansh'));
  tearDown(() => temp.deleteSync(recursive: true));

  String file(List<int> bytes) =>
      (File('${temp.path}/settings.plist')..writeAsBytesSync(bytes)).path;

  Future<String> refusal(Future<Object?> run) async {
    try {
      await run;
    } on JeanshRefusal catch (e) {
      return e.message;
    }
    return 'nothing was refused';
  }

  test('each kind has its count and comes over', () async {
    final from = await _read(jeanshValues());
    expect(
      {for (final kind in ImportKind.values) kind: from.count(kind)},
      {
        ImportKind.profiles: 2,
        ImportKind.machines: 3,
        ImportKind.databases: 2,
        ImportKind.queries: 2,
        ImportKind.appearance: 3,
        ImportKind.shortcuts: 2,
      },
    );

    final here = MemoryPrefs();
    final result = await importJeansh(from, _all, here);

    expect(here.ids(_hosts), ['gate', 'inner', 'plain']);
    expect(here.ids(_databases), ['shop', 'cache']);
    expect(_profileList(here).map((p) => p['name']), ['Mine', 'Work']);
    expect(here.values['sshbox.db.favorites'], contains('select 1'));
    expect(here.values['sshbox.db.mongo.queries'], contains('new ones'));
    expect(here.values['sshbox.theme.mode'], 'dark');
    expect(here.values['sshbox.terminal.fontSize'], 15.0);
    expect(here.values['sshbox.tabs.position'], 'vertical');
    expect(here.values['sshbox.chat.enterSends'], true);
    expect(result.added, {for (final k in ImportKind.values) k: from.count(k)});
    expect(result.brought.values.every((n) => n == 0), isTrue);
    // gate signs in through Tailscale: nothing to enter there.
    expect((result.askMachines, result.askDatabases), (2, 2));
    // What would open a port or write on the host does not come.
    expect(_host(here, 'inner')['forwardPorts'], false);
    expect(_host(here, 'inner')['installOpenCommand'], false);
    expect(_host(here, 'inner')['recordPanes'], false);
    expect(_host(here, 'inner')['jumpHostId'], 'gate');
  });

  test('a second import changes nothing', () async {
    final here = MemoryPrefs();
    await _import(here);
    final once = {...here.values};

    final again = await _import(here);

    expect(here.values, once);
    expect(again.keys, isEmpty);
    expect(again.added.values.every((n) => n == 0), isTrue);
    expect(again.alreadyHere, 9);
  });

  test('what is here already is kept as it is', () async {
    final here = MemoryPrefs({
      _hosts: jsonEncode([machine('plain', host: 'mine.example')]),
      _profiles: jsonEncode({
        'active': 'personal',
        'profiles': [profile('personal', 'Chosen')],
      }),
      'sshbox.theme.mode': 'light',
    });

    final result = await _import(here);

    expect(_host(here, 'plain')['host'], 'mine.example');
    expect(_profileList(here).map((p) => p['name']), ['Chosen', 'Work']);
    expect(result.alreadyHere, 2);
    expect(result.added[ImportKind.machines], 2);
    // One value each, so taken from Jeansh.
    expect(here.values['sshbox.theme.mode'], 'dark');
  });

  test('Personal that nobody changed takes Jeansh\'s', () async {
    final here = MemoryPrefs({
      _profiles: jsonEncode({
        'active': 'personal',
        'profiles': [profile('personal', 'Personal', 'blue')],
      }),
    });

    final result = await _import(here);

    expect(_profileList(here).first['name'], 'Mine');
    expect(result.added[ImportKind.profiles], 2);
  });

  test(
    'a database brings its machine, the jump host and the profile',
    () async {
      final here = MemoryPrefs();

      final result = await _import(here, picked: {ImportKind.databases});

      expect(here.ids(_hosts), ['gate', 'inner', 'plain']);
      expect(_profileList(here).map((p) => p['id']), ['personal', 'p1']);
      expect(_profileList(here).first['name'], 'Personal');
      expect(result.brought[ImportKind.machines], 3);
      expect(result.brought[ImportKind.profiles], 1);
      expect(here.values.containsKey('sshbox.theme.mode'), isFalse);
      expect(here.values.containsKey('sshbox.db.favorites'), isFalse);
    },
  );

  test('a saved query brings its database and machine', () async {
    final here = MemoryPrefs();

    final result = await _import(here, picked: {ImportKind.queries});

    expect(here.ids(_databases), ['shop', 'cache']);
    expect(here.ids(_hosts), ['gate', 'inner', 'plain']);
    expect(result.brought[ImportKind.databases], 2);
  });

  test('nothing points at what is nowhere', () async {
    final here = MemoryPrefs();

    final result = await _import(
      here,
      from: {
        'flutter.$_hosts': jsonEncode([
          machine('lost', jump: 'gone'),
          machine('behind', jump: 'lost'),
          machine('fine', profileId: 'gone'),
        ]),
        'flutter.$_databases': jsonEncode([database('orphan', 'lost')]),
        'flutter.sshbox.db.favorites': jsonEncode({
          'orphan': [
            {'id': 'f1', 'name': 'x', 'sql': 'select 1', 'at': ''},
          ],
        }),
      },
    );

    expect(here.ids(_hosts), ['fine']);
    expect(_host(here, 'fine')['profileId'], isNull);
    expect(here.values.containsKey(_databases), isFalse);
    expect(here.values.containsKey('sshbox.db.favorites'), isFalse);
    expect(result.leftOut, 4);
  });

  test('hostile names and hosts are left out', () async {
    final here = MemoryPrefs();

    final result = await _import(
      here,
      from: {
        'flutter.$_hosts': jsonEncode([
          machine('a', host: 'two words'),
          machine('b', host: 'line\nbreak'),
          machine('c', label: 'x' * 201),
          machine('../d'),
          machine('e'),
        ]),
      },
    );

    expect(here.ids(_hosts), ['e']);
    expect(result.leftOut, 4);
  });

  test('secrets and keys sync does not know are never taken', () async {
    final here = MemoryPrefs();

    final result = await _import(
      here,
      from: {
        ...jeanshValues(),
        'flutter.sshbox.password.plain': 'made-up-secret',
        'flutter.sshbox.db.password.shop': 'made-up-secret',
        'flutter.sshbox.pem.plain': 'made-up-secret',
        'flutter.sshbox.knownhosts.v2': 'made-up-secret',
        'flutter.sshbox.local.tmuxPath': 'made-up-secret',
        'flutter.sshbox.somethingNew': 'made-up-secret',
        'sshbox.hosts.v1.other': 'made-up-secret',
      },
    );

    expect('${here.values}', isNot(contains('made-up-secret')));
    expect(result.keys, everyElement(isNot(contains('password'))));
  });

  test('a file as Jeansh 1.0.178 kept it', () async {
    final here = MemoryPrefs();

    // No profiles, no profile ids, and what 1.x kept that sync does not take.
    await _import(
      here,
      from: {
        'flutter.$_hosts': jsonEncode([
          {
            ...machine('box'),
            'os': {'id': 'ubuntu'},
          },
        ]),
        'flutter.$_databases': jsonEncode([
          {
            ...database('shop', 'box'),
            'safety': {'env': 'production', 'readOnly': true, 'level': 3},
          },
        ]),
        'flutter.sshbox.onboarding.done': true,
        'flutter.sshbox.tabs.v1': '[]',
        'NSWindow Frame main': '0 0 100 100',
      },
    );

    expect(here.ids(_hosts), ['box']);
    expect(here.ids(_databases), ['shop']);
    expect(here.values[_databases], contains('"readOnly":true'));
    expect(here.values.keys, unorderedEquals([_hosts, _databases]));
  });

  test('a password a machine left here waits for the question', () async {
    final old = HostProfile.fromJson(machine('plain', host: 'old.example'));
    final here = MemoryPrefs({
      movedKey: jsonEncode({
        'h:plain': {'old': placeOfHost(old), 'new': null, 'name': 'plain'},
      }),
    });

    await _import(here);

    final note =
        (jsonDecode(here.values[movedKey] as String) as Map)['h:plain'];
    expect((note['new'] as Map)['host'], 'box.example');
  });

  group('a database that is a file', () {
    Map<String, Object> values() => {
      'flutter.$_hosts': jsonEncode([machine('box')]),
      'flutter.$_databases': jsonEncode([
        localFile('notes'),
        {...localFile('bad'), 'name': 'two\nlines'},
        {...database('remote', 'box', kind: 'sqlite'), 'database': '/srv/a.db'},
      ]),
    };

    Future<JeanshSettings> thisMac() async {
      addTearDown(() => jeanshSource = const JeanshSource());
      jeanshSource = FakeJeansh(bytes: plistBytes(values()));
      return (await JeanshSettings.onThisMac())!;
    }

    test('on this Mac comes over, checked like any other', () async {
      final from = await thisMac();
      final here = MemoryPrefs();

      final result = await importJeansh(from, _all, here);

      expect(here.ids(_databases), ['notes', 'remote']);
      expect(here.values[_databases], contains('/Users/sam/notes.db'));
      expect((result.filesElsewhere, result.leftOut), (0, 1));
      expect(result.askDatabases, 0);

      final again = await importJeansh(from, _all, here);
      expect(again.added[ImportKind.databases], 0);
      expect(again.keys, isEmpty);
    });

    test('from a file stays on the other Mac', () async {
      final from = await JeanshSettings.fromFile(file(plistBytes(values())));
      final here = MemoryPrefs();

      final result = await importJeansh(from, _all, here);

      expect(here.ids(_databases), ['remote']);
      expect((result.filesElsewhere, result.leftOut), (1, 1));
      final without = await importJeansh(from, {
        ImportKind.machines,
      }, MemoryPrefs());
      expect(without.filesElsewhere, 0);
    });

    test('and nothing else in the file is refused saying so', () async {
      final path = file(
        plistBytes({
          'flutter.$_databases': jsonEncode([localFile('notes')]),
        }),
      );

      await expectLater(
        JeanshSettings.fromFile(path),
        throwsA(
          isA<JeanshRefusal>().having(
            (r) => r.message,
            'message',
            contains('files on the other Mac'),
          ),
        ),
      );
    });

    test('is never synced', () {
      final here = MemoryPrefs({
        _databases: jsonEncode([localFile('notes')]),
      });

      expect(readLocal(SyncKind.databases, here), {'c:notes': null});
    });
  });

  test('a broken, huge or wrong file is refused whole', () async {
    Future<String> of(List<int> bytes) =>
        refusal(JeanshSettings.fromFile(file(bytes)));

    expect(await of([0, 1, 2, 255]), contains('not a settings file'));
    expect(await of(utf8.encode('<plist><dict><key>')), contains('not a set'));
    expect(await of(utf8.encode('<html/>')), contains('not a settings file'));
    expect(
      await of(plistBytes({'flutter.other.app': 'x'})),
      'There are no Jeansh settings in that file.',
    );
    expect(await of(Uint8List(jeanshFileLimit + 1)), contains('too large'));
    // One damaged list, and the good ones do not come either.
    expect(
      await of(
        plistBytes({...jeanshValues(), 'flutter.$_databases': '[{"id":'}),
      ),
      contains('damaged'),
    );
    expect(
      await refusal(JeanshSettings.fromFile('${temp.path}/not-there.plist')),
      contains('not a settings file'),
    );
  });

  test('a list here that cannot be read stops the import', () async {
    final here = MemoryPrefs({_hosts: '{'});

    expect(await refusal(_import(here)), contains('cannot be read'));
    expect(here.values, {_hosts: '{'});
  });

  group('this Mac', () {
    test('the running app\'s own domain is never offered', () async {
      final ran = <String>[];
      MacJeanshSource of(Future<String> Function() id) => MacJeanshSource(
        bundleId: id,
        run: (exe, args, [input]) async {
          ran.add('$exe ${args.join(' ')}');
          return plistBytes(jeanshValues());
        },
      );

      expect(await of(() async => jeanshDomain).domain(), isNull);
      expect(await of(() async => throw StateError('no')).domain(), isNull);
      expect(ran, isEmpty);
      expect(await of(() async => '$jeanshDomain.rc').domain(), isNotNull);
      expect(ran, ['/usr/bin/defaults export $jeanshDomain -']);
    });

    test('nothing is read until main says which Mac to read', () async {
      expect(jeanshSource.runtimeType, JeanshSource);
      expect(await JeanshSettings.onThisMac(), isNull);
    });

    test('a binary plist is read through plutil', () async {
      addTearDown(() => jeanshSource = const JeanshSource());
      jeanshSource = const MacJeanshSource();
      final path = file(plistBytes(jeanshValues()));
      Process.runSync('/usr/bin/plutil', ['-convert', 'binary1', path]);
      expect(File(path).readAsBytesSync().take(6), utf8.encode('bplist'));

      final from = await JeanshSettings.fromFile(path);

      expect(from.count(ImportKind.machines), 3);
      expect(from.count(ImportKind.queries), 2);
    }, skip: Platform.isMacOS ? false : 'plutil is a Mac\'s');
  });
}
