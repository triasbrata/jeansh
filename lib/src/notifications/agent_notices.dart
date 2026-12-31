import 'dart:async';

import 'package:flutter/widgets.dart';

import '../agent/agent_background.dart' show BackgroundTask;
import '../agent/agent_workspaces.dart';
import '../models/host_profile.dart';
import '../ui/agent/agent_defaults.dart';
import 'notification_gateway.dart';

/// An agent of a host, as a window has it on show.
typedef ShownAgent = ({String host, String ws, String tab});

/// Says once, in a notification, that an agent of a connected host waits for
/// the user: for a permission or a question, while its tab is not on show or
/// the app is in the background. It learns of the wait from what the host says
/// of its agents, whoever reads it (the sidebar or an agent window), so it
/// never has the question's text, only the agent's and the host's names.
class AgentNotices {
  /// Set by the app; with none, nothing is shown.
  NotificationGateway? gateway;

  /// The agents that were waiting at the last reading, told of or not.
  final _waiting = <String>{};

  /// Those with a notification up.
  final _posted = <String>{};

  /// What each window of agents has on show.
  final _views = <Object, ShownAgent? Function()>{};

  /// The number of the last reading taken of each host.
  final _read = <String, int>{};

  static String _key(String host, String ws, String tab) => '$host\n$ws\n$tab';

  /// An id that is the same for one agent each time, so that a second notice
  /// of it replaces the first.
  static int _id(String key) => key.hashCode & 0x7fffffff;

  /// Whether a wait would be told of: while it would, the agents are read
  /// behind a hidden window too.
  bool get listening => gateway != null && agentDefaults.notify.value;

  bool get _inFront {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  bool _onShow(String key) =>
      _inFront &&
      _views.values.any((shown) {
        final s = shown();
        return s != null && _key(s.host, s.ws, s.tab) == key;
      });

  /// A window of agents, and what it has on show when asked.
  void watch(Object view, ShownAgent? Function() shown) => _views[view] = shown;

  void unwatch(Object view) => _views.remove(view);

  /// What [host] said of its agents in [from], in the reading numbered
  /// [reading]. A reading asked before one already taken is old news.
  void read(HostProfile host, AgentWorkspaces from, int reading) {
    if (reading < (_read[host.id] ?? 0)) return;
    _read[host.id] = reading;
    final names = {
      for (final w in from.workspaces)
        for (final t in w.allTabs) (w.id, t.id): t.name,
    };
    final now = <String>{};
    for (final a in from.infos) {
      if (a.state != 'running' || a.asking < 1) continue;
      final key = _key(host.id, a.ws, a.tab);
      now.add(key);
      // Only the change from not waiting to waiting says anything.
      if (!_waiting.add(key)) continue;
      final gateway = this.gateway;
      if (gateway == null || !agentDefaults.notify.value || _onShow(key)) {
        continue;
      }
      _posted.add(key);
      final name = BackgroundTask.text(names[(a.ws, a.tab)], 80);
      unawaited(
        gateway.showAgentWaiting(
          id: _id(key),
          title: '${name.isEmpty ? 'An agent' : name} needs you',
          body: 'On ${BackgroundTask.text(host.displayName, 80)}',
          open: Uri(
            scheme: 'sshbox',
            host: 'agent',
            pathSegments: [host.id, a.ws, a.tab],
          ),
        ),
      );
    }
    final answered = _waiting
        .where((k) => k.startsWith('${host.id}\n') && !now.contains(k))
        .toList();
    for (final key in answered) {
      _waiting.remove(key);
      _cancel(key);
    }
  }

  /// Takes down the notice of an agent that has come on show.
  void look() {
    for (final key in _posted.where(_onShow).toList()) {
      _cancel(key);
    }
  }

  void _cancel(String key) {
    if (!_posted.remove(key)) return;
    unawaited(gateway?.cancelAgentWaiting(_id(key)));
  }

  @visibleForTesting
  void reset() {
    gateway = null;
    _waiting.clear();
    _posted.clear();
    _views.clear();
    _read.clear();
  }
}

/// The app's one.
final agentNotices = AgentNotices();
