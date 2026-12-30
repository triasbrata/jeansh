// The rest of asking for a secret that is not saved (#1253): a question comes
// once and in turn, leaves with what asked it, and only what a connect that
// was taken used is saved.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_links.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/net/wol.dart';
import 'package:sshbox/src/session/secret_ask.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/connect_sheet.dart';
import 'package:sshbox/src/ui/db_browser_page.dart';
import 'package:sshbox/src/ui/db_tab_pages.dart';
import 'package:sshbox/src/ui/secret_prompt.dart';
import 'package:sshbox/src/ui/tui.dart';

const _box = HostProfile(
  id: 'box',
  label: 'box',
  host: 'old.example',
  username: 'me',
  wol: true,
  wolMac: 'a8:bb:cc:dd:ee:f0',
);

const _timedOut = 'Timed out reaching the host.';

/// A host that signs in with `right`: after it, each connect fails with the
/// next of [fail], and waits for [gate].
class _Host implements SessionTransport, TerminalSession {
  _Host({this.fail = const []});

  final List<String> fail;
  final sent = <String>[];
  var tries = 0;
  Completer<void>? gate;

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
    if (password == null) {
      throw SecretException(
        'Needs its password.',
        host: host,
        kind: SecretKind.password,
        chain: [host],
      );
    }
    sent.add('$password -> ${host.host}');
    await gate?.future;
    if (tries < fail.length) throw SshSessionException(fail[tries++]);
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

/// A keychain that will not be written to.
class _ReadOnlyStore extends InMemorySecretStore {
  @override
  Future<void> write(String key, String? value) async =>
      throw StateError('no: $value');
}

/// A machine a database goes through, to the server on [port].
class _Ssh implements SessionTransport, TerminalSession, ForwardCapable {
  _Ssh(this.port);

  final int port;

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async => this;

  @override
  Future<Tunnel> forward(String host, int port) async {
    final socket = await Socket.connect('127.0.0.1', this.port);
    return (output: socket, input: socket);
  }

  @override
  ValueNotifier<SessionStatus> get status => _status;
  final _status = ValueNotifier(SessionStatus.connected);

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A Redis that wants `right` as its password.
Future<ServerSocket> _redis() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((client) {
    var signedIn = false;
    client.listen((bytes) {
      final said = utf8.decode(bytes);
      if (said.contains('AUTH')) signedIn = said.contains('right');
      final reply = said.contains('AUTH')
          ? (signedIn ? '+OK' : '-WRONGPASS invalid password')
          : (signedIn ? '+PONG' : '-NOAUTH Authentication required.');
      client.add(utf8.encode('$reply\r\n'));
    }, onError: (_) {});
  });
  return server;
}

DbConnection _db(String id, {int port = 6379, String hostId = ''}) =>
    DbConnection(
      id: id,
      kind: DbKind.redis,
      hostId: hostId,
      name: id,
      address: '127.0.0.1',
      port: port,
    );

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextFormField).first, text);
  await tester.tap(find.bySemanticsLabel('Connect'));
  await _frames(tester);
}

void _wide(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// An open that asks for its database's password and then fails.
DbOpener _asking(List<SecretAnswer?> answers) =>
    (
      db, {
      required confirmHostKey,
      required onSignIn,
      required askSecret,
    }) async {
      answers.add(
        await askSecret?.call(SecretAsk(SecretKind.databasePassword, db: db)),
      );
      throw const DbException('no');
    };

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  late _Host host;
  late LiveSession session;
  late SecretStore secrets;
  late List<String> said;

  /// The connect sheet of [_box] on [with_], over an empty page.
  Future<BuildContext> sheet(
    WidgetTester tester,
    _Host with_, {
    SecretStore? store,
  }) async {
    host = with_;
    secrets = store ?? InMemorySecretStore();
    said = [];
    final manager = SessionManager();
    addTearDown(manager.closeAll);
    session = manager.create(_box, transport: (_, _) => host)
      ..onOpenProblem = said.add;
    await tester.pumpWidget(
      MaterialApp(home: const Scaffold(body: SizedBox())),
    );
    final context = tester.element(find.byType(Scaffold));
    unawaited(
      connectInSheet(
        context,
        session,
        secrets: secrets,
        inTab: (_) {},
        wake: WakeHooks(
          onLan: () async => true,
          send: (_) async {},
          pause: Duration.zero,
          resendAfter: const Duration(days: 1),
        ),
      ),
    );
    await _frames(tester);
    return context;
  }

  Future<String?> saved() => secrets.read(SecretKeys.password('box'));

  group('the connect sheet', () {
    testWidgets('a password that cannot be saved costs no connection, and is '
        'said', (tester) async {
      await sheet(tester, _Host(), store: _ReadOnlyStore());
      await _type(tester, 'right');

      expect(session.isConnected, isTrue);
      expect(said, [
        'Connected, but the password could not be saved on this device.',
      ]);
    });

    testWidgets('Try again asks nothing twice', (tester) async {
      await sheet(tester, _Host(fail: ['Connection refused.']));
      await _type(tester, 'right');
      expect(await saved(), isNull);

      await tester.tap(find.bySemanticsLabel(RegExp('Retry|Try again')).first);
      await _frames(tester);

      expect(find.byType(SecretPrompt), findsNothing);
      expect(session.isConnected, isTrue);
      expect(await saved(), 'right');
    });

    testWidgets('Wake and retry asks nothing twice', (tester) async {
      await sheet(tester, _Host(fail: [_timedOut, _timedOut, _timedOut]));
      await _type(tester, 'right');

      await tester.tap(find.byKey(const ValueKey('wake-retry')));
      await _frames(tester);

      expect(find.byType(SecretPrompt), findsNothing);
      expect(session.isConnected, isTrue);
      expect(host.tries, 3);
    });

    testWidgets('closed while connecting saves nothing', (tester) async {
      final context = await sheet(tester, _Host()..gate = Completer());
      await _type(tester, 'right');
      expect(host.sent, isNotEmpty);

      Navigator.of(context).pop();
      await _frames(tester);
      host.gate!.complete();
      await _frames(tester);

      expect(session.isConnected, isFalse);
      expect(await saved(), isNull);
    });

    testWidgets('a machine edited under its question is asked about again, '
        'where it is now', (tester) async {
      await sheet(tester, _Host());
      expect(find.text('me@old.example:22'), findsOneWidget);

      session.host = _box.copyWith(host: 'new.example');
      await _type(tester, 'right');

      // Nothing went to the new place under the old one's name.
      expect(host.sent, isEmpty);
      expect(find.byType(SecretPrompt), findsOneWidget);
      expect(find.text('me@new.example:22'), findsOneWidget);

      await _type(tester, 'right');
      expect(host.sent, ['right -> new.example']);
      expect(session.isConnected, isTrue);
    });
  });

  test('a change to the login or to a jump host on the way is a new place', () {
    const gate = HostProfile(
      id: 'gate',
      label: 'gate',
      host: 'g',
      username: 'u',
    );
    final behind = _box.copyWith(jumpHostId: 'gate');
    final was = placeOfChain('box', [gate, behind]);

    expect(placeOfChain('box', [gate, behind]), was);
    expect(placeOfChain('box', [gate, behind.copyWith(username: 'x')]), isNot(was));
    expect(placeOfChain('box', [gate.copyWith(host: 'h'), behind]), isNot(was));
    expect(
      placeOfChain('box', [gate.copyWith(label: 'Renamed'), behind]),
      was,
    );
  });

  test('a refused secret is not kept for another try', () async {
    final typed = TypedSecrets(InMemorySecretStore())
      ..put(
        const SecretAsk(SecretKind.password, host: _box),
        const SecretAnswer('nope'),
      );

    final again = await typed.question(
      const SecretException('Authentication rejected.', host: _box),
    );

    expect(again!.wrong, isTrue);
    expect(await typed.read(SecretKeys.password('box')), isNull);
  });

  group('one question at a time', () {
    testWidgets('a second database waits for the first', (tester) async {
      _wide(tester);
      final one = <SecretAnswer?>[];
      final two = <SecretAnswer?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                Expanded(
                  child: DbBrowserPage(
                    db: _db('one'),
                    title: 'one',
                    open: _asking(one),
                  ),
                ),
                Expanded(
                  child: DbBrowserPage(
                    db: _db('two'),
                    title: 'two',
                    open: _asking(two),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await _frames(tester);

      expect(find.byType(SecretPrompt, skipOffstage: false), findsOneWidget);
      await _type(tester, 'first');
      expect(one.single!.value, 'first');
      expect(find.text('Password for two'), findsOneWidget);
      await _type(tester, 'second');
      expect(two.single!.value, 'second');
    });

    testWidgets('the connect sheet waits behind a database\'s question', (
      tester,
    ) async {
      _wide(tester);
      final answers = <SecretAnswer?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DbBrowserPage(
              db: _db('one'),
              title: 'one',
              open: _asking(answers),
            ),
          ),
        ),
      );
      await _frames(tester);
      final manager = SessionManager();
      addTearDown(manager.closeAll);
      unawaited(
        connectInSheet(
          tester.element(find.byType(Scaffold).first),
          manager.create(_box, transport: (_, _) => _Host()),
          secrets: InMemorySecretStore(),
          inTab: (_) {},
        ),
      );
      await _frames(tester);

      expect(find.byType(SecretPrompt, skipOffstage: false), findsOneWidget);
    });

    testWidgets('a database disconnected takes its question away', (
      tester,
    ) async {
      _wide(tester);
      final answers = <SecretAnswer?>[];
      final links = DbLinks();
      addTearDown(links.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DbLinkGate(
              links: links,
              db: _db('one'),
              open: _asking(answers),
              builder: (_, _) => const SizedBox(),
            ),
          ),
        ),
      );
      await _frames(tester);
      expect(find.byType(SecretPrompt), findsOneWidget);

      links.disconnect('one');
      await _frames(tester);

      expect(find.byType(SecretPrompt), findsNothing);
      expect(answers, [null]);
    });

    testWidgets('a database\'s page closed takes its question away', (
      tester,
    ) async {
      _wide(tester);
      final answers = <SecretAnswer?>[];
      Widget app(Widget body) => MaterialApp(home: Scaffold(body: body));
      await tester.pumpWidget(
        app(DbBrowserPage(db: _db('one'), title: 'one', open: _asking(answers))),
      );
      await _frames(tester);
      expect(find.byType(SecretPrompt), findsOneWidget);

      await tester.pumpWidget(app(const SizedBox()));
      await _frames(tester);

      expect(find.byType(SecretPrompt), findsNothing);
    });

    test('closing the only tab of a database gives its connect up', () async {
      final manager = SessionManager();
      addTearDown(manager.closeAll);
      final tab = manager.openDb(_db('one'), 'one');
      unawaited(
        manager.dbLinks.connect('one', (_) => Completer<DbSession>().future),
      );
      final gone = manager.dbLinks.letGo('one');
      var told = false;
      unawaited(gone!.then((_) => told = true));

      manager.closeDb(tab);
      await pumpEventQueue();

      expect(manager.dbLinks.of('one').state, DbLinkState.off);
      expect(told, isTrue);
    });
  });

  group('a database', () {
    Future<DbSession> open(DbConnection db, SecretStore store) =>
        DbSession.open(
          db,
          secrets: store,
          askSecret: (_) async => const SecretAnswer('right'),
        );

    test('saves only what was taken, once', () async {
      final server = await _redis();
      addTearDown(server.close);
      final store = InMemorySecretStore();
      final opened = await open(_db('r', port: server.port), store);
      addTearDown(opened.close);
      Future<String?> kept() => store.read(DbConnection.passwordKey('r'));

      expect(await kept(), isNull);
      expect(await keepSecrets(opened), isNull);
      expect(await kept(), 'right');
    });

    test('that cannot save it stays open, and says so', () async {
      final server = await _redis();
      addTearDown(server.close);
      final opened = await open(_db('r', port: server.port), _ReadOnlyStore());
      addTearDown(opened.close);

      expect(
        await keepSecrets(opened),
        'Connected, but the password could not be saved on this device.',
      );
    });

    testWidgets('page closed while it connects saves nothing, and one that '
        'stays up saves', (tester) async {
      _wide(tester);
      for (final closed in [true, false]) {
        final store = InMemorySecretStore();
        late ServerSocket server;
        late DbSession opened;
        await tester.runAsync(() async {
          server = await _redis();
          opened = await open(_db('r', port: server.port), store);
        });
        final gate = Completer<DbSession>();
        Widget app(Widget body) => MaterialApp(home: Scaffold(body: body));
        await tester.pumpWidget(
          app(
            DbBrowserPage(
              key: ValueKey(closed),
              db: _db('r'),
              title: 'r',
              open:
                  (
                    db, {
                    required confirmHostKey,
                    required onSignIn,
                    required askSecret,
                  }) => gate.future,
            ),
          ),
        );
        if (closed) await tester.pumpWidget(app(const SizedBox()));
        gate.complete(opened);
        await _frames(tester);

        expect(
          await store.read(DbConnection.passwordKey('r')),
          closed ? isNull : 'right',
        );
        await tester.pumpWidget(app(const SizedBox()));
        await tester.runAsync(() async {
          await opened.close();
          await server.close();
        });
      }
    });

    testWidgets('a tree or a tab says when it cannot save', (tester) async {
      _wide(tester);
      late ServerSocket server;
      late DbSession opened;
      await tester.runAsync(() async {
        server = await _redis();
        opened = await open(_db('r', port: server.port), _ReadOnlyStore());
      });
      final links = DbLinks();
      addTearDown(links.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DbLinkGate(
              links: links,
              db: _db('r'),
              open:
                  (
                    db, {
                    required confirmHostKey,
                    required onSignIn,
                    required askSecret,
                  }) async => opened,
              builder: (_, _) => const SizedBox(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.textContaining('could not be saved'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.runAsync(server.close);
    });

    test('reached through a machine, its question names that machine', () async {
      final server = await _redis();
      addTearDown(server.close);
      const gate = HostProfile(
        id: 'gate',
        label: 'Gate',
        host: 'g',
        username: 'u',
      );
      SharedPreferences.setMockInitialValues({
        'sshbox.hosts.v1': jsonEncode([gate.toJson()]),
      });
      final asked = <SecretAsk>[];

      final opened = await DbSession.open(
        _db('r', hostId: 'gate'),
        secrets: InMemorySecretStore(),
        transport: _Ssh(server.port),
        askSecret: (ask) async {
          asked.add(ask);
          return const SecretAnswer('right');
        },
      );
      addTearDown(opened.close);

      expect(asked.single.through, 'Gate');
    });
  });

  group('the question', () {
    Future<List<SecretAnswer?>> prompt(
      WidgetTester tester,
      SecretAsk ask,
    ) async {
      final answers = <SecretAnswer?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SecretPrompt(ask: ask, onAnswer: answers.add),
          ),
        ),
      );
      return answers;
    }

    testWidgets('says what a database goes through', (tester) async {
      await prompt(
        tester,
        SecretAsk(SecretKind.databasePassword, db: _db('r'), through: 'Gate'),
      );

      expect(find.textContaining('through Gate'), findsOneWidget);
    });

    testWidgets('shows a password at its eye', (tester) async {
      await prompt(
        tester,
        const SecretAsk(SecretKind.password, host: _box),
      );
      bool masked() =>
          tester.widget<EditableText>(find.byType(EditableText)).obscureText;

      expect(masked(), isTrue);
      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();

      expect(masked(), isFalse);
    });

    testWidgets('opens a key off the interface\'s thread, showing that it '
        'works, and answers nothing once it is gone', (tester) async {
      final real = checkKey;
      addTearDown(() => checkKey = real);
      expect(real, keyProblemAside);
      for (final gone in [false, true]) {
        final opening = Completer<String?>();
        checkKey = (_, _) => opening.future;
        final answers = await prompt(
          tester,
          const SecretAsk(SecretKind.passphrase, host: _box, pem: 'a key'),
        );
        await tester.enterText(find.byType(TextFormField), 'sesame');
        await tester.tap(find.bySemanticsLabel('Connect'));
        await tester.pump();

        expect(find.text('Checking…'), findsOneWidget);
        expect(answers, isEmpty);
        await tester.tap(find.text('Checking…'), warnIfMissed: false);
        if (gone) await tester.pumpWidget(const SizedBox());
        opening.complete(null);
        await tester.pump();

        expect(answers.map((a) => a!.value), gone ? isEmpty : ['sesame']);
        await tester.pumpWidget(const SizedBox());
      }
    });

    test('a key is opened on an isolate of its own', () async {
      expect(
        await keyProblemAside('not a key', ''),
        startsWith("Couldn't read this key"),
      );
    });
  });
}
