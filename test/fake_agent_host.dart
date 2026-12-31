import 'dart:convert';

import 'package:sshbox/src/agent/agent_cli.dart';

/// A host's jeansh-agent as far as workspaces and starting go: answers the
/// commands [AgentCommands] builds, keeps the workspace files with the
/// host's `updated` stamp and refuses a stale `--if-updated` as the real
/// one does.
class FakeAgentHost {
  final Map<String, Map<String, dynamic>> files = {};
  final List<String> commands = [];

  /// What `jobs tail` prints.
  String jobOutput = '';

  /// What `peermessages` answers, by the session's name; a missing one has no
  /// messages. Null stands for a helper without the command, which prints
  /// nothing.
  Map<String, Map<String, dynamic>>? peerMessages = {};
  final Map<String, String> states = {};
  int _stamp = 0;
  int _sessions = 0;

  /// Starts in flight (one per agent, as the real helper is one process
  /// setting itself up), and how long a start takes. A second start of an
  /// agent still being set up is refused as the host refuses it.
  Duration startDelay = Duration.zero;
  final _settingUp = <String>{};

  /// What `import list` answers: Claude Code's sessions by folder, as the
  /// agent prints them; and the session ids `import adopt` refuses, with why.
  List<Map<String, dynamic>> importGroups = [];
  final Map<String, String> adoptRefusals = {};

  /// The home `import list` names; what `import adopt` fails with once it has
  /// stopped the session, once; what happens just before an adopt; and the
  /// sessions adopted, by `ws/tab`, as `list` then says of them.
  String home = '';
  String? failAdoptStart;
  void Function()? beforeAdopt;
  final Map<String, String> agentSessions = {};

  /// What `version` names among its features; which of the listed sessions
  /// `import list --peer` proves the agent talked with (null: every one of
  /// that name); and what each folder really is.
  List<String> features = ['bring'];

  /// What `limit` says, for a helper with `limit` among its [features].
  bool limitOn = true;
  List<String>? provenPeers;
  Map<String, String> realPaths = {};

  /// Every row of [importGroups] that is [session]: claude can list one
  /// twice.
  List<Map<String, dynamic>> importRows(String session) => [
    for (final g in importGroups)
      for (final r in g['sessions'] as List)
        if ((r as Map)['sessionId'] == session) r as Map<String, dynamic>,
  ];

  /// What `import list` says of copies among the proven, and whether a `ws
  /// put` is applied with its answer lost, every `ws list` after it failing.
  bool peerCopies = false;
  bool losePutAnswer = false;
  bool failLists = false;

  /// What `import status` answers by Claude session (a missing one is not
  /// found), and what `transcript` prints: the lines of a transcript.
  final Map<String, Map<String, dynamic>> sessions = {};
  final Map<String, List<String>> transcripts = {};

  /// The host's idle time (`idle --default`, null while nobody set one), each
  /// agent's own (`idle --set`, absent for one that follows the host), and
  /// what `list` says of an agent beyond its state: bg, cron, sleep_at,
  /// restart_pending.
  String? idleDefault;
  final Map<String, String> idleSet = {};
  final Map<String, Map<String, dynamic>> holds = {};

  /// Agents whose relay runs a helper from before relays reload themselves:
  /// `list` says they need one and `idle --set` refuses, until they are
  /// Whether `idle --set` on an old relay says it kept the choice.
  bool idleSaved = false;

  /// stopped and started.
  final Set<String> oldRelays = {};

  static int _secs(String v) => switch (v) {
    'never' || '0s' => 0,
    '5m' => 300,
    '15m' => 900,
    '30m' => 1800,
    '1h' => 3600,
    _ => 900,
  };

  /// The next start fails with this message.
  String? failNextStart;

  /// Every start fails with this message while it is set.
  String? failStarts;

  /// Whether the wake hooks are in the host's settings.json, as `hook status`
  /// says; null for a jeansh-agent that has no hooks (an unknown command).
  bool? hooksInstalled;

  /// What `hook install` refuses with, when it does.
  String? hookInstallError;

  /// The defaults and archived projects, as `ws pref` keeps them.
  final Map<String, dynamic> prefs = {};

  /// Runs before a put is applied, so a test can have another device write
  /// in between.
  void Function()? beforePut;

  /// Database grants by `ws/tab`, as `db grants|grant` keep them; a `ws put`
  /// that takes an agent off drops its own, as the real helper does.
  final Map<String, List<Map<String, dynamic>>> grants = {};

  /// Agents a `stop --if-idle` finds working, and agents no stop gets to end.
  final Set<String> busy = {};
  final Set<String> unstoppable = {};

  /// A helper from before `stop --if-idle`.
  bool noIfIdle = false;

  /// An agent from before project colours: it refuses a workspace with one.
  bool oldColours = false;

  static String _unquote(String body) => body.replaceAll(r"'\''", "'");

  Future<String> run(String command) async {
    commands.add(command);
    if (command.contains(' jobs stop ')) return jsonEncode({'stopped': true});
    if (command.contains(' jobs tail ')) return jobOutput;
    final asked = RegExp(r"peermessages --ws '.*' --name '([^']*)'$")
        .firstMatch(command);
    if (asked != null) {
      final answers = peerMessages;
      if (answers == null) return '';
      return jsonEncode(
        answers[asked.group(1)] ?? {'messages': [], 'more': false},
      );
    }
    final put = RegExp(
      r"^printf %s '(.*)' \| \S+ ws put '([^']+)'(?: --if-updated '([^']*)')?$",
      dotAll: true,
    ).firstMatch(command);
    if (put != null) {
      beforePut?.call();
      beforePut = null;
      final id = put.group(2)!;
      final ifUpdated = put.group(3);
      final doc = jsonDecode(_unquote(put.group(1)!)) as Map<String, dynamic>;
      final stored = files[id];
      if (oldColours && put.group(1)!.contains('"colour"')) {
        return jsonEncode({'error': 'unknown field "colour"'});
      }
      if (ifUpdated != null) {
        final ok = ifUpdated == 'new'
            ? stored == null
            : stored != null && stored['updated'] == ifUpdated;
        if (!ok) {
          return jsonEncode({
            'error': 'conflict',
            'updated': stored?['updated'] ?? '',
          });
        }
      }
      doc['updated'] = 'u${++_stamp}';
      files[id] = doc;
      final kept = {
        for (final p in doc['projects'] as List)
          for (final t in (p as Map)['tabs'] as List? ?? const [])
            '$id/${(t as Map)['id']}',
      };
      grants.removeWhere((k, _) => k.startsWith('$id/') && !kept.contains(k));
      if (losePutAnswer) {
        failLists = true;
        return '';
      }
      return jsonEncode(doc);
    }
    final listGrants = RegExp(r"db grants --ws '([^']+)'$").firstMatch(command);
    if (listGrants != null) {
      final ws = '${listGrants[1]}/';
      return jsonEncode({
        'agents': {
          for (final e in grants.entries)
            if (e.key.startsWith(ws)) e.key.substring(ws.length): e.value,
        },
      });
    }
    final grant = RegExp(
      r"^printf %s '(.*)' \| \S+ db grant --ws '([^']+)' --tab '([^']+)'$",
      dotAll: true,
    ).firstMatch(command);
    if (grant != null) {
      (grants['${grant[2]}/${grant[3]}'] ??= []).add(
        jsonDecode(_unquote(grant[1]!)) as Map<String, dynamic>,
      );
      return jsonEncode({'ok': true});
    }
    if (hooksInstalled != null && command.contains(' hook ')) {
      if (command.endsWith(' hook status')) {
        return jsonEncode({'ok': true, 'installed': hooksInstalled});
      }
      if (command.endsWith(' hook install')) {
        if (hookInstallError != null) {
          return jsonEncode({'error': hookInstallError});
        }
        hooksInstalled = true;
        return jsonEncode({'ok': true, 'installed': true, 'changed': true});
      }
      if (command.endsWith(' hook uninstall')) {
        hooksInstalled = false;
        return jsonEncode({'ok': true, 'installed': false, 'changed': true});
      }
    }
    if (command.endsWith(' version')) {
      return jsonEncode({
        'version': '1.0.0',
        'protocol': 1,
        'features': features,
      });
    }
    if (command.contains(' import list')) {
      final peer = RegExp(r"--peer '([^']*)'$").firstMatch(command)?[1];
      return jsonEncode({
        'groups': importGroups,
        'home': home,
        'real': realPaths,
        'peerCopies': peerCopies,
        if (peer != null)
          'peer':
              provenPeers ??
              [
                for (final g in importGroups)
                  for (final r in g['sessions'] as List)
                    if ('${(r as Map)['name']}'.toLowerCase() ==
                        peer.toLowerCase())
                      r['sessionId'],
              ],
      });
    }
    final status = RegExp(r"import status --session '([^']+)'")
        .firstMatch(command);
    if (status != null) {
      return jsonEncode(
        sessions[status.group(1)] ??
            {'found': false, 'live': false, 'busy': false},
      );
    }
    final transcript = RegExp(r"transcript --session '([^']+)'")
        .firstMatch(command);
    if (transcript != null) {
      return (transcripts[transcript.group(1)] ?? const []).join('\n');
    }
    final adopt = RegExp(
      r"import adopt --session '([^']+)' --ws '([^']+)' --tab '([^']+)'",
    ).firstMatch(command);
    if (adopt != null) {
      beforeAdopt?.call();
      beforeAdopt = null;
      // An agent of a workspace that is gone is stopped for this one, unless
      // it works; its own claude was what had the session listed as running in
      // a terminal.
      for (final e in agentSessions.entries.toList()) {
        if (e.value != adopt.group(1) ||
            e.key == '${adopt.group(2)}/${adopt.group(3)}' ||
            files.containsKey(e.key.split('/').first)) {
          continue;
        }
        if (busy.contains(e.key)) {
          return jsonEncode({
            'error':
                'Wren still runs it for a workspace that is gone, in the '
                'middle of a turn.',
            'code': 'agent_busy',
          });
        }
        states.remove(e.key);
        agentSessions.remove(e.key);
        for (final r in importRows(e.value)) {
          if (r['id'] == '') r['live'] = false;
        }
      }
      // A listed session is treated as the real helper treats it: live where
      // any of its rows is.
      final rows = importRows(adopt.group(1)!);
      if (rows.any((r) => r['live'] == true)) {
        final working = rows.any((r) => r['busy'] == true);
        if (!command.contains(' --stop') ||
            working && !command.contains(' --force')) {
          return jsonEncode({
            'error': 'session is alive',
            'code': 'session_live',
            'live': true,
          });
        }
        for (final r in rows) {
          r['live'] = false;
          r['busy'] = false;
        }
      }
      if (failAdoptStart case final why?) {
        failAdoptStart = null;
        return jsonEncode({'error': why});
      }
      if (rows.isNotEmpty) {
        agentSessions.putIfAbsent(
          '${adopt.group(2)}/${adopt.group(3)}',
          () => adopt.group(1)!,
        );
      }
      final refused = adoptRefusals[adopt.group(1)];
      if (refused != null) return jsonEncode({'error': refused});
      final known = sessions[adopt.group(1)];
      if (known != null && known['live'] == true) {
        if (!command.contains('--stop')) {
          return jsonEncode({'error': 'session is alive', 'live': true});
        }
        known['live'] = false;
      }
      final key = '${adopt.group(2)}/${adopt.group(3)}';
      // An agent that is there is handed back as it is, as the helper does.
      final there = states.containsKey(key);
      states.putIfAbsent(key, () => 'running');
      return jsonEncode({
        'session_id': agentSessions[key] ?? adopt.group(1),
        'agent': key,
        'was_running': there,
      });
    }
    if (command.endsWith('ws list')) {
      if (failLists) return '';
      return jsonEncode({'workspaces': files.values.toList(), 'prefs': prefs});
    }
    final pref = RegExp(r"ws pref '([^']+)' (\w+) '([^']+)'$")
        .firstMatch(command);
    if (pref != null) {
      final [ws, change, project] = [for (var i = 1; i <= 3; i++) pref[i]!];
      final archived = (prefs['archived'] ??= <String, dynamic>{}) as Map;
      final ids = (archived[ws] ??= <dynamic>[]) as List;
      if (change == 'default') {
        prefs['default_workspace'] = ws;
        (prefs['default'] ??= <String, dynamic>{}) as Map;
        (prefs['default'] as Map)[ws] = project;
      }
      if (change == 'archive') ids.add(project);
      if (change == 'restore') ids.remove(project);
      return jsonEncode({'prefs': prefs});
    }
    final del = RegExp(r"ws delete '([^']+)'$").firstMatch(command);
    if (del != null) {
      return jsonEncode({'deleted': files.remove(del.group(1)) != null});
    }
    final start = RegExp(
      r"start --ws '([^']+)' --tab '([^']+)'.*?(?: --resume '([^']+)')?$",
    ).firstMatch(command);
    if (start != null) {
      final key = '${start.group(1)}/${start.group(2)}';
      if (failStarts case final why?) return jsonEncode({'error': why});
      if (failNextStart != null) {
        final why = failNextStart!;
        failNextStart = null;
        return jsonEncode({'error': why});
      }
      if (_settingUp.contains(key)) {
        return jsonEncode({
          'error':
              'start: agent is running but has no meta: open meta.json: '
              'no such file or directory',
        });
      }
      _settingUp.add(key);
      if (startDelay > Duration.zero) await Future<void>.delayed(startDelay);
      _settingUp.remove(key);
      states.putIfAbsent(key, () => 'running');
      final resume = RegExp(r"--resume '([^']+)'").firstMatch(command);
      return jsonEncode({
        'session_id': resume?.group(1) ?? 'sess-${++_sessions}',
        'agent': key,
      });
    }
    final stop = RegExp(r"stop --ws '([^']+)' --tab '([^']+)'")
        .firstMatch(command);
    if (stop != null) {
      final key = '${stop.group(1)}/${stop.group(2)}';
      if (command.endsWith(' --if-idle')) {
        if (noIfIdle) {
          return jsonEncode({
            'error': 'stop: flag provided but not defined: -if-idle',
          });
        }
        if (busy.contains(key)) {
          return jsonEncode({
            'error': 'a turn is in progress',
            'code': 'agent_busy',
          });
        }
      }
      if (unstoppable.contains(key)) {
        return jsonEncode({'error': 'stop: the agent did not stop'});
      }
      states.remove(key);
      oldRelays.remove('${stop.group(1)}/${stop.group(2)}');
      return jsonEncode({'ok': true});
    }
    final idleDef = RegExp(r"idle --default '([^']+)'$").firstMatch(command);
    if (idleDef != null) {
      idleDefault = idleDef.group(1);
      return jsonEncode({'ok': true, 'default_secs': _secs(idleDefault!)});
    }
    final idleOne = RegExp(
      r"idle --ws '([^']+)' --tab '([^']+)' --set '([^']+)'$",
    ).firstMatch(command);
    if (idleOne != null) {
      final key = '${idleOne.group(1)}/${idleOne.group(2)}';
      if (oldRelays.contains(key)) {
        return jsonEncode({
          'error': 'this agent runs an older helper; reload it',
          'code': 'helper_too_old',
          if (idleSaved) 'saved': true,
        });
      }
      if (idleOne.group(3) == 'default') {
        idleSet.remove(key);
      } else {
        idleSet[key] = idleOne.group(3)!;
      }
      return jsonEncode({'ok': true});
    }
    final limit = RegExp(r" limit( --default (on|off))?$").firstMatch(command);
    if (limit != null) {
      // A helper without it prints its usage to stderr, and nothing here.
      if (!features.contains('limit')) return '';
      if (limit[2] != null) limitOn = limit[2] == 'on';
      return jsonEncode({'on': limitOn});
    }
    if (command.endsWith(' idle')) {
      return jsonEncode({
        'default_secs': _secs(idleDefault ?? '15m'),
        'default_set': idleDefault != null,
      });
    }
    if (command.contains(' list')) {
      return jsonEncode({
        'agents': [
          for (final e in states.entries)
            {
              'ws': e.key.split('/').first,
              'tab': e.key.split('/').last,
              'state': e.value,
              'session': ?agentSessions[e.key],
              'idle_secs': _secs(idleSet[e.key] ?? idleDefault ?? '15m'),
              if (idleSet[e.key] != null) 'idle_set': idleSet[e.key],
              if (oldRelays.contains(e.key)) 'needs_reload': true,
              ...?holds[e.key],
            },
        ],
      });
    }
    return jsonEncode({'error': 'unknown command'});
  }

  /// Another device writes workspace [id] directly.
  void otherDeviceWrites(String id, void Function(Map<String, dynamic>) edit) {
    final doc = files[id]!;
    edit(doc);
    doc['updated'] = 'u${++_stamp}';
  }
}
