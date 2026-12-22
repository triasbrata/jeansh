import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/db_links.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/session/terminal_session.dart';

class _Session extends DbSession {
  _Session([this.ssh]);

  final ValueNotifier<SessionStatus>? ssh;
  var closed = 0;

  @override
  ValueListenable<SessionStatus>? get sshStatus => ssh;
  @override
  String get hint => '';
  @override
  Future<Map<String, List<DbObject>>> objects(
    String filter, {
    String? type,
  }) async => {};
  @override
  Future<String> queryFor(String group, String name) async => '';
  @override
  Future<DbResult> run(String query) async => const DbResult();
  @override
  Future<void> close() async => closed++;
}

void main() {
  late DbLinks links;
  var told = 0;
  setUp(() {
    told = 0;
    links = DbLinks()..addListener(() => told++);
  });

  test('one connection, asked for twice, is dialled once', () async {
    final up = Completer<DbSession>();
    var dialled = 0;
    Future<DbSession> dial(void Function(Uri) _) {
      dialled++;
      return up.future;
    }

    final first = links.connect('a', dial);
    expect(links.of('a').state, DbLinkState.connecting);
    await links.connect('a', dial);
    final session = _Session();
    up.complete(session);
    await first;
    await links.connect('a', dial);
    expect(dialled, 1);
    expect(links.of('a').session, session);
    expect(links.of('a').state, DbLinkState.on);
    expect(links.of('a').dropped, isFalse);
    expect(links.of('b').state, DbLinkState.off);
    expect(told, 2);
  });

  test('a connect let go before it ends leaves nothing open', () async {
    final up = Completer<DbSession>();
    void Function(Uri)? signIn;
    final connect = links.connect('a', (onSignIn) {
      signIn = onSignIn;
      return up.future;
    });
    signIn!(Uri.parse('https://one.example'));
    expect(links.of('a').signIn, Uri.parse('https://one.example'));
    links.disconnect('a');
    expect(links.of('a').state, DbLinkState.off);
    expect(links.of('a').signIn, isNull);
    signIn!(Uri.parse('https://late.example'));
    expect(links.of('a').signIn, isNull);
    final session = _Session();
    up.complete(session);
    await connect;
    expect(session.closed, 1);
    expect(links.of('a').session, isNull);
  });

  test('a failure let go of is not said, and one kept is', () async {
    final late = Completer<DbSession>();
    final connect = links.connect('a', (_) => late.future);
    links.disconnect('a');
    late.completeError(const DbException('refused'));
    await connect;
    expect(links.of('a').state, DbLinkState.off);
    expect(links.of('a').error, isNull);

    await links.connect('a', (_) async => throw const DbException('refused'));
    expect(links.of('a').state, DbLinkState.failed);
    expect('${links.of('a').error}', 'refused');
    // Asked again, it dials again.
    await links.connect('a', (_) async => _Session());
    expect(links.of('a').state, DbLinkState.on);
    expect(links.of('a').error, isNull);
  });

  test('a connection that drops is let go and marked so', () async {
    final ssh = ValueNotifier(SessionStatus.connected);
    final session = _Session(ssh);
    await links.connect('a', (_) async => session);
    ssh.value = SessionStatus.connecting;
    expect(links.of('a').state, DbLinkState.on);
    ssh.value = SessionStatus.closed;
    expect(links.of('a').state, DbLinkState.off);
    expect(links.of('a').dropped, isTrue);
    expect(session.closed, 1);
    // Heard no more.
    final before = told;
    ssh.value = SessionStatus.failed;
    expect(told, before);
    links.disconnect('a');
    expect(links.of('a').dropped, isFalse);
  });

  test('one that is already down when it arrives is not kept', () async {
    final session = _Session(ValueNotifier(SessionStatus.failed));
    await links.connect('a', (_) async => session);
    expect(links.of('a').state, DbLinkState.off);
    expect(links.of('a').dropped, isTrue);
    expect(session.closed, 1);
  });

  test('closing all, or the window, closes every connection', () async {
    final one = _Session(), two = _Session();
    await links.connect('a', (_) async => one);
    await links.connect('b', (_) async => two);
    links.closeAll();
    expect([one.closed, two.closed], [1, 1]);
    links.disconnect('never asked for');

    final three = _Session();
    await links.connect('a', (_) async => three);
    links.dispose();
    expect(three.closed, 1);
  });
}
