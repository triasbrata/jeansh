import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';

import '../data/host_repository.dart';
import '../data/known_host_store.dart';
import '../data/secret_store.dart';
import '../files/file_browser.dart';
import '../files/sftp_file_browser.dart';
import '../models/host_profile.dart';
import '../sync/moved_gate.dart';
import 'auth_prompt.dart';
import 'secret_ask.dart';
import 'terminal_session.dart';

/// The SSH implementation of [SessionTransport].
///
/// `dartssh2` is imported here and in `files/sftp_file_browser.dart`, and
/// nowhere else. Both are SSH implementations of an interface the rest of the
/// app is written against, which is what makes a future mosh transport — or a
/// daemon behind a port forward — a drop-in rather than a rewrite.
class Dartssh2Transport implements SessionTransport {
  Dartssh2Transport({
    KnownHostStore? knownHosts,
    this.confirmHostKey,
    this.onAuthBanner,
    this.onNotice,
    this.loadHosts,
    this.onPrompt,
    this.onSecret,
    this.signInLimit = const Duration(seconds: 20),
  }) : _knownHosts = knownHosts ?? KnownHostStore();

  final KnownHostStore _knownHosts;

  /// The saved hosts a jump chain is resolved against.
  ///
  /// Left out, they come from [HostRepository], which needs shared
  /// preferences — a Flutter plugin, and so out of reach of the worker
  /// isolate `IsolateTransport` runs this on. That one hands over a loader
  /// that asks the UI isolate instead.
  final Future<List<HostProfile>> Function()? loadHosts;

  /// How long a server has to get as far as asking for the password or the
  /// key, on each hop. Not counted while the host key question is on screen,
  /// and over for good once that question is reached: what a person is asked
  /// for after it (a one-time code, a Tailscale check) has no end from here.
  final Duration signInLimit;

  /// Asked when a host's key is not the one pinned for it — the first
  /// connect, or a key that has changed — so the user decides rather than
  /// the app trusting a stranger silently. Left out, such a key is refused.
  final Future<bool> Function(HostKeyCheck check)? confirmHostKey;

  /// Text the server sent during authentication. Tailscale SSH puts its
  /// "visit this URL" check in here.
  final void Function(String banner)? onAuthBanner;

  /// A line for the user about the connection itself, quietly: today, that a
  /// host answered at its alternative address rather than its saved one.
  final void Function(String message)? onNotice;

  /// Asked for the answers when a server signs in by keyboard-interactive:
  /// a password and a one-time code, one round each. Left out, that method is
  /// not offered, so a host that wants it is refused as before.
  final AuthPromptHandler? onPrompt;

  /// Asked when a hop behind an already-open jump host lacks a saved secret
  /// (or refuses a typed one), so the jump host connection stays open instead
  /// of tearing down and re-asking its one-time code.
  final SecretHandler? onSecret;

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async {
    final session = _Dartssh2Session(
      _knownHosts,
      confirmHostKey,
      onAuthBanner,
      onNotice,
      loadHosts,
      onPrompt,
      onSecret,
      signInLimit,
    ).._environment = environment;
    await session._open(
      host: host,
      secrets: secrets,
      columns: columns,
      rows: rows,
      shell: shell,
      beforeShell: beforeShell,
    );
    return session;
  }
}

/// The jump hosts [host] is reached through, from [hosts], the one dialled
/// directly first. Empty when [host] has none.
List<HostProfile> jumpChain(HostProfile host, List<HostProfile> hosts) {
  final chain = <HostProfile>[];
  var hop = host;
  while (hop.jumpHostId.isNotEmpty) {
    final jump = hosts.where((saved) => saved.id == hop.jumpHostId).firstOrNull;
    if (jump == null) {
      throw SshSessionException(
        'The jump host of ${hop.displayName} was deleted. Edit it and pick '
        'another.',
      );
    }
    if (jump.id == host.id || chain.any((seen) => seen.id == jump.id)) {
      throw SshSessionException(
        'The jump hosts go round in a loop at ${jump.displayName}. Edit one '
        'of them and pick another.',
      );
    }
    chain.insert(0, jump);
    hop = jump;
  }
  return chain;
}

/// How long a dial has to itself before the next address is tried as well:
/// the connection attempt delay of a browser's happy eyeballs (RFC 8305),
/// which uses the same 250 ms.
const _attemptDelay = Duration(milliseconds: 250);

/// Opens the first of [dials] that answers, by the address it answered at.
///
/// The first goes out at once; the next starts 250 ms later, or as soon as
/// every one before it has failed. So a saved address that is up wins the
/// head start it was given, and one that is down — a tailnet that is off,
/// with its packets going nowhere — costs a quarter of a second rather than a
/// TCP timeout.
///
/// A loser is destroyed the moment it arrives, before a byte is written to
/// it, so only the winner ever starts an SSH handshake: a wrong password or a
/// host key that does not match happens afterwards, on that one connection,
/// and is never retried anywhere else. Every dial failing throws the first
/// one's error, which is about the address the host is saved with.
@visibleForTesting
Future<({String address, SSHSocket socket})> firstToAnswer(
  Map<String, Future<SSHSocket> Function()> dials, {
  Duration delay = _attemptDelay,
}) {
  final answered = Completer<({String address, SSHSocket socket})>();
  final addresses = dials.keys.toList();
  final errors = <String, Object>{};
  final started = <int>{};
  final timers = <Timer>[];

  void dial(int index) {
    if (index >= addresses.length || answered.isCompleted) return;
    // The timer and the failure of an earlier dial both ask for this one.
    if (!started.add(index)) return;
    final address = addresses[index];
    if (index + 1 < addresses.length) {
      timers.add(Timer(delay, () => dial(index + 1)));
    }
    dials[address]!().then(
      (socket) {
        if (answered.isCompleted) {
          socket.destroy();
          return;
        }
        for (final timer in timers) {
          timer.cancel();
        }
        answered.complete((address: address, socket: socket));
      },
      onError: (Object error) {
        errors[address] = error;
        if (answered.isCompleted) return;
        if (errors.length == addresses.length) {
          answered.completeError(errors[addresses.first]!);
        } else {
          dial(index + 1);
        }
      },
    );
  }

  dial(0);
  return answered.future;
}

/// A connection that opens a session on a spare one where the host has no room
/// for it here.
///
/// sshd takes `MaxSessions` sessions on one connection, 10 as it comes, and a
/// shell, each agent's attach, each terminal and SFTP hold one for as long as
/// they live: past that every read of history or of a picture was refused
/// ("open failed"). Spares are made as they are needed, kept while they live,
/// and closed with this one.
class _RoomyClient extends SSHClient {
  _RoomyClient(
    super.socket, {
    required super.username,
    super.identities,
    super.onPasswordRequest,
    super.onUserInfoRequest,
    super.onUserauthBanner,
    super.authTimeout,
    super.onVerifyHostKey,
    super.algorithms,
    super.printDebug,
  }) {
    done.catchError((Object _) {}).whenComplete(_closeSpares);
  }

  /// Signs another in to the same host; null on a spare itself.
  Future<SSHClient> Function()? another;

  final _spares = <Future<SSHClient>>[];
  static const _most = 4;

  /// When the host last would not take another: not asked again at once, as
  /// each try is a sign-in it logs.
  DateTime? _refused;

  @override
  Future<SSHSession> execute(
    String command, {
    SSHPtyConfig? pty,
    SSHX11Config? x11,
    Map<String, String>? environment,
  }) => _room(
    () => super.execute(command, pty: pty, x11: x11, environment: environment),
    (spare) =>
        spare.execute(command, pty: pty, x11: x11, environment: environment),
  );

  @override
  Future<SftpClient> sftp() => _room(super.sftp, (spare) => spare.sftp());

  @override
  Future<void> close() {
    _closeSpares();
    return super.close();
  }

  void _closeSpares() {
    another = null;
    final spares = [..._spares];
    _spares.clear();
    for (final spare in spares) {
      spare.then((s) => s.close(), onError: (Object _) {});
    }
  }

  /// [here], or [there] on a spare when this connection is full. With no spare
  /// to be had, the host's own refusal.
  Future<T> _room<T>(
    Future<T> Function() here,
    Future<T> Function(SSHClient spare) there,
  ) async {
    try {
      return await here();
    } on SSHChannelOpenError {
      for (var i = 0; i < _most; i++) {
        final SSHClient spare;
        try {
          spare = await _spare(i);
        } catch (_) {
          break;
        }
        try {
          return await there(spare);
        } on SSHChannelOpenError {
          // That one is full too.
        }
      }
      rethrow;
    }
  }

  Future<SSHClient> _spare(int i) {
    if (i < _spares.length) return _spares[i];
    final connect = another;
    final refused = _refused;
    if (connect == null ||
        refused != null &&
            DateTime.now().difference(refused) < const Duration(minutes: 1)) {
      return Future.error(StateError('no spare connection'));
    }
    final made = connect();
    _spares.add(made);
    made.then(
      (spare) => spare.done
          .catchError((Object _) {})
          .whenComplete(() => _spares.remove(made)),
      onError: (Object _) {
        _refused = DateTime.now();
        _spares.remove(made);
      },
    );
    return made;
  }
}

/// [socket] with a `close` that cannot fail.
///
/// dart:io's `close` hands back the socket's `done`, and a write that failed
/// fails that. A host that takes the connection and hangs up before the
/// handshake — sshd over its MaxStartups, a load balancer with nothing behind
/// it, a port-knock gate — fails dartssh2's first writes with a broken pipe.
/// dartssh2 hears it through `done`, which it listens to, and the connect
/// fails with it; but it also closes its transport from a callback that drops
/// the future `close` returns, so the same error went on uncaught, to the
/// zone's handler and so to Sentry. Only that second copy is dropped here.
class _QuietCloseSocket implements SSHSocket {
  _QuietCloseSocket(this.socket);

  final SSHSocket socket;

  @override
  Stream<Uint8List> get stream => socket.stream;

  @override
  StreamSink<List<int>> get sink => socket.sink;

  @override
  Future<void> get done => socket.done;

  @override
  Future<void> close() => socket.close().catchError((Object _) {});

  @override
  void destroy() => socket.destroy();

  @override
  Future<void> flush() => socket.flush();
}

class _Dartssh2Session
    implements
        TerminalSession,
        FileUploadCapable,
        FileBrowseCapable,
        CommandCapable,
        ChannelCapable,
        TerminalChannelCapable,
        ForwardCapable,
        PingCapable {
  _Dartssh2Session(
    this._knownHosts,
    this._confirmHostKey,
    this._onAuthBannerReceived,
    this._onNotice,
    this._loadHosts,
    this._onPrompt,
    this._onSecret,
    this._signInLimit,
  );

  final KnownHostStore _knownHosts;
  final Future<bool> Function(HostKeyCheck check)? _confirmHostKey;
  final void Function(String banner)? _onAuthBannerReceived;
  final void Function(String message)? _onNotice;
  final Future<List<HostProfile>> Function()? _loadHosts;
  final AuthPromptHandler? _onPrompt;
  final SecretHandler? _onSecret;
  final Duration _signInLimit;

  final _output = StreamController<String>.broadcast();
  final _status = ValueNotifier(SessionStatus.connecting);

  /// True while `beforeShell` runs, after the login and before the shell:
  /// what it asks of the host over this connection — the install of
  /// `jeansh` and the push key — is run on it then, though the session is not
  /// connected yet.
  bool _preparing = false;

  /// Whether a command may be run on the connection now: it is up, or it is
  /// being prepared for its shell.
  @visibleForTesting
  bool get canExec =>
      _client != null && (_status.value == SessionStatus.connected || _preparing);
  final _subscriptions = <StreamSubscription<Object?>>[];

  SSHClient? _client;

  /// The jump hosts [_client] is tunnelled through, first dialled first.
  final _jumps = <SSHClient>[];
  SSHSession? _shell;

  /// Sent with the shell and with each command [open] starts: see
  /// [SessionTransport.connect]. Emptied once the host has refused it.
  Map<String, String> _environment = const {};
  String? _failure;
  bool _disposed = false;

  /// Set while an address of the host being signed in to is dialled: a failure
  /// then never reached it, see [UnreachedException].
  bool _dialling = false;

  /// Set from a server turning the password down until it asks for something
  /// that was not just turned down. macOS's sshd never does: given the same
  /// password over keyboard-interactive, it says nothing until its own two
  /// minutes are up and then drops the connection, which is the refusal.
  bool _turnedDown = false;

  /// Set when a server ran out of [_signInLimit]: the same, as nothing secret
  /// had been asked of us yet.
  bool _silent = false;

  /// Set when we reject the server's key, so the generic handshake failure
  /// that follows can be reported as the security event it actually is.
  String? _hostKeyRefused;

  /// Set when the user gave up on a server's questions, so the failure that
  /// follows is reported as their choice and not as a rejected login.
  String? _signInCancelled;

  @override
  Stream<String> get output => _output.stream;

  @override
  ValueListenable<SessionStatus> get status => _status;

  @override
  String? get failure => _failure;

  Future<void> _open({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    required bool shell,
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async {
    // The host being signed in to, so a failure on a jump host says so.
    var hop = host;
    var chain = [host];
    try {
      chain = [
        if (host.jumpHostId.isNotEmpty)
          ...jumpChain(
            host,
            await (_loadHosts?.call() ?? HostRepository(secrets).load()),
          ),
        host,
      ];
      // Before any saved secret is read, or anything dialled.
      await askAboutMoves(secrets, chain);

      Future<SSHClient> connectHop(
        HostProfile target,
        Future<({String address, SSHSocket socket})> Function() dial,
      ) async {
        while (true) {
          SSHClient? attempt;
          try {
            attempt = await _login(target, secrets, dial);
            // What opening a shell or forwarding through a jump host would
            // otherwise wait out, and fail on.
            await attempt.authenticated;
            return attempt;
          } catch (error) {
            await attempt?.close().catchError((Object _) {});
            final onSecret = _onSecret;
            if (_jumps.isEmpty || onSecret == null) rethrow;
            final stopped = _secretStopped(error, target, host, chain);
            if (stopped == null) rethrow;
            switch (await onSecret(stopped)) {
              case SecretReply.retry:
                _turnedDown = false;
                _dialling = false;
                _silent = false;
                _hostKeyRefused = null;
                _signInCancelled = null;
                continue;
              case SecretReply.cancelled:
                _signInCancelled = 'Connection cancelled.';
                throw const SshSessionException('Connection cancelled.');
              case SecretReply.moved:
                throw const SecretMovedException();
              case SecretReply.stop:
                rethrow;
            }
          }
        }
      }

      hop = chain.first;
      // No pacing on the socket: this runs on an isolate of its own, where
      // nothing is waiting for a frame. Handing dartssh2 the reads in pieces
      // was what kept the UI isolate's frames coming, and it cost the whole
      // of the link — see `IsolateTransport`.
      var client = await connectHop(
        hop,
        () => _dial(
          hop,
          (address) => SSHSocket.connect(
            address,
            hop.port,
            timeout: const Duration(seconds: 15),
          ),
        ),
      );
      for (final next in chain.skip(1)) {
        final jump = client;
        _jumps.add(jump);
        hop = next;
        client = await connectHop(
          next,
          () => _dial(
            next,
            (address) => jump
                .forwardLocal(address, next.port)
                .timeout(const Duration(seconds: 15)),
          ),
        );
      }
      _client = client;
      if (beforeShell != null) {
        _preparing = true;
        try {
          _environment = {..._environment, ...await beforeShell(this)};
        } finally {
          _preparing = false;
        }
      }

      if (!shell) {
        unawaited(
          _client!.done.catchError((Object _) {}).whenComplete(_markClosed),
        );
        _status.value = SessionStatus.connected;
        return;
      }

      _shell = await _withEnvironment(
        (environment) => _client!.shell(
          pty: SSHPtyConfig(width: columns, height: rows),
          environment: environment,
        ),
      );

      // One decoder bound per stream. Multi-byte runes are routinely split
      // across TCP reads, so decoding each chunk independently would corrupt
      // any non-ASCII output. `bind` keeps the decoder's carry-over state.
      const decoder = Utf8Decoder(allowMalformed: true);
      _subscriptions.add(decoder.bind(_shell!.stdout).listen(_emit));
      _subscriptions.add(decoder.bind(_shell!.stderr).listen(_emit));

      unawaited(_shell!.done.whenComplete(_markClosed));

      _status.value = SessionStatus.connected;
    } catch (error) {
      if (error is SecretMovedException) {
        await _teardown();
        _status.value = SessionStatus.failed;
        rethrow;
      }
      final stopped = _secretStopped(error, hop, host, chain);
      final refused = _turnedDown && error is SSHAuthError;
      final problem = _describe(
        refused ? SSHAuthFailError('All authentication methods failed') : error,
      );
      _failure =
          hop == host || _signInCancelled == 'Connection cancelled.'
          ? problem
          : 'Through ${hop.displayName}: $problem';
      await _teardown();
      _status.value = SessionStatus.failed;
      // Said apart, so that a sheet can ask: a secret not saved, or a sign-in
      // the server refused.
      if (stopped != null) throw stopped;
      if (_dialling || _silent) throw UnreachedException(_failure!);
      throw SshSessionException(_failure!);
    }
  }

  /// Wraps [error] as a [SecretException] when a secret prompt can address it
  /// (a secret not saved, or a sign-in the server refused), else null.
  SecretException? _secretStopped(
    Object error,
    HostProfile hop,
    HostProfile host,
    List<HostProfile> chain,
  ) {
    final refused = _turnedDown && error is SSHAuthError;
    final kind = error is SecretException ? error.kind : null;
    if (kind == null &&
        !((error is SSHAuthFailError || refused) &&
            _signInCancelled == null &&
            _hostKeyRefused == null)) {
      return null;
    }
    final problem = _describe(
      refused ? SSHAuthFailError('All authentication methods failed') : error,
    );
    final message = hop == host ? problem : 'Through ${hop.displayName}: $problem';
    return SecretException(
      message,
      host: hop,
      kind: kind,
      via: hop == host ? '' : host.displayName,
      chain: chain.sublist(0, chain.indexOf(hop) + 1),
    );
  }

  /// Opens a connection to [hop] at whichever of its addresses answers, with
  /// [open] dialling one of them — a socket for the host in front of the
  /// chain, a channel through the jump host for the rest, so both get the
  /// fallback.
  ///
  /// The address that answered comes back with the socket, because that is
  /// the machine the host key belongs to and the one the trust prompt has to
  /// name — see [_verifyHostKey].
  Future<({String address, SSHSocket socket})> _dial(
    HostProfile hop,
    Future<SSHSocket> Function(String address) open,
  ) async {
    final addresses = hop.addresses;
    final answered = await firstToAnswer({
      for (final address in addresses) address: () => open(address),
    });
    // Said while connecting: a spare connection dials again, unremarked.
    if (answered.address != addresses.first &&
        _status.value == SessionStatus.connecting) {
      _onNotice?.call(
        'Reached ${hop.displayName} at ${answered.address}\n'
        'Its alternative address answered first.',
      );
    }
    return answered;
  }

  /// Signs in to [host] over the connection [dial] opens: straight to it, or
  /// through the jump host before it. Its credentials are read before
  /// dialling, so a host with nothing stored fails without a connection
  /// left open.
  ///
  /// The client can make [_RoomyClient.another] like itself when the host has
  /// no room for one more session on it, asking the user nothing: no prompt,
  /// no sign-in link, and only the host key already trusted.
  Future<SSHClient> _login(
    HostProfile host,
    SecretStore secrets,
    Future<({String address, SSHSocket socket})> Function() dial,
  ) async {
    final identities = await _loadIdentities(host, secrets);
    final password = await _loadPassword(host, secrets);
    final isTailscale = host.authMethod == SshAuthMethod.tailscale;

    Future<_RoomyClient> signIn({required bool spare}) async {
      // A spare's dial is after the connect, which this is not about.
      if (!spare) {
        _dialling = true;
        _turnedDown = false;
      }
      final answered = await dial();
      if (!spare) _dialling = false;
      final AuthPromptHandler? prompts = !spare
          ? _onPrompt
          : _onPrompt == null
          ? null
          : (_) async => null;
      /// It asks for something new, so what it turned down is not the end.
      void more() {
        if (!spare) _turnedDown = false;
      }
      final answerer = prompts == null || isTailscale
          ? null
          : KeyboardInteractiveAnswerer(
              savedPassword: password,
              ask: (request) {
                more();
                return prompts(request);
              },
            );
      // A server that takes the connection and then says nothing, or stops
      // part way, is given up on: dartssh2 would wait for it for ever. Its own
      // `handshakeTimeout` would count the host key question too.
      late final _RoomyClient client;
      Timer? limit;
      var asked = false;
      // The password is with the server, and its answer not in.
      var unanswered = false;
      void count() {
        if (asked) return;
        limit = Timer(_signInLimit, () {
          if (!spare) _silent = true;
          client.close().ignore();
          // Through a jump host a close only says goodbye and waits for one.
          answered.socket.destroy();
        });
      }

      /// The server got to the password or the key, so it is an SSH server.
      void reached() {
        asked = true;
        limit?.cancel();
      }

      count();
      client = _RoomyClient(
        _QuietCloseSocket(answered.socket),
        username: host.username,
        identities: [
          for (final key in identities)
            SSHIdentity.custom(
              type: key.type,
              publicKey: key.toPublicKey(),
              comment: key.comment,
              shouldProbe: key.shouldProbe,
              signer: (data) {
                reached();
                return key.sign(data);
              },
            ),
        ],
        // Offer nothing for Tailscale SSH. dartssh2 always appends `none` as
        // the last method to try, so with no others configured that is the
        // only one attempted — which is what tailscaled expects. Anything else
        // would be tried first and rejected before we ever got there.
        onPasswordRequest: isTailscale
            ? null
            : () {
                reached();
                unanswered = true;
                return password;
              },
        // Never offered for Tailscale SSH, whose check is the banner below.
        onUserInfoRequest: answerer == null
            ? null
            : (request) async {
                // A question of the server's own: a person may be typing a
                // one-time code. The password or the key came before it, as
                // dartssh2 orders things today.
                reached();
                // A round with nothing to answer is the server saying
                // something, such as that it sent a push.
                if (request.prompts.isEmpty) more();
                try {
                  return await answerer.answerOrCancel(request);
                } on SignInCancelled {
                  if (!spare) _signInCancelled = 'Sign-in cancelled.';
                  // Thrown on, not answered with null: dartssh2 takes null for
                  // "this method is done", answers the server with nothing,
                  // and a PAM stack asks again. An error closes the connection
                  // there and then, and no other method starts.
                  rethrow;
                }
              },
        // Tailscale SSH asks for no password or key: its check comes here.
        onUserauthBanner: (banner) {
          reached();
          if (!spare) _onAuthBanner(banner);
        },
        // The check is completed in a browser by a human, so the usual auth
        // deadline is far too short; a spare has nobody to complete it.
        authTimeout: spare
            ? const Duration(seconds: 20)
            : isTailscale
            ? const Duration(minutes: 5)
            : null,
        onVerifyHostKey: (type, fingerprint) async {
          // The user may be asked, and takes as long as they take.
          limit?.cancel();
          try {
            return await (spare
                ? _knownHosts.trust(
                    host,
                    answered.address,
                    utf8.decode(fingerprint),
                    null,
                    keyType: type,
                  )
                : _verifyHostKey(
                    host,
                    answered.address,
                    utf8.decode(fingerprint),
                    type,
                  ));
          } finally {
            count();
          }
        },
        // dartssh2 says only here that the server turned something down.
        printDebug: (line) {
          if (line == 'SSHClient._handleUserauthFailure' && unanswered) {
            unanswered = false;
            if (!spare) _turnedDown = true;
          } else if (line?.startsWith('Authentication partially') ?? false) {
            // Taken, not refused: a second factor may take a person's time.
            more();
          }
        },
        // OpenSSH's own order. dartssh2 puts AES-GCM first, and pointycastle's
        // GCM runs about 1.3 MB/s, some 30 times slower than ChaCha20 or
        // AES-CTR, all of it on the UI isolate: a 70 MB download held it for
        // a minute and Android called the app not responding.
        algorithms: const SSHAlgorithms(
          cipher: [
            SSHCipherType.chacha20poly1305,
            SSHCipherType.aes128ctr,
            SSHCipherType.aes256ctr,
            SSHCipherType.aes128gcm,
            SSHCipherType.aes256gcm,
          ],
        ),
      );
      // Signed in, or the connection is gone: nothing left to count.
      client.authenticated.then((_) => reached(), onError: (_) => reached());
      return client;
    }

    final client = await signIn(spare: false);
    client.another = () async {
      final spare = await signIn(spare: true);
      try {
        await spare.authenticated;
      } catch (_) {
        spare.close();
        rethrow;
      }
      return spare;
    };
    return client;
  }

  /// Servers can send text during authentication. Tailscale SSH uses it to
  /// hand over the URL a user has to visit before the session is allowed, so
  /// this is where that link surfaces.
  void _onAuthBanner(String banner) {
    _onAuthBannerReceived?.call(banner);
  }

  /// Runs before authentication, so a refused key costs no credential.
  ///
  /// [address] is the one that answered, and the key is pinned against it
  /// rather than against the profile: a prompt has to name the machine that
  /// is really on the other end. The same key already trusted at the host's
  /// other address is taken silently, so an alternative address that reaches
  /// the same machine still neither asks again nor cries "the host key has
  /// changed", which has to keep meaning what it says — see
  /// `KnownHostStore.trust`.
  Future<bool> _verifyHostKey(
    HostProfile host,
    String address,
    String fingerprint,
    String keyType,
  ) async {
    if (await _knownHosts.trust(
      host,
      address,
      fingerprint,
      _confirmHostKey,
      keyType: keyType,
    )) {
      return true;
    }
    _hostKeyRefused =
        await _knownHosts.pinnedFor(host, address, keyType: keyType) ==
            null
        ? 'The host key was not trusted, so nothing was sent to the host.'
        : 'Host key changed since the last connection. This can mean the '
            'server was rebuilt — or that something is intercepting the '
            'connection. Replace the pinned key only if you know why it '
            'changed.';
    return false;
  }

  /// Read once, up front, so a host with nothing stored fails immediately.
  ///
  /// Handing back an empty string from `onPasswordRequest` instead makes the
  /// server prompt again and again until the auth timeout — the UI just spins
  /// for a minute and then gives a vague error.
  Future<String> _loadPassword(HostProfile host, SecretStore secrets) async {
    if (host.authMethod != SshAuthMethod.password) return '';

    final password = await secrets.read(SecretKeys.password(host.id));
    if (password == null || password.isEmpty) {
      throw SecretException(
        'Needs its password.',
        host: host,
        kind: SecretKind.password,
      );
    }
    return password;
  }

  Future<List<SSHKeyPair>> _loadIdentities(
    HostProfile host,
    SecretStore secrets,
  ) async {
    if (host.authMethod != SshAuthMethod.privateKey) return const [];

    final pem = await secrets.read(SecretKeys.privateKey(host.id));
    if (pem == null || pem.trim().isEmpty) {
      throw SecretException(
        'Needs its key.',
        host: host,
        kind: SecretKind.privateKey,
      );
    }

    final passphrase = await secrets.read(SecretKeys.passphrase(host.id));
    if ((passphrase == null || passphrase.isEmpty) && _isLocked(pem)) {
      throw SecretException(
        'Needs its passphrase.',
        host: host,
        kind: SecretKind.passphrase,
      );
    }
    return SSHKeyPair.fromPem(pem, passphrase);
  }

  /// Whether [pem] is encrypted; false for one that cannot be read, which
  /// reading it then says.
  static bool _isLocked(String pem) {
    try {
      return SSHKeyPair.isEncryptedPem(pem);
    } catch (_) {
      return false;
    }
  }

  /// Starts a session channel with [_environment], or without it once the
  /// host has refused it. sshd takes only the names its `AcceptEnv` lists,
  /// and dartssh2 fails the whole channel over a refused one where `ssh(1)`
  /// carries on, so the channel is started again without them, and the rest
  /// of this connection stops asking.
  Future<SSHSession> _withEnvironment(
    Future<SSHSession> Function(Map<String, String>? environment) start,
  ) async {
    if (_environment.isEmpty) return start(null);
    try {
      return await start(_environment);
    } on SSHChannelRequestError {
      _environment = const {};
      return start(null);
    }
  }

  void _emit(String data) {
    if (_output.isClosed) return;
    _output.add(data);
  }

  void _markClosed() {
    if (_disposed || _status.value == SessionStatus.failed) return;
    _status.value = SessionStatus.closed;
  }

  @override
  void send(String data) {
    final shell = _shell;
    if (shell == null || _status.value != SessionStatus.connected) return;
    shell.write(Uint8List.fromList(utf8.encode(data)));
  }

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {
    final shell = _shell;
    if (shell == null || _status.value != SessionStatus.connected) return;
    // A zero dimension makes dartssh2 throw; a mid-rotation layout pass can
    // legitimately report one.
    if (columns <= 0 || rows <= 0) return;
    shell.resizeTerminal(columns, rows, pixelWidth, pixelHeight);
  }

  @override
  FileBrowser openFileBrowser() {
    final client = _client;
    if (client == null || _status.value != SessionStatus.connected) {
      throw const SshSessionException('Not connected.');
    }
    return SftpFileBrowser(client);
  }

  /// One exec channel per command, on the connection the shell already holds.
  @override
  Stream<String> run(String command, {bool pty = false}) async* {
    final client = _client;
    if (client == null || _status.value != SessionStatus.connected) {
      throw const SshSessionException('Not connected.');
    }
    final session = await client.execute(
      command,
      pty: pty ? const SSHPtyConfig() : null,
    );
    try {
      const decoder = Utf8Decoder(allowMalformed: true);
      yield* const LineSplitter().bind(decoder.bind(session.stdout));
    } finally {
      // Reached on cancellation too. `destroy` rather than `close`: dartssh2's
      // close only sends EOF and waits for the far end to finish, which a
      // command that never reads its stdin never does. Destroying sends the
      // close outright, and sshd hangs up what it was running.
      session.channel.destroy();
    }
  }

  /// An exec channel with no pty, and the environment the shell would have
  /// had, closed with `destroy` for the same reason [run]'s is.
  @override
  Future<CommandChannel> open(String command) async {
    final client = _client;
    if (client == null || !canExec) {
      throw const SshSessionException('Not connected.');
    }
    final SSHSession session;
    try {
      session = await _withEnvironment(
        (environment) => client.execute(command, environment: environment),
      );
    } on SSHStateError catch (error) {
      // The connection closed while the channel was still being asked for.
      // Callers know the session's own error, not dartssh2's.
      throw SshSessionException(error.message);
    }
    return (
      output: session.stdout,
      write: session.write,
      close: session.channel.destroy,
    );
  }

  /// As [open], with a pty of its own: the same environment, and closed with
  /// `destroy`, which hangs the pty up and so ends what it runs.
  @override
  Future<CommandChannel> openTerminal(
    String command, {
    int columns = 120,
    int rows = 40,
  }) async {
    final client = _client;
    if (client == null || !canExec) {
      throw const SshSessionException('Not connected.');
    }
    final session = await _withEnvironment(
      (environment) => client.execute(
        command,
        environment: environment,
        pty: SSHPtyConfig(width: columns, height: rows),
      ),
    );
    final channel = (
      output: session.stdout,
      write: session.write,
      close: session.channel.destroy,
    );
    registerTerminalResize(
      channel,
      (columns, rows) => session.resizeTerminal(columns, rows),
    );
    return channel;
  }

  /// A direct-tcpip channel on the connection the shell holds — through the
  /// jump hosts too, when there are some, as the shell is.
  @override
  Future<Duration> ping() async {
    final client = _client;
    if (client == null || _status.value != SessionStatus.connected) {
      throw const SshSessionException('Not connected.');
    }
    final watch = Stopwatch()..start();
    await client.ping();
    watch.stop();
    return watch.elapsed;
  }

  @override
  Future<Tunnel> forward(String host, int port) async {
    final client = _client;
    if (client == null || _status.value != SessionStatus.connected) {
      throw const SshSessionException('Not connected.');
    }
    try {
      final channel = await client.forwardLocal(host, port);
      return (output: channel.stream, input: channel.sink);
    } on SSHChannelOpenError catch (error) {
      throw SshSessionException(error.description);
    }
  }

  /// A tcpip-forward on the connection the shell holds. Its channels come
  /// only from the port asked for, or the one the host picked for port 0:
  /// dartssh2 refuses any other.
  ///
  /// While connecting too: a shell's notification port is asked for before
  /// the shell starts — see [SessionTransport.connect]'s `beforeShell`.
  @override
  Future<RemotePort> listen(String host, int port) async {
    final client = _client;
    if (client == null || _status.value == SessionStatus.closed) {
      throw const SshSessionException('Not connected.');
    }
    final forward = await client.forwardRemote(host: host, port: port);
    if (forward == null) {
      throw const SshSessionException(
        'The host refused to open it: the port may be in use, below 1024 '
        'without root, or port forwarding is off in its sshd.',
      );
    }
    return (
      port: forward.port,
      connections: forward.connections.map(
        (channel) => (output: channel.stream, input: channel.sink),
      ),
      // Not forward.close, which leaves its cancel failing unhandled once the
      // connection has gone — and a connection going cancels it anyway.
      close: () => client.cancelForwardRemote(forward).ignore(),
    );
  }

  /// Everything lands in `/tmp`, named after the file the user picked,
  /// scrubbed by [uploadName].
  static String _remotePathFor(String fileName) =>
      '/tmp/${uploadName(fileName)}';

  @override
  Future<String> uploadToTmp({
    required String localPath,
    required String fileName,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  }) async {
    final client = _client;
    if (client == null || _status.value != SessionStatus.connected) {
      throw const SshSessionException('Not connected.');
    }

    var remotePath = _remotePathFor(fileName);

    final sftp = await client.sftp();
    try {
      // Exclusive, and 0600 before the bytes go in (see
      // [SftpFileBrowser.sendFile]): /tmp is shared, so a link planted under
      // the name would aim this write at another file, and whatever is left
      // readable there every login on the host can read. An earlier upload of
      // ours under the name is replaced; someone else's, which we cannot
      // remove, makes way for a name nobody can guess.
      Future<SftpFile> create(String path) => sftp.open(
            path,
            mode: SftpFileOpenMode.create |
                SftpFileOpenMode.exclusive |
                SftpFileOpenMode.write,
          );
      SftpFile remote;
      try {
        await sftp.remove(remotePath).catchError((Object _) {});
        remote = await create(remotePath);
      } on SftpStatusError {
        remotePath = '/tmp/${SftpFileBrowser.randomName()}-'
            '${remotePath.substring('/tmp/'.length)}';
        remote = await create(remotePath);
      }
      try {
        await SftpFileBrowser.sendFile(
          remote,
          localPath,
          onProgress: onProgress,
          cancel: cancel,
        );
      } catch (_) {
        // Ours, made just now, and in a sticky /tmp nobody else can have
        // swapped it since: half a file is no use to anyone.
        await sftp.remove(remotePath).catchError((Object _) {});
        rethrow;
      }
    } finally {
      sftp.close();
    }

    return remotePath;
  }

  Future<void> _teardown() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    _shell?.close();
    _client?.close();
    for (final jump in _jumps.reversed) {
      await jump
          .close()
          .catchError((Object _) {})
          .timeout(const Duration(seconds: 2), onTimeout: () {});
    }
    _jumps.clear();
    _shell = null;
    _client = null;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _teardown();
    await _output.close();
    if (_status.value != SessionStatus.failed) {
      _status.value = SessionStatus.closed;
    }
    _status.dispose();
  }

  String _describe(Object error) {
    final refused = _hostKeyRefused;
    if (refused != null) return refused;
    final cancelled = _signInCancelled;
    if (cancelled != null) return cancelled;
    if (_silent) return 'The server did not answer as an SSH server.';
    if (error is SshSessionException) return error.message;
    if (error is SSHAuthFailError) {
      return 'Authentication rejected. Check the username and credentials.';
    }
    if (error is SSHAuthAbortError) {
      return 'Authentication was aborted by the server.';
    }
    if (error is SSHKeyDecryptError) {
      return 'Could not decrypt the private key — the passphrase looks wrong.';
    }
    if (error is SSHKeyDecodeError) {
      return 'Could not read the private key. It must be an OpenSSH or PEM key.';
    }
    if (error is SSHChannelOpenError) {
      return 'The jump host cannot reach this host: ${error.description}';
    }
    if (error is TimeoutException) {
      return 'Timed out reaching the host.';
    }
    if (error is SocketException) {
      return 'Cannot reach the host: ${error.message}';
    }
    return error.toString();
  }
}

/// Answers a server's keyboard-interactive rounds for one login.
///
/// The password saved with the host answers the first question that asks for
/// it, once: a server that asks again is being told no, and asking the user
/// beats sending the same wrong password in a loop. Nothing else is answered
/// from storage, and nothing typed is kept — a one-time code is good for one
/// use and goes nowhere but to the server.
@visibleForTesting
class KeyboardInteractiveAnswerer {
  KeyboardInteractiveAnswerer({required this.savedPassword, required this.ask});

  final String? savedPassword;
  final AuthPromptHandler ask;
  bool _savedUsed = false;

  /// [answer], but giving up throws [SignInCancelled] — see `_login`.
  Future<List<String>> answerOrCancel(SSHUserInfoRequest request) async =>
      await answer(request) ?? (throw SignInCancelled());

  /// The answers for [request], or null when the user gave up.
  Future<List<String>?> answer(SSHUserInfoRequest request) async {
    final fields = [
      for (final p in request.prompts) AuthPromptField(p.promptText, echo: p.echo),
    ];
    if (fields.isEmpty) return const [];
    final answers = List<String?>.filled(fields.length, null);
    final saved = savedPassword;
    if (!_savedUsed && saved != null && saved.isNotEmpty) {
      final at = fields.indexWhere(asksForPassword);
      if (at >= 0) {
        answers[at] = saved;
        _savedUsed = true;
      }
    }
    final open = [
      for (var i = 0; i < fields.length; i++)
        if (answers[i] == null) i,
    ];
    if (open.isNotEmpty) {
      final given = await ask(
        AuthPromptRequest(
          name: request.name,
          instruction: request.instruction,
          prompts: [for (final i in open) fields[i]],
        ),
      );
      if (given == null || given.length != open.length) return null;
      for (var k = 0; k < open.length; k++) {
        answers[open[k]] = given[k];
      }
    }
    return [for (final a in answers) a!];
  }
}

/// The user gave up on a server's questions.
@visibleForTesting
class SignInCancelled implements Exception {
  @override
  String toString() => 'Sign-in cancelled.';
}
