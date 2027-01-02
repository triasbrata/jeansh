/// A connect that lacks a saved secret asks for it, rather than fail (#1253):
/// after an import, or on a second Mac with settings sync, machines and
/// databases are there without their passwords and keys. What is typed is
/// used for that connect, and saved only once it has worked.
library;

import 'dart:convert';

import '../data/secret_store.dart';
import '../db/db_session.dart' show DbConnection;
import '../models/host_profile.dart';
import '../sync/moved_gate.dart';
import '../telemetry/app_log.dart';
import 'terminal_session.dart';

enum SecretKind {
  password('Enter password', 'Needs its password.'),
  privateKey('Add key', 'Needs its key.'),
  passphrase('Enter passphrase', 'Needs its passphrase.'),
  databasePassword('Enter password', 'Needs its password.');

  const SecretKind(this.action, this.needs);

  /// The button that asks for it.
  final String action;

  /// What is said of a connect that stopped for it.
  final String needs;
}

/// A connect to [host] stopped for a secret: [kind] is not saved, or with no
/// [kind] the server refused the sign-in.
class SecretException extends SshSessionException {
  const SecretException(
    super.message, {
    required this.host,
    this.kind,
    this.via = '',
    this.chain = const [],
  });

  /// The machine signed in to: a jump host's own, when it is the one.
  final HostProfile host;
  final SecretKind? kind;

  /// The machine [host] is a jump host on the way to, else empty.
  final String via;

  /// [host] and the jump hosts before it, first one first.
  final List<HostProfile> chain;
}

/// One question: whose secret, and which.
class SecretAsk {
  const SecretAsk(
    this.kind, {
    this.host,
    this.db,
    this.via = '',
    this.chain = const [],
    this.wrong = false,
    this.pem = '',
    this.through = '',
  });

  final SecretKind kind;

  /// Set for a machine's, [db] for a database's.
  final HostProfile? host;
  final DbConnection? db;
  final String via;
  final List<HostProfile> chain;

  /// What was typed for it last was refused.
  final bool wrong;

  /// The saved key a [SecretKind.passphrase] must open.
  final String pem;

  /// The machine [db] is reached through, empty for one reached directly.
  final String through;
}

/// What was typed. [value] is the password, the key or the passphrase as
/// [SecretAsk.kind] says; [passphrase] goes with a key.
class SecretAnswer {
  const SecretAnswer(this.value, {this.passphrase = '', this.save = true});

  final String value;
  final String passphrase;

  /// "Save on this device".
  final bool save;
}

/// Puts one question to the person; null is Cancel.
typedef AskSecret = Future<SecretAnswer?> Function(SecretAsk ask);

/// What to do after asking for a secret that a connect stopped for.
enum SecretReply {
  /// A secret was typed; try that hop again.
  retry,

  /// Asking would not help: nobody to ask, or a saved secret was refused.
  stop,

  /// The user cancelled the question.
  cancelled,

  /// The machine or a jump host on the way changed while the question was up;
  /// drop what was typed and restart the connect against the new place.
  moved,
}

/// Asks for a secret while a connect is in progress so already-open jump hosts
/// stay connected across the prompt.
typedef SecretHandler = Future<SecretReply> Function(SecretException stopped);

/// Thrown when a machine or jump host was edited while its secret question was
/// up, so [connectAsking] restarts against the new place.
class SecretMovedException implements Exception {
  const SecretMovedException();
}

/// The saved secrets with what has been typed for this connect over them.
class TypedSecrets implements SecretStore, SecretPresence {
  TypedSecrets(this._saved);

  final SecretStore _saved;
  final _typed = <String, String?>{};
  final _keep = <String>{};

  /// Where each machine's typed secret was asked to go, by its id.
  final _places = <String, String>{};

  /// Set when the server asked for a password as well as being given one, so
  /// the typed one cannot be known to be right: it is not saved.
  bool passwordDoubted = false;

  @override
  Future<String?> read(String key) async =>
      _typed.containsKey(key) ? _typed[key] : await _saved.read(key);

  @override
  Future<bool> has(String key) async {
    if (_typed.containsKey(key)) return true;
    final Object store = _saved;
    return store is! SecretPresence || await store.has(key);
  }

  @override
  Future<void> write(String key, String? value) => _saved.write(key, value);

  @override
  Future<void> purgeHost(String hostId) => _saved.purgeHost(hostId);

  /// What to ask after [stopped], or null when asking would not help: a
  /// refused sign-in is asked about again only where its secret was typed.
  Future<SecretAsk?> question(SecretException stopped) async {
    final id = stopped.host.id;
    final kind =
        stopped.kind ??
        (_typed.containsKey(SecretKeys.password(id))
            ? SecretKind.password
            : _typed.containsKey(SecretKeys.privateKey(id))
            ? SecretKind.privateKey
            : null);
    if (kind == null) return null;
    // A refused one is not tried again, by Try again or a wake.
    if (stopped.kind == null) _forget(id);
    return SecretAsk(
      kind,
      host: stopped.host,
      via: stopped.via,
      chain: stopped.chain,
      wrong: stopped.kind == null,
      pem: kind == SecretKind.passphrase
          ? await read(SecretKeys.privateKey(id)) ?? ''
          : '',
    );
  }

  /// What to ask after [db]'s server refused the sign-in, or null when its
  /// saved password was the one refused.
  Future<SecretAsk?> databaseQuestion(
    DbConnection db, {
    String through = '',
  }) async {
    final key = DbConnection.passwordKey(db.id);
    final wrong = _typed.containsKey(key);
    if (!wrong && (await _saved.read(key) ?? '').isNotEmpty) return null;
    return SecretAsk(
      SecretKind.databasePassword,
      db: db,
      wrong: wrong,
      through: through,
    );
  }

  /// Takes [answer] to [ask]. [place] is where it was asked to go, for a
  /// machine: see [dropMoved].
  void put(SecretAsk ask, SecretAnswer answer, {String place = ''}) {
    final id = ask.host?.id ?? ask.db!.id;
    if (ask.host != null && place.isNotEmpty) _places[id] = place;
    final values = switch (ask.kind) {
      SecretKind.password => {SecretKeys.password(id): answer.value},
      SecretKind.privateKey => {
        SecretKeys.privateKey(id): answer.value,
        SecretKeys.passphrase(id): answer.passphrase.isEmpty
            ? null
            : answer.passphrase,
      },
      SecretKind.passphrase => {SecretKeys.passphrase(id): answer.value},
      SecretKind.databasePassword => {
        DbConnection.passwordKey(id): answer.value,
      },
    };
    _typed.addAll(values);
    answer.save ? _keep.addAll(values.keys) : _keep.removeAll(values.keys);
    if (ask.kind == SecretKind.password) passwordDoubted = false;
  }

  void _forget(String id) {
    for (final key in [
      SecretKeys.password(id),
      SecretKeys.privateKey(id),
      SecretKeys.passphrase(id),
    ]) {
      _typed.remove(key);
      _keep.remove(key);
    }
    _places.remove(id);
  }

  /// Takes back everything typed: it was sent, or may have been, on a try
  /// that failed, so the next one asks.
  void forgetAll() {
    _typed.clear();
    _keep.clear();
    _places.clear();
  }

  /// Takes back what was typed for a machine that is no longer where it was
  /// asked about: it was edited, so it is asked about again.
  Future<void> dropMoved(Future<String> Function(String hostId) placeNow) async {
    for (final id in _places.keys.toList()) {
      if (await placeNow(id) != _places[id]) _forget(id);
    }
  }

  /// Keeps what was typed, once the connect it was typed for has worked. A
  /// store that cannot write costs the connection nothing: null, or the
  /// sentence to say.
  Future<String?> save() async {
    final failed = <String>{};
    for (final key in _keep.toList()) {
      if (passwordDoubted && key.startsWith(SecretKeys.password(''))) continue;
      try {
        await _saved.write(key, _typed[key]);
      } catch (error) {
        // The type alone: a store's message can quote what it was given.
        appLog.warn('connect: secret not saved ${error.runtimeType}');
        failed.add(
          key.startsWith(SecretKeys.privateKey(''))
              ? 'key'
              : key.startsWith(SecretKeys.passphrase(''))
              ? 'passphrase'
              : 'password',
        );
      }
    }
    if (failed.isEmpty) return null;
    return 'Connected, but the ${failed.join(' and ')} could not be saved on '
        'this device.';
  }
}

/// Where [id] among [hosts] is, and each jump host on the way to it: what a
/// question about it named.
String placeOfChain(String id, List<HostProfile> hosts) {
  final chain = <HostProfile>[];
  final seen = <String>{};
  var next = id;
  while (next.isNotEmpty && seen.add(next)) {
    final host = hosts.where((h) => h.id == next).firstOrNull;
    if (host == null) break;
    chain.add(host);
    next = host.jumpHostId;
  }
  return _places(chain);
}

/// [chain] as [placeOfChain] writes it: the machine first, then each jump
/// host behind it.
String _places(Iterable<HostProfile> chain) =>
    jsonEncode([for (final host in chain) placeOfHost(host)]);

/// [ask]s [question], after settings sync's own where it moved the item: a
/// secret typed goes to the new place as a saved one would.
Future<SecretAnswer?> askForSecret(
  SecretStore secrets,
  SecretAsk question,
  AskSecret ask,
) async {
  await movedGate.check(
    secrets,
    chain: question.chain,
    db: question.db,
    asking: true,
  );
  return ask(question);
}

/// Asks through [ask] for the secret [stopped] needs and puts the answer in
/// [secrets].
Future<SecretReply> askStoppedSecret(
  TypedSecrets secrets,
  AskSecret? ask,
  SecretException stopped,
) async {
  final question = ask == null ? null : await secrets.question(stopped);
  if (question == null) return SecretReply.stop;
  // As the question names it: where this try went, not where the machine
  // is by now.
  final place = _places(
    stopped.chain.isEmpty ? [stopped.host] : stopped.chain.reversed,
  );
  final answer = await askForSecret(secrets, question, ask!);
  if (answer == null) return SecretReply.cancelled;
  secrets.put(question, answer, place: place);
  return SecretReply.retry;
}

/// Builds a [SecretHandler] for a transport so a hop behind an open jump host
/// can ask for its secret without closing the jump host.
///
/// If the machine or any jump host before it was edited while the question was
/// up, the answer is dropped and [SecretReply.moved] is returned so the
/// connect restarts cleanly against the new place.
SecretHandler? secretHandler(
  TypedSecrets secrets,
  AskSecret? ask, {
  required Future<String> Function(String hostId) placeNow,
}) {
  if (ask == null) return null;
  return (stopped) async {
    final reply = await askStoppedSecret(secrets, ask, stopped);
    if (reply != SecretReply.retry) return reply;
    final place = _places(
      stopped.chain.isEmpty ? [stopped.host] : stopped.chain.reversed,
    );
    if (await placeNow(stopped.host.id) != place) {
      await secrets.dropMoved(placeNow);
      return SecretReply.moved;
    }
    return SecretReply.retry;
  };
}

/// Runs [connect], which reads [secrets], asking through [ask] for what it
/// lacks until it is through. With no [ask], for a connect nobody opened, it
/// fails as it is. Nothing is saved here: the caller does that with
/// [TypedSecrets.save], and not at all for a connect that was given up.
///
/// [placeNow] says where a machine is now (see [placeOfChain]): what was
/// typed for one that moved since it was asked about is not sent.
///
/// What was typed is good for another run of this only where the server was
/// never reached ([UnreachedException]). After any other failure it is
/// forgotten: a wrong one is not sent again.
Future<T> connectAsking<T>(
  TypedSecrets secrets,
  AskSecret? ask,
  Future<T> Function() connect, {
  required Future<String> Function(String hostId) placeNow,
}) async {
  while (true) {
    await secrets.dropMoved(placeNow);
    try {
      return await connect();
    } on SecretMovedException {
      continue;
    } on SecretException catch (stopped) {
      final reply = await askStoppedSecret(secrets, ask, stopped);
      if (reply == SecretReply.stop) rethrow;
      if (reply == SecretReply.cancelled) {
        throw const SshSessionException('Connection cancelled.');
      }
    } on UnreachedException {
      rethrow;
    } catch (_) {
      secrets.forgetAll();
      rethrow;
    }
  }
}
