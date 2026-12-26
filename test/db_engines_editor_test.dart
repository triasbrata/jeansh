import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/ui/db_editor_page.dart';
import 'package:sshbox/src/ui/termul/tui_checkbox.dart';
import 'package:sshbox/src/ui/termul/tui_dropdown.dart';
import 'package:sshbox/src/ui/termul/tui_field.dart';

import 'fake_file_browser.dart';
import 'tui_finders.dart';

import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/session/terminal_session.dart'
    show FileBrowseCapable;

Finder _label(String text) => find.byWidgetPredicate(
  (w) => w is Text && w.data?.toLowerCase() == text.toLowerCase(),
);

Finder _field(String label) => find.descendant(
  of: find.byWidgetPredicate((w) => w is TuiField && w.label == label),
  matching: find.byType(TextFormField),
);

/// Picks [label] in the Host field, which starts empty.
Future<void> _pickHost(WidgetTester tester, [String label = 'box']) async {
  await tester.tap(find.byType(TuiDropdown<String>));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> open(
    WidgetTester tester,
    InMemorySecretStore secrets, {
    DbConnection? existing,
  }) async {
    final host = HostProfile(
      id: 'h',
      label: 'box',
      host: 'box.example',
      username: 'u',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => editDatabase(
              context,
              hosts: [host],
              secrets: secrets,
              existing: existing,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('SQLite asks for a file, not an address, and saves port 0', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, InMemorySecretStore());
    await _pickHost(tester);

    // A server kind has address, port, user and password.
    expect(_label('Address'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    expect(_label('File on the host'), findsNothing);

    // The picker offers the three new engines.
    for (final kind in ['postgres', 'mysql', 'mariadb', 'sqlite']) {
      expect(
        find.byKey(ValueKey('engine-$kind')),
        findsOneWidget,
        reason: kind,
      );
    }
    await tester.tap(find.byKey(const ValueKey('engine-sqlite')));
    await tester.pumpAndSettle();
    expect(_label('File on the host'), findsOneWidget);
    expect(_label('Address'), findsNothing);
    expect(_label('Port'), findsNothing);
    expect(_label('User'), findsNothing);
    // (`password` is also a masked column of the AI part.)
    expect(find.text('Password'), findsNothing);

    // No file named: refused. Then named, it saves with no port.
    await tester.tap(find.text('SAVE'));
    await tester.pumpAndSettle();
    expect(_label('Name the file on the host'), findsOneWidget);
    expect((await loadDatabases()), isEmpty);

    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '~/data/app.sqlite',
      ),
      '~/data/app.sqlite',
    );
    await tester.tap(find.text('SAVE'));
    await tester.pumpAndSettle();
    final saved = (await loadDatabases()).single;
    expect(
      (saved.kind, saved.port, saved.user, saved.database, saved.hostId),
      (DbKind.sqlite, 0, '', '~/data/app.sqlite', 'h'),
    );
    // Off unless ticked: a typo in the path is not a new database.
    expect(saved.createIfMissing, isFalse);
    expect(saved.toJson().containsKey('createIfMissing'), isFalse);
  });

  testWidgets(
    '"Create the file if it doesn\'t exist" is off, only SQLite has it, '
    'and ticked it is saved',
    (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester, InMemorySecretStore());
      final box = find.byKey(const ValueKey('create-if-missing'));
      expect(box, findsNothing); // a server kind has no file
      await _pickHost(tester);
      await tester.tap(find.byKey(const ValueKey('engine-sqlite')));
      await tester.pumpAndSettle();
      expect(box, findsOneWidget);
      expect(tester.widget<TuiCheckboxRow>(box).value, isFalse);
      await tester.tap(find.byType(TuiCheckbox));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byWidgetPredicate(
          (w) =>
              w is TextField && w.decoration?.hintText == '~/data/app.sqlite',
        ),
        '~/new.sqlite',
      );
      await tester.tap(find.text('SAVE'));
      await tester.pumpAndSettle();
      final saved = (await loadDatabases()).single;
      expect(saved.createIfMissing, isTrue);
      expect(DbConnection.fromJson(saved.toJson()).createIfMissing, isTrue);
    },
  );

  testWidgets('a SQLite connection tagged Production saves read-only at 3, '
      'Development saves writable', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (label, readOnly, level) in [
      ('Production', true, 3),
      ('Development', false, 1),
    ]) {
      SharedPreferences.setMockInitialValues({});
      await open(tester, InMemorySecretStore());
      await _pickHost(tester);
      await tester.tap(find.byKey(const ValueKey('engine-sqlite')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(findTuiButton(label));
      await tester.tap(findTuiButton(label));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byWidgetPredicate(
          (w) =>
              w is TextField && w.decoration?.hintText == '~/data/app.sqlite',
        ),
        '/x/a.db',
      );
      await tester.tap(find.text('SAVE'));
      await tester.pumpAndSettle();
      final saved = (await loadDatabases()).single;
      expect(
        (saved.safety.readOnly, saved.safety.level),
        (readOnly, level),
        reason: label,
      );
    }
  });

  testWidgets('the full page editor saves AI access and the masked columns', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, InMemorySecretStore());
    await tester.enterText(
      find.descendant(
        of: find.byWidgetPredicate((w) => w is TuiField && w.label == 'Name'),
        matching: find.byType(TextFormField),
      ),
      'orders',
    );
    await tester.ensureVisible(find.byKey(const ValueKey('mask-email')));
    await tester.tap(find.byKey(const ValueKey('mask-email')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Never'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('SAVE'));
    await tester.tap(find.text('SAVE'));
    await tester.pumpAndSettle();

    final saved = (await loadDatabases()).single;
    expect(saved.aiAccess, DbAiAccess.never);
    expect(saved.maskedColumns, ['password', 'token', 'secret']);
  });

  testWidgets('MySQL keeps the server fields and its 3306', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, InMemorySecretStore());
    await tester.tap(find.byKey(const ValueKey('engine-mysql')));
    await tester.pumpAndSettle();
    expect(_label('Address'), findsOneWidget);
    expect(_label('File on the host'), findsNothing);
    expect(_label('Database'), findsWidgets);
    await tester.tap(find.text('SAVE'));
    await tester.pumpAndSettle();
    final saved = (await loadDatabases()).single;
    expect((saved.kind, saved.port), (DbKind.mysql, 3306));
  });

  testWidgets('a connection can be saved with no host', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, InMemorySecretStore());

    // Empty from the start, even with one host saved.
    expect(find.text('This computer'), findsOneWidget);
    expect(find.text('optional'), findsOneWidget);
    expect(find.text('Leave empty to connect from this computer.'), findsOne);
    expect(find.bySemanticsLabel('Clear host'), findsNothing);
    expect(find.text('direct or via SSH host'), findsNWidgets(5));
    expect(find.text('File on this computer'), findsOneWidget);
    expect(
      find.text('As this computer reaches it: localhost is this computer.'),
      findsOne,
    );
    await tester.tap(find.text('SAVE'));
    await tester.pumpAndSettle();
    final saved = (await loadDatabases()).single;
    expect(
      (saved.hostId, saved.direct, saved.address, saved.port),
      ('', true, 'localhost', 5432),
    );
    expect(saved.displayName(null), 'PostgreSQL on this computer');
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('clearing the host makes it direct', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const existing = DbConnection(
      id: 'd',
      kind: DbKind.postgres,
      hostId: 'h',
      port: 5432,
    );
    await saveDatabases([existing]);
    await open(tester, InMemorySecretStore(), existing: existing);
    expect(find.textContaining('As the host reaches it'), findsOneWidget);
    expect(find.text('This device'), findsNothing);

    await tester.tap(find.bySemanticsLabel('Clear host'));
    await tester.pumpAndSettle();
    // On a phone it is "this device".
    expect(find.text('This device'), findsOneWidget);
    expect(
      find.text('Leave empty to connect from this device.'),
      findsOneWidget,
    );
    expect(find.textContaining('As this device reaches it'), findsOneWidget);
    expect(find.bySemanticsLabel('Clear host'), findsNothing);
    await tester.tap(find.text('SAVE'));
    await tester.pumpAndSettle();
    expect((await loadDatabases()).single.direct, isTrue);

    // And back through SSH again.
    await open(tester, InMemorySecretStore(), existing: existing);
    await tester.tap(find.bySemanticsLabel('Clear host'));
    await tester.pumpAndSettle();
    await _pickHost(tester);
    await tester.tap(find.text('SAVE'));
    await tester.pumpAndSettle();
    expect((await loadDatabases()).single.hostId, 'h');
  });

  testWidgets('a deleted host does not turn into this computer by a save', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const existing = DbConnection(
      id: 'd',
      kind: DbKind.postgres,
      hostId: 'gone',
      port: 5432,
    );
    await saveDatabases([existing]);
    await open(tester, InMemorySecretStore(), existing: existing);
    expect(find.text('Deleted host'), findsOneWidget);
    await tester.tap(find.text('SAVE'));
    await tester.pumpAndSettle();
    expect(
      find.text('Its host was deleted. Pick another, or clear it.'),
      findsOneWidget,
    );
    expect((await loadDatabases()).single.hostId, 'gone');
    await tester.ensureVisible(find.bySemanticsLabel('Clear host'));
    await tester.tap(find.bySemanticsLabel('Clear host'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SAVE'));
    await tester.pumpAndSettle();
    expect((await loadDatabases()).single.direct, isTrue);
  });

  testWidgets('SQLite on a phone needs a host, and says so at Save', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, InMemorySecretStore());
    await tester.tap(find.byKey(const ValueKey('engine-sqlite')));
    await tester.pumpAndSettle();
    const needs = 'SQLite on a phone needs a host.';
    expect(find.text(needs), findsOneWidget);
    expect(find.text('optional'), findsNothing);
    expect(find.text('This device'), findsNothing);
    // Its file is a host's, so nothing speaks of one here.
    expect(_label('File on this device'), findsNothing);
    expect(_label('File on the host'), findsOneWidget);
    await tester.enterText(_field('File on the host'), '~/a.db');
    await tester.tap(find.text('SAVE'));
    await tester.pumpAndSettle();
    expect(find.text(needs), findsWidgets);
    expect(await loadDatabases(), isEmpty);

    await _pickHost(tester);
    await tester.tap(find.text('SAVE'));
    await tester.pumpAndSettle();
    expect((await loadDatabases()).single.hostId, 'h');
  });

  testWidgets('Browse with no host picks a file of this computer', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dialed = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => editDatabase(
              context,
              hosts: const [],
              secrets: InMemorySecretStore(),
              connect:
                  ({
                    required host,
                    required secrets,
                    required columns,
                    required rows,
                    required shell,
                  }) async {
                    dialed.add(host.id);
                    return _Host(_WithDb(), () {});
                  },
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('engine-sqlite')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Browse this computer'));
    await tester.pumpAndSettle();
    expect(dialed, ['local']);
    await tester.tap(find.text('app.sqlite'));
    await tester.pumpAndSettle();
    expect(find.text('/home/me/app.sqlite'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('Browse picks a file from the host, .db kinds first', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final browser = _WithDb();
    var disposed = false;
    var connected = 0;
    final host = HostProfile(
      id: 'h',
      label: 'box',
      host: 'box.example',
      username: 'u',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => editDatabase(
              context,
              hosts: [host],
              secrets: InMemorySecretStore(),
              connect:
                  ({
                    required host,
                    required secrets,
                    required columns,
                    required rows,
                    required shell,
                  }) async {
                    connected++;
                    return _Host(browser, () => disposed = true);
                  },
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await _pickHost(tester);
    await tester.tap(find.byKey(const ValueKey('engine-sqlite')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Browse the host'));
    await tester.pumpAndSettle();
    expect(connected, 1);

    // Only the kinds asked for, and folders to reach them.
    expect(find.text('app.sqlite'), findsOneWidget);
    expect(find.text('notes.txt'), findsNothing);
    // All files shows the rest.
    await tester.tap(
      findTuiSwitchTrack('All files (now *.db *.sqlite *.sqlite3 *.db3)'),
    );
    await tester.pumpAndSettle();
    expect(find.text('notes.txt'), findsOneWidget);
    // A tap on a file closes the picker with its path in the field.
    await tester.tap(find.text('app.sqlite'));
    await tester.pumpAndSettle();
    expect(disposed, isTrue);
    expect(find.text('/home/me/app.sqlite'), findsOneWidget);
  });
}

class _Host implements FileBrowseCapable {
  _Host(this.browser, this.onDispose);
  final FileBrowser browser;
  final void Function() onDispose;

  @override
  FileBrowser openFileBrowser() => browser;

  Future<void> dispose() async => onDispose();
}

class _WithDb extends FakeFileBrowser {
  @override
  Future<List<RemoteEntry>> list(String path) async => [
    ...await super.list(path),
    if (path == '/home/me')
      const RemoteEntry(
        name: 'app.sqlite',
        path: '/home/me/app.sqlite',
        kind: RemoteEntryKind.file,
        size: 10,
      ),
  ];
}
