/// A message for a sub-agent, written in its own view (#1121). Claude Code has
/// no way for a stream-json client to reach a sub-agent, so it goes to the main
/// conversation as a message of the user's that asks the agent to pass the
/// words on with SendMessage. It is built and read here alone, so every device
/// draws it as one short row and never as that text.
library;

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
/// For [backend] `'agy'`, instructs Antigravity to call `send_message` with
/// `Recipient` and `Message`; otherwise instructs Claude Code to call
/// `SendMessage` with `to` and `message`.
String subMessageText(
  String taskId,
  String name,
  String words, {
  String backend = 'claude',
}) {
  var tag = 'words';
  for (var n = 2; words.contains('</$tag>'); n++) {
    tag = 'words-$n';
  }
  final who = BackgroundTask.text(
    name.replaceAll(RegExp('["<>\r\n]'), ' '),
    60,
  );
  final instruction = backend == 'agy'
      ? 'Pass the words inside <$tag> on to that sub-agent: call send_message '
            'once, with `Recipient` set to "$taskId" and `Message` set to '
            'those words, word for word. Do nothing else: do not answer them '
            'yourself, run no other tool and add nothing.'
      : 'Pass the words inside <$tag> on to that sub-agent: call SendMessage '
            'once, with `to` set to "$taskId" and `message` set to those words, '
            'word for word. Do nothing else: do not answer them yourself, run '
            'no other tool and add nothing.';
  return '$_open task="$taskId" name="$who">\n'
      '$instruction\n'
      '<$tag>\n$words\n</$tag>\n$_close';
}

/// What [text] asks to be passed on, or null for any other message.
({String taskId, String name, String words})? parseSubMessage(String text) {
  if (!text.startsWith(_open)) return null;
  final m = _shape.firstMatch(text);
  return m == null ? null : (taskId: m[1]!, name: m[2]!, words: m[4]!);
}

/// Where each sub-agent's conversation was read to, keyed by workspace, tab
/// and sub-agent id; infinity for its end, which is then followed.
final subPlaces = <String, double>{};

/// The lost messages Try again was tapped on, so none is sent twice by a view
/// opened again.
final subRetried = Expando<bool>();

/// Passed relay messages whose sub-agent run already ended, so a later restart
/// does not mark them Waiting again.
final subSettled = Expando<bool>();

/// Why the sub-agent [id] takes no message, or null where it takes one.
String? subReadOnlyReason(AgentChat chat, String id, BackgroundTask? task) {
  final run = chat.subAgentRun(id);
  if (chat.hold != null) return 'the agent runs elsewhere';
  final parent = chat.backgroundTasks
      .where((t) => t.taskId == task?.parentTaskId)
      .firstOrNull;
  if (run?.call?.name == 'Workflow' ||
      run?.call?.name == 'run_workflow' ||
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

  /// The agent may be on it now: read from the transcript, only the newest
  /// message can be.
  bool current = true;

  /// Whether to say it waits: only while someone is on it, the main agent with
  /// it or a running sub-agent that has not read it.
  bool waits({required bool working, required bool running}) => switch (state) {
    SubRelayState.passed => running && !(subSettled[entry] ?? false),
    SubRelayState.waiting =>
      entry.delivery == Delivery.queued || working && current,
    SubRelayState.notPassed => false,
  };
}

/// The messages for the task [taskId] in [entries], oldest first. One is passed
/// by a SendMessage to the task after it. It is not passed only on proof: a
/// SendMessage that says so, or a turn known to have ended with none
/// ([ChatSaid.turnOver]). Without either it waits, or nothing is known.
List<SubRelay> subRelays(
  Iterable<ChatEntry> entries, {
  required String taskId,
}) {
  final all = <SubRelay>[];
  final open = <SubRelay>[];
  final refused = <SubRelay>{};
  ChatSaid? newest;
  for (final e in entries) {
    if (e is ChatSaid && e.mine) {
      newest = e;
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
        ((e.name == 'SendMessage' && e.input['to'] == taskId) ||
            (e.name == 'send_message' && e.input['Recipient'] == taskId)) &&
        open.isNotEmpty) {
      // By its words first. A reworded one is the oldest still tried for, or
      // else the newest.
      final said =
          '${e.name == 'send_message' ? e.input['Message'] : e.input['message']}';
      final relay =
          open
              .where((r) => normalTold(r.words) == normalTold(said))
              .firstOrNull ??
          open
              .where((r) => !r.entry.turnOver && !refused.contains(r))
              .firstOrNull ??
          open.last;
      if (e.failed || undelivered(e)) {
        refused.add(relay);
        continue;
      }
      relay
        ..state = SubRelayState.passed
        ..sent = said;
      open.remove(relay);
    }
  }
  for (final r in open) {
    if (r.entry.turnOver || refused.contains(r)) {
      r.state = SubRelayState.notPassed;
    }
  }
  for (final r in all) {
    r.current = !r.entry.past || identical(r.entry, newest);
  }
  return all;
}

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
