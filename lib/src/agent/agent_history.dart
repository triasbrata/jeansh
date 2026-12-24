import 'dart:convert';

import '../chat/claude_chat.dart';

/// A conversation read a page at a time, from the index jeansh-agent keeps
/// beside Claude Code's transcript on the host (`history open|page|jump`).
/// See agent/README.md.

/// How much of the relay's log an attach asks for: the rest is history.
const agentTailBytes = 256 << 10;

/// One page: transcript lines, oldest first, and where they lie among all the
/// conversation's messages.
class AgentHistoryPage {
  const AgentHistoryPage({
    required this.at,
    required this.total,
    required this.generation,
    required this.lines,
  });

  /// The number of the first line's message, from 0; line `i` is `at + i`.
  final int at;

  /// How many messages the conversation has.
  final int total;

  /// Changes when the index was built again: numbers read before say nothing.
  final String generation;
  final List<String> lines;

  int get end => at + lines.length;
  bool get moreBefore => at > 0;

  /// A page as the helper prints it: a header, then the lines. Throws a
  /// [FormatException] for anything else, the helper's `{"error":…}` with its
  /// words.
  static AgentHistoryPage parse(String out) {
    final all = const LineSplitter()
        .convert(out)
        .where((l) => l.startsWith('{'))
        .toList();
    final head = all.isEmpty ? null : jsonDecode(all.first);
    if (head case {
      'at': final int at,
      'total': final int total,
      'generation': final String generation,
    }) {
      return AgentHistoryPage(
        at: at,
        total: total,
        generation: generation,
        lines: all.sublist(1),
      );
    }
    throw FormatException(
      head is Map && head['error'] is String
          ? head['error'] as String
          : 'not a history page',
    );
  }
}

/// A prompt typed in the session, by the name of its message.
typedef AgentPrompt = ({String uuid, String text});

/// What reads a session's history from the host.
abstract class AgentHistoryPages {
  /// Whether the helper on the host has the verbs and `attach --tail`.
  Future<bool> supported();

  /// The newest messages.
  Future<AgentHistoryPage> open(String session);

  /// Those before, or after, the message [id].
  Future<AgentHistoryPage> before(String session, String id);
  Future<AgentHistoryPage> after(String session, String id);

  /// The message [id] and those around it.
  Future<AgentHistoryPage> jump(String session, String id);

  /// What was typed in the session, oldest first.
  Future<List<AgentPrompt>> prompts(String session);

  /// The lines of the calls that wrote files, and succeeded.
  Future<List<String>> changes(String session);
}

/// Where messages are missing between two loaded stretches of a conversation,
/// as after a jump far back: a row that reads them in as it is reached.
class ChatHole extends ChatNotice {
  ChatHole({
    required this.from,
    required this.to,
    required this.afterId,
    required this.beforeId,
  }) : super('Loading…');

  /// The numbers of the first message missing and of the first after them.
  int from, to;

  /// The messages on either side.
  String afterId, beforeId;
}
