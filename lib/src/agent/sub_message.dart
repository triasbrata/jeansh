/// A message for a sub-agent, written in its own view (#1121). Claude Code has
/// no way for a stream-json client to reach a sub-agent, so it goes to the main
/// conversation as a message of the user's that asks the agent to pass the
/// words on with SendMessage. It is built and read here alone, so every device
/// draws it as one short row and never as that text.
library;

import 'dart:convert';

import '../chat/claude_chat.dart';
import 'agent_background.dart';
import 'agent_chat.dart';

/// It starts with `<`, so the pin, ↑ and the host's search take it for none of
/// the user's own words.
const _open = '<jeansh-to-sub-agent';
const _close = '</jeansh-to-sub-agent>';

final _shape = RegExp(
  '^$_open task="([0-9A-Za-z_-]{1,100})" name="([^"<>\n]*)">\n'
  '[^\n]*\n'
  '<(words(?:-[0-9]+)?)>\n'
  '([\\s\\S]*)\n'
  '</\\3>\n'
  '$_close\$',
);

/// The message that asks for [words] to reach the sub-agent [name] of the task
/// [taskId]. The words stand unchanged between tags they do not hold.
String subMessageText(String taskId, String name, String words) {
  var tag = 'words';
  for (var n = 2; words.contains('</$tag>'); n++) {
    tag = 'words-$n';
  }
  final who = BackgroundTask.text(
    name.replaceAll(RegExp('["<>\r\n]'), ' '),
    60,
  );
  return '$_open task="$taskId" name="$who">\n'
      'Pass the words inside <$tag> on to that sub-agent: call SendMessage '
      'once, with `to` set to "$taskId" and `message` set to those words, word '
      'for word. Do nothing else: do not answer them yourself, run no other '
      'tool and add nothing.\n'
      '<$tag>\n$words\n</$tag>\n$_close';
}

/// What [text] asks to be passed on, or null for any other message.
({String taskId, String name, String words})? parseSubMessage(String text) {
  if (!text.startsWith(_open)) return null;
  final m = _shape.firstMatch(text);
  return m == null ? null : (taskId: m[1]!, name: m[2]!, words: m[4]!);
}

/// What the user is writing to each sub-agent, kept while the app runs.
final subDrafts = <String, String>{};

/// Why the sub-agent [id] takes no message, or null where it takes one.
String? subReadOnlyReason(AgentChat chat, String id, BackgroundTask? task) {
  final run = chat.subAgentRun(id);
  if (chat.hold != null) return 'the agent runs elsewhere';
  final parent = chat.backgroundTasks
      .where((t) => t.taskId == task?.parentTaskId)
      .firstOrNull;
  if (run?.call?.name == 'Workflow' ||
      (task?.workflow ?? false) ||
      (parent?.workflow ?? false)) {
    return 'it is part of a workflow';
  }
  if (run?.parentToolUseId != null ||
      task?.parentTaskId != null ||
      (task?.ownedBySubagent ?? false)) {
    return 'another sub-agent started it';
  }
  if (task == null) return 'its task id is not known';
  if (!task.acceptsMessages) return 'it takes no messages';
  return null;
}

/// How far a message for a sub-agent has come in the main conversation.
enum SubRelayState { waiting, passed, notPassed }

class SubRelay {
  SubRelay(this.entry, this.words);
  final ChatSaid entry;
  final String words;

  /// What the main agent's SendMessage really said, once it was passed on.
  String? sent;
  SubRelayState state = SubRelayState.waiting;
}

/// The messages for the task [taskId] in [entries], oldest first. One is passed
/// by a SendMessage to the task after it. It is not passed once the turn that
/// took it up has ended without one ([ChatSaid.turnOver]).
List<SubRelay> subRelays(
  Iterable<ChatEntry> entries, {
  required String taskId,
}) {
  final all = <SubRelay>[];
  final open = <SubRelay>[];
  for (final e in entries) {
    if (e is ChatSaid && e.mine) {
      final m = parseSubMessage(e.text);
      if (m == null || m.taskId != taskId) continue;
      final relay = SubRelay(e, m.words);
      all.add(relay);
      if (e.delivery == Delivery.failed) {
        relay.state = SubRelayState.notPassed;
      } else {
        open.add(relay);
      }
    } else if (e is ChatToolRun &&
        e.name == 'SendMessage' &&
        e.input['to'] == taskId &&
        !e.failed &&
        !_undelivered(e.result) &&
        open.isNotEmpty) {
      // By its words first. A reworded one is the oldest of this turn, or
      // else the newest.
      final said = '${e.input['message']}';
      final relay =
          open
              .where((r) => normalTold(r.words) == normalTold(said))
              .firstOrNull ??
          open.where((r) => !r.entry.turnOver).firstOrNull ??
          open.last;
      relay
        ..state = SubRelayState.passed
        ..sent = said;
      open.remove(relay);
    }
  }
  for (final r in open) {
    if (r.entry.turnOver) r.state = SubRelayState.notPassed;
  }
  return all;
}

/// A SendMessage result that says the message did not arrive.
bool _undelivered(String? result) {
  final text = result?.trim() ?? '';
  if (!text.startsWith('{')) return false;
  try {
    final v = jsonDecode(text);
    return v is Map && v['success'] == false;
  } on FormatException {
    return false;
  }
}

/// [text] as both sides of a message are compared: line ends and control
/// characters are not the same on every way it travels.
String normalTold(String text) =>
    stripControls(text.replaceAll('\r\n', '\n')).trim();

/// Which of [relays] each of the sub-agent's own [told] messages is: the words
/// stand on lines of their own in it, whatever Claude Code puts around them.
Map<ChatEntry, SubRelay> matchTold(
  Iterable<ChatSaid> told,
  List<SubRelay> relays,
) {
  final left = [
    ...relays.where((r) => r.state != SubRelayState.notPassed),
    ...relays.where((r) => r.state == SubRelayState.notPassed),
  ];
  final out = <ChatEntry, SubRelay>{};
  for (final t in told) {
    final lines = '\n${normalTold(t.text)}\n';
    final hit = left
        .where((r) => lines.contains('\n${normalTold(r.sent ?? r.words)}\n'))
        .firstOrNull;
    if (hit == null) continue;
    out[t] = hit;
    left.remove(hit);
  }
  return out;
}
