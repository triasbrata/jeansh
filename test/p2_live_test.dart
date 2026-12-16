import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/mongo.dart';
import 'package:sshbox/src/db/mongo_engine.dart';
import 'package:sshbox/src/db/mongo_schema.dart';
import 'package:sshbox/src/db/redis.dart';
import 'package:sshbox/src/db/redis_ops.dart';
import 'package:sshbox/src/db/redis_stream.dart';
import 'package:sshbox/src/db/wire.dart' show DbException;
import 'package:sshbox/src/session/terminal_session.dart';

/// Against throwaway servers, skipping where none listens:
/// `container run -d --name dbmongo-p2 -p 127.0.0.1:57217:27017 mongo:7`
/// (JEANSH_MONGO_P2_PORT) and
/// `container run -d --name dbredis-p2 -p 127.0.0.1:56417:6379 redis:7`
/// (JEANSH_REDIS_P2_PORT).
Future<Tunnel?> _dial(int port) async {
  try {
    final s = await Socket.connect(
      '127.0.0.1',
      port,
      timeout: const Duration(seconds: 2),
    );
    return (output: s, input: s);
  } on SocketException {
    return null;
  }
}

int _port(String env, int d) =>
    int.tryParse(Platform.environment[env] ?? '') ?? d;

void main() {
  group('MongoDB: schema sample and stage previews', () {
    const db = 'jeansh_p2_live';
    late MongoClient client;
    late MongoEngine engine;
    var up = false;

    setUpAll(() async {
      final t = await _dial(_port('JEANSH_MONGO_P2_PORT', 57217));
      if (t == null) return;
      up = true;
      client = await MongoClient.connect(t);
      engine = MongoEngine(
        (d, c) => client.command(d, c, typedLongs: true),
        authSource: 'admin',
      );
      await client.command(db, {'dropDatabase': 1});
      await engine.write(db, {
        'insert': 'users',
        'documents': [
          for (var i = 1; i <= 40; i++)
            {
              'name': 'U$i',
              if (i % 10 != 0) 'email': 'u$i@x.id',
              'plan': i <= 30 ? 'free' : 'pro',
              'createdAt': i == 1
                  ? 'yesterday'
                  : {
                      r'$date':
                          '2026-01-${i.toString().padLeft(2, '0')}T00:00:00Z',
                    },
              'visits': i,
            },
        ],
      });
    });

    tearDownAll(() async {
      if (!up) return;
      await client.command(db, {'dropDatabase': 1});
      await client.close();
    });

    test('the sample is read into types, values and missing', () async {
      if (!up) return markTestSkipped('no MongoDB');
      final docs = await engine.sample(db, 'users', size: 1000);
      expect(docs, hasLength(40));
      final r = analyzeSchema(docs);
      final f = {for (final f in r.fields) f.path: f};
      expect(f['_id']!.types, {'ObjectId': 40});
      expect(f['email']!.missing, 4);
      expect(f['createdAt']!.types, {'date': 39, 'string': 1});
      expect(f['plan']!.segments.map((s) => (s.label, s.count)), [
        ('"free"', 30),
        ('"pro"', 10),
      ]);
      // A smaller sample is smaller.
      expect(await engine.sample(db, 'users', size: 7), hasLength(7));
    });

    test('a slice filter finds exactly what it counted', () async {
      if (!up) return markTestSkipped('no MongoDB');
      final r = analyzeSchema(await engine.sample(db, 'users'));
      final f = {for (final f in r.fields) f.path: f};
      Future<int> count(Map<String, Object?> filter) async =>
          (await engine.find(
            MongoQuery(db: db, collection: 'users', filter: filter),
          )).total!;
      expect(await count(f['email']!.missingFilter), 4);
      expect(await count(f['createdAt']!.segments.first.filter), 39);
      expect(await count(f['createdAt']!.segments.last.filter), 1);
      expect(await count(f['plan']!.segments.first.filter), 30);
    });

    test('a stage preview is the pipeline up to it, with a limit, and a bad '
        'stage says why', () async {
      if (!up) return markTestSkipped('no MongoDB');
      Future<MongoCommandResult> upTo(List<Map<String, Object?>> stages) =>
          engine.runCommand(db, {
            'aggregate': 'users',
            'pipeline': [
              ...stages,
              {r'$limit': 20},
            ],
            'cursor': <String, Object?>{},
            'maxTimeMS': 10000,
            r'$db': db,
          });
      final match = {
        r'$match': {'plan': 'free'},
      };
      expect((await upTo([match])).documents, hasLength(20));
      expect(
        (await upTo([
          match,
          {r'$count': 'n'},
        ])).documents.single['n'],
        30,
      );
      await expectLater(
        upTo([
          match,
          {r'$nope': 1},
        ]),
        throwsA(
          isA<DbException>().having(
            (e) => e.message,
            'message',
            contains(r'$nope'),
          ),
        ),
      );
    });
  });

  group('Redis: streams', () {
    late RedisClient client;
    late RedisOps ops;
    var up = false;
    const key = 'p2:jobs';

    setUpAll(() async {
      final t = await _dial(_port('JEANSH_REDIS_P2_PORT', 56417));
      if (t == null) return;
      up = true;
      client = await RedisClient.connect(t);
      ops = RedisOps(client);
      await client.command(['DEL', key]);
      for (var i = 1; i <= 120; i++) {
        await client.command([
          'XADD',
          key,
          '1700000000000-$i',
          'job',
          i.isEven ? 'refund' : 'invoice',
          'n',
          '$i',
        ]);
      }
      await client.command(['XGROUP', 'CREATE', key, 'workers', '0']);
      // worker-1 reads 3 and acknowledges none; worker-2 reads 2.
      await client.command([
        'XREADGROUP',
        'GROUP',
        'workers',
        'worker-1',
        'COUNT',
        '3',
        'STREAMS',
        key,
        '>',
      ]);
      await client.command([
        'XREADGROUP',
        'GROUP',
        'workers',
        'worker-2',
        'COUNT',
        '2',
        'STREAMS',
        key,
        '>',
      ]);
    });

    tearDownAll(() async {
      if (!up) return;
      await client.command(['DEL', key]);
      await client.close();
    });

    test('entries page by id with no gap and no repeat', () async {
      if (!up) return markTestSkipped('no Redis');
      expect(await ops.streamLength(key), 120);
      final seen = <String>[];
      var start = '-';
      for (;;) {
        final page = await ops.streamPage(key, start: start, count: 50);
        seen.addAll(page.entries.map((e) => e.id));
        if (page.next == null) break;
        start = page.next!;
      }
      expect(seen, hasLength(120));
      expect(seen.toSet(), hasLength(120));
      expect(seen.first, '1700000000000-1');
      expect(seen.last, '1700000000000-120');
      final first = (await ops.streamPage(key, count: 1)).entries.single;
      expect(first.fields, [('job', 'invoice'), ('n', '1')]);
    });

    test('groups, consumers and pending read as the server has them', () async {
      if (!up) return markTestSkipped('no Redis');
      final g = (await ops.streamGroups(key)).single;
      expect((g.name, g.consumers, g.pending), ('workers', 2, 5));
      final cs = {
        for (final c in await ops.streamConsumers(key, 'workers')) c.name: c,
      };
      expect(cs['worker-1']!.pending, 3);
      expect(cs['worker-2']!.pending, 2);
      final p = await ops.streamPending(key, 'workers');
      expect(p, hasLength(5));
      expect(p.first.consumer, 'worker-1');
      expect(p.first.deliveries, 1);
    });

    test('XCLAIM moves an entry, XACK clears it, XDEL removes it', () async {
      if (!up) return markTestSkipped('no Redis');
      final p = await ops.streamPending(key, 'workers');
      final one = p.firstWhere((e) => e.consumer == 'worker-1');
      await ops.exec([
        xclaimCommand(key, 'workers', 'worker-2', [one.id]),
      ]);
      final after = await ops.streamPending(key, 'workers');
      expect(after.firstWhere((e) => e.id == one.id).consumer, 'worker-2');
      expect(after.firstWhere((e) => e.id == one.id).deliveries, 2);

      await ops.exec([
        xackCommand(key, 'workers', [one.id]),
      ]);
      expect(
        (await ops.streamPending(key, 'workers')).any((e) => e.id == one.id),
        isFalse,
      );

      final gone = (await ops.streamPage(
        key,
        start: '-',
        count: 1,
      )).entries.single.id;
      await ops.exec([
        xdelCommand(key, [gone]),
      ]);
      expect(await ops.streamLength(key), 119);
      expect(
        (await ops.streamPage(key, count: 1)).entries.single.id,
        isNot(gone),
      );
    });
  });
}
