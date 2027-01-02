/// Signing in to GitHub with a code typed in the browser: GitHub's device flow
/// (RFC 8628) for a GitHub App, and the renewal of its 8 hour user token.
/// What the app may read is set on the App's registration, not asked for here.
///
/// Nothing here logs, and no error leaves with its cause: a response holds the
/// tokens, and Dart quotes what it could not parse.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../data/secret_store.dart';

/// The GitHub App's client id, public, from `--dart-define`. Empty in a build
/// that cannot sign in. There is no client secret.
const githubClientId = String.fromEnvironment('WREN_GITHUB_CLIENT_ID');

/// How a [GitHubSignIn.signIn] ended.
enum GitHubSignInEnd {
  signedIn,

  /// The code was too old before anybody agreed.
  codeExpired,

  /// The person said no at GitHub.
  refused,

  /// The person cancelled or left.
  cancelled,

  /// GitHub could not be reached.
  offline,

  /// GitHub answered with something else, or the sign-in could not be kept.
  failed,

  /// This build has no client id.
  cannotSignIn,
}

/// Where the sign-in stands.
sealed class GitHubSignInState {
  const GitHubSignInState();
}

class GitHubSignedOut extends GitHubSignInState {
  const GitHubSignedOut([this.why]);

  /// Why the last try ended, null when there was none.
  final GitHubSignInEnd? why;
}

/// Waiting for the person to type [userCode] at [verificationUri].
class GitHubWaiting extends GitHubSignInState {
  const GitHubWaiting(this.userCode, this.verificationUri);

  final String userCode;
  final String verificationUri;
}

class GitHubSignedIn extends GitHubSignInState {
  const GitHubSignedIn(this.login);

  final String login;
}

/// There was a sign-in, and GitHub would not renew it.
class GitHubSignInAgain extends GitHubSignInState {
  const GitHubSignInAgain();
}

/// Why [GitHubSignIn.token] has no token to give.
enum GitHubTokenProblem {
  /// Nobody is signed in, or the sign-in has ended: [GitHubSignIn.state] says.
  signIn,
  offline,
  failed,
  cannotSignIn,
}

class GitHubTokenException implements Exception {
  const GitHubTokenException(this.problem);

  final GitHubTokenProblem problem;

  @override
  String toString() => 'GitHubTokenException(${problem.name})';
}

/// The one sign-in of this device, for all its windows.
class GitHubSignIn {
  GitHubSignIn({
    required this._secrets,
    this._clientId = githubClientId,
    Uri? web,
    Uri? api,
    this._now = DateTime.now,
    this._timer = Timer.new,
  }) : _web = web ?? Uri.parse('https://github.com/'),
       _api = api ?? Uri.parse('https://api.github.com/');

  static final shared = GitHubSignIn(secrets: KeystoreSecretStore());

  /// The one thing kept: JSON in the secret store, never synced.
  static const storageKey = 'sshbox.tickets.github';

  /// A token this close to its end is renewed before it is handed out.
  static const _early = Duration(minutes: 5);

  /// The slowest that polling gets while GitHub cannot be reached.
  static const _slowest = Duration(minutes: 1);

  /// The token endpoint's ways of saying this refresh token is no good:
  /// GitHub's, RFC 6749's, and a client id that is not the token's.
  static const _dead = {
    'bad_refresh_token',
    'invalid_grant',
    'incorrect_client_credentials',
  };

  final SecretStore _secrets;
  final String _clientId;
  final Uri _web;
  final Uri _api;
  final DateTime Function() _now;
  final Timer Function(Duration, void Function()) _timer;

  final _state = ValueNotifier<GitHubSignInState>(const GitHubSignedOut());
  ValueListenable<GitHubSignInState> get state => _state;

  _Flow? _flow;
  Future<void>? _loading;
  Future<String>? _renewing;

  /// What the secret store would not take, kept until it does: after a renewal
  /// it is the only pair that still works.
  String? _unsaved;

  /// Everything that writes the sign-in runs in turn: a renewal under way must
  /// not be saved over a newer sign-in.
  Future<void> _turn = Future.value();

  Future<T> _inTurn<T>(Future<T> Function() work) {
    final result = _turn.then((_) => work());
    _turn = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Reads what is kept, once. A secret store that will not answer is asked
  /// again by the next call.
  Future<void> load() => _loading ??= _read().then(
    (saved) {
      if (saved == null) return;
      _rest(
        saved.access == null
            ? const GitHubSignInAgain()
            : GitHubSignedIn(saved.login),
      );
    },
    onError: (Object _) {
      _loading = null;
      throw const GitHubTokenException(GitHubTokenProblem.failed);
    },
  );

  /// Gets a code, waits for the person to agree and keeps the sign-in. While
  /// one is under way, that one's end. Anything but
  /// [GitHubSignInEnd.signedIn] saves nothing.
  Future<GitHubSignInEnd> signIn() {
    final running = _flow;
    if (running != null) return running.done;
    final flow = _flow = _Flow(_state.value);
    final run = _run(flow)
        .catchError((Object _) => GitHubSignInEnd.failed)
        .then((end) {
          flow.client.close(force: true);
          if (flow.over) return GitHubSignInEnd.cancelled;
          _finish(flow, end);
          return end;
        });
    return flow.done = Future.any([
      run,
      flow.stopped.future.then((_) => GitHubSignInEnd.cancelled),
    ]);
  }

  /// Stops asking. The next [signIn] has a new code. Too late once GitHub has
  /// agreed and the sign-in is being saved.
  void cancel() {
    final flow = _flow;
    if (flow == null || flow.saving) return;
    flow.stop();
    _finish(flow, GitHubSignInEnd.cancelled);
  }

  void _finish(_Flow flow, GitHubSignInEnd end) {
    _flow = null;
    if (end == GitHubSignInEnd.signedIn) return;
    final before = flow.before;
    _state.value = before is GitHubSignedOut ? GitHubSignedOut(end) : before;
  }

  /// Sets where things stand: under a sign-in under way, for when it ends.
  void _rest(GitHubSignInState state) {
    final flow = _flow;
    if (flow == null) {
      _state.value = state;
    } else {
      flow.before = state;
    }
  }

  Future<GitHubSignInEnd> _run(_Flow flow) async {
    try {
      await load();
    } on GitHubTokenException {
      // Signing in afresh needs nothing that is kept.
    }
    if (flow.over) return GitHubSignInEnd.cancelled;
    if (_clientId.isEmpty) return GitHubSignInEnd.cannotSignIn;

    final _Reply asked;
    try {
      asked = await _post(flow.client, 'login/device/code', {
        'client_id': _clientId,
      });
    } on _Offline {
      return GitHubSignInEnd.offline;
    }
    if (flow.over) return GitHubSignInEnd.cancelled;
    final device = asked.body['device_code'];
    final user = asked.body['user_code'];
    final uri = asked.body['verification_uri'];
    final life = asked.body['expires_in'];
    if (device is! String ||
        user is! String ||
        uri is! String ||
        life is! int) {
      return GitHubSignInEnd.failed;
    }
    final ends = _now().add(Duration(seconds: life));
    _state.value = GitHubWaiting(user, uri);

    var interval = Duration(
      seconds: switch (asked.body['interval']) {
        final int seconds => seconds,
        _ => 5,
      },
    );
    var wait = interval;
    // Set while the last poll got no answer, so that a code that runs out
    // meanwhile is not blamed on the person.
    GitHubSignInEnd? trouble;
    while (true) {
      final left = ends.difference(_now());
      if (left > Duration.zero) await _pause(flow, wait < left ? wait : left);
      if (flow.over) return GitHubSignInEnd.cancelled;
      if (!_now().isBefore(ends)) {
        return trouble ?? GitHubSignInEnd.codeExpired;
      }

      _Reply? reply;
      try {
        reply = await _post(flow.client, 'login/oauth/access_token', {
          'client_id': _clientId,
          'device_code': device,
          'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
        });
        trouble = reply.busy ? GitHubSignInEnd.failed : null;
      } on _Offline {
        trouble = GitHubSignInEnd.offline;
      }
      if (flow.over) return GitHubSignInEnd.cancelled;
      if (trouble != null) {
        // RFC 8628 3.5: poll less often while there is no answer.
        final slower = wait * 2;
        wait = slower < _slowest ? slower : _slowest;
        if (wait < interval) wait = interval;
        continue;
      }
      final body = reply!.body;
      if (body['access_token'] is String) return _keepNew(flow, body);
      switch (body['error']) {
        case 'authorization_pending':
          break;
        case 'slow_down':
          // Five seconds more, or what GitHub names if that is longer.
          final named = body['interval'];
          interval = Duration(
            seconds: max(interval.inSeconds + 5, named is int ? named : 0),
          );
        case 'expired_token':
          return GitHubSignInEnd.codeExpired;
        case 'access_denied':
          return GitHubSignInEnd.refused;
        default:
          return GitHubSignInEnd.failed;
      }
      wait = interval;
    }
  }

  Future<void> _pause(_Flow flow, Duration wait) {
    final done = Completer<void>();
    flow.timer = _timer(wait, done.complete);
    return Future.any([done.future, flow.stopped.future]);
  }

  /// GitHub said yes: asks who that was, then keeps the pair.
  Future<GitHubSignInEnd> _keepNew(
    _Flow flow,
    Map<String, Object?> granted,
  ) async {
    final _Reply who;
    try {
      who = await _send(
        flow.client,
        'GET',
        _api.resolve('user'),
        headers: {
          'accept': 'application/vnd.github+json',
          'authorization': 'Bearer ${granted['access_token']}',
          'x-github-api-version': '2026-03-10',
        },
      );
    } on _Offline {
      return GitHubSignInEnd.offline;
    }
    if (flow.over) return GitHubSignInEnd.cancelled;
    final login = who.body['login'];
    if (who.status != 200 || login is! String) return GitHubSignInEnd.failed;

    return _inTurn(() async {
      if (flow.over) return GitHubSignInEnd.cancelled;
      flow.saving = true;
      await _secrets.write(storageKey, _pair(login, granted).encode());
      _unsaved = null;
      _state.value = GitHubSignedIn(login);
      return GitHubSignInEnd.signedIn;
    });
  }

  /// A token that is good now, renewed first if the kept one is at its end.
  /// Throws only [GitHubTokenException]. The one way to the token: never log
  /// it, and ask again for each use.
  Future<String> token() async {
    await load();
    final saved = await _read();
    final access = saved?.access;
    if (saved == null || access == null) {
      throw const GitHubTokenException(GitHubTokenProblem.signIn);
    }
    if (_unsaved == null && !_atItsEnd(saved)) return access;
    return _renewing ??= _inTurn(_renew).whenComplete(() {
      _renewing = null;
    });
  }

  bool _atItsEnd(_Saved saved) {
    final ends = saved.ends;
    return ends != null && !_now().isBefore(ends.subtract(_early));
  }

  Future<String> _renew() async {
    final unsaved = _unsaved;
    if (unsaved != null) await _keep(unsaved);
    final saved = await _read();
    final access = saved?.access;
    if (saved == null || access == null) {
      throw const GitHubTokenException(GitHubTokenProblem.signIn);
    }
    // Renewed or signed in afresh while this waited for its turn.
    if (!_atItsEnd(saved)) return access;
    final refresh = saved.refresh;
    if (refresh == null) return _end(saved.login);
    if (_clientId.isEmpty) {
      throw const GitHubTokenException(GitHubTokenProblem.cannotSignIn);
    }

    final client = _client();
    final _Reply reply;
    try {
      reply = await _post(client, 'login/oauth/access_token', {
        'client_id': _clientId,
        'grant_type': 'refresh_token',
        'refresh_token': refresh,
      });
    } on _Offline {
      throw const GitHubTokenException(GitHubTokenProblem.offline);
    } finally {
      client.close(force: true);
    }
    final renewed = reply.body['access_token'];
    if (!reply.busy && renewed is String) {
      // GitHub has let the old pair go: the new one is kept before anything
      // uses it.
      await _keep(_pair(saved.login, reply.body).encode());
      return renewed;
    }
    if (!reply.busy && _dead.contains(reply.body['error'])) {
      return _end(saved.login);
    }
    throw const GitHubTokenException(GitHubTokenProblem.failed);
  }

  /// Keeps only whose sign-in ended, so that a restart still says so.
  Future<Never> _end(String login) async {
    await _keep(_Saved(login).encode());
    _rest(const GitHubSignInAgain());
    throw const GitHubTokenException(GitHubTokenProblem.signIn);
  }

  Future<void> _keep(String value) async {
    _unsaved = value;
    try {
      await _secrets.write(storageKey, value);
      _unsaved = null;
    } catch (_) {
      // Tried again by the next [token].
    }
  }

  _Saved _pair(String login, Map<String, Object?> granted) => _Saved(
    login,
    access: granted['access_token'] as String,
    refresh: granted['refresh_token'] as String?,
    ends: switch (granted['expires_in']) {
      final int seconds => _now().add(Duration(seconds: seconds)),
      _ => null,
    },
  );

  Future<_Saved?> _read() async {
    try {
      final value = _unsaved ?? await _secrets.read(storageKey);
      return value == null ? null : _Saved.decode(value);
    } catch (_) {
      throw const GitHubTokenException(GitHubTokenProblem.failed);
    }
  }

  static HttpClient _client() =>
      HttpClient()..connectionTimeout = const Duration(seconds: 10);

  /// A form to one of the sign-in's endpoints: in the body, as RFC 8628 says,
  /// so that no token or code is part of an address.
  Future<_Reply> _post(
    HttpClient client,
    String path,
    Map<String, String> form,
  ) => _send(
    client,
    'POST',
    _web.resolve(path),
    headers: {
      'accept': 'application/json',
      'content-type': 'application/x-www-form-urlencoded',
    },
    body: Uri(queryParameters: form).query,
  );

  /// One request. A redirect is not followed: it would take the token or the
  /// code where this did not send it.
  Future<_Reply> _send(
    HttpClient client,
    String method,
    Uri url, {
    required Map<String, String> headers,
    String body = '',
  }) async {
    const limit = Duration(seconds: 15);
    final int status;
    final String text;
    try {
      final request = await client.openUrl(method, url);
      request.followRedirects = false;
      request.headers.set('user-agent', 'Wren');
      headers.forEach(request.headers.set);
      if (method == 'POST') {
        final bytes = utf8.encode(body);
        request
          ..contentLength = bytes.length
          ..add(bytes);
      }
      final response = await request.close().timeout(limit);
      status = response.statusCode;
      text = await utf8.decodeStream(response).timeout(limit);
    } on IOException {
      throw const _Offline();
    } on TimeoutException {
      throw const _Offline();
    }
    Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      // Not JSON: an empty body says as much.
    }
    return _Reply(status, json is Map<String, Object?> ? json : const {});
  }
}

/// No answer from GitHub.
class _Offline implements Exception {
  const _Offline();
}

/// Not a record: a record's `toString` prints what it holds.
class _Reply {
  const _Reply(this.status, this.body);

  final int status;
  final Map<String, Object?> body;

  /// Worth asking again later, whatever the body says.
  bool get busy => status == 429 || status >= 500;
}

class _Saved {
  const _Saved(this.login, {this.access, this.refresh, this.ends});

  factory _Saved.decode(String value) {
    final json = jsonDecode(value) as Map<String, Object?>;
    final ends = json['ends'] as String?;
    return _Saved(
      json['login'] as String,
      access: json['access'] as String?,
      refresh: json['refresh'] as String?,
      ends: ends == null ? null : DateTime.parse(ends),
    );
  }

  final String login;

  /// Null once the sign-in has ended.
  final String? access;
  final String? refresh;

  /// When [access] ends, null for one that does not.
  final DateTime? ends;

  String encode() => jsonEncode({
    'login': login,
    'access': ?access,
    'refresh': ?refresh,
    'ends': ?ends?.toUtc().toIso8601String(),
  });
}

/// One sign-in under way.
class _Flow {
  _Flow(this.before);

  /// Where to go back to if it does not sign in.
  GitHubSignInState before;

  final client = GitHubSignIn._client();
  final stopped = Completer<void>();
  late final Future<GitHubSignInEnd> done;
  Timer? timer;
  bool saving = false;

  bool get over => stopped.isCompleted;

  void stop() {
    stopped.complete();
    timer?.cancel();
    client.close(force: true);
  }
}
