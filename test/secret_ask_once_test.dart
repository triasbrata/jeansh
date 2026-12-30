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
import 'package:sshbox/src/session/isolate_transport.dart';
import 'package:sshbox/src/session/secret_ask.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/telemetry/scrub.dart';
import 'package:sshbox/src/ui/connect_sheet.dart';
import 'package:sshbox/src/ui/db_browser_page.dart';
import 'package:sshbox/src/ui/db_tab_pages.dart';
import 'package:sshbox/src/ui/secret_prompt.dart';

const _box = HostProfile(
  id: 'box',
  label: 'box',
  host: 'old.example',
  username: 'me',
  wol: true,
  wolMac: 'a8:bb:cc:dd:ee:f0',
);

const _timedOut = 'Timed out reaching the host.';

/// A host that asks for its password, then fails each connect with the next
/// of [fail], after waiting for [gate]. It refuses `wrong`, telling
/// [onRefuse].
class _Host implements SessionTransport, TerminalSession {
  _Host({this.fail = const []});

  final List<SshSessionException> fail;
  final sent = <String>[];
  var tries = 0;
  var connects = 0;
  Completer<void>? gate;

  /// Waited for before anything, the password included.
  Completer<void>? slow;
  SecretKind kind = SecretKind.password;
  void Function()? onRefuse;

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
    connects++;
    await slow?.future;
    final password = await secrets.read(SecretKeys.password(host.id));
    if (password == null) {
      throw SecretException(
        'Needs its password.',
        host: host,
        kind: kind,
        chain: [host],
      );
    }
    sent.add('$password -> ${host.host}');
    await gate?.future;
    if (password == 'wrong') {
      onRefuse?.call();
      throw SecretException('Rejected.', host: host, chain: [host]);
    }
    if (tries < fail.length) throw fail[tries++];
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

/// A keychain that takes its time, until [gate].
class _SlowStore extends InMemorySecretStore {
  final gate = Completer<void>();

  @override
  Future<void> write(String key, String? value) async {
    await gate.future;
    await super.write(key, value);
  }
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
      await sheet(
        tester,
        _Host(fail: const [UnreachedException('Connection refused.')]),
      );
      await _type(tester, 'right');
      expect(await saved(), isNull);

      await tester.tap(find.bySemanticsLabel(RegExp('Retry|Try again')).first);
      await _frames(tester);

      expect(find.byType(SecretPrompt), findsNothing);
      expect(session.isConnected, isTrue);
      expect(await saved(), 'right');
    });

    testWidgets('Wake and retry asks nothing twice', (tester) async {
      const out = UnreachedException(_timedOut);
      await sheet(tester, _Host(fail: const [out, out, out]));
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

  group('a try that failed', () {
    testWidgets('where the server may have heard it, Try again asks', (
      tester,
    ) async {
      await sheet(
        tester,
        _Host(
          fail: const [
            SshSessionException('Authentication was aborted by the server.'),
          ],
        ),
      );
      await _type(tester, 'right');

      await tester.tap(find.bySemanticsLabel(RegExp('Retry|Try again')).first);
      await _frames(tester);

      expect(find.byType(SecretPrompt), findsOneWidget);
      expect(host.sent, ['right -> old.example']);
      expect(await saved(), isNull);
    });

    testWidgets('the sheet closed while the keychain is slow leaves a '
        'connected tab as it is', (tester) async {
      final store = _SlowStore();
      final context = await sheet(tester, _Host(), store: store);
      await _type(tester, 'right');
      expect(session.isConnected, isTrue);

      Navigator.of(context).pop();
      await _frames(tester);
      store.gate.complete();
      await _frames(tester);

      expect(session.isConnected, isTrue);
      expect(session.error, isNull);
      expect(await saved(), 'right');
    });

    testWidgets('edited meanwhile, the next question names where it went, and '
        'nothing goes to the new place under that name', (tester) async {
      final refusing = _Host();
      await sheet(tester, refusing);
      refusing.onRefuse = () =>
          session.host = _box.copyWith(host: 'new.example');
      await _type(tester, 'wrong');
      expect(find.text('me@old.example:22'), findsOneWidget);
      refusing.onRefuse = null;

      await _type(tester, 'right');

      expect(refusing.sent, ['wrong -> old.example']);
      expect(find.text('me@new.example:22'), findsOneWidget);
      await _type(tester, 'right');
      expect(refusing.sent.last, 'right -> new.example');
    });
  });

  test('a jump host on the way is part of the place asked about', () async {
    const gate = HostProfile(id: 'gate', label: 'gate', host: 'g', username: 'u');
    final behind = _box.copyWith(jumpHostId: 'gate');
    final typed = TypedSecrets(InMemorySecretStore());
    var asked = 0;

    final got = await connectAsking(
      typed,
      (_) async => ++asked > 2 ? null : const SecretAnswer('right'),
      () async =>
          await typed.read(SecretKeys.password('box')) ??
          (throw SecretException(
            'Needs its password.',
            host: behind,
            kind: SecretKind.password,
            chain: [gate, behind],
          )),
      placeNow: (id) async => placeOfChain(id, [gate, behind]),
    );

    expect(got, 'right');
    expect(asked, 1);
  });

  group('the transport says whether the server was reached', () {
    Future<Object> failure(SessionTransport transport, int port) async {
      final secrets = InMemorySecretStore();
      await secrets.write(SecretKeys.password('box'), 'made-up');
      try {
        await transport.connect(
          host: _box.copyWith(host: '127.0.0.1', port: port),
          secrets: secrets,
          columns: 80,
          rows: 24,
        );
      } catch (error) {
        return error;
      }
      return 'connected';
    }

    test('not with nothing listening', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();

      expect(
        await failure(IsolateTransport(), port),
        isA<UnreachedException>(),
      );
      // Its text is as much the user's as any other connect's.
      expect(droppedValues, contains('$UnreachedException'));
      expect(ordinaryFailures, contains('$UnreachedException'));
    });

    test('yes by a server that hangs up', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((client) => client.destroy());

      final error = await failure(IsolateTransport(), server.port);

      expect(error, isA<SshSessionException>());
      expect(error, isNot(isA<UnreachedException>()));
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

    testWidgets('a connect sheet opened over a database\'s question asks on '
        'top of it', (tester) async {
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
      final box = manager.create(_box, transport: (_, _) => _Host());
      unawaited(
        connectInSheet(
          tester.element(find.byType(Scaffold).first),
          box,
          secrets: InMemorySecretStore(),
          inTab: (_) {},
        ),
      );
      await _frames(tester);

      expect(find.text('Password for box'), findsOneWidget);
      expect(find.byType(TextFormField).hitTestable(), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).hitTestable(), 'right');
      await tester.tap(find.bySemanticsLabel('Connect').hitTestable());
      await _frames(tester);

      expect(box.isConnected, isTrue);
      // The database's is there again, and can be answered.
      expect(find.text('Password for one'), findsOneWidget);
      await _type(tester, 'first');
      expect(answers.single!.value, 'first');
    });

    testWidgets('the connect sheet waits behind a database\'s question', (
      tester,
    ) async {
      _wide(tester);
      final manager = SessionManager();
      addTearDown(manager.closeAll);
      final slow = _Host()..slow = Completer();
      await tester.pumpWidget(
        MaterialApp(home: const Scaffold(body: SizedBox())),
      );
      final context = tester.element(find.byType(Scaffold));
      // The sheet first, still on its way to the server.
      unawaited(
        connectInSheet(
          context,
          manager.create(_box, transport: (_, _) => slow),
          secrets: InMemorySecretStore(),
          inTab: (_) {},
        ),
      );
      await _frames(tester);
      unawaited(
        promptSecret(
          context,
          SecretAsk(SecretKind.databasePassword, db: _db('one')),
        ),
      );
      await _frames(tester);
      slow.slow!.complete();
      await _frames(tester);

      expect(find.byType(SecretPrompt, skipOffstage: false), findsOneWidget);
      expect(find.text('Password for one'), findsOneWidget);
    });

    testWidgets('a database disconnected while it dials asks nothing', (
      tester,
    ) async {
      _wide(tester);
      final answers = <SecretAnswer?>[];
      final links = DbLinks();
      addTearDown(links.dispose);
      final dial = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(home: const Scaffold(body: SizedBox())),
      );
      final asking = _asking(answers);
      unawaited(
        connectShared(
          tester.element(find.byType(Scaffold)),
          links,
          _db('one'),
          (
            db, {
            required confirmHostKey,
            required onSignIn,
            required askSecret,
          }) async {
            await dial.future;
            return asking(
              db,
              confirmHostKey: confirmHostKey,
              onSignIn: onSignIn,
              askSecret: askSecret,
            );
          },
        ),
      );
      await tester.pump();

      links.disconnect('one');
      await tester.pump();
      dial.complete();
      await _frames(tester);

      expect(find.byType(SecretPrompt), findsNothing);
      expect(answers, [null]);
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

  group('a key still being checked', () {
    late Completer<String?> checked;
    var answers = <SecretAnswer?>[];

    setUp(() {
      final real = checkKey;
      addTearDown(() => checkKey = real);
      checkKey = (_, _) => checked.future;
      answers = [];
    });

    Future<BuildContext> app(WidgetTester tester) async {
      _wide(tester);
      // Made here, not in setUp: its listeners must run on the test's clock.
      checked = Completer();
      await tester.pumpWidget(
        MaterialApp(home: const Scaffold(body: Text('THE APP'))),
      );
      return tester.element(find.byType(Scaffold));
    }

    /// The question, with Connect pressed and the key not opened yet.
    Future<BuildContext> checking(WidgetTester tester) async {
      final context = await app(tester);
      unawaited(
        promptSecret(
          context,
          const SecretAsk(SecretKind.passphrase, host: _box, pem: 'k'),
        ).then(answers.add),
      );
      await _frames(tester);
      await tester.enterText(find.byType(TextFormField), 'pw');
      await tester.tap(find.bySemanticsLabel('Connect'));
      await tester.pump(const Duration(milliseconds: 50));
      return context;
    }

    testWidgets('Cancel closes the question and nothing under it', (
      tester,
    ) async {
      await checking(tester);
      await tester.tap(find.bySemanticsLabel('Cancel'));
      await tester.pump(const Duration(milliseconds: 20));
      checked.complete(null);
      await _frames(tester);

      expect(find.text('THE APP'), findsOneWidget);
      expect(answers, [null]);
    });

    testWidgets('taken away without an answer, the key\'s check closes '
        'nothing under it', (tester) async {
      final context = await checking(tester);
      // As the system's back, or a swipe.
      Navigator.of(context).pop();
      await tester.pump(const Duration(milliseconds: 20));
      checked.complete(null);
      await _frames(tester);

      expect(find.text('THE APP'), findsOneWidget);
      expect(answers, [null]);
    });

    testWidgets('its answer takes the question away, not what opened over it', (
      tester,
    ) async {
      final context = await checking(tester);
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) => const Dialog(child: Text('OVER IT')),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      checked.complete(null);
      await _frames(tester);

      expect(find.text('OVER IT'), findsOneWidget);
      expect(find.byType(SecretPrompt, skipOffstage: false), findsNothing);
      expect(answers.single!.value, 'pw');
    });

    /// The connect sheet on a machine that lacks its key, with Connect
    /// pressed and the key not opened yet.
    Future<_Host> sheetChecking(WidgetTester tester) async {
      final context = await app(tester);
      final manager = SessionManager();
      addTearDown(manager.closeAll);
      final host = _Host()..kind = SecretKind.privateKey;
      final box = manager.create(_box, transport: (_, _) => host);
      unawaited(
        connectInSheet(
          context,
          box,
          secrets: InMemorySecretStore(),
          inTab: (_) {},
        ),
      );
      await _frames(tester);
      await tester.enterText(find.byType(TextFormField).first, 'a key');
      await tester.tap(find.bySemanticsLabel('Connect'));
      await tester.pump(const Duration(milliseconds: 50));
      return host;
    }

    testWidgets('Cancel in the connect sheet leaves the app', (tester) async {
      await sheetChecking(tester);
      await tester.tap(find.bySemanticsLabel('Cancel'));
      await tester.pump(const Duration(milliseconds: 20));
      checked.complete(null);
      await _frames(tester);

      expect(find.text('THE APP'), findsOneWidget);
      expect(find.byType(SecretPrompt, skipOffstage: false), findsNothing);
    });

    testWidgets('a connect sheet swiped away sends nothing once the key is '
        'open', (tester) async {
      final host = await sheetChecking(tester);
      Navigator.of(tester.element(find.text('THE APP'))).pop();
      await tester.pump(const Duration(milliseconds: 20));
      checked.complete(null);
      await _frames(tester);

      expect(host.connects, 1);
      expect(find.text('THE APP'), findsOneWidget);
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
