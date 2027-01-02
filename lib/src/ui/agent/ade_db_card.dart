/// The database cards in an agent's conversation (#548): the question the
/// bridge holds, at its place in the chat, and the result under its tool row.
library;

import 'package:flutter/material.dart';

import '../../app_name.dart';
import '../../chat/claude_chat.dart';
import '../../data/host_repository.dart';
import '../../data/known_host_store.dart';
import '../../data/profile_store.dart';
import '../../db/ai/ade_databases.dart';
import '../../db/ai/db_bridge.dart';
import '../../db/ai/db_identity.dart';
import '../../db/ai/db_result.dart';
import '../../db/db_session.dart';
import '../../db/safety/safety_gate.dart';
import '../../db/wire.dart' show DbException;
import '../composer_chips.dart' show composerSheetBelow;
import '../termul/components.dart';
import '../termul/termul_theme.dart';
import '../toast.dart';
import 'db_access_cards.dart';
import 'db_add_connection.dart';
import 'db_result_cards.dart';

/// Shows a statement in this device's Database tab: [run] for a read, a write
/// only filled in.
typedef OpenInDatabase = void Function(
  DbConnection db,
  String statement, {
  required bool run,
});

/// Why there is no Allow, or what was answered, where no card can be drawn.
Widget _line(BuildContext context, String text) => Text(
  text,
  style: TextStyle(
    color: TermulThemeData.of(context).palette.muted,
    fontSize: 12,
  ),
);

/// The picker's rows: every connection of this device, one not pinned yet
/// under [dbUnpinnedKey].
List<DbCardChoice> dbChoices(AdeDatabases databases) => [
  for (final l in databases.bridge?.locals ?? const <DbLocal>[])
    // One database saved twice is one choice, the strictest.
    if (l.fp == null || identical(databases.bridge!.localOf(l.fp!), l))
      DbCardChoice(
        fp: l.fp ?? dbUnpinnedKey(l.db),
        name: l.name,
        engine: engineName(l.db.kind),
        via: l.db.direct
            ? thisMachine
            : databases.hosts[l.db.hostId]?.displayName ?? '',
        env: l.db.safety.env,
        never: l.never,
      ),
];

/// Opens [statement] on the connection [match] picks, or says it is not here.
VoidCallback _opener(
  BuildContext context,
  AdeDatabases? databases,
  OpenInDatabase? open,
  bool Function(DbLocal local) match,
  String statement, {
  required bool write,
}) => () {
  final local = databases?.bridge?.locals.where(match).firstOrNull;
  if (local == null || open == null) {
    showToast(context, "This database's settings aren't on this device.");
    return;
  }
  open(local.db, statement, run: !write);
};

bool Function(DbLocal) _matches(DbAiResult result) =>
    (l) => result.connection.isNotEmpty
    ? l.fp?.startsWith(result.connection) ?? false
    : l.name == result.name;

bool Function(DbLocal) _matchesConnection(String connection) => (l) {
  if (connection.isEmpty) return false;
  final fp = l.fp;
  if (fp != null && (fp == connection || fp.startsWith(connection))) {
    return true;
  }
  return l.name.toLowerCase() == connection.toLowerCase();
};

String _inputText(ChatToolRun run, String key) {
  final value = run.input[key];
  return value is String ? value : '';
}

/// Whether [error] is a refusal, denial, disconnect, or missing-connection
/// notice from the helper/bridge rather than an error from the database.
bool _isDbRefusal(String error) {
  final text = error.trim();
  if (text.isEmpty) return true;
  if (text == 'Denied' ||
      text == 'Denied by the user' ||
      text == 'The user did not allow it' ||
      text == 'Cancelled by the user') {
    return true;
  }
  if (text.startsWith('Not available:') ||
      text.startsWith('No database called ') ||
      text.startsWith('Unknown tool or a missing argument') ||
      text.startsWith('The device that allowed it disconnected')) {
    return true;
  }
  // Current app name, plus the pre-2.0 name for older helpers or transcripts.
  final lower = text.toLowerCase();
  for (final app in {appName.toLowerCase(), 'jeansh'}) {
    if (lower == '$app is not connected' ||
        lower == '$app did not answer' ||
        lower.startsWith('$app refused:') ||
        lower.startsWith('$app sent no result')) {
      return true;
    }
  }
  return false;
}

bool _askMatchesCall(DbAsk ask, String connection, String statement) {
  if (ask.statement.trim() != statement.trim()) return false;
  if (connection.isEmpty) return true;
  if (ask.fp.isNotEmpty &&
      (ask.fp == connection || ask.fp.startsWith(connection))) {
    return true;
  }
  return ask.name.toLowerCase() == connection.toLowerCase();
}

bool _askMatchesResult(DbAsk ask, DbAiResult result) {
  if (ask.statement.trim() != result.statement.trim()) return false;
  if (result.connection.isNotEmpty && ask.fp.isNotEmpty) {
    if (!ask.fp.startsWith(result.connection)) return false;
  } else if (ask.name != result.name) {
    return false;
  }
  return true;
}

/// Whether a live [DbAskCard] in [dbRequests] already displays this write's
/// outcome (so the tool row must not show a second result underneath).
bool _hasWriteAskCard(
  DbAiResult result, {
  required AdeDatabases? databases,
  required String tab,
  required Iterable<ChatDbRequest> dbRequests,
}) {
  final bridge = databases?.bridge;
  if (bridge == null) return false;
  for (final entry in dbRequests) {
    final req = bridge.request(entry.id);
    if (req is! DbAsk || !req.write || (tab.isNotEmpty && req.tab != tab)) {
      continue;
    }
    if (!_askMatchesResult(req, result)) continue;
    switch (req.state) {
      case DbAskState.done:
        final r = req.result;
        if (r != null && r.affected == result.affected && r.ms == result.ms) {
          return true;
        }
      case DbAskState.elsewhere:
        final outcome = req.outcome;
        if (outcome != null &&
            outcome.allowed &&
            outcome.affected == result.affected) {
          return true;
        }
      default:
        break;
    }
  }
  return false;
}

/// Whether a live [DbAskCard] in [dbRequests] already displays this failure.
bool _hasFailedAskCard(
  String connection,
  String statement,
  String error, {
  required AdeDatabases? databases,
  required String tab,
  required Iterable<ChatDbRequest> dbRequests,
}) {
  final bridge = databases?.bridge;
  if (bridge == null) return false;
  for (final entry in dbRequests) {
    final req = bridge.request(entry.id);
    if (req is! DbAsk || (tab.isNotEmpty && req.tab != tab)) continue;
    if (!_askMatchesCall(req, connection, statement)) continue;
    if (req.state == DbAskState.failed && req.error.trim() == error.trim()) {
      return true;
    }
    if (req.state == DbAskState.elsewhere &&
        req.outcome != null &&
        req.outcome!.error.trim() == error.trim()) {
      return true;
    }
  }
  return false;
}

ChatDbRequest? _matchingDbRequest(
  Iterable<ChatDbRequest> dbRequests,
  String connection,
  String statement,
) {
  for (final entry in dbRequests) {
    final card = entry.card;
    final cardStatement = card['statement'];
    if (cardStatement is! String || cardStatement.trim() != statement.trim()) {
      continue;
    }
    if (connection.isEmpty) return entry;
    final fp = card['fp'];
    final name = card['name'];
    if (fp is String && (fp == connection || fp.startsWith(connection))) {
      return entry;
    }
    if (name is String && name.toLowerCase() == connection.toLowerCase()) {
      return entry;
    }
  }
  return null;
}

/// "Set up now": the "Add connection" form filled from the grant.
Future<void> setUpDatabase(
  BuildContext context,
  AdeDatabases databases,
  DbSetup setup,
) async {
  final grant = setup.descriptor;
  final kind = DbKind.values
      .where((k) => engineName(k) == grant.engine)
      .firstOrNull;
  if (kind == null) {
    showToast(context, 'This $appName cannot connect to ${grant.engine}.');
    return;
  }
  final hosts = [
    for (final h in await HostRepository(databases.secrets).load())
      if (h.profile == databases.host.profile) h,
  ];
  // The host it was allowed through, by its key. An address that means the
  // same from anywhere goes through the agents' own; else it is asked.
  String? known;
  for (final h in hosts) {
    final pin = await KnownHostStore(h.profile).pinnedKey(h.host, h.port);
    if (pin != null && pin == grant.via) {
      known = h.id;
      break;
    }
  }
  // The agents' own is no saved host when they run on this machine.
  final mine = hosts.where((h) => h.id == databases.host.id).firstOrNull?.id;
  final through = known ?? mine ?? hosts.firstOrNull?.id;
  if (!context.mounted) return;
  if (through == null) {
    showToast(context, 'Save the SSH host this database runs through first.');
    return;
  }
  final ask = known == null && (grant.via.isNotEmpty || mine == null);
  var saved = false;
  final answered = await databases.setUp(setup.id, () async {
    final phone = MediaQuery.sizeOf(context).width < composerSheetBelow;
    Widget form(BuildContext _) => DbAddConnection(
      grant: grant,
      kind: kind.label,
      host: databases.host.displayName,
      phone: phone,
      through: ask ? hosts : const [],
      initialThrough: through,
    );
    final added = phone
        ? await Navigator.of(
            context,
            rootNavigator: true,
          ).push<DbAdded>(MaterialPageRoute(builder: form))
        : await showDialog<DbAdded>(context: context, builder: form);
    if (added == null) return false;
    final db = DbConnection(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      profileId: profileStore.stamp,
      kind: kind,
      hostId: added.through!,
      name: grant.name,
      address: grant.host.isEmpty ? 'localhost' : grant.host,
      port: grant.port ?? kind.port,
      user: grant.user,
      database: grant.database,
      safety: DbSafety.defaultsFor(grant.env),
      maskedColumns: grant.mask.isEmpty ? defaultMaskedColumns : grant.mask,
    );
    await databases.secrets.write(
      DbConnection.passwordKey(db.id),
      added.password,
    );
    await saveDatabases([...await loadDatabases(), db]);
    saved = true;
    // A host never connected to has no key to tell the database by.
    if (ask) {
      try {
        await databases.session(db, asked: true);
      } on DbException catch (e) {
        if (context.mounted) showToast(context, e.message);
      }
    }
    return true;
  });
  if (saved && !answered && setup.state != DbAskState.gone && context.mounted) {
    showToast(context, 'Saved, but it is not the database that was allowed.');
  }
}

/// The question at [entry]'s place.
class AdeDbCard extends StatelessWidget {
  const AdeDbCard({
    super.key,
    required this.entry,
    required this.databases,
    required this.agent,
    required this.workspace,
    required this.tab,
    this.onOpen,
    this.asks,
  });

  final ChatDbRequest entry;
  final AdeDatabases? databases;

  /// The names the picker asks about.
  final String agent;
  final String workspace;
  final String tab;
  final OpenInDatabase? onOpen;

  /// What else is waiting in the conversation, as a card's Allow waits for.
  final String Function()? asks;

  @override
  Widget build(BuildContext context) {
    final databases = this.databases;
    if (databases == null) return _past(context);
    return ListenableBuilder(
      listenable: databases,
      builder: (context, _) {
        final bridge = databases.bridge;
        final request = bridge?.request(entry.id);
        // Not asked over this device's channel: the log's word is all.
        if (bridge == null || request == null || request.tab != tab) {
          return _past(context);
        }
        final phone = MediaQuery.sizeOf(context).width < composerSheetBelow;
        return switch (request) {
          DbAsk() => _ask(context, bridge, request, phone),
          DbPick() => _pick(context, bridge, request, phone),
          DbSetup() => _setup(context, bridge, request, phone),
        };
      },
    );
  }

  /// A card this device cannot answer: replayed, or another window's.
  Widget _past(BuildContext context) {
    final name = entry.card['name'];
    final what = name is String && name.isNotEmpty
        ? 'Database: $name'
        : 'Database request';
    return _line(
      context,
      entry.cancelled
          ? '$what · no longer waited for'
          : entry.answered
          ? '$what · answered'
          : '$what · waiting for an answer on another device',
    );
  }

  Widget _ask(BuildContext context, DbBridge bridge, DbAsk ask, bool phone) =>
      DbAskCard(
        name: ask.name,
        engine: ask.local == null ? '' : engineName(ask.local!.db.kind),
        env: ask.local?.db.safety.env ?? DbEnvironment.none,
        statement: ask.statement,
        state: ask.state,
        read: !ask.write,
        wide: !phone,
        impact: ask.impact,
        blocked: ask.blocked,
        result: ask.result,
        error: ask.error,
        outcome: ask.outcome,
        asks: asks,
        onAllow: () {
          bridge.active();
          bridge.allow(ask.id);
        },
        onDeny: () => bridge.deny(ask.id),
        onCancel: () => bridge.cancel(ask.id),
        onOpen: _opener(
          context,
          databases,
          onOpen,
          (l) => l.fp == ask.fp,
          ask.statement,
          write: ask.write,
        ),
      );

  Widget _pick(BuildContext context, DbBridge bridge, DbPick pick, bool phone) {
    switch (pick.state) {
      case DbAskState.asking:
        break;
      case DbAskState.denied:
        return _line(context, 'Database: not now');
      case DbAskState.elsewhere:
        return _line(context, 'Database: answered on another device');
      case DbAskState.gone:
        return _line(context, 'Database: no longer waited for');
      default:
        return _line(context, 'Database: allowed');
    }
    final databases = this.databases!;
    final host = databases.host.displayName;
    final differs = pick.differs.firstOrNull;
    final here = differs == null
        ? null
        : bridge.locals
              .where((l) => l.name == differs.name && l.fp != null && !l.never)
              .firstOrNull;
    if (differs != null && here != null) {
      return DbDiffersCard(
        workspace: workspace,
        host: host,
        granted: differs,
        here: here.descriptor,
        onAllow: () => databases.pick(pick.id, {here.fp!}, whole: false),
        onNotNow: () => bridge.deny(pick.id),
        phone: phone,
        asks: asks,
      );
    }
    return DbPickerCard(
      key: ValueKey('db-pick-${pick.id}'),
      agent: agent,
      workspace: workspace,
      host: host,
      phone: phone,
      choices: dbChoices(databases),
      wanted: pick.wanted,
      confirming: pick.confirming,
      asks: asks,
      onAllow: (fps, whole) {
        bridge.active();
        databases.pick(pick.id, fps, whole: whole);
      },
      onNotNow: () => bridge.deny(pick.id),
    );
  }

  Widget _setup(
    BuildContext context,
    DbBridge bridge,
    DbSetup setup,
    bool phone,
  ) {
    switch (setup.state) {
      case DbAskState.asking:
        break;
      case DbAskState.elsewhere:
        return _line(context, 'Database: answered on another device');
      case DbAskState.done:
        return _line(context, 'Database: ${setup.descriptor.name} set up');
      default:
        return _line(context, 'Database: not set up here');
    }
    return DbNoticeCard.notHere(
      granted: setup.descriptor,
      onSetUp: () => setUpDatabase(context, databases!, setup),
      onNotNow: () => bridge.deny(setup.id),
      phone: phone,
    );
  }
}

/// The card under a `mcp__jeansh-db__query` row; null for any other row, a
/// denied/refused/skipped call, a write already shown by its [DbAskCard], or
/// an answer that is no result.
Widget? adeDbResult(
  BuildContext context,
  ChatToolRun run, {
  required AdeDatabases? databases,
  OpenInDatabase? onOpen,
  String tab = '',
  Iterable<ChatDbRequest> dbRequests = const [],
}) {
  if (run.name != dbQueryTool || run.denied || run.skipped) return null;
  if (run.failed) {
    final error = run.result ?? '';
    if (_isDbRefusal(error) || DbAiResult.parse(error) != null) return null;
    final connection = _inputText(run, 'connection');
    final rawStatement = _inputText(run, 'statement');
    final statement = rawStatement.isNotEmpty
        ? rawStatement
        : _inputText(run, 'query');
    if (_hasFailedAskCard(
      connection,
      statement,
      error,
      databases: databases,
      tab: tab,
      dbRequests: dbRequests,
    )) {
      return null;
    }
    final match = _matchesConnection(connection);
    final local = databases?.bridge?.locals.where(match).firstOrNull;
    final card = _matchingDbRequest(dbRequests, connection, statement)?.card;
    final name = local?.name ??
        (card?['name'] is String && (card!['name'] as String).isNotEmpty
            ? card['name'] as String
            : connection.isNotEmpty
            ? connection
            : 'database');
    final engine = local != null
        ? engineName(local.db.kind)
        : (card?['engine'] is String ? card!['engine'] as String : '');
    final env = local?.db.safety.env ?? envOfLabel(card?['env']);
    return Padding(
      key: ValueKey('db-failed-${run.id}'),
      padding: const EdgeInsets.only(top: 6),
      child: Builder(
        builder: (context) => DbFailedCard(
          name: name,
          engine: engine,
          env: env,
          statement: statement,
          error: error,
          wide: MediaQuery.sizeOf(context).width >= composerSheetBelow,
          onOpen: _opener(
            context,
            databases,
            onOpen,
            match,
            statement,
            write: true,
          ),
        ),
      ),
    );
  }
  final result = run.dbResult ?? DbAiResult.parse(run.result ?? '');
  if (result == null) return null;
  if (result.write) {
    if (_hasWriteAskCard(
      result,
      databases: databases,
      tab: tab,
      dbRequests: dbRequests,
    )) {
      return null;
    }
    return Padding(
      key: ValueKey('db-result-${run.id}'),
      padding: const EdgeInsets.only(top: 4),
      child: TuiText(
        [dbAffected(result), if (result.ms > 0) took(result.ms)].join(' · '),
        tone: TuiTextTone.muted,
        size: 12,
      ),
    );
  }
  final device = databases?.bridge?.device ?? '';
  VoidCallback opener(BuildContext context) => _opener(
    context,
    databases,
    onOpen,
    _matches(result),
    result.statement,
    write: false,
  );
  return Padding(
    key: ValueKey('db-result-${run.id}'),
    padding: const EdgeInsets.only(top: 6),
    child: Builder(
      builder: (context) =>
          MediaQuery.sizeOf(context).width < composerSheetBelow
          ? DbResultCard(
              result: result,
              onShow: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) => DbResultSheet(
                  result: result,
                  device: device,
                  onOpen: opener(context),
                ),
              ),
            )
          : DbResultPanel(
              result: result,
              device: device,
              onOpen: opener(context),
            ),
    ),
  );
}
