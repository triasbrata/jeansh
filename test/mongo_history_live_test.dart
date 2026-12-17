import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/db/history/mongo_query_history.dart';
import 'package:sshbox/src/db/mongo.dart';
import 'package:sshbox/src/db/mongo_engine.dart';
import 'package:sshbox/src/db/mongo_json.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// Against a throwaway server, skipping where none listens:
/// `container run -d --name dbmongo-hist -p 127.0.0.1:57218:27017 mongo:7`
/// (JEANSH_MONGO_HIST_PORT).
void main() {
  const db = 'jeansh_hist_live';
  late MongoClient client;
  late MongoEngine engine;
  var up = false;

  setUpAll(() async {
    final port =
        int.tryParse(Platform.environment['JEANSH_MONGO_HIST_PORT'] ?? '') ??
        57218;
    Tunnel? t;
    try {
      final s = await Socket.connect(
        '127.0.0.1',
        port,
        timeout: const Duration(seconds: 2),
      );
      t = (output: s, input: s);
    } on SocketException {
      return;
    }
    up = true;
    client = await MongoClient.connect(t);
    engine = MongoEngine(
      (d, c) => client.command(d, c, typedLongs: true),
      authSource: 'admin',
    );
    await client.command(db, {'dropDatabase': 1});
    await engine.write(db, {
      'insert': 'orders',
      'documents': [
        for (var i = 1; i <= 40; i++)
          {'n': i, 'status': i.isEven ? 'done' : 'pending', 'total': i * 1000},
      ],
    });
  });

  tearDownAll(() async {
    if (up) {
      await client.command(db, {'dropDatabase': 1});
      await client.close();
    }
  });

  test('a recorded query, read back from the device, finds the same '
      'documents', () async {
    if (!up) return;
    SharedPreferences.setMockInitialValues({});
    final store = PrefsMongoQueryStore();
    final scope = mongoQueryScope('c1', db, 'orders');
    final q = MongoQuery(
      db: db,
      collection: 'orders',
      filter: parseJsonObject('{ status: "done", total: { \$gt: 10000 } }'),
      sort: parseJsonObject('{ n: -1 }'),
      size: 10,
    );
    final first = await engine.find(q);
    expect(first.documents, isNotEmpty);
    await store.record(
      scope,
      MongoSavedQuery(
        filter: jsonEncode(q.filter),
        sort: jsonEncode(q.sort),
        size: q.size,
      ),
    );
    final back = (await PrefsMongoQueryStore().recents(scope)).single.query;
    final again = await engine.find(
      MongoQuery(
        db: db,
        collection: 'orders',
        filter: parseJsonObject(back.filter),
        sort: parseJsonObject(back.sort),
        size: back.size!,
      ),
    );
    expect(again.documents.map((d) => d['n']), first.documents.map((d) => d['n']));
    expect(again.documents.first['n'], 40);
  });

  test('a query the server refuses is told apart from one that ran', () async {
    if (!up) return;
    await expectLater(
      engine.find(
        MongoQuery(
          db: db,
          collection: 'orders',
          filter: parseJsonObject('{ n: { \$nope: 1 } }'),
        ),
      ),
      throwsA(anything),
    );
  });
}
