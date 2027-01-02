import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/telemetry/app_log.dart';
import 'package:sshbox/src/tickets/github_sign_in.dart';

/// Made up, and unlike anything else in a test's output.
const _access1 = 'ghu_ACCESS_ONE';
const _access2 = 'ghu_ACCESS_TWO';
const _refresh1 = 'ghr_REFRESH_ONE';
const _refresh2 = 'ghr_REFRESH_TWO';
const _device = 'DEVICE_CODE';
const _tokens = [_access1, _access2, _refresh1, _refresh2, _device];

class _Request {
  _Request(this.path, this.form, this.headers);

  final String path;
  final Map<String, String> form;
  final HttpHeaders headers;
}

/// GitHub's two hosts as one local server. Each poll takes the next of
/// [polls], and keeps the last one.
class _GitHub {
  late HttpServer server;
  final requests = <_Request>[];
  var codes = 0;
  var codeLife = 900;
  var polls = <Object>[_granted(_access1, _refresh1)];
  Object renewal = _granted(_access2, _refresh2);
  Object user = {'login': 'robin-k'};

  /// Holds a renewal's answer back until completed.
  Completer<void>? holdRenewal;

  /// Holds the name's answer back until completed.
  Completer<void>? holdUser;

  Uri get url => Uri.parse('http://127.0.0.1:${server.port}/');

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final path = request.uri.path;
      final form = Uri.splitQueryString(await utf8.decodeStream(request));
      requests.add(_Request(request.uri.toString(), form, request.headers));
      Object answer;
      if (path == '/login/device/code') {
        codes++;
        answer = {
          'device_code': _device,
          'user_code': 'CODE-000$codes',
          'verification_uri': 'https://github.com/login/device',
          'expires_in': codeLife,
          'interval': 5,
        };
      } else if (path == '/user') {
        await holdUser?.future;
        answer = user;
      } else if (form['grant_type'] == 'refresh_token') {
        await holdRenewal?.future;
        answer = renewal;
      } else {
        answer = polls.length > 1 ? polls.removeAt(0) : polls.first;
      }
      final response = request.response;
      switch (answer) {
        case final int status:
          response.statusCode = status;
        case final Uri elsewhere:
          response.statusCode = 307;
          response.headers.set('location', '$elsewhere');
        case final String text:
          response.write(text);
        default:
          response.write(jsonEncode(answer));
      }
      await response.close();
    });
  }

  int count(String path) =>
      requests.where((request) => request.path == path).length;

  int get renewals => requests
      .where((request) => request.form['grant_type'] == 'refresh_token')
      .length;
}

Map<String, Object> _granted(String access, String refresh) => {
  'access_token': access,
  'expires_in': 28800,
  'refresh_token': refresh,
  'refresh_token_expires_in': 15897600,
  'token_type': 'bearer',
  'scope': '',
};

Map<String, Object> _error(String error, [int? interval]) => {
  'error': error,
  'interval': ?interval,
};

class _Store extends InMemorySecretStore {
  var refusesWrites = false;
  var refusesReads = false;
  var writes = 0;

  /// Holds the next write until completed.
  Completer<void>? hold;

  @override
  Future<String?> read(String key) async {
    if (refusesReads) throw StateError('locked');
    return super.read(key);
  }

  @override
  Future<void> write(String key, String? value) async {
    writes++;
    await hold?.future;
    // As a plugin's own error might: with what it was given.
    if (refusesWrites) throw StateError('cannot write $value');
    return super.write(key, value);
  }

  Future<String?> get kept => super.read(GitHubSignIn.storageKey);
}

void main() {
  late _GitHub github;
  late _Store store;
  late DateTime now;
  late List<Duration> waits;
  late List<String> printed;

  /// Runs at each wait instead of its time passing.
  void Function()? onWait;
  var stall = false;

  GitHubSignIn signIn({String clientId = 'client', Uri? url}) => GitHubSignIn(
    secrets: store,
    clientId: clientId,
    web: url ?? github.url,
    api: url ?? github.url,
    now: () => now,
    timer: (wait, fire) {
      waits.add(wait);
      onWait?.call();
      if (stall) return Timer(const Duration(days: 1), fire);
      now = now.add(wait);
      return Timer(Duration.zero, fire);
    },
  );

  setUp(() async {
    github = _GitHub();
    await github.start();
    store = _Store();
    now = DateTime.utc(2027);
    waits = [];
    onWait = null;
    stall = false;
    SharedPreferences.setMockInitialValues({});
    printed = [];
    final print = debugPrint;
    debugPrint = (message, {wrapWidth}) => printed.add('$message');
    addTearDown(() => debugPrint = print);
    addTearDown(() => github.server.close(force: true));
  });

  Future<void> waiting(GitHubSignIn sign) async {
    if (sign.state.value is GitHubWaiting) return;
    final done = Completer<void>();
    void look() {
      if (sign.state.value is GitHubWaiting && !done.isCompleted) {
        done.complete();
      }
    }

    sign.state.addListener(look);
    await done.future;
    sign.state.removeListener(look);
  }

  Matcher noToken(GitHubTokenProblem problem) => throwsA(
    isA<GitHubTokenException>().having((e) => e.problem, 'problem', problem),
  );

  Matcher signedOut(GitHubSignInEnd why) =>
      isA<GitHubSignedOut>().having((s) => s.why, 'why', why);

  Future<GitHubSignIn> signedIn() async {
    final sign = signIn();
    expect(await sign.signIn(), GitHubSignInEnd.signedIn);
    return sign;
  }

  test('agreed: a code, then signed in as a name, kept in one key', () async {
    github.polls = [
      _error('authorization_pending'),
      _granted(_access1, _refresh1),
    ];
    final sign = signIn();
    final states = <GitHubSignInState>[];
    sign.state.addListener(() => states.add(sign.state.value));

    expect(await sign.signIn(), GitHubSignInEnd.signedIn);

    final code = states.first as GitHubWaiting;
    expect(code.userCode, 'CODE-0001');
    expect(code.verificationUri, 'https://github.com/login/device');
    expect((states.last as GitHubSignedIn).login, 'robin-k');
    expect(waits, const [Duration(seconds: 5), Duration(seconds: 5)]);
    expect(await sign.token(), _access1);
    expect(await store.kept, contains(_refresh1));

    final asked = github.requests[0];
    expect(asked.form, {'client_id': 'client'});
    expect(asked.headers.value('accept'), 'application/json');
    expect(github.requests[1].form, {
      'client_id': 'client',
      'device_code': _device,
      'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
    });
    final user = github.requests.last;
    expect(user.path, '/user');
    expect(user.headers.value('authorization'), 'Bearer $_access1');
    // Nothing secret is part of an address.
    for (final request in github.requests) {
      expect(Uri.parse(request.path).hasQuery, isFalse);
    }
  });

  group('ends without a sign-in and saves nothing', () {
    Future<void> ends(GitHubSignInEnd end, {GitHubSignIn? sign}) async {
      sign ??= signIn();
      expect(await sign.signIn(), end);
      expect(sign.state.value, signedOut(end));
      expect(store.writes, 0);
      await expectLater(sign.token(), noToken(GitHubTokenProblem.signIn));
    }

    test('GitHub says the code is too old', () async {
      github.polls = [_error('expired_token')];
      await ends(GitHubSignInEnd.codeExpired);
    });

    test("the code's time runs out: no poll after it", () async {
      github
        ..codeLife = 12
        ..polls = [_error('authorization_pending')];
      await ends(GitHubSignInEnd.codeExpired);
      expect(waits.map((w) => w.inSeconds), [5, 5, 2]);
      expect(github.count('/login/oauth/access_token'), 2);
    });

    test('said no at GitHub', () async {
      github.polls = [_error('access_denied')];
      await ends(GitHubSignInEnd.refused);
      expect(github.count('/login/oauth/access_token'), 1);
    });

    test('cancelled while waiting: asking stops, then a new code', () async {
      github.polls = [_error('authorization_pending')];
      stall = true;
      final sign = signIn();
      final first = sign.signIn();
      await waiting(sign);

      sign.cancel();

      expect(sign.state.value, signedOut(GitHubSignInEnd.cancelled));
      expect(await first, GitHubSignInEnd.cancelled);
      expect(store.writes, 0);
      expect(github.count('/login/oauth/access_token'), 0);
      final second = sign.signIn();
      await waiting(sign);
      expect((sign.state.value as GitHubWaiting).userCode, 'CODE-0002');
      sign.cancel();
      await second;
    });

    test('cancelled before the code has come', () async {
      final sign = signIn();
      final run = sign.signIn();
      sign.cancel();
      expect(await run, GitHubSignInEnd.cancelled);
      await pumpEventQueue();
      expect(sign.state.value, signedOut(GitHubSignInEnd.cancelled));
      expect(store.writes, 0);
    });

    test('cancelled as GitHub agrees', () async {
      github.holdUser = Completer();
      final sign = signIn();
      final run = sign.signIn();
      while (github.count('/user') == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      sign.cancel();
      expect(await run, GitHubSignInEnd.cancelled);
      github.holdUser!.complete();
      await pumpEventQueue();
      expect(store.writes, 0);
    });

    test('offline when asking for the code', () async {
      final port = github.url;
      await github.server.close(force: true);
      await ends(GitHubSignInEnd.offline, sign: signIn(url: port));
    });

    test('offline while waiting: polls ever slower, then says so', () async {
      github.codeLife = 200;
      var closed = false;
      onWait = () {
        if (!closed) unawaited(github.server.close(force: true));
        closed = true;
      };
      await ends(GitHubSignInEnd.offline);
      expect(waits.map((w) => w.inSeconds), [5, 10, 20, 40, 60, 60, 5]);
    });

    test('a server that is busy is asked again, less often', () async {
      github.polls = [503, 429, _granted(_access1, _refresh1)];
      expect(await signIn().signIn(), GitHubSignInEnd.signedIn);
      expect(waits.map((w) => w.inSeconds), [5, 10, 20]);
    });

    test('a build with no client id asks nothing', () async {
      await ends(GitHubSignInEnd.cannotSignIn, sign: signIn(clientId: ''));
      expect(github.requests, isEmpty);
    });

    test('an answer that makes no sense', () async {
      github.polls = [_error('device_flow_disabled')];
      await ends(GitHubSignInEnd.failed);
    });

    test('a name that does not come', () async {
      github.user = 401;
      await ends(GitHubSignInEnd.failed);
    });
  });

  test('a store that will not take the sign-in is not a sign-in', () async {
    store.refusesWrites = true;
    final sign = signIn();
    expect(await sign.signIn(), GitHubSignInEnd.failed);
    expect(sign.state.value, signedOut(GitHubSignInEnd.failed));
    await expectLater(sign.token(), noToken(GitHubTokenProblem.signIn));
  });

  test('two windows asking to sign in share one code', () async {
    final sign = signIn();
    final both = await Future.wait([sign.signIn(), sign.signIn()]);
    expect(both, [GitHubSignInEnd.signedIn, GitHubSignInEnd.signedIn]);
    expect(github.codes, 1);
  });

  test('slow_down: five seconds more each time, or what is named', () async {
    github.polls = [
      _error('slow_down'),
      _error('authorization_pending'),
      _error('slow_down', 30),
      _granted(_access1, _refresh1),
    ];
    await signedIn();
    expect(waits.map((w) => w.inSeconds), [5, 10, 10, 30]);
  });

  test('signed in after a restart, and after the token has ended', () async {
    await signedIn();

    final restarted = signIn();
    await restarted.load();
    expect((restarted.state.value as GitHubSignedIn).login, 'robin-k');
    expect(await restarted.token(), _access1);
    expect(github.renewals, 0);

    now = now.add(const Duration(hours: 9));
    expect(await restarted.token(), _access2);
    expect(github.renewals, 1);
    final renewal = github.requests.last;
    expect(renewal.form, {
      'client_id': 'client',
      'grant_type': 'refresh_token',
      'refresh_token': _refresh1,
    });
    expect(await store.kept, allOf(contains(_access2), contains(_refresh2)));
    expect(await signIn().token(), _access2);
    expect(github.renewals, 1);
  });

  test('renewed a little before the end, not long before', () async {
    final sign = await signedIn();
    now = now.add(const Duration(hours: 7, minutes: 54));
    expect(await sign.token(), _access1);
    now = now.add(const Duration(minutes: 2));
    expect(await sign.token(), _access2);
  });

  test('two calls that need a renewal at once make one', () async {
    final sign = await signedIn();
    now = now.add(const Duration(hours: 9));
    github.holdRenewal = Completer();

    final both = Future.wait([sign.token(), sign.token()]);
    while (github.renewals == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    final third = sign.token();
    await pumpEventQueue();
    github.holdRenewal!.complete();

    expect(await both, [_access2, _access2]);
    expect(await third, _access2);
    expect(github.renewals, 1);
  });

  test('the new pair is saved before it is handed out', () async {
    final sign = await signedIn();
    now = now.add(const Duration(hours: 9));
    store.hold = Completer();
    String? handed;
    final asked = sign.token().then((token) => handed = token);
    while (store.writes < 2) {
      await Future<void>.delayed(Duration.zero);
    }
    await pumpEventQueue();
    expect(handed, isNull);
    expect(await store.kept, contains(_refresh1));
    store.hold!.complete();
    await asked;
    expect(await store.kept, contains(_refresh2));
  });

  test('a pair the store would not take is kept and saved later', () async {
    final sign = await signedIn();
    now = now.add(const Duration(hours: 9));
    store.refusesWrites = true;
    expect(await sign.token(), _access2);
    expect(await sign.token(), _access2);
    expect(await store.kept, contains(_refresh1));

    store.refusesWrites = false;
    expect(await sign.token(), _access2);
    expect(await store.kept, contains(_refresh2));
    expect(github.renewals, 1);
  });

  test('a renewal under way does not undo a newer sign-in', () async {
    final sign = await signedIn();
    now = now.add(const Duration(hours: 9));
    github
      ..holdRenewal = Completer()
      ..polls = [_granted('ghu_NEWER', 'ghr_NEWER')];
    final renewed = sign.token();
    while (github.renewals == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    final again = sign.signIn();
    while (github.count('/user') < 2) {
      await Future<void>.delayed(Duration.zero);
    }
    // Time for the newer sign-in to be saved, if nothing held it back.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    github.holdRenewal!.complete();

    expect(await again, GitHubSignInEnd.signedIn);
    await renewed;
    expect(await store.kept, contains('ghr_NEWER'));
    expect(await sign.token(), 'ghu_NEWER');
  });

  group('a renewal', () {
    late GitHubSignIn sign;
    setUp(() async {
      sign = await signedIn();
      now = now.add(const Duration(hours: 9));
    });

    test('refused: sign in again, also after a restart', () async {
      github.renewal = _error('bad_refresh_token');
      await expectLater(sign.token(), noToken(GitHubTokenProblem.signIn));
      expect(sign.state.value, isA<GitHubSignInAgain>());
      expect(await store.kept, isNot(contains('gh')));

      await expectLater(sign.token(), noToken(GitHubTokenProblem.signIn));
      expect(github.renewals, 1);
      final restarted = signIn();
      await restarted.load();
      expect(restarted.state.value, isA<GitHubSignInAgain>());

      // A try that is cancelled leaves it so.
      stall = true;
      final run = restarted.signIn();
      await waiting(restarted);
      restarted.cancel();
      expect(await run, GitHubSignInEnd.cancelled);
      expect(restarted.state.value, isA<GitHubSignInAgain>());
    });

    for (final (name, answer) in <(String, Object)>[
      ('a server error', 502),
      ('too many requests', 429),
      ('a page that is not JSON', '<html>$_refresh1'),
      ('an error it does not know', _error('something_new')),
    ]) {
      test('answered with $name keeps the sign-in', () async {
        github.renewal = answer;
        await expectLater(sign.token(), noToken(GitHubTokenProblem.failed));
        expect(await store.kept, contains(_refresh1));
        expect(sign.state.value, isA<GitHubSignedIn>());
        github.renewal = _granted(_access2, _refresh2);
        expect(await sign.token(), _access2);
      });
    }

    test('offline keeps the sign-in', () async {
      await github.server.close(force: true);
      await expectLater(sign.token(), noToken(GitHubTokenProblem.offline));
      expect(await store.kept, contains(_refresh1));
      expect(sign.state.value, isA<GitHubSignedIn>());
    });

    test('in a build with no client id keeps the sign-in', () async {
      final other = signIn(clientId: '');
      await expectLater(
        other.token(),
        noToken(GitHubTokenProblem.cannotSignIn),
      );
      expect(await store.kept, contains(_refresh1));
    });
  });

  test('a store that will not be read is asked again later', () async {
    await signedIn();
    final sign = signIn();
    store.refusesReads = true;
    await expectLater(sign.token(), noToken(GitHubTokenProblem.failed));
    store.refusesReads = false;
    expect(await sign.token(), _access1);
  });

  group('a redirect takes nothing to another server', () {
    late _GitHub other;
    setUp(() async {
      other = _GitHub();
      await other.start();
      addTearDown(() => other.server.close(force: true));
    });

    test('from the name, which carries the token', () async {
      github.user = other.url.resolve('user');
      expect(await signIn().signIn(), GitHubSignInEnd.failed);
      expect(other.requests, isEmpty);
    });

    test('from the renewal, which carries the refresh token', () async {
      final sign = await signedIn();
      now = now.add(const Duration(hours: 9));
      github.renewal = other.url.resolve('login/oauth/access_token');
      await expectLater(sign.token(), noToken(GitHubTokenProblem.failed));
      expect(other.requests, isEmpty);
    });
  });

  test('no token in the log, preferences, printing or any text', () async {
    final said = <Object?>[];
    Future<void> collect(Future<Object?> work) async {
      try {
        await work;
      } catch (error, stack) {
        said
          ..add(error)
          ..add(stack);
      }
    }

    final sign = signIn();
    sign.state.addListener(() => said.add(sign.state.value));
    await collect(sign.signIn());
    now = now.add(const Duration(hours: 9));
    github.renewal = '{"access_token":"$_access2", broken';
    await collect(sign.token());
    github.renewal = _granted(_access2, _refresh2);
    store.refusesWrites = true;
    await collect(sign.token());
    await collect(sign.signIn());
    store.refusesWrites = false;
    // A token no header can carry: Dart's own error quotes it.
    github.polls = [_granted('$_access1\n', _refresh1)];
    await collect(sign.signIn().then(said.add));
    now = now.add(const Duration(hours: 9));
    github.renewal = _error('bad_refresh_token');
    await collect(sign.token());
    said.addAll([sign, sign.state.value, appLog.current, ...printed]);

    final prefs = await SharedPreferences.getInstance();
    said.addAll([for (final key in prefs.getKeys()) prefs.get(key)]);
    final text = said.join('\n');
    for (final token in _tokens) {
      expect(text, isNot(contains(token)));
    }
  });
}
