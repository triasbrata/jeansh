/// A connect that lacks a saved secret asks for it, rather than fail (#1253):
/// after an import, or on a second Mac with settings sync, machines and
/// databases are there without their passwords and keys. What is typed is
/// used for that connect, and saved only once it has worked.
library;

import '../data/secret_store.dart';
import '../db/db_session.dart' show DbConnection;
import '../models/host_profile.dart';
import '../sync/moved_gate.dart';
import 'terminal_session.dart';

enum SecretKind {
  password('Enter password'),
  privateKey('Add key'),
  passphrase('Enter passphrase'),
  databasePassword('Enter password');

  const SecretKind(this.action);

  /// The button that asks for it.
  final String action;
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

/// The saved secrets with what has been typed for this connect over them.
class TypedSecrets implements SecretStore, SecretPresence {
  TypedSecrets(this._saved);

  final SecretStore _saved;
  final _typed = <String, String?>{};
  final _keep = <String>{};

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
  Future<SecretAsk?> databaseQuestion(DbConnection db) async {
    final key = DbConnection.passwordKey(db.id);
    final wrong = _typed.containsKey(key);
    if (!wrong && (await _saved.read(key) ?? '').isNotEmpty) return null;
    return SecretAsk(SecretKind.databasePassword, db: db, wrong: wrong);
  }

  void put(SecretAsk ask, SecretAnswer answer) {
    final id = ask.host?.id ?? ask.db!.id;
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

  /// Keeps what was typed, once the connect it was typed for has worked.
  Future<void> save() async {
    for (final key in _keep) {
      if (passwordDoubted && key.startsWith(SecretKeys.password(''))) continue;
      await _saved.write(key, _typed[key]);
    }
  }
}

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

/// Runs [connect], which reads [secrets], asking through [ask] for what it
/// lacks until it is through, then saves what was typed. With no [ask], for a
/// connect nobody opened, it fails as it is.
Future<T> connectAsking<T>(
  TypedSecrets secrets,
  AskSecret? ask,
  Future<T> Function() connect,
) async {
  while (true) {
    try {
      final result = await connect();
      await secrets.save();
      return result;
    } on SecretException catch (stopped) {
      final question = ask == null ? null : await secrets.question(stopped);
      if (question == null) rethrow;
      final answer = await askForSecret(secrets, question, ask!);
      if (answer == null) {
        throw const SshSessionException('Connection cancelled.');
      }
      secrets.put(question, answer);
    }
  }
}
