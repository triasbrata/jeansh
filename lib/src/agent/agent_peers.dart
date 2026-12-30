import 'agent_background.dart' show BackgroundTask;

/// The sessions an agent talks with, as its relay reports them in the `peers`
/// event and banner and over the host's `peers` command: who messaged it,
/// whom it messaged, how often and the newest message's preview. Read from
/// the session's transcript on the host (see agent/README.md). Host text:
/// drawn, never run, and kept short.

/// What the host calls a session that was never named: no one session.
const peersUnnamed = 'Unnamed session';

enum PeerDirection {
  /// They message this agent.
  incoming,

  /// This agent messages them.
  outgoing,

  /// Both.
  both;

  static PeerDirection? read(Object? v) => switch (v) {
    'in' => incoming,
    'out' => outgoing,
    'both' => both,
    _ => null,
  };

  bool get hearsFrom => this != outgoing;
  bool get speaksTo => this != incoming;
}

class AgentPeer {
  const AgentPeer({
    required this.name,
    required this.direction,
    required this.lastAt,
    required this.count,
    required this.lastPreview,
    this.uuid,
    this.ws,
    this.tab,
  });

  /// The session's name, as it signs its messages.
  final String name;
  final PeerDirection direction;

  /// When the newest message, either way, was written; null when not known.
  final DateTime? lastAt;

  /// Messages seen, both ways.
  final int count;
  final String lastPreview;

  /// The transcript line of that newest message.
  final String? uuid;

  /// The agent of this host it is, when the helper could tell; an older helper
  /// never says.
  final String? ws;
  final String? tab;

  static AgentPeer? parse(Object? v) {
    if (v is! Map) return null;
    final name = BackgroundTask.text(v['name'], 100);
    final direction = PeerDirection.read(v['direction']);
    if (name.isEmpty || direction == null) return null;
    final at = v['last_at'];
    final count = v['count'];
    final uuid = BackgroundTask.text(v['uuid'], 100);
    final ws = BackgroundTask.text(v['ws'], 100);
    final tab = BackgroundTask.text(v['tab'], 100);
    return AgentPeer(
      name: name,
      direction: direction,
      lastAt: at is num && at > 0
          ? DateTime.fromMillisecondsSinceEpoch(at.toInt())
          : null,
      count: count is num && count > 0 ? count.toInt() : 1,
      lastPreview: BackgroundTask.text(v['last_preview'], 200),
      uuid: uuid.isEmpty ? null : uuid,
      ws: ws.isEmpty ? null : ws,
      tab: tab.isEmpty ? null : tab,
    );
  }

  /// The list of an event or of the host command's answer, newest first as the
  /// relay sorts it.
  static List<AgentPeer> parseList(Object? list) => [
    if (list is List)
      for (final p in list.take(100)) ?AgentPeer.parse(p),
  ];
}

/// One message between the agent and a session, whole.
class PeerMessage {
  const PeerMessage({
    required this.incoming,
    required this.text,
    this.at,
    this.show,
  });

  /// From the session to the agent; else the agent's own.
  final bool incoming;
  final String text;
  final DateTime? at;

  /// The transcript line the conversation shows it at, where the helper knows
  /// one.
  final String? show;

  static PeerMessage? parse(Object? v) {
    if (v is! Map) return null;
    final direction = v['direction'];
    final text = v['text'];
    if (text is! String || direction != 'in' && direction != 'out') return null;
    final at = v['at'];
    final show = BackgroundTask.text(v['show'], 100);
    return PeerMessage(
      incoming: direction == 'in',
      // Its lines are kept: only what steers a terminal goes.
      text: text.replaceAll(RegExp(r'[\x00-\x08\x0b-\x1f\x7f-\x9f]'), ''),
      at: at is num && at > 0
          ? DateTime.fromMillisecondsSinceEpoch(at.toInt())
          : null,
      show: show.isEmpty ? null : show,
    );
  }
}

/// One session's messages, oldest first, as `peermessages` answers.
class PeerMessages {
  const PeerMessages(this.list, {this.more = false});

  final List<PeerMessage> list;

  /// Older ones were left out.
  final bool more;

  static PeerMessages parse(Map<String, dynamic> v) => PeerMessages([
    if (v['messages'] case final List l)
      for (final m in l) ?PeerMessage.parse(m),
  ], more: v['more'] == true);
}
