import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/db/mongo_engine.dart';
import 'package:sshbox/src/db/redis_ops.dart';
import 'package:sshbox/src/db/redis.dart';
import 'package:sshbox/src/session/session_manager.dart' show DbShow;
import 'package:sshbox/src/ui/db_browser_page.dart';

import 'support/fake_mongo.dart';

class _NoClient implements RedisClient {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Two string keys and nothing else.
class _Keys extends RedisOps {
  _Keys() : super(_NoClient());

  final asked = <String>[];

  @override
  Future<RedisPage<String>> scan({
    String cursor = '0',
    String match = '*',
    String? type,
    int count = 500,
  }) async => (cursor: '0', items: ['session:1', 'session:2']);
  @override
  Future<List<String>> types(List<String> keys) async => [
    for (final _ in keys) 'string',
  ];
  @override
  Future<int> dbSize() async => 2;
  @override
  Future<RedisKeyInfo> info(String key) async =>
      (type: 'string', ttlMs: null, bytes: 8, length: 1);
  @override
  Future<String?> getString(String key) async {
    asked.add(key);
    return 'value of $key';
  }
}

class _Session extends DbSession {
  _Session({this.documents, this.keys});

  final MongoEngine? documents;
  final _Keys? keys;

  @override
  MongoEngine? get mongo => documents;
  @override
  RedisOps? get redis => keys;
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
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _page(
  WidgetTester tester,
  DbKind kind,
  ValueNotifier<DbShow?> show,
  Future<DbSession> session,
) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(1300, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: DbBrowserPage(
          db: DbConnection(id: 'd', kind: kind, hostId: 'h', port: 1),
          title: 'd',
          show: show,
          open: (
            db, {
            required confirmHostKey,
            required onSignIn,
            required askSecret,
          }) => session,
        ),
      ),
    ),
  );
  await _settle(tester);
}

void main() {
  testWidgets('a collection asked for before the connection is up is shown '
      'once it is', (tester) async {
    final server = FakeMongo({
      'app': {
        'posts': [
          {'_id': 1, 'title': 'first post'},
        ],
        'users': [],
      },
    });
    final show = ValueNotifier<DbShow?>((group: 'app', name: 'posts'));
    final up = Completer<DbSession>();
    await _page(tester, DbKind.mongo, show, up.future);
    expect(show.value, isNotNull);

    up.complete(
      _Session(documents: MongoEngine(server.run, authSource: 'admin')),
    );
    await _settle(tester);
    expect(find.textContaining('first post'), findsWidgets);
    expect(show.value, isNull);

    // Asked again of the page that is up.
    show.value = (group: 'app', name: 'users');
    await _settle(tester);
    expect(show.value, isNull);
    expect(server.log.map((c) => c.$2['find']), contains('users'));
  });

  testWidgets('a key asked for is the one shown', (tester) async {
    final keys = _Keys();
    final show = ValueNotifier<DbShow?>(null);
    await _page(tester, DbKind.redis, show, Future.value(_Session(keys: keys)));
    expect(keys.asked, isEmpty);
    show.value = (group: '', name: 'session:2');
    await _settle(tester);
    expect(keys.asked, ['session:2']);
    expect(find.textContaining('value of session:2'), findsWidgets);
    expect(show.value, isNull);
  });
}
