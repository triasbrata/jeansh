import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'tracker.dart';

typedef _Json = Map<String, dynamic>;

/// Items of a board that are read to find its repositories.
const _maxItems = 500;

const _boardFields = '''
id title url closed
repositories(first: 100) { pageInfo { hasNextPage endCursor } nodes { nameWithOwner } }
''';

const _viewerQuery = 'query { viewer { id login } }';

const _boardsQuery =
    '''
query(\$owner: String!, \$after: String) {
  repositoryOwner(login: \$owner) {
    __typename
    ... on ProjectV2Owner {
      projectsV2(first: 100, after: \$after) {
        totalCount
        pageInfo { hasNextPage endCursor }
        nodes { $_boardFields }
      }
    }
  }
}''';

const _linkedQuery = r'''
query($id: ID!, $after: String) {
  node(id: $id) {
    ... on ProjectV2 {
      repositories(first: 100, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes { nameWithOwner }
      }
    }
  }
}''';

const _statesQuery = r'''
query($id: ID!) {
  node(id: $id) {
    ... on ProjectV2 {
      id
      field(name: "Status") {
        ... on ProjectV2SingleSelectField { options { id name } }
      }
    }
  }
}''';

const _itemsQuery = r'''
query($id: ID!, $after: String) {
  node(id: $id) {
    ... on ProjectV2 {
      items(first: 100, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes {
          type
          content {
            ... on Issue { repository { nameWithOwner } }
            ... on PullRequest { repository { nameWithOwner } }
          }
        }
      }
    }
  }
}''';

const _labelsQuery = r'''
query($owner: String!, $name: String!, $after: String) {
  repository(owner: $owner, name: $name) {
    labels(first: 100, after: $after) {
      pageInfo { hasNextPage endCursor }
      nodes { name }
    }
    issueTypes(first: 100) { nodes { name isEnabled } }
  }
}''';

/// GitHub through its documented REST and GraphQL APIs, for the user token of
/// a GitHub App. A place is a repository, its id `owner/repo`; a board is a
/// GitHub Project.
class GitHubTracker implements Tracker {
  /// [address] is the API's, `https://api.github.com`. [connectLimit] is for
  /// reaching it, [answerLimit] for one whole request, and as long again for
  /// [token].
  GitHubTracker({
    required this.address,
    required this.token,
    Duration connectLimit = const Duration(seconds: 10),
    this.answerLimit = const Duration(seconds: 15),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       _http = HttpClient()..connectionTimeout = connectLimit {
    // The token goes over the network only encrypted.
    if (address.scheme != 'https' &&
        !const ['127.0.0.1', '::1', 'localhost'].contains(address.host)) {
      throw ArgumentError('The tracker address must be https.');
    }
    // Only tells a refused certificate from a handshake that was cut.
    _http.badCertificateCallback = (_, _, _) {
      _refused++;
      return false;
    };
  }

  /// Certificates refused so far.
  int _refused = 0;

  final Uri address;
  final TrackerToken token;
  final Duration answerLimit;
  final DateTime Function() _now;
  final HttpClient _http;

  @override
  void close() => _http.close(force: true);

  @override
  Future<TrackerUser> whoAmI() => _read(() async {
    final viewer = (await _graphql(_viewerQuery, const {}))['viewer'] as _Json;
    return TrackerUser(
      id: viewer['id'] as String,
      name: viewer['login'] as String,
    );
  });

  @override
  Future<PlaceList> places() => _read(() async {
    final places = <String, Place>{};
    final unreadable = <String>[];
    await for (final installation in _pages(
      'user/installations',
      'installations',
    )) {
      final account = installation['account'] as _Json?;
      final owner =
          (account?['login'] ?? account?['slug'] ?? '${installation['id']}')
              as String;
      // A suspended installation refuses every request.
      if (installation['suspended_at'] != null) {
        unreadable.add(owner);
        continue;
      }
      try {
        await for (final repo in _pages(
          'user/installations/${installation['id'] as int}/repositories',
          'repositories',
        )) {
          final name = repo['full_name'] as String;
          places[placeKey(name)] = Place(id: name, name: name);
        }
      } on TrackerNoAccess {
        // One account that refuses (single sign-on, say) leaves the others.
        unreadable.add(owner);
      }
    }
    return PlaceList(places: [...places.values], unreadable: unreadable);
  });

  @override
  Future<BoardList> boards(Iterable<Place> places) => _read(() async {
    final owners = <String, String>{};
    for (final place in places) {
      final owner = place.id.split('/').first;
      owners.putIfAbsent(placeKey(owner), () => owner);
    }
    final boards = <String, Board>{};
    final unreadable = <UnreadableBoards>[];
    for (final owner in owners.values) {
      try {
        await _boardsOf(owner, boards, unreadable);
      } on TrackerNoAccess {
        unreadable.add(UnreadableBoards(owner, refused: true));
      }
    }
    return BoardList(boards: [...boards.values], unreadable: unreadable);
  });

  Future<void> _boardsOf(
    String owner,
    Map<String, Board> boards,
    List<UnreadableBoards> unreadable,
  ) async {
    String? after;
    var seen = 0;
    var total = 0;
    var person = false;
    do {
      final data = await _graphql(_boardsQuery, {
        'owner': owner,
        'after': after,
      }, partial: true);
      final found = data['repositoryOwner'] as _Json?;
      final projects = found?['projectsV2'] as _Json?;
      if (projects == null) throw const TrackerNoAccess();
      person = found!['__typename'] == 'User';
      total = projects['totalCount'] as int;
      for (final board in (projects['nodes'] as List).whereType<_Json>()) {
        seen++;
        if (board['closed'] == true) continue;
        final id = board['id'] as String;
        boards[id] = Board(
          id: id,
          name: board['title'] as String,
          owner: owner,
          url: board['url'] as String,
          places: await _linked(id, board['repositories'] as _Json?),
        );
      }
      after = _next(projects);
    } while (after != null);
    if (seen < total) {
      unreadable.add(UnreadableBoards(owner, refused: true));
    } else if (person && total == 0) {
      // GitHub names Projects permissions for organisations only, so a GitHub
      // App may get an empty list for a person who has boards.
      unreadable.add(UnreadableBoards(owner, refused: false));
    }
  }

  /// The repositories a board is linked to, from its first page on.
  Future<List<String>> _linked(String id, _Json? page) async {
    final names = <String>[];
    while (page != null) {
      for (final repo in (page['nodes'] as List).whereType<_Json>()) {
        names.add(repo['nameWithOwner'] as String);
      }
      final after = _next(page);
      if (after == null) break;
      final data = await _graphql(_linkedQuery, {
        'id': id,
        'after': after,
      }, partial: true);
      page = (data['node'] as _Json?)?['repositories'] as _Json?;
    }
    return names;
  }

  @override
  Future<List<BoardState>> states(Board board) => _read(() async {
    if (board.id.isEmpty) return const [];
    final data = await _graphql(_statesQuery, {'id': board.id});
    final project = data['node'] as _Json?;
    if (project?['id'] == null) throw const TrackerNoAccess();
    // No field Status, or one of another kind, which has no options.
    final options = (project!['field'] as _Json?)?['options'] as List?;
    return [
      for (final option in (options ?? const []).cast<_Json>())
        BoardState(id: option['id'] as String, name: option['name'] as String),
    ];
  });

  @override
  Future<BoardPlaces> placesOf(Board board) => _read(() async {
    if (board.id.isEmpty) {
      return BoardPlaces(
        places: {for (final place in _once(board.places)) place: 0},
      );
    }
    final places = <String, int>{};
    final spelled = <String, String>{};
    var hidden = 0;
    var read = 0;
    String? after;
    do {
      final data = await _graphql(_itemsQuery, {
        'id': board.id,
        'after': after,
      }, partial: true);
      final items = (data['node'] as _Json?)?['items'] as _Json?;
      if (items == null) throw const TrackerNoAccess();
      for (final item in (items['nodes'] as List).cast<_Json?>()) {
        read++;
        // A draft is in no repository.
        if (item?['type'] == 'DRAFT_ISSUE') continue;
        final content = item?['content'] as _Json?;
        final repo = (content?['repository'] as _Json?)?['nameWithOwner'];
        if (item?['type'] == 'REDACTED' || repo is! String) {
          hidden++;
        } else {
          final name = spelled.putIfAbsent(placeKey(repo), () => repo);
          places[name] = (places[name] ?? 0) + 1;
        }
      }
      after = _next(items);
    } while (after != null && read < _maxItems);
    return BoardPlaces(places: places, hidden: hidden, complete: after == null);
  });

  @override
  Future<List<EpicChoices>> epicChoices(Board board) => _read(() async {
    final repos = _once([
      ...board.places,
      if (board.id.isNotEmpty) ...(await placesOf(board)).places.keys,
    ]);
    final answers = <EpicChoices>[];
    for (final repo in repos) {
      try {
        answers.add(await _choicesOf(repo));
      } on TrackerNoAccess {
        answers.add(EpicChoices(place: repo, readable: false));
      }
    }
    return answers;
  });

  /// Each place once, as it was first spelled.
  Iterable<String> _once(Iterable<String> ids) {
    final seen = <String, String>{};
    for (final id in ids) {
      seen.putIfAbsent(placeKey(id), () => id);
    }
    return seen.values;
  }

  Future<EpicChoices> _choicesOf(String repo) async {
    final parts = repo.split('/');
    final labels = <String>[];
    var ownType = false;
    String? after;
    do {
      final data = await _graphql(_labelsQuery, {
        'owner': parts.first,
        'name': parts.last,
        'after': after,
      }, partial: true);
      final found = data['repository'] as _Json?;
      final page = found?['labels'] as _Json?;
      if (page == null) throw const TrackerNoAccess();
      for (final label in (page['nodes'] as List).whereType<_Json>()) {
        labels.add(label['name'] as String);
      }
      // Null where the owner has no issue types.
      final types = (found!['issueTypes'] as _Json?)?['nodes'] as List?;
      ownType = (types ?? const []).whereType<_Json>().any(
        (type) =>
            type['isEnabled'] == true &&
            (type['name'] as String).toLowerCase() == 'epic',
      );
      after = _next(page);
    } while (after != null);
    final epic = labels.where((name) => name.toLowerCase() == 'epic');
    return EpicChoices(
      place: repo,
      choices: [for (final name in labels) EpicLabel(name)],
      filled: epic.isEmpty ? const NoEpicRule() : EpicLabel(epic.first),
      ownType: ownType,
    );
  }

  /// Anything an answer of an unexpected shape throws becomes a typed error.
  Future<T> _read<T>(Future<T> Function() read) async {
    try {
      return await read();
    } on TrackerException {
      rethrow;
    } catch (_) {
      throw const TrackerFailed();
    }
  }

  /// The cursor of the page after [connection]'s, or null at its end.
  String? _next(_Json connection) {
    final info = connection['pageInfo'] as _Json;
    return info['hasNextPage'] == true ? info['endCursor'] as String : null;
  }

  /// Every entry of a REST list that answers [key], page after page as its
  /// `link` header names them.
  Stream<_Json> _pages(String path, String key) async* {
    Uri? url = _url(path, {'per_page': '100'});
    final asked = <Uri>{};
    while (url != null) {
      if (!asked.add(url)) throw const TrackerFailed();
      final answer = await _send(url);
      yield* Stream.fromIterable((answer.body[key] as List).cast<_Json>());
      url = _nextPage(answer.headers);
    }
  }

  Uri? _nextPage(HttpHeaders headers) {
    final next = RegExp(r'<([^>]*)>\s*;\s*rel="next"')
        .firstMatch(headers['link']?.join(',') ?? '');
    if (next == null) return null;
    final url = Uri.parse(next[1]!);
    // The token goes to the tracker's address and nowhere else.
    if (url.origin != address.origin) throw const TrackerFailed();
    return url;
  }

  Uri _url(String path, [Map<String, String>? query]) => address.replace(
    pathSegments: [
      ...address.pathSegments.where((part) => part.isNotEmpty),
      ...path.split('/'),
    ],
    queryParameters: query,
  );

  /// The `data` of one GraphQL query. With [partial], what may not be seen is
  /// left null in it for the caller to count; any other error is thrown.
  Future<_Json> _graphql(
    String query,
    Map<String, Object?> variables, {
    bool partial = false,
  }) async {
    final answer = await _send(
      _url('graphql'),
      body: {'query': query, 'variables': variables},
    );
    final data = answer.body['data'] as _Json?;
    final errors = (answer.body['errors'] as List?)?.cast<_Json>() ?? const [];
    var refused = false;
    for (final error in errors) {
      final type = error['type'];
      final message = '${error['message']}'.toLowerCase();
      // A passed hourly limit still answers 200.
      if (type == 'RATE_LIMITED' || message.contains('rate limit')) {
        throw TrackerRateLimited(_retryAt(answer.headers));
      }
      if (type == 'FORBIDDEN' ||
          type == 'NOT_FOUND' ||
          type == 'INSUFFICIENT_SCOPES' ||
          message.startsWith('resource not accessible')) {
        refused = true;
      } else {
        throw const TrackerFailed();
      }
    }
    if (refused && (!partial || data == null)) throw const TrackerNoAccess();
    return data!;
  }

  DateTime _retryAt(HttpHeaders headers) {
    final wait = int.tryParse(headers.value('retry-after') ?? '');
    if (wait != null) return _now().add(Duration(seconds: wait));
    final reset = int.tryParse(headers.value('x-ratelimit-reset') ?? '');
    if (reset != null && headers.value('x-ratelimit-remaining') == '0') {
      return DateTime.fromMillisecondsSinceEpoch(reset * 1000);
    }
    // GitHub asks for at least a minute when it names no time.
    return _now().add(const Duration(minutes: 1));
  }

  Future<String> _token() async {
    try {
      return await token().timeout(answerLimit);
    } on TrackerException {
      rethrow;
    } on TimeoutException {
      throw const TrackerOffline();
    } on IOException {
      throw const TrackerOffline();
    } catch (_) {
      throw const TrackerFailed();
    }
  }

  /// One request: a GET, or a POST of [body]. A redirect is not followed, so
  /// the token goes to [address] and nowhere else.
  Future<({_Json body, HttpHeaders headers})> _send(
    Uri url, {
    Object? body,
  }) async {
    final secret = await _token();
    if (secret.isEmpty) throw const TrackerSignInAgain();
    HttpClientRequest? request;
    StreamSubscription<String>? reading;
    var expired = false;
    final refusedBefore = _refused;
    Future<({_Json body, HttpHeaders headers})> exchange() async {
      final sent = request = await _http.openUrl(
        body == null ? 'GET' : 'POST',
        url,
      );
      if (expired) {
        sent.abort();
        throw const TrackerOffline();
      }
      sent.followRedirects = false;
      // A token that is no header value throws a FormatException holding it,
      // which [_read] replaces.
      sent.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer $secret')
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
        ..set(HttpHeaders.userAgentHeader, 'Wren')
        ..set('X-GitHub-Api-Version', '2022-11-28');
      if (body != null) {
        sent.headers.contentType = ContentType.json;
        sent.add(utf8.encode(jsonEncode(body)));
      }
      final response = await sent.close();
      // Read by hand: cancelling is what closes an answer that has begun.
      final whole = Completer<String>();
      final read = StringBuffer();
      reading = utf8.decoder
          .bind(response)
          .listen(
            read.write,
            onError: whole.completeError,
            onDone: () => whole.complete(read.toString()),
            cancelOnError: true,
          );
      final text = await whole.future;
      final status = response.statusCode;
      if (status == 401) throw const TrackerSignInAgain();
      if (status == 429 ||
          (status == 403 &&
              (response.headers.value('x-ratelimit-remaining') == '0' ||
                  response.headers.value('retry-after') != null ||
                  text.toLowerCase().contains('rate limit')))) {
        throw TrackerRateLimited(_retryAt(response.headers));
      }
      if (status == 403 || status == 404) throw const TrackerNoAccess();
      if (status != 200) throw TrackerFailed(status);
      return (body: jsonDecode(text) as _Json, headers: response.headers);
    }

    try {
      return await exchange().timeout(answerLimit);
    } on TrackerException {
      rethrow;
    } on TimeoutException {
      expired = true;
      request?.abort();
      unawaited(reading?.cancel());
      throw const TrackerOffline();
    } on TlsException {
      if (_refused != refusedBefore) throw const TrackerUntrusted();
      throw const TrackerOffline();
    } on IOException {
      throw const TrackerOffline();
    }
  }
}
