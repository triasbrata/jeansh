import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/host_profile.dart';
import 'agent_cli.dart';

/// A live connection whose jeansh-agent can be asked about one host's wake
/// hooks: the sidebar's, or an agent page's.
class AgentHookLink {
  const AgentHookLink({
    required this.host,
    required this.cli,
    required this.isConnected,
    required this.changes,
  });

  final HostProfile host;
  final AgentCli cli;
  final bool Function() isConnected;

  /// Tells when [isConnected] may have changed.
  final Listenable changes;
}

/// What the person said, per host, to Jeansh adding the hooks that wake a
/// sleeping agent when another Claude session messages it (#569) to the
/// host's ~/.claude/settings.json: `installed`, or `declined`. Nothing before
/// the question was answered. Kept beside it, whether the hooks were there
/// when this device last saw, and the connections that can ask again.
class AgentWakeHooks {
  const AgentWakeHooks._();

  static String key(String hostId) => 'sshbox.agent.wakeHooks.$hostId';

  static String seenKey(String hostId) => 'sshbox.agent.wakeHooks.seen.$hostId';

  /// A test that is not about the question has it answered Not now.
  @visibleForTesting
  static bool declineByDefault = false;

  static Future<String?> answer(String hostId) async =>
      (await SharedPreferences.getInstance()).getString(key(hostId)) ??
      (declineByDefault ? 'declined' : null);

  static Future<void> remember(String hostId, String answer) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key(hostId), answer);
    await report(hostId, answer == 'installed');
  }

  /// Whether the hooks were in [hostId]'s settings.json when this device last
  /// heard; null when it never did.
  static Future<bool?> lastKnown(String hostId) async {
    final prefs = await SharedPreferences.getInstance();
    final seen = prefs.getBool(seenKey(hostId));
    if (seen != null) return seen;
    final said = prefs.getString(key(hostId));
    return said == null ? null : said == 'installed';
  }

  /// What the host answered when asked. Leaves the question as it was, so
  /// that asking it here does not stop it being put to the person.
  static Future<void> report(String hostId, bool installed) async {
    await (await SharedPreferences.getInstance()).setBool(
      seenKey(hostId),
      installed,
    );
    _changes.tell();
  }

  static final _links = <AgentHookLink>[];
  static final _changes = _Changes();

  /// Tells when [lastKnown] or [cliFor] may answer differently.
  static Listenable get changes => _changes;

  /// Lends [link] until the function given back is called.
  static VoidCallback register(AgentHookLink link) {
    var up = link.isConnected();
    void listener() {
      if (up == link.isConnected()) return;
      up = !up;
      _changes.tell();
    }

    _links.add(link);
    link.changes.addListener(listener);
    _changes.tell();
    return () {
      link.changes.removeListener(listener);
      _links.remove(link);
      _changes.tell();
    };
  }

  /// Asks [hostId] over a connection that is up; null when there is none. No
  /// connection is ever made for it.
  static AgentCli? cliFor(String hostId) => _links
      .where((l) => l.host.id == hostId && l.isConnected())
      .lastOrNull
      ?.cli;

  /// The hosts some connection is lent for, up or not.
  static Iterable<HostProfile> get linked => _links.map((l) => l.host);
}

class _Changes extends ChangeNotifier {
  bool _due = false;

  /// After the current build: a link is lent and taken back while one runs.
  void tell() {
    if (_due) return;
    _due = true;
    scheduleMicrotask(() {
      _due = false;
      notifyListeners();
    });
  }
}
