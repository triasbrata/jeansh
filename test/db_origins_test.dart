import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/db/postgres.dart';
import 'package:sshbox/src/db/postgres_engine.dart';

List<int> _int(int v, int bytes) => [
  for (var i = bytes - 1; i >= 0; i--) v >> (8 * i) & 0xff,
];

List<int> _message(String type, List<int> body) => [
  type.codeUnitAt(0),
  ..._int(body.length + 4, 4),
  ...body,
];

/// A result of [fields], `(name, table, column)`, and [rows].
List<int> _result(List<(String, int, int)> fields, List<List<String>> rows) => [
  ..._message('T', [
    ..._int(fields.length, 2),
    for (final (name, table, column) in fields) ...[
      ...utf8.encode(name),
      0,
      ..._int(table, 4),
      ..._int(column, 2),
      ..._int(25, 4),
      ..._int(-1, 2),
      ..._int(-1, 4),
      ..._int(0, 2),
    ],
  ]),
  for (final row in rows)
    ..._message('D', [
      ..._int(row.length, 2),
      for (final v in row) ...[..._int(v.length, 4), ...utf8.encode(v)],
    ]),
  ..._message('C', [...utf8.encode('SELECT ${rows.length}'), 0]),
  ..._message('Z', utf8.encode('I')),
];

void main() {
  test('PostgreSQL says which column an alias is of, and an expression has '
      'none', () async {
    final answers = [
      // Signed in without a password.
      [..._message('R', _int(0, 4)), ..._message('Z', utf8.encode('I'))],
      _result(
        [('p', 16384, 2), ('one', 0, 0)],
        [
          ['hunter2', '1'],
        ],
      ),
      _result(
        [('attrelid', 1, 1), ('attnum', 1, 2), ('attname', 1, 3)],
        [
          ['16384', '2', 'password'],
        ],
      ),
      _result(
        [('one', 0, 0)],
        [
          ['1'],
        ],
      ),
    ];
    final server = StreamController<Uint8List>();
    final client = StreamController<List<int>>();
    final sent = <String>[];
    client.stream.listen((bytes) {
      sent.add(utf8.decode(bytes, allowMalformed: true));
      if (answers.isNotEmpty) {
        server.add(Uint8List.fromList(answers.removeAt(0)));
      }
    });
    final engine = PostgresEngine(
      await PostgresClient.connect(
        (output: server.stream, input: client.sink),
        user: 'u',
        password: '',
      ),
      redial: () async => throw StateError('not dialled'),
    );
    final aliased = (await engine.run('SELECT password AS p, 1 AS one FROM u'))
        .single;
    expect(aliased.originRefs, [(16384, 2), (0, 0)]);
    expect(await engine.originNames(aliased), ['password', '']);
    expect(sent.last, contains('IN ((16384,2))'));

    final plain = (await engine.run('SELECT 1 AS one')).single;
    final asked = sent.length;
    expect(await engine.originNames(plain), isEmpty);
    expect(sent, hasLength(asked));
  });
}
