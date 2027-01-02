/// The databases of an Agent window (#548): one `db-bridge` channel while the
/// window is open, the saved connections it offers, and the sessions an
/// agent's statements run on, kept apart from the user's own database tabs
/// since a read here is made read-only.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;
import 'package:shared_preferences/shared_preferences.dart';

import '../../agent/agent_cli.dart';
import '../../agent/agent_grpc_client.dart';
import '../../agent/proto/wren_agent.pb.dart' as pb;
import '../../app_name.dart';
import '../../data/host_repository.dart';
import '../../data/known_host_store.dart';
import '../../data/secret_store.dart';
import '../../models/host_profile.dart';
import '../../models/profile.dart' show defaultProfileId;
import '../../session/terminal_session.dart';
import '../../sync/moved_gate.dart';
import '../../telemetry/app_log.dart';
import '../db_session.dart';
import '../wire.dart' show DbException;
import 'db_ai_policy.dart';
import 'db_bridge.dart';
import 'db_identity.dart';
import 'db_runner.dart';

/// This install's id on the bridge: random, and no name of the device.
Future<String> dbDeviceId() async {
  const key = 'sshbox.db.device';
  final prefs = await SharedPreferences.getInstance();
  final saved = prefs.getString(key);
  if (saved != null) return saved;
  final random = Random.secure();
  final id = [
    for (var i = 0; i < 16; i++)
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
  await prefs.setString(key, id);
  return id;
}

/// The key a picker gives a connection with no fingerprint yet: its SSH host
/// is pinned when it is picked.
String dbUnpinnedKey(DbConnection db) => 'db:${db.id}';

class AdeDatabases extends ChangeNotifier {
  AdeDatabases({
    required this.host,
    required this.open,
    required this.cli,
    required this.secrets,
    required this.label,
    required this.connected,
    required this.dial,
    required this.confirm,
    this.retry = const Duration(seconds: 2),
  });

  /// The host the agents run on.
  final HostProfile host;
  final Future<CommandChannel> Function(String command) open;
  final AgentCli cli;
  final SecretStore secrets;
  final String label;
  final bool Function() connected;

  /// Opens a connection, as a database tab does.
  final Future<DbSession> Function(DbConnection db) dial;

  /// Safe mode's own checks on a tap, see [dbTapGate].
  final Future<bool?> Function(DbConnection db, String statement) confirm;
  final Duration retry;

  DbBridge? _bridge;
  DbBridge? get bridge => _bridge;

  /// The saved hosts, for the names beside connections.
  Map<String, HostProfile> get hosts => _hosts;
  Map<String, HostProfile> _hosts = const {};

  CommandChannel? _channel;
  StreamSubscription<String>? _lines;
  GrpcDbBridgeStream? _grpcBridge;
  StreamSubscription<pb.DbBridgeFrame>? _grpcFrames;
  bool _grpcBridgeUnavailable = false;
  Timer? _retry;
  var _unanswered = 0;
  var _disposed = false;
  final _sessions = <String, ({String saved, DbSession session})>{};

  /// Whether the database bridge is currently connected over gRPC.
  bool get usingGrpc => _grpcBridge != null;

  void _sendLine(String line) {
    final grpcBridge = _grpcBridge;
    if (grpcBridge != null && !grpcBridge.isClosed) {
      grpcBridge.sendLine(line);
      return;
    }
    _channel?.write(Uint8List.fromList(utf8.encode('$line\n')));
  }

  Future<void> start() async {
    final device = await dbDeviceId();
    if (_disposed) return;
    _bridge = DbBridge(
      host: host.id,
      device: device,
      send: _sendLine,
      connections: locals,
      runner: DbRunner(session),
      grants: cli.dbGrants,
      confirm: (local, statement) => confirm(local.db, statement),
    )..addListener(notifyListeners);
    databasesChanged.addListener(_saved);
    // A Never picked in Settings reaches the helper at once.
    dbAiPolicy.addListener(_saved);
    await _connect();
  }

  var _settingUp = 0;

  void _saved() {
    if (_settingUp == 0) unawaited(_bridge?.refresh());
  }

  /// "Set up now": [edit] saves the connection, and the helper hears of it
  /// only once this device's grant for it is kept. True once [id] is answered.
  Future<bool> setUp(String id, Future<bool> Function() edit) async {
    _settingUp++;
    try {
      return await edit() && await (_bridge?.setUp(id) ?? Future.value(false));
    } finally {
      _settingUp--;
      _saved();
    }
  }

  /// This profile's saved connections with their fingerprints.
  Future<List<DbLocal>> locals() async {
    _hosts = {for (final h in await HostRepository(secrets).load()) h.id: h};
    await dbAiPolicy.load();
    final out = <DbLocal>[];
    for (final db in await loadDatabases()) {
      // With no host it is this device's own, of the profile it was saved in.
      final via = _hosts[db.hostId];
      final profile = db.direct
          ? db.profileId ?? defaultProfileId
          : via?.profile;
      if (profile != host.profile) continue;
      final pin = via == null
          ? null
          : await KnownHostStore(via.profile).pinnedKey(via.host, via.port);
      out.add(
        DbLocal(
          db: db,
          name: db.displayName(via),
          fp: dbFingerprint(db, hostPin: pin),
          hostPin: pin,
        ),
      );
    }
    return out;
  }

  /// [db]'s session, opened once and again after it was edited or lost. What
  /// opening said stays here: it may name an address, and the answer goes to
  /// Anthropic.
  Future<DbSession> session(DbConnection db, {bool asked = false}) async {
    final saved = jsonEncode(db.toJson());
    final held = _sessions[db.id];
    if (held != null) {
      final status = held.session.sshStatus?.value;
      if (held.saved == saved &&
          status != SessionStatus.closed &&
          status != SessionStatus.failed) {
        return held.session;
      }
      _sessions.remove(db.id);
      unawaited(held.session.close());
    }
    final DbSession opened;
    try {
      // A query of an agent's own is nobody opening the database: it is
      // refused rather than asked about.
      await movedGate.checkDatabase(secrets, db, quiet: !asked);
      opened = await dial(db);
    } catch (error) {
      appLog.add('agent database: could not connect (${error.runtimeType})');
      throw const DbException(
        '$appName could not connect to this database on this device.',
      );
    }
    if (_disposed) {
      await opened.close();
      throw const DbException('The window closed.');
    }
    _sessions[db.id] = (saved: saved, session: opened);
    return opened;
  }

  /// The picker's Allow: a connection not pinned yet is connected first, which
  /// is where the user trusts its SSH host and it gets a fingerprint.
  Future<void> pick(String id, Set<String> keys, {required bool whole}) async {
    final bridge = _bridge;
    if (bridge == null) return;
    bridge.pick(id, await _fingerprints(bridge, keys), whole: whole);
  }

  /// [keys] as fingerprints: a connection with none yet is dialled once, which
  /// pins its SSH host.
  Future<Set<String>> _fingerprints(DbBridge bridge, Set<String> keys) async {
    final unpinned = [
      for (final l in bridge.locals)
        if (l.fp == null && keys.contains(dbUnpinnedKey(l.db))) l.db,
    ];
    if (unpinned.isNotEmpty) {
      for (final db in unpinned) {
        try {
          await session(db, asked: true);
        } on DbException {
          // Not pinned, then; what was picked beside it still goes.
        }
      }
      await bridge.refresh();
    }
    return {
      ...keys,
      for (final l in bridge.locals)
        if (l.fp != null && keys.contains(dbUnpinnedKey(l.db))) l.fp!,
    };
  }

  /// Allows [keys] for every agent of [ws], here and on the host.
  Future<void> allow(String ws, Set<String> keys) async {
    final bridge = _bridge;
    if (bridge == null) return;
    for (final fp in await _fingerprints(bridge, keys)) {
      final local = bridge.localOf(fp);
      if (local == null || local.never) continue;
      await bridge.own.add(host.id, ws, '', [fp]);
      await cli.dbGrant(ws, null, local.descriptor);
    }
  }

  /// Takes [fp] from [ws], or from the agent in [tab] alone. This device's own
  /// goes first: a host that cannot be told leaves less allowed, not more.
  Future<void> revoke(String ws, String? tab, String fp) async {
    await _bridge?.own.remove(host.id, ws, tab ?? '', fp);
    await cli.dbRevoke(ws, tab, fp);
  }

  static String _frameToLine(pb.DbBridgeFrame frame) {
    if (frame.jsonPayload.isNotEmpty) {
      return utf8.decode(frame.jsonPayload, allowMalformed: true);
    }
    return jsonEncode(<String, Object?>{
      if (frame.type.isNotEmpty) 't': frame.type,
      if (frame.id.isNotEmpty) 'id': frame.id,
      if (frame.device.isNotEmpty) 'device': frame.device,
    });
  }

  Future<void> _connect() async {
    _retry?.cancel();
    final bridge = _bridge;
    if (_disposed ||
        bridge == null ||
        _channel != null ||
        _grpcBridge != null) {
      return;
    }
    // Not up yet: nothing to count against the helper.
    if (!connected()) return _later(retry);
    if (!_grpcBridgeUnavailable && cli.grpc != null) {
      final grpcClient = await cli.resolveGrpc();
      if (_disposed || _channel != null || _grpcBridge != null) return;
      if (grpcClient != null) {
        try {
          final stream = await grpcClient.openDbBridge();
          if (_disposed) {
            unawaited(stream.close());
            return;
          }
          _grpcBridge = stream;
          _grpcFrames = stream.frames.listen(
            (frame) => unawaited(bridge.onLine(_frameToLine(frame))),
            onDone: _onGrpcDone,
            onError: (Object error) => _onGrpcDone(error),
            cancelOnError: true,
          );
          await bridge.start();
          return;
        } catch (error) {
          if (error is GrpcError && error.code == StatusCode.unimplemented) {
            _grpcBridgeUnavailable = true;
          }
          _grpcBridge = null;
          // Fall through transparently to the legacy CLI db-bridge channel.
        }
      }
    }
    try {
      final channel = await open(AgentCommands.dbBridge(label));
      if (_disposed) {
        channel.close();
        return;
      }
      _channel = channel;
      _lines = utf8.decoder
          .bind(channel.output)
          .transform(const LineSplitter())
          .listen(
            (line) => unawaited(bridge.onLine(line)),
            onDone: _onDone,
            onError: (_) => _onDone(),
            cancelOnError: true,
          );
      await bridge.start();
    } catch (error) {
      appLog.add('agent database: no bridge (${error.runtimeType})');
      _channel = null;
      _later(retry * 5);
    }
  }

  void _onGrpcDone([Object? error]) {
    final bridge = _bridge;
    final stream = _grpcBridge;
    if (_disposed || bridge == null || stream == null) return;
    _grpcBridge = null;
    unawaited(_grpcFrames?.cancel());
    _grpcFrames = null;
    unawaited(stream.close());
    final wasWelcomed = bridge.welcomed;
    bridge.dropped();
    if (error is GrpcError && error.code == StatusCode.unimplemented) {
      _grpcBridgeUnavailable = true;
      unawaited(_connect());
      return;
    }
    _unanswered = wasWelcomed ? 0 : _unanswered + 1;
    if (_unanswered >= 3) {
      appLog.add('agent database: this jeansh-agent has no database bridge');
      return;
    }
    _later(retry);
  }

  void _later(Duration after) {
    if (_disposed) return;
    _retry?.cancel();
    _retry = Timer(after, () => unawaited(_connect()));
  }

  void _onDone() {
    final bridge = _bridge;
    if (_disposed || bridge == null || _channel == null) return;
    _unanswered = bridge.welcomed ? 0 : _unanswered + 1;
    _lines?.cancel();
    _channel?.close();
    _channel = null;
    _grpcFrames?.cancel();
    _grpcFrames = null;
    final grpcBridge = _grpcBridge;
    _grpcBridge = null;
    if (grpcBridge != null) unawaited(grpcBridge.close());
    bridge.dropped();
    // A helper that has no bridge ends at once, every time: three times is
    // enough to know.
    if (_unanswered >= 3) {
      appLog.add('agent database: this jeansh-agent has no database bridge');
      return;
    }
    _later(retry);
  }

  @override
  void dispose() {
    _disposed = true;
    _retry?.cancel();
    databasesChanged.removeListener(_saved);
    dbAiPolicy.removeListener(_saved);
    _lines?.cancel();
    _channel?.close();
    _channel = null;
    _grpcFrames?.cancel();
    _grpcFrames = null;
    final grpcBridge = _grpcBridge;
    _grpcBridge = null;
    if (grpcBridge != null) unawaited(grpcBridge.close());
    _bridge?.removeListener(notifyListeners);
    _bridge?.dispose();
    for (final held in _sessions.values) {
      unawaited(held.session.close());
    }
    _sessions.clear();
    super.dispose();
  }
}
