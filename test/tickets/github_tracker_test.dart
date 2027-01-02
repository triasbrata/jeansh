import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/tickets/github_tracker.dart';
import 'package:sshbox/src/tickets/tracker.dart';

const _token = 'ghu_s3cretTokenOfRobin';
final _now = DateTime.utc(2027, 1, 2, 12);

typedef _Answer = ({int status, Object? body, Map<String, String> headers});

_Answer _ok(Object? body, [Map<String, String> headers = const {}]) =>
    (status: 200, body: body, headers: headers);

_Answer _status(
  int status, [
  Map<String, String> headers = const {},
  Object? body,
]) => (
  status: status,
  body: body ?? {'message': 'no: $_token'},
  headers: headers,
);

Map<String, Object?> _page(List<Object?> nodes, [String? next]) => {
  'pageInfo': {'hasNextPage': next != null, 'endCursor': next},
  'nodes': nodes,
};

Map<String, Object?> _board(
  String id, {
  List<String> linked = const [],
  String? linkedNext,
  bool closed = false,
}) => {
  'id': id,
  'title': 'Board $id',
  'url': 'https://github.com/orgs/acme/projects/1',
  'closed': closed,
  'repositories': _page([
    for (final name in linked) {'nameWithOwner': name},
  ], linkedNext),
};

_Answer _boards(
  List<Object?> nodes, {
  String kind = 'Organization',
  int? total,
  String? next,
}) => _ok({
  'data': {
    'repositoryOwner': {
      '__typename': kind,
      'projectsV2': {
        'totalCount': total ?? nodes.length,
        ..._page(nodes, next),
      },
    },
  },
});

Map<String, Object?> _issue(String repo, [String type = 'ISSUE']) => {
  'type': type,
  'content': {
    'repository': {'nameWithOwner': repo},
  },
};

_Answer _items(List<Object?> nodes, [String? next]) => _ok({
  'data': {
    'node': {'items': _page(nodes, next)},
  },
});

_Answer _labels(List<String> labels, {List<Object?>? types, String? next}) =>
    _ok({
      'data': {
        'repository': {
          'labels': _page([
            for (final name in labels) {'name': name},
          ], next),
          'issueTypes': types == null ? null : {'nodes': types},
        },
      },
    });

const _repo = Place(id: 'acme/web', name: 'acme/web');

void main() {
  late HttpServer server;
  late GitHubTracker tracker;
  late List<HttpRequest> requests;
  late List<String> bodies;

  /// What the server answers. A GraphQL request is given its variables.
  late FutureOr<_Answer> Function(String path, Map<String, dynamic> asked)
  answer;

  setUp(() async {
    requests = [];
    bodies = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests.add(request);
      final text = await utf8.decodeStream(request);
      bodies.add(text);
      final asked = request.method == 'POST'
          ? (jsonDecode(text) as Map<String, dynamic>)
          : <String, dynamic>{...request.uri.queryParameters};
      final reply = await answer(request.uri.path, asked);
      request.response.statusCode = reply.status;
      reply.headers.forEach(request.response.headers.set);
      final body = reply.body;
      request.response.write(body is String ? body : jsonEncode(body));
      await request.response.close();
    });
    tracker = GitHubTracker(
      address: Uri.parse('http://127.0.0.1:${server.port}'),
      token: () async => _token,
      now: () => _now,
    );
  });

  tearDown(() async {
    tracker.close();
    await server.close(force: true);
  });

  /// The error of [read], after checking that it says nothing secret.
  Future<TrackerException> failureOf(Future<Object?> Function() read) async {
    try {
      await read();
    } on TrackerException catch (e) {
      expect('$e', isNot(contains('s3cret')));
      return e;
    }
    fail('no error');
  }

  test('who am I, with the token on the request and only there', () async {
    answer = (_, _) => _ok({
      'data': {
        'viewer': {'id': 'U_1', 'login': 'robin-k'},
      },
    });
    final me = await tracker.whoAmI();
    expect((me.id, me.name), ('U_1', 'robin-k'));
    expect(requests.single.headers.value('authorization'), 'Bearer $_token');
    expect(requests.single.uri.toString(), '/graphql');
    expect(bodies.single, isNot(contains('s3cret')));
  });

  test('a path in the address is kept', () async {
    answer = (_, _) => _ok({
      'data': {
        'viewer': {'id': 'U_1', 'login': 'robin-k'},
      },
    });
    final under = GitHubTracker(
      address: Uri.parse('http://127.0.0.1:${server.port}/api/'),
      token: () async => _token,
    );
    addTearDown(under.close);
    await under.whoAmI();
    expect(requests.single.uri.path, '/api/graphql');
  });

  test('an address without https is refused', () {
    expect(
      () => GitHubTracker(
        address: Uri.parse('http://api.github.com'),
        token: () async => _token,
      ),
      throwsArgumentError,
    );
  });

  test(
    'more than 100 repositories, over two installations, are all there',
    () async {
      answer = (path, asked) {
        final page = int.parse(asked['page'] as String);
        expect(asked['per_page'], '100');
        switch (path) {
          case '/user/installations':
            return _ok({
              'total_count': 4,
              'installations': [
                {'id': 4},
                {'id': 1, 'suspended_at': null},
                {'id': 2},
                {'id': 3, 'suspended_at': '2027-01-01T00:00:00Z'},
              ],
            });
          case '/user/installations/1/repositories':
            return _ok({
              'total_count': 150,
              'repositories': [
                for (var i = (page - 1) * 100; i < page * 100 && i < 150; i++)
                  {'full_name': 'acme/r$i'},
              ],
            });
          case '/user/installations/2/repositories':
            return _ok({
              'total_count': 1,
              'repositories': [
                {'full_name': 'robin-k/notes'},
              ],
            });
        }
        // Installation 4 refuses.
        return _status(403);
      };
      final places = await tracker.places();
      expect(places, hasLength(151));
      expect(places.first.id, 'acme/r0');
      expect(places[149].id, 'acme/r149');
      expect(places.last.id, 'robin-k/notes');
      // The suspended one is not asked.
      expect(requests.map((r) => r.uri.path), isNot(contains(contains('/3/'))));
    },
  );

  test(
    'a board is listed once, whatever the number of its repositories',
    () async {
      answer = (_, asked) {
        final query = asked['query'] as String;
        final variables = asked['variables'] as Map<String, dynamic>;
        if (query.contains('repositoryOwner')) {
          expect((variables['owner'] as String).toLowerCase(), 'acme');
          return variables['after'] == null
              ? _boards(
                  [
                    _board(
                      'A',
                      linked: ['acme/web', 'acme/api'],
                      linkedNext: 'r2',
                    ),
                    _board('old', closed: true),
                  ],
                  total: 3,
                  next: 'p2',
                )
              : _boards([_board('B')], total: 3);
        }
        expect(variables, {'id': 'A', 'after': 'r2'});
        return _ok({
          'data': {
            'node': {
              'repositories': _page([
                {'nameWithOwner': 'acme/ios'},
              ]),
            },
          },
        });
      };
      final found = await tracker.boards(const [
        _repo,
        Place(id: 'acme/api', name: 'acme/api'),
        Place(id: 'Acme/ios', name: 'Acme/ios'),
      ]);
      expect(found.boards.map((b) => b.id), ['A', 'B']);
      expect(found.boards.first.places, ['acme/web', 'acme/api', 'acme/ios']);
      expect(found.boards.first.name, 'Board A');
      expect(found.boards.first.owner.toLowerCase(), 'acme');
      expect(found.boards.last.places, isEmpty);
      expect(found.unreadable, isEmpty);
      expect(requests, hasLength(3));
    },
  );

  test(
    'an organisation without a board has none and nothing unreadable',
    () async {
      answer = (_, _) => _boards([]);
      final found = await tracker.boards(const [_repo]);
      expect(found.boards, isEmpty);
      expect(found.unreadable, isEmpty);
    },
  );

  group('a board that cannot be read is said and does not stop the rest:', () {
    const mine = Place(id: 'robin-k/notes', name: 'robin-k/notes');
    const forbidden = {
      'type': 'FORBIDDEN',
      'message': 'Resource not accessible by integration',
    };
    final answers = <String, _Answer>{
      'an error and no data': _ok({
        'errors': [forbidden],
      }),
      'an error and null projects': _ok({
        'data': {
          'repositoryOwner': {'__typename': 'User', 'projectsV2': null},
        },
        'errors': [forbidden],
      }),
      'null in the list': _ok({
        'data': {
          'repositoryOwner': {
            '__typename': 'User',
            'projectsV2': {
              'totalCount': 1,
              ..._page([null]),
            },
          },
        },
        'errors': [forbidden],
      }),
      'fewer than counted': _boards([], kind: 'User', total: 1),
    };
    for (final MapEntry(key: name, value: reply) in answers.entries) {
      test(name, () async {
        answer = (_, asked) => (asked['variables'] as Map)['owner'] == 'robin-k'
            ? reply
            : _boards([_board('A')]);
        final found = await tracker.boards(const [mine, _repo]);
        expect(found.boards.map((b) => b.id), ['A']);
        expect(found.unreadable.map((u) => (u.owner, u.refused)), [
          ('robin-k', true),
        ]);
      });
    }

    test('an empty list for a person may be a refusal', () async {
      answer = (_, _) => _boards([], kind: 'User');
      final found = await tracker.boards(const [mine]);
      expect(found.unreadable.map((u) => (u.owner, u.refused)), [
        ('robin-k', false),
      ]);
    });
  });

  test(
    'the states of a board are the options of Status, with their ids',
    () async {
      answer = (_, _) => _ok({
        'data': {
          'node': {
            'id': 'A',
            'field': {
              'options': [
                {'id': 'f75', 'name': 'Todo'},
                {'id': '47f', 'name': 'In Progress'},
              ],
            },
          },
        },
      });
      final states = await tracker.states(const Board(id: 'A'));
      expect(states.map((s) => (s.id, s.name)), [
        ('f75', 'Todo'),
        ('47f', 'In Progress'),
      ]);
    },
  );

  test(
    'a board without Status, or with one of another kind, has no states',
    () async {
      for (final field in [null, <String, Object?>{}]) {
        answer = (_, _) => _ok({
          'data': {
            'node': {'id': 'A', 'field': field},
          },
        });
        expect(await tracker.states(const Board(id: 'A')), isEmpty);
      }
    },
  );

  test('a board that is gone or not mine is no access', () async {
    for (final reply in [
      _ok({
        'data': {'node': null},
        'errors': [
          {'type': 'NOT_FOUND', 'message': 'Could not resolve to a node'},
        ],
      }),
      _ok({
        'errors': [
          {'type': 'INSUFFICIENT_SCOPES', 'message': 'not been granted'},
        ],
      }),
      // A node that is no board.
      _ok({
        'data': {'node': <String, Object?>{}},
      }),
    ]) {
      answer = (_, _) => reply;
      expect(
        await failureOf(() => tracker.states(const Board(id: 'A'))),
        isA<TrackerNoAccess>(),
      );
      expect(
        await failureOf(() => tracker.placesOf(const Board(id: 'A'))),
        isA<TrackerNoAccess>(),
      );
    }
  });

  test(
    'items of three repositories are counted, and the hidden ones',
    () async {
      answer = (_, asked) => (asked['variables'] as Map)['after'] == null
          ? _ok({
              'data': {
                'node': {
                  'items': _page([
                    _issue('acme/web'),
                    _issue('acme/api'),
                    _issue('acme/web', 'PULL_REQUEST'),
                    {'type': 'REDACTED', 'content': null},
                    // A repository the app is not installed in, both ways.
                    {'type': 'ISSUE', 'content': null},
                    null,
                    {'type': 'DRAFT_ISSUE', 'content': <String, Object?>{}},
                  ], 'i2'),
                },
              },
              'errors': [
                {'type': 'FORBIDDEN', 'message': 'Resource not accessible'},
              ],
            })
          : _items([_issue('other/lib')]);
      final found = await tracker.placesOf(const Board(id: 'A'));
      expect(found.places, {'acme/web': 2, 'acme/api': 1, 'other/lib': 1});
      expect(found.hidden, 3);
      expect(found.complete, isTrue);
    },
  );

  test(
    'at most 500 items are read, and the answer says there are more',
    () async {
      var pages = 0;
      answer = (_, _) {
        pages++;
        return _items(List.filled(100, _issue('acme/web')), 'next$pages');
      };
      final found = await tracker.placesOf(const Board(id: 'A'));
      expect(pages, 5);
      expect(found.places, {'acme/web': 500});
      expect(found.complete, isFalse);
    },
  );

  group('what an epic is', () {
    _Answer repositories(String path, Map<String, dynamic> asked) {
      if ((asked['query'] as String).contains('items(')) {
        return _items([_issue('acme/api'), _issue('acme/secret')]);
      }
      final variables = asked['variables'] as Map<String, dynamic>;
      return switch (variables['name']) {
        'web' =>
          variables['after'] == null
              ? _labels(['bug'], types: [], next: 'l2')
              : _labels(
                  ['Epic'],
                  types: [
                    {'name': 'EPIC', 'isEnabled': true},
                  ],
                ),
        'api' => _labels(
          ['bug'],
          types: [
            {'name': 'Bug', 'isEnabled': true},
            {'name': 'Epic', 'isEnabled': false},
          ],
        ),
        'ios' => _labels(['epic']),
        _ => _ok({
          'data': {'repository': null},
          'errors': [
            {'type': 'NOT_FOUND', 'message': 'Could not resolve'},
          ],
        }),
      };
    }

    test('one answer for each repository of the board', () async {
      answer = repositories;
      final found = await tracker.epicChoices(
        const Board(id: 'A', places: ['acme/web', 'acme/ios']),
      );
      expect(found.map((c) => c.place), ['acme/web', 'acme/ios', 'acme/api']);
      final [web, ios, api] = found;
      expect(web.choices, const [EpicLabel('bug'), EpicLabel('Epic')]);
      expect(web.filled, const EpicLabel('Epic'));
      expect(web.ownType, isTrue);
      expect(ios.filled, const EpicLabel('epic'));
      expect(ios.ownType, isFalse);
      expect(api.choices, const [EpicLabel('bug')]);
      expect(api.filled, const NoEpicRule());
      expect(api.ownType, isFalse);
    });

    test('no board asks only its repository', () async {
      answer = repositories;
      final found = await tracker.epicChoices(
        const Board(id: '', places: ['acme/ios']),
      );
      expect(found.single.filled, const EpicLabel('epic'));
      expect(requests, hasLength(1));
      expect(await tracker.states(const Board(id: '')), isEmpty);
      expect(
        (await tracker.placesOf(const Board(id: '', places: ['a/b']))).places,
        {'a/b': 0},
      );
      expect(requests, hasLength(1));
    });
  });

  group('errors have their type:', () {
    Future<TrackerException> of(_Answer reply) {
      answer = (_, _) => reply;
      return failureOf(tracker.whoAmI);
    }

    test('401 is sign in again', () async {
      expect(await of(_status(401)), isA<TrackerSignInAgain>());
    });

    test('403 and 404 are no access', () async {
      expect(await of(_status(403)), isA<TrackerNoAccess>());
      expect(await of(_status(404)), isA<TrackerNoAccess>());
    });

    test('the hourly limit, with the time to try again', () async {
      final reset = _now.add(const Duration(minutes: 20));
      final headers = {
        'x-ratelimit-remaining': '0',
        'x-ratelimit-reset': '${reset.millisecondsSinceEpoch ~/ 1000}',
      };
      for (final reply in [
        _status(403, headers),
        _status(429, headers),
        // GraphQL answers 200.
        _ok({
          'errors': [
            {'type': 'RATE_LIMITED', 'message': 'API rate limit exceeded'},
          ],
        }, headers),
      ]) {
        final error = await of(reply) as TrackerRateLimited;
        expect(
          error.retryAt.isAtSameMomentAs(reset),
          isTrue,
          reason: '${error.retryAt}',
        );
      }
    });

    test('a secondary limit waits as long as it says, else a minute', () async {
      for (final (reply, seconds) in [
        (_status(403, {'retry-after': '90'}), 90),
        (_status(429), 60),
        (
          _status(403, {}, {'message': 'You exceeded a secondary rate limit'}),
          60,
        ),
      ]) {
        final error = await of(reply) as TrackerRateLimited;
        expect(error.retryAt, _now.add(Duration(seconds: seconds)));
      }
    });

    test('another status, broken JSON and another shape are "other"', () async {
      expect((await of(_status(502)) as TrackerFailed).status, 502);
      expect(await of(_ok('{"data": $_token')), isA<TrackerFailed>());
      expect(await of(_ok('[]')), isA<TrackerFailed>());
      expect(
        await of(_ok({'data': <String, Object?>{}})),
        isA<TrackerFailed>(),
      );
      expect(
        await of(
          _ok({
            'errors': [
              {'message': 'Something went wrong with $_token'},
            ],
          }),
        ),
        isA<TrackerFailed>(),
      );
    });

    test(
      'a redirect is not followed, so the token goes nowhere else',
      () async {
        expect(
          await of(
            _status(302, {'location': 'http://127.0.0.1:${server.port}/b'}),
          ),
          isA<TrackerFailed>(),
        );
        answer = (_, _) => _status(301, {'location': '/b'});
        await failureOf(tracker.places);
        expect(requests.map((r) => r.uri.path), isNot(contains('/b')));
      },
    );

    test('a cut connection is offline', () async {
      final cut = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      cut.listen((socket) {
        socket.listen((_) {
          socket.write('HTTP/1.1 200 OK\r\ncontent-length: 500\r\n\r\n{"data"');
          socket.flush().then((_) => socket.destroy());
        });
      });
      addTearDown(cut.close);
      final to = GitHubTracker(
        address: Uri.parse('http://127.0.0.1:${cut.port}'),
        token: () async => _token,
      );
      addTearDown(to.close);
      expect(await failureOf(to.whoAmI), isA<TrackerOffline>());
    });

    test('no server is offline', () async {
      await server.close(force: true);
      expect(await failureOf(tracker.whoAmI), isA<TrackerOffline>());
    });

    test('no answer in time is offline', () async {
      final held = Completer<_Answer>();
      addTearDown(() => held.complete(_status(500)));
      answer = (_, _) => held.future;
      final slow = GitHubTracker(
        address: Uri.parse('http://127.0.0.1:${server.port}'),
        token: () async => _token,
        answerLimit: const Duration(milliseconds: 100),
      );
      addTearDown(slow.close);
      expect(await failureOf(slow.whoAmI), isA<TrackerOffline>());
    });

    test('a token that cannot be had or sent is not repeated', () async {
      answer = (_, _) => _status(500);
      for (final (token, type) in [
        (() async => '', isA<TrackerSignInAgain>()),
        (() async => throw StateError(_token), isA<TrackerSignInAgain>()),
        (() async => throw const TrackerOffline(), isA<TrackerOffline>()),
        // No header can hold a line break; what Dart throws holds the value.
        (() async => '$_token\nx', isA<TrackerFailed>()),
      ]) {
        final with_ = GitHubTracker(
          address: Uri.parse('http://127.0.0.1:${server.port}'),
          token: token,
        );
        addTearDown(with_.close);
        expect(await failureOf(with_.whoAmI), type);
      }
      expect(requests, isEmpty);
    });
  });
}
