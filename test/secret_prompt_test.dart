// What a connect that lacks a saved secret shows (#1253): the question in the
// connect sheet and over a database's tab, and no question for a tab nobody
// opened.
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_links.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/wire.dart' show DbNeedsSecret;
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/secret_ask.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/connect_sheet.dart';
import 'package:sshbox/src/ui/db_browser_page.dart';
import 'package:sshbox/src/ui/db_tab_pages.dart';
import 'package:sshbox/src/ui/secret_prompt.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/tui.dart';

const _box = HostProfile(id: 'box', label: 'box', host: 'h', username: 'me');

const _db = DbConnection(
  id: 'r',
  kind: DbKind.redis,
  hostId: '',
  name: 'Cache',
  port: 6379,
);

/// A host that signs in with `right` as the password of [_box].
class _Host implements SessionTransport, TerminalSession {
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
    final password = await secrets.read(SecretKeys.password(host.id));
    if (password != 'right') {
      throw SecretException(
        password == null ? 'Needs its password.' : 'Authentication rejected.',
        host: host,
        kind: password == null ? SecretKind.password : null,
        chain: [host],
      );
    }
    return this;
  }

  @override
  Stream<String> get output => const Stream.empty();

  @override
  ValueNotifier<SessionStatus> get status => _status;
  final _status = ValueNotifier(SessionStatus.connected);

  @override
  String? get failure => null;

  @override
  void send(String data) {}

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {}

  @override
  Future<void> dispose() async {}
}

class _Picker extends FilePickerPlatform {
  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => _Picked();

  @override
  Future<void> clearTemporaryFiles() async {}
}

const _pem =
    '-----BEGIN OPENSSH PRIVATE KEY-----\n'
    'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAAB\n'
    '-----END OPENSSH PRIVATE KEY-----\n';

final class _Picked extends PlatformFile {
  final _bytes = utf8.encode(_pem);

  @override
  String get name => 'id_ed25519';

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      switch (invocation.memberName) {
        #length => Future.value(_bytes.length),
        #readAsBytes => Future.value(Uint8List.fromList(_bytes)),
        _ => super.noSuchMethod(invocation),
      };
}

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextFormField).first, text);
  await tester.tap(find.bySemanticsLabel('Connect'));
  await _frames(tester);
}

/// A database's page spins while its question is up, so nothing settles.
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('the connect sheet', () {
    late InMemorySecretStore secrets;
    late LiveSession session;
    bool? kept;

    Future<void> open(WidgetTester tester, {bool ask = true}) async {
      secrets = InMemorySecretStore();
      final manager = SessionManager();
      addTearDown(manager.closeAll);
      session = manager.create(_box, transport: (_, _) => _Host());
      kept = null;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TuiButton(
                label: 'go',
                onPressed: () async => kept = await connectInSheet(
                  context,
                  session,
                  secrets: secrets,
                  inTab: (_) {},
                  ask: ask,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
    }

    Future<String?> saved() => secrets.read(SecretKeys.password('box'));

    testWidgets('asks for a password not saved, again when it is wrong, and '
        'saves the one that worked', (tester) async {
      await open(tester);

      expect(find.text('Password for box'), findsOneWidget);
      expect(find.text('me@h:22'), findsOneWidget);
      expect(tester.widget<TuiSwitch>(find.byType(TuiSwitch)).value, isTrue);
      expect(find.text('Save on this device'), findsOneWidget);

      await _type(tester, 'wrong');
      expect(find.textContaining('did not accept'), findsOneWidget);
      expect(await saved(), isNull);

      await _type(tester, 'right');
      expect(kept, isTrue);
      expect(session.isConnected, isTrue);
      expect(await saved(), 'right');
    });

    testWidgets('keeps nothing with "Save on this device" off', (tester) async {
      await open(tester);

      await tester.tap(
        find.descendant(
          of: find.byType(TuiSwitch),
          matching: find.byType(AnimatedContainer),
        ),
      );
      await tester.pump();
      await _type(tester, 'right');

      expect(session.isConnected, isTrue);
      expect(await saved(), isNull);
    });

    testWidgets('Cancel leaves everything as it was', (tester) async {
      await open(tester);

      await tester.tap(find.bySemanticsLabel('Cancel'));
      await tester.pumpAndSettle();

      expect(kept, isFalse);
      expect(session.isConnected, isFalse);
      expect(session.needsSecret, SecretKind.password);
      expect(await saved(), isNull);
    });

    testWidgets('closes without a question for a connect nobody opened', (
      tester,
    ) async {
      await open(tester, ask: false);

      expect(find.text('Password for box'), findsNothing);
      expect(kept, isFalse);
      expect(session.needsSecret, SecretKind.password);
    });
  });

  testWidgets('a tab brought back puts no question: it says it needs its '
      'password, with a button that asks', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sshbox.tabs.v1': jsonEncode({
        'sessions': [
          {'hostId': 'box', 'tmux': 'sshbox-abc'},
        ],
        'databases': ['r'],
      }),
    });
    final manager = SessionManager();
    addTearDown(manager.closeAll);
    await manager.restoreTabs(
      hosts: [_box],
      databases: [_db],
      transport: (_, _) => _Host(),
    );
    final asks = <AskSecret?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: TabsShell(
          repository: HostRepository(InMemorySecretStore()),
          secrets: InMemorySecretStore(),
          sessions: manager,
          onOpenHost: (_) async {},
          openDatabase:
              (
                db, {
                required confirmHostKey,
                required onSignIn,
                required askSecret,
              }) async {
                asks.add(askSecret);
                throw const DbNeedsSecret(
                  'Needs its password.',
                  'Enter password',
                );
              },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('box'));
    await tester.pumpAndSettle();
    expect(find.text('Password for box'), findsNothing);
    expect(find.text('Needs its password.'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Enter password'));
    await tester.pumpAndSettle();
    expect(find.text('Password for box'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Cancel'));
    await tester.pumpAndSettle();

    expect(manager.dbTabs.single.restored, isTrue);
    await tester.tap(find.text(manager.dbTabs.single.title).first);
    await tester.pumpAndSettle();
    expect(asks, [null]);
    await tester.tap(find.bySemanticsLabel('Enter password'));
    await tester.pumpAndSettle();
    expect(asks.last, isNotNull);
  });

  test('a tab the person opens is not one brought back', () {
    final manager = SessionManager();
    addTearDown(manager.closeAll);
    expect(manager.openDb(_db, 'Cache').restored, isFalse);
  });

  group('a database', () {
    /// An open that asks through what it is given, and notes it.
    DbOpener opener(List<(bool, SecretAnswer?)> seen) =>
        (
          db, {
          required confirmHostKey,
          required onSignIn,
          required askSecret,
        }) async {
          final answer = await askSecret?.call(
            SecretAsk(SecretKind.databasePassword, db: db),
          );
          seen.add((askSecret != null, answer));
          throw const DbNeedsSecret('Needs its password.', 'Enter password');
        };

    Future<void> over(
      WidgetTester tester,
      Widget page,
      List<(bool, SecretAnswer?)> seen,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: page)));
      await _frames(tester);
    }

    testWidgets('page asks over itself for its password', (tester) async {
      final seen = <(bool, SecretAnswer?)>[];
      await over(
        tester,
        DbBrowserPage(db: _db, title: 'Cache', open: opener(seen)),
        seen,
      );

      expect(find.text('Password for Cache'), findsOneWidget);
      await _type(tester, 'pw');

      expect(seen.single.$2!.value, 'pw');
      expect(seen.single.$2!.save, isTrue);
    });

    testWidgets('table or query asks too, unless its tab was brought back', (
      tester,
    ) async {
      for (final quiet in [false, true]) {
        final seen = <(bool, SecretAnswer?)>[];
        final links = DbLinks();
        addTearDown(links.dispose);
        await over(
          tester,
          DbLinkGate(
            key: ValueKey(quiet),
            links: links,
            db: _db,
            quiet: quiet,
            open: opener(seen),
            builder: (_, _) => const SizedBox(),
          ),
          seen,
        );

        expect(
          find.text('Password for Cache'),
          quiet ? findsNothing : findsOneWidget,
        );
        if (!quiet) {
          await tester.tap(find.bySemanticsLabel('Cancel'));
          await _frames(tester);
        }
        expect(seen.single.$1, !quiet);
        expect(find.bySemanticsLabel('Enter password'), findsOneWidget);
      }
    });
  });

  testWidgets('a key is pasted or chosen, and one that does not read is '
      'refused in the sheet; a jump host is named', (tester) async {
    final real = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _Picker();
    addTearDown(() => FilePickerPlatform.instance = real);
    // Opened here rather than on an isolate, whose answer a pump cannot wait
    // for.
    checkKey = (pem, passphrase) async => keyProblem(pem, passphrase);
    addTearDown(() => checkKey = keyProblemAside);
    final answers = <SecretAnswer?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SecretPrompt(
              ask: const SecretAsk(
                SecretKind.privateKey,
                host: _box,
                via: 'behind',
              ),
              onAnswer: answers.add,
            ),
          ),
        ),
      ),
    );

    expect(find.text('Private key for box'), findsOneWidget);
    expect(
      find.text('me@h:22 · jump host on the way to behind'),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextFormField).first, 'not a key');
    await tester.ensureVisible(find.bySemanticsLabel('Connect'));
    await tester.tap(find.bySemanticsLabel('Connect'));
    await tester.pump();
    expect(find.textContaining("Couldn't read this key"), findsOneWidget);
    expect(answers, isEmpty);

    await tester.tap(find.bySemanticsLabel('Choose file'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextFormField>(find.byType(TextFormField).first)
          .controller!
          .text,
      _pem,
    );
  });
}
