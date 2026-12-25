/// This device's end of `jeansh-agent db-bridge` (#548): it says which
/// databases it has, answers what the helper asks, and runs a statement only
/// under a grant its own user gave. A write runs only from a tap here, on the
/// statement shown here, and only once the helper says the tap was first:
/// anything running on the host can write to this channel, the agent included.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app_name.dart';
import '../../security/app_lock.dart';
import '../db_session.dart';
import '../safety/safety_gate.dart';
import '../wire.dart' show DbException;
import 'db_identity.dart';
import 'db_ai_policy.dart';
import 'db_result.dart';
import 'db_runner.dart';

/// One of this device's saved connections, as the bridge knows it.
class DbLocal {
  const DbLocal({
    required this.db,
    required this.name,
    required this.fp,
    this.hostPin,
  });

  final DbConnection db;
  final String name;

  /// Null until the SSH host's key is pinned, where the fingerprint needs it.
  final String? fp;
  final String? hostPin;

  /// The database's own Never, or what Settings says of its host.
  bool get never =>
      db.aiAccess == DbAiAccess.never ||
      dbAiPolicy.of(db.hostId) == DbAiAccess.never;

  DbGrant get descriptor =>
      DbGrant.of(db, fp: fp!, name: name, hostPin: hostPin);

  /// What the host is told before anything is allowed.
  Map<String, dynamic> get summary => {
    'fp': fp,
    'name': name,
    'engine': engineName(db.kind),
    'env': envWord(db.safety.env),
    'read_only': db.safety.readOnly,
  };
}

/// What this device's user has allowed, by host, workspace, agent and
/// database. The host's grants file alone allows nothing.
class DbOwnGrants {
  const DbOwnGrants();

  static const key = 'sshbox.db.granted';

  static String _id(String host, String ws, String tab, String fp) =>
      jsonEncode([host, ws, tab, fp]);

  /// The write going on, null when there is none.
  static Future<void>? _writes;

  static Future<Set<String>> _read() async => {
    ...?(await SharedPreferences.getInstance()).getStringList(key),
  };

  Future<void> _change(void Function(Set<String> all) edit) {
    final before = _writes;
    final done = () async {
      await before;
      final all = await _read();
      edit(all);
      await (await SharedPreferences.getInstance()).setStringList(key, [
        ...all,
      ]);
    }();
    late final Future<void> settled;
    settled = done.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_writes, settled)) _writes = null;
    });
    _writes = settled;
    return done;
  }

  /// Whether the agent in [tab] may use [fp] here: its own grant, or the
  /// workspace's. It waits for what is being written.
  Future<bool> has(String host, String ws, String tab, String fp) async {
    await _writes;
    final all = await _read();
    return all.contains(_id(host, ws, '', fp)) ||
        all.contains(_id(host, ws, tab, fp));
  }

  /// [tab] empty for the whole workspace.
  Future<void> add(String host, String ws, String tab, Iterable<String> fps) =>
      _change(
        (all) => all.addAll([for (final fp in fps) _id(host, ws, tab, fp)]),
      );

  Future<void> remove(String host, String ws, String tab, String fp) =>
      _change((all) => all.remove(_id(host, ws, tab, fp)));
}

/// Something the user is asked, under the id the helper gave it.
sealed class DbRequest {
  DbRequest({required this.id, required this.ws, required this.tab});

  final String id;
  final String ws;
  final String tab;
  DbAskState state = DbAskState.asking;
}

/// A write, or the one read safe mode asks about.
class DbAsk extends DbRequest {
  DbAsk({
    required super.id,
    required super.ws,
    required super.tab,
    required this.session,
    required this.fp,
    required this.name,
    required this.statement,
    required this.write,
    required this.local,
    required this.blocked,
    required this.impact,
    required this.mask,
    required this.maxRows,
  });

  final String session;
  final String fp;
  final String name;
  final String statement;

  /// This device's own judgement, or the helper's where that is stricter.
  final bool write;
  final DbLocal? local;

  /// Why it cannot be allowed here; blank when it can.
  final String blocked;
  final String impact;
  final List<String> mask;
  final int maxRows;
  DbAiResult? result;
  String error = '';

  /// How it went where another device was tapped; null until that is said.
  DbOutcome? outcome;

  /// Tapped, and through safe mode's own checks.
  bool _confirmed = false;
}

/// Which databases the agent may use.
class DbPick extends DbRequest {
  DbPick({
    required super.id,
    required super.ws,
    required super.tab,
    required this.wanted,
    this.differs = const [],
    this.confirming,
  });

  /// The fingerprints of this device's connections that were asked for.
  final Set<String> wanted;

  /// Allowed under the same name but set up otherwise here.
  final List<DbGrant> differs;

  /// Set when the grant exists and only this device has not agreed to it:
  /// true for the workspace's.
  final bool? confirming;

  Set<String> _picked = const {};
  bool _whole = false;
}

/// Allowed, but no connected device has the connection.
class DbSetup extends DbRequest {
  DbSetup({
    required super.id,
    required super.ws,
    required super.tab,
    required this.descriptor,
  });

  final DbGrant descriptor;
}

/// The gate's prompts for a statement whose card was tapped: the card was the
/// confirmation, so only what a tap cannot stand for is still asked, a name
/// to type. Nothing is trusted from here, and read-only is never lifted.
class _Tapped implements GatePrompter {
  _Tapped(this.ui);

  final GatePrompter ui;

  /// The user backed out of what was asked after the tap.
  bool cancelled = false;

  @override
  Future<GateAnswer> confirm(GateRequest request) async {
    if (request.typedTargets.isEmpty) {
      return const GateAnswer(confirmed: true);
    }
    final answer = await ui.confirm(request);
    cancelled = !answer.confirmed;
    return GateAnswer(confirmed: answer.confirmed, typed: answer.typed);
  }

  @override
  Future<bool> offerEnableWrites(ReadOnlyBlock block) async => false;

  @override
  Future<bool> typedConfirmation(String expected, String reason) =>
      ui.typedConfirmation(expected, reason);
}

/// A tapped statement through [db]'s safe mode: true to run it, false when
/// refused, null when the user backed out and the card still stands.
Future<bool?> dbTapGate(
  DbConnection db, {
  required String label,
  required String statement,
  required GatePrompter prompter,
  DbAuditLog? audit,
  BiometricAuth biometrics = const LocalBiometricAuth(),
}) async {
  final tapped = _Tapped(prompter);
  final gate = SafetyGate(
    connection: db,
    label: label,
    prompter: tapped,
    audit: audit,
    biometrics: biometrics,
  );
  try {
    final checked = await gate.check([dbPlanned(db, statement)]);
    if (checked.allowed) return true;
    return tapped.cancelled ? null : false;
  } finally {
    gate.dispose();
  }
}

class DbBridge extends ChangeNotifier {
  DbBridge({
    required this.host,
    required this.device,
    required this.send,
    required this.connections,
    required this.runner,
    required this.grants,
    required this.confirm,
    this.own = const DbOwnGrants(),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// The saved host this bridge is on.
  final String host;

  /// This install's random id.
  final String device;

  /// One line to the helper.
  final void Function(String line) send;
  final Future<List<DbLocal>> Function() connections;
  final DbRunner runner;

  /// The host's grants file for a workspace.
  final Future<DbGrants> Function(String ws) grants;

  /// Safe mode's own checks on a tap, as [dbTapGate].
  final Future<bool?> Function(DbLocal local, String statement) confirm;
  final DbOwnGrants own;
  final DateTime Function() _now;

  List<DbLocal> _locals = const [];
  final _requests = <String, DbRequest>{};
  final _ran = <String>{};
  final _closed = <String, DbAskState>{};
  final _outcomes = <String, DbOutcome>{};
  bool _disposed = false;

  /// Reads allowed, and refused, for an agent session's life.
  final _reads = <String>{};
  final _noReads = <String>{};
  DateTime? _active;

  /// Whether the helper answered: an old one has no bridge and never does.
  bool get welcomed => _welcomed;
  bool _welcomed = false;

  /// The channel went: nothing still unanswered can be answered on it, and
  /// no `go` of it can come.
  void dropped() {
    _welcomed = false;
    _requests.removeWhere(
      (_, r) => r.state == DbAskState.asking || r.state == DbAskState.allowed,
    );
    notifyListeners();
  }

  /// The question [id], null when there is none (any more).
  DbRequest? request(String id) => _requests[id];

  List<DbLocal> get locals => _locals;

  void _send(Map<String, dynamic> line) => send(jsonEncode(line));

  Map<String, dynamic> get _offered => {
    'connections': [
      for (final fp in {for (final l in _locals) ?l.fp})
        if (!localOf(fp)!.never) localOf(fp)!.summary,
    ],
    'never': [
      for (final fp in {for (final l in _locals) ?l.fp})
        if (localOf(fp)!.never) fp,
    ],
  };

  Future<void> start() async {
    _locals = await connections();
    _send({'t': 'hello', 'v': 1, 'device': device, ..._offered});
  }

  /// The saved connections changed.
  Future<void> refresh() async {
    _locals = await connections();
    _send({'t': 'connections', ..._offered});
    notifyListeners();
  }

  /// The user is at this device: said at most once in ten seconds.
  void active() {
    final now = _now();
    final last = _active;
    if (last != null && now.difference(last) < const Duration(seconds: 10)) {
      return;
    }
    _active = now;
    _send({'t': 'active'});
  }

  /// The saved connection with [fp]. Two may be one database: the stricter
  /// of them answers.
  DbLocal? localOf(String fp) {
    int strictness(DbLocal l) =>
        (l.never ? 100 : 0) +
        (l.db.safety.readOnly ? 10 : 0) +
        l.db.safety.level;
    final same = _locals.where((l) => l.fp == fp).toList()
      ..sort((a, b) => strictness(b) - strictness(a));
    return same.firstOrNull;
  }

  /// One line from the helper. A line that is not understood is dropped.
  Future<void> onLine(String line) async {
    final Object? json;
    try {
      json = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (json is! Map<String, dynamic>) return;
    final id = json['id'] is String ? json['id'] as String : '';
    switch (json['t']) {
      case 'welcome':
        _welcomed = true;
        notifyListeners();
      case 'check':
        await _check(id, json);
      case 'run':
        await _run(id, json);
      case 'ask':
        await _ask(id, json);
      case 'pick':
        await _pick(id, json);
      case 'setup':
        _setup(id, json);
      case 'go':
        await _go(id);
      case 'answered':
        _close(id, DbAskState.elsewhere);
      case 'cancelled':
        _close(id, DbAskState.gone);
      case 'outcome':
        _outcome(id, json);
      case 'grants':
        notifyListeners();
    }
  }

  static String _text(Map<String, dynamic> json, String key) =>
      json[key] is String ? json[key] as String : '';

  static List<String> _strings(Object? list) => [
    if (list is List) ...list.whereType<String>(),
  ];

  String _readKey(Map<String, dynamic> json) => jsonEncode([
    for (final k in ['ws', 'tab', 'session', 'fp']) _text(json, k),
  ]);

  Future<bool> _granted(Map<String, dynamic> json) =>
      own.has(host, _text(json, 'ws'), _text(json, 'tab'), _text(json, 'fp'));

  /// Why [local] may not be asked for [statement] at all; blank when it may.
  String _refusal(DbLocal? local, {required bool write}) {
    if (local == null) {
      return "Not available: this database's settings aren't on this device.";
    }
    if (local.never) {
      return '$appName refused: ${local.name} is hidden from agents';
    }
    if (write && local.db.safety.readOnly) {
      return '$appName refused: ${local.name} is read-only';
    }
    return '';
  }

  static bool _isWrite(DbLocal? local, Map<String, dynamic> json) =>
      local != null &&
      _text(json, 'op') != 'schema' &&
      classifyForAgent(local.db, _text(json, 'statement')).risk.isWrite;

  /// Safe mode asks before reading at these levels.
  static bool _asksReads(DbLocal local) =>
      local.db.safety.level == 2 || local.db.safety.level == 4;

  Future<void> _check(String id, Map<String, dynamic> json) async {
    final local = localOf(_text(json, 'fp'));
    final write = _isWrite(local, json);
    var refused = _refusal(local, write: write);
    if (refused.isEmpty && !write && _noReads.contains(_readKey(json))) {
      refused = 'Denied by the user';
    }
    final confirm = refused.isEmpty && !await _granted(json);
    final statement = _text(json, 'statement');
    final schema = _text(json, 'op') == 'schema';
    final ok = refused.isEmpty && !confirm;
    _send({
      't': 'checked',
      'id': id,
      'class': write ? 'write' : 'read',
      'ask':
          ok &&
          !schema &&
          (write || _asksReads(local!) && !_reads.contains(_readKey(json))),
      'impact': ok && write ? await runner.impact(local!.db, statement) : '',
      'safe': local == null
          ? ''
          : [
              '${local.db.safety.level}',
              if (local.db.safety.env != DbEnvironment.none)
                envWord(local.db.safety.env),
            ].join(' · '),
      'danger':
          ok &&
          write &&
          classifyForAgent(local!.db, statement).risk ==
              CommandRisk.destructive,
      if (refused.isNotEmpty) 'refused': refused,
      if (confirm) 'confirm': true,
    });
  }

  /// A read, or the schema, with no question: only what this device's user
  /// has allowed, and only what needs no tap.
  Future<void> _run(String id, Map<String, dynamic> json) async {
    if (!_ran.add(id)) return;
    final local = localOf(_text(json, 'fp'));
    final write = _isWrite(local, json);
    final schema = _text(json, 'op') == 'schema';
    var refused = _refusal(local, write: write);
    if (refused.isEmpty && !schema && _noReads.contains(_readKey(json))) {
      refused = 'Denied by the user';
    }
    if (refused.isNotEmpty) return _failed(id, refused);
    if (write ||
        !await _granted(json) ||
        !schema && _asksReads(local!) && !_reads.contains(_readKey(json))) {
      _send({'t': 'needs_ask', 'id': id});
      return;
    }
    try {
      final result = schema
          ? await runner.schema(
              local!.db,
              name: local.name,
              table: _text(json, 'table'),
              connection: local.fp!.substring(0, 16),
              ranOn: device,
            )
          : await runner.run(
              local!.db,
              _text(json, 'statement'),
              write: false,
              name: local.name,
              mask: _strings(json['mask']),
              connection: local.fp!.substring(0, 16),
              ranOn: device,
              maxRows: json['max_rows'] is int ? json['max_rows'] : dbMaxRows,
            );
      _ok(id, result);
    } catch (error) {
      _failed(id, _said(error));
    }
  }

  /// The database's own words; anything else may name an address, and these
  /// go to Anthropic.
  static String _said(Object error) => error is DbException
      ? error.message
      : '$appName could not run it on this device.';

  void _ok(String id, DbAiResult result) =>
      _send({'t': 'result', 'id': id, 'ok': true, 'result': result.toJson()});

  void _failed(String id, String error) =>
      _send({'t': 'result', 'id': id, 'ok': false, 'error': error});

  /// The first request under an id stands: a second one, still being made
  /// when the first was shown, must not change what a tap would run.
  /// Says how another device's run of [id] ended. It may come before the card
  /// is made.
  void _outcome(String id, Map<String, dynamic> json) {
    final allowed = json['allowed'];
    if (id.isEmpty || allowed is! bool) return;
    final affected = json['affected'];
    final outcome = (
      allowed: allowed,
      affected: affected is int ? affected : null,
      error: _text(json, 'error'),
    );
    switch (_requests[id]) {
      case final DbAsk ask when ask.state == DbAskState.elsewhere:
        ask.outcome = outcome;
        notifyListeners();
      case null:
        _outcomes[id] = outcome;
      default:
    }
  }

  void _put(DbRequest request) {
    if (_requests.containsKey(request.id)) return;
    request.state = _closed.remove(request.id) ?? request.state;
    final outcome = _outcomes.remove(request.id);
    if (request is DbAsk) request.outcome = outcome;
    _requests[request.id] = request;
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> _ask(String id, Map<String, dynamic> json) async {
    if (id.isEmpty || _requests.containsKey(id)) return;
    final local = localOf(_text(json, 'fp'));
    final statement = _text(json, 'statement');
    final write =
        _text(json, 'kind') != 'read' ||
        local != null && classifyForAgent(local.db, statement).risk.isWrite;
    var blocked = '';
    if (local == null || local.never) {
      blocked =
          "This database's settings aren't on this device. Answer on another "
          'device.';
    } else if (write && local.db.safety.readOnly) {
      blocked = '${local.name} is read-only on this device.';
    } else if (!await _granted(json)) {
      blocked =
          "You haven't allowed this database on this device. Answer on "
          'another device.';
    }
    _put(
      DbAsk(
        id: id,
        ws: _text(json, 'ws'),
        tab: _text(json, 'tab'),
        session: _text(json, 'session'),
        fp: _text(json, 'fp'),
        name: local?.name ?? _text(json, 'name'),
        statement: statement,
        write: write,
        local: local,
        blocked: blocked,
        // This device's own estimate, where it can make one.
        impact: write && blocked.isEmpty
            ? await runner.impact(local!.db, statement)
            : '',
        mask: _strings(json['mask']),
        maxRows: json['max_rows'] is int ? json['max_rows'] : dbMaxRows,
      ),
    );
  }

  String _readKeyOf(DbAsk ask) =>
      jsonEncode([ask.ws, ask.tab, ask.session, ask.fp]);

  /// The user tapped Allow on [id].
  Future<void> allow(String id) async {
    final ask = _requests[id];
    if (ask is! DbAsk ||
        ask.state != DbAskState.asking ||
        ask.blocked.isNotEmpty) {
      return;
    }
    ask.state = DbAskState.allowed;
    notifyListeners();
    bool? go;
    try {
      go = await confirm(ask.local!, ask.statement);
    } catch (_) {
      go = null;
    }
    // Answered elsewhere, or given up on, while safe mode asked.
    if (ask.state != DbAskState.allowed) return;
    if (go == null) {
      ask.state = DbAskState.asking;
      notifyListeners();
      return;
    }
    if (!go) return deny(id);
    ask._confirmed = true;
    _send({'t': 'answer', 'id': id, 'allow': true});
  }

  /// The user tapped Deny, or Not now.
  void deny(String id) {
    final request = _requests[id];
    if (request == null ||
        request.state != DbAskState.asking &&
            request.state != DbAskState.allowed) {
      return;
    }
    request.state = DbAskState.denied;
    if (request is DbPick) {
      _send({
        't': 'picked',
        'id': id,
        'allow': false,
        'scope': 'agent',
        'connections': const [],
      });
    } else {
      if (request is DbAsk && !request.write) {
        _noReads.add(_readKeyOf(request));
      }
      _send({'t': 'answer', 'id': id, 'allow': false});
    }
    notifyListeners();
  }

  /// The user picked [fps] on [id], for this agent or, with [whole], the
  /// workspace.
  void pick(String id, Set<String> fps, {required bool whole}) {
    final request = _requests[id];
    if (request is! DbPick || request.state != DbAskState.asking) return;
    final chosen = [
      for (final fp in fps)
        if (localOf(fp) case final l? when !l.never) l,
    ];
    if (chosen.isEmpty) return;
    request
      .._picked = {for (final l in chosen) l.fp!}
      .._whole = whole
      ..state = DbAskState.allowed;
    _send({
      't': 'picked',
      'id': id,
      'allow': true,
      'scope': whole ? 'workspace' : 'agent',
      'connections': [for (final l in chosen) l.descriptor.toJson()],
    });
    notifyListeners();
  }

  Future<void> _go(String id) async {
    final request = _requests[id];
    // A go for what was not tapped here is ignored.
    if (request == null || request.state != DbAskState.allowed) return;
    switch (request) {
      case DbPick():
        request.state = DbAskState.done;
        await own.add(
          host,
          request.ws,
          request._whole ? '' : request.tab,
          request._picked,
        );
        notifyListeners();
      case DbAsk():
        if (!request._confirmed || !_ran.add(id)) return;
        request.state = DbAskState.running;
        notifyListeners();
        if (!request.write) _reads.add(_readKeyOf(request));
        final local = request.local!;
        try {
          final result = await runner.run(
            local.db,
            request.statement,
            write: request.write,
            name: local.name,
            mask: request.mask,
            connection: local.fp!.substring(0, 16),
            ranOn: device,
            maxRows: request.maxRows,
          );
          request.result = result;
          _ok(id, result);
          if (request.state == DbAskState.running) {
            request.state = DbAskState.done;
          }
        } catch (error) {
          request.error = _said(error);
          _failed(id, request.error);
          if (request.state == DbAskState.running) {
            request.state = DbAskState.failed;
          }
        }
        notifyListeners();
      case DbSetup():
        return;
    }
  }

  /// The user pressed Cancel on a running card.
  Future<void> cancel(String id) async {
    if (_requests[id]?.state != DbAskState.running) return;
    _send({'t': 'cancel', 'id': id});
    await runner.cancel();
  }

  void _close(String id, DbAskState state) {
    final request = _requests[id];
    if (request == null) {
      if (id.isNotEmpty) _closed[id] = state;
      return;
    }
    switch (request.state) {
      case DbAskState.asking || DbAskState.allowed:
      // A "no" that came second stands for nothing.
      case DbAskState.denied when state == DbAskState.elsewhere:
      case DbAskState.running when state == DbAskState.gone:
        break;
      default:
        return;
    }
    request.state = state;
    notifyListeners();
  }

  Future<void> _pick(String id, Map<String, dynamic> json) async {
    if (id.isEmpty || _requests.containsKey(id)) return;
    // Hosts pinned since the channel opened have fingerprints now.
    _locals = await connections();
    final asked = _strings(json['wanted']);
    final wanted = {
      for (final l in _locals)
        if (l.fp != null &&
            !l.never &&
            (asked.contains(l.fp) || asked.contains(l.name)))
          l.fp!,
    };
    final ws = _text(json, 'ws');
    final here = json['here'] == true;
    bool? confirming;
    if (here) {
      // Which of its grants is being agreed to: the workspace's or an
      // agent's. Nothing to agree to where this device has none of them.
      if (wanted.isEmpty) return;
      confirming = await _workspaceHas(ws, wanted);
    }
    _put(
      DbPick(
        id: id,
        ws: ws,
        tab: _text(json, 'tab'),
        wanted: wanted,
        differs: [
          if (json['differs'] case final List list)
            for (final d in list)
              if (d is Map) ?DbGrant.parse(d['granted']),
        ],
        confirming: confirming,
      ),
    );
  }

  /// Whether the host's file grants one of [fps] to the whole workspace. Where
  /// the file cannot be read, the narrower answer: no.
  Future<bool> _workspaceHas(String ws, Set<String> fps) async {
    try {
      return (await grants(ws)).workspace.any((g) => fps.contains(g.fp));
    } catch (_) {
      return false;
    }
  }

  void _setup(String id, Map<String, dynamic> json) {
    final descriptor = DbGrant.parse(json['descriptor']);
    if (id.isEmpty || descriptor == null || _requests.containsKey(id)) return;
    _put(
      DbSetup(
        id: id,
        ws: _text(json, 'ws'),
        tab: _text(json, 'tab'),
        descriptor: descriptor,
      ),
    );
  }

  /// "Set up now" saved a connection. False when it is not the one asked for.
  Future<bool> setUp(String id) async {
    final request = _requests[id];
    // The helper may see the connection, and close the card, before this is
    // through: the user's own "Set up now" still stands.
    if (request is! DbSetup ||
        request.state != DbAskState.asking &&
            request.state != DbAskState.elsewhere) {
      return false;
    }
    _locals = await connections();
    final fp = request.descriptor.fp;
    final local = localOf(fp);
    if (local == null || local.never) return false;
    // The grant's own scope, as the host has it. It is kept before the helper
    // hears of the connection, or its check would find no grant here.
    final whole = await _workspaceHas(request.ws, {fp});
    await own.add(host, request.ws, whole ? '' : request.tab, [fp]);
    request.state = DbAskState.done;
    await refresh();
    _send({'t': 'ready', 'id': id});
    notifyListeners();
    return true;
  }
}
