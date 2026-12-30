import 'dart:async';

import 'package:flutter/foundation.dart';

import '../session/terminal_session.dart' show SessionStatus;
import 'db_session.dart';

/// Opens a connection, telling of a sign-in to finish through [onSignIn].
typedef DbDial = Future<DbSession> Function(void Function(Uri url) onSignIn);

enum DbLinkState { off, connecting, on, failed }

/// Where one saved database's shared connection stands.
class DbLink {
  DbLink._();

  DbLinkState get state => _state;
  DbLinkState _state = DbLinkState.off;

  /// Set while [state] is on.
  DbSession? get session => _session;
  DbSession? _session;

  /// What the last connect said, while [state] is failed.
  Object? get error => _error;
  Object? _error;

  /// A sign-in the connect is waiting for.
  Uri? get signIn => _signIn;
  Uri? _signIn;

  /// Whether it was up and was lost, rather than never asked for or let go.
  bool get dropped => _dropped;
  bool _dropped = false;

  /// Bumped by every connect and disconnect, so a connect that finishes
  /// after one of them lets its session go.
  int _attempt = 0;
  VoidCallback? _unwatch;

  /// Completed when the connect under way is let go.
  Completer<void>? _letGo;
}

/// One connection to each saved database that a window uses, shared by the
/// sidebar's tree and the data and query tabs opened from it.
class DbLinks extends ChangeNotifier {
  final _links = <String, DbLink>{};

  /// The connection of the database [id], off until [connect].
  DbLink of(String id) => _links[id] ??= DbLink._();

  /// Done once the connect of [id] now under way is given up: what it has on
  /// screen, as a question for a password, goes then. Null with none.
  Future<void>? letGo(String id) => _links[id]?._letGo?.future;

  /// Connects the database [id] through [dial]; nothing to do while it is up
  /// or on its way.
  Future<void> connect(String id, DbDial dial) async {
    final link = of(id);
    if (link._state == DbLinkState.connecting ||
        link._state == DbLinkState.on) {
      return;
    }
    final attempt = ++link._attempt;
    link._letGo = Completer<void>();
    link
      .._state = DbLinkState.connecting
      .._error = null
      .._signIn = null
      .._dropped = false;
    notifyListeners();
    try {
      final session = await dial((url) {
        if (link._attempt != attempt) return;
        link._signIn = url;
        notifyListeners();
      });
      if (link._attempt != attempt) {
        await session.close();
        return;
      }
      link
        .._session = session
        .._signIn = null
        .._state = DbLinkState.on;
      _watch(link, session);
    } catch (error) {
      if (link._attempt != attempt) return;
      link
        .._error = error
        .._signIn = null
        .._state = DbLinkState.failed;
    }
    notifyListeners();
  }

  void _watch(DbLink link, DbSession session) {
    final status = session.sshStatus;
    if (status == null) return;
    void changed() {
      if (status.value == SessionStatus.connected ||
          status.value == SessionStatus.connecting) {
        return;
      }
      _drop(link);
      link._dropped = true;
      notifyListeners();
    }

    status.addListener(changed);
    link._unwatch = () => status.removeListener(changed);
    changed();
  }

  void _drop(DbLink link) {
    link._attempt++;
    link._letGo?.complete();
    link._letGo = null;
    link._unwatch?.call();
    link._unwatch = null;
    final session = link._session;
    link
      .._session = null
      .._error = null
      .._signIn = null
      .._dropped = false
      .._state = DbLinkState.off;
    if (session != null) unawaited(session.close());
  }

  /// Lets the database [id]'s connection go.
  void disconnect(String id) {
    final link = _links[id];
    if (link == null) return;
    _drop(link);
    notifyListeners();
  }

  /// Lets every connection go, as when the window closes.
  void closeAll() {
    for (final link in _links.values) {
      _drop(link);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    for (final link in _links.values) {
      _drop(link);
    }
    super.dispose();
  }
}
