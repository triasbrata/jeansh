import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/wire.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/terminal_session.dart';

const _closed = SshSessionException('The session was closed.');

/// The same failure as a [DbException], which is all a caller expects.
final _asDatabase = throwsA(
  isA<DbException>().having((e) => e.message, 'message', _closed.message),
);

/// A host that answers SQLite's first questions, then nothing until the
/// connection goes: the way the isolate fails what is still being read.
class _Ssh implements SessionTransport, TerminalSession, ChannelCapable {
  final _waiting = <StreamController<Uint8List>>[];
  var opens = 0;
  var gone = false;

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
  Future<CommandChannel> open(String command) async {
    if (gone) throw _closed;
    opens++;
    final out = StreamController<Uint8List>();
    final answer = command.contains('command -v sqlite3')
        ? 'found\n'
        : command.contains('[ -f ')
        ? 'yes\n'
        : null;
    if (answer != null) {
      out.add(Uint8List.fromList(answer.codeUnits));
      unawaited(out.close());
    } else if (opens <= 4) {
      // The version, then the schema's read.
      const version = "@@S0\n'v'\n'3.45.0'\n\u001eRC:0\u001e\n";
      out.add(Uint8List.fromList(version.codeUnits));
      unawaited(out.close());
    } else {
      _waiting.add(out);
    }
    return (output: out.stream, write: (Uint8List _) {}, close: () {});
  }

  @override
  Future<void> dispose() async {
    gone = true;
    for (final out in _waiting) {
      out.addError(_closed);
      unawaited(out.close());
    }
    _waiting.clear();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a query still being read when the connection closes fails as a '
      'database error', () async {
    final secrets = InMemorySecretStore();
    await HostRepository(secrets).upsert(
      const HostProfile(id: 'h', label: 'box', host: 'a', username: 'me'),
    );
    final ssh = _Ssh();
    final session = await DbSession.open(
      const DbConnection(
        id: 'd',
        kind: DbKind.sqlite,
        hostId: 'h',
        port: 0,
        database: '/tmp/a.sqlite',
      ),
      secrets: secrets,
      transport: ssh,
    );
    final running = expectLater(session.sql!.run('SELECT 1'), _asDatabase);
    await Future<void>.delayed(Duration.zero);
    await session.close();
    await running;
    // And one asked for after it has gone.
    await expectLater(session.sql!.run('SELECT 1'), _asDatabase);
    await session.close();
  });

  test(
    'a database socket whose connection closes fails the same way',
    () async {
      final out = StreamController<Uint8List>();
      final wire = Wire((
        output: out.stream,
        input: StreamController<List<int>>(),
      ));
      final read = expectLater(wire.read(1), _asDatabase);
      out.addError(_closed);
      await read;
    },
  );
}
