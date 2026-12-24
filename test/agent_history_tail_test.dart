// An agent opened by the log's end alone (`attach --tail`) stands as one
// opened by the whole replay does: the state banner says what the left out
// part of the log said, and the history page says what was said in it.
// The log and the banner are written by the helper's own test
// (agent/tailstate_test.go).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_history.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/session/terminal_session.dart';

final _log = File('test/fixtures/agent_tail/log.jsonl').readAsLinesSync();
final _cut = int.parse(
  File('test/fixtures/agent_tail/cut.txt').readAsStringSync().trim(),
);
final _state = File('test/fixtures/agent_tail/state.json').readAsStringSync();
const _sid = '0a1b2c3d-1111-4222-8333-944455566677';

/// What Claude Code's transcript holds of the log: its messages, without the
/// sub-agents' and those still waiting to be read.
List<String> _transcript() {
  final events = [for (final l in _log) (jsonDecode(l) as Map)['ev'] as Map];
  final waiting = {
    for (final e in events)
      if (e['type'] == 'command_lifecycle' && e['state'] == 'queued')
        e['command_uuid'],
  };
  return [
    for (final e in events)
      if (e['relay'] == 'user' && !waiting.contains(e['message']['uuid']))
        jsonEncode(e['message'])
      else if ((e['type'] == 'user' || e['type'] == 'assistant') &&
          e['parent_tool_use_id'] == null)
        jsonEncode(e),
  ];
}

class _Pages implements AgentHistoryPages {
  _Pages(this.lines);
  final List<String> lines;
  final asked = <String>[];
  bool has = true;
  bool fails = false;

  @override
  Future<bool> supported() async => has;

  @override
  Future<AgentHistoryPage> open(String session) async {
    asked.add('open $session');
    if (fails) throw const FormatException('no index');
    return AgentHistoryPage(
      at: 0,
      total: lines.length,
      generation: 'g',
      lines: lines,
    );
  }

  @override
  Future<AgentHistoryPage> before(String session, String id) =>
      throw StateError('nothing is before');
  @override
  Future<AgentHistoryPage> after(String session, String id) =>
      throw StateError('nothing is after');
  @override
  Future<AgentHistoryPage> jump(String session, String id) =>
      throw StateError('all is loaded');
  @override
  Future<List<AgentPrompt>> prompts(String session) async => const [];
  @override
  Future<List<String>> changes(String session) async => const [];
}

/// The relay of one host: every attach gets the next output.
class _Relay {
  final commands = <String>[];
  final outs = <StreamController<Uint8List>>[];

  Future<CommandChannel> open(String command) async {
    commands.add(command);
    final out = StreamController<Uint8List>();
    outs.add(out);
    return (output: out.stream, write: (Uint8List _) {}, close: () {});
  }

  void send(String line) => outs.last.add(utf8.encode('$line\n'));

  void relay(Map<String, dynamic> ev) => send(jsonEncode({'ev': ev}));
}

AgentChat _make(_Relay relay, {_Pages? pages, List<String>? whole}) =>
    AgentChat(
      open: relay.open,
      ws: 'w',
      tab: 't',
      device: 'mac',
      sessionId: _sid,
      reconnectDelay: const Duration(milliseconds: 1),
      pages: pages,
      history: whole == null ? null : (_) async => whole,
    );

void _replayWhole(_Relay relay) {
  relay.relay({'relay': 'attached', 'session_id': _sid});
  _log.forEach(relay.send);
  relay.relay({'relay': 'live'});
}

void _replayTail(_Relay relay) {
  relay.relay({'relay': 'attached', 'session_id': _sid, 'tail': true});
  relay.send(jsonEncode({'ev': jsonDecode(_state)}));
  _log.skip(_cut).forEach(relay.send);
  relay.relay({'relay': 'live'});
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 30));

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 500 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

String _entry(ChatEntry e) => switch (e) {
  ChatSaid() => '${e.mine ? 'me' : 'claude'}: ${e.text} ${e.delivery?.name}',
  ChatToolRun() => 'run ${e.id} ${e.name} ${jsonEncode(e.input)} ${e.result}',
  ChatQuestion() => 'question ${e.ask.toolUseId} open=${e.ask.open}',
  ChatPermissionRequest() =>
    'permission ${e.requestId} ${e.tool} pending=${e.pending}',
  _ => '${e.runtimeType}',
};

bool _answered(ChatEntry e) => e is ChatPermissionRequest && !e.pending;

/// Everything the replay sets, to be said the same by both.
Map<String, Object?> _stands(AgentChat c) => {
  'session': c.sessionId,
  'link': c.link,
  'loading': c.loading,
  'caughtUp': c.caughtUp,
  'working': c.working,
  'sleep': c.sleep,
  'notSignedIn': c.notSignedIn,
  'bgRefused': c.bgRefused,
  'model': c.modelId,
  'modelAlias': c.modelAlias,
  'effort': c.effort,
  'permission': c.permission,
  'slash': [for (final s in c.slashCommands ?? const []) s.name],
  'claude': [c.claudePath, c.claudeVersion, c.claudeDiag],
  'cost': c.costUsd,
  'tokens': [c.tokensIn, c.tokensOut],
  'context': [c.context?.tokens, c.context?.model, c.context?.reportedWindow],
  'quota': [
    for (final w in c.quota?.windows ?? const []) '${w.label} ${w.percent}',
  ],
  'restart': c.restartWaiting,
  'background': [
    for (final t in c.backgroundTasks)
      '${t.taskId} ${t.kind.name} ${t.status.name} ${t.description} '
          '${t.subagentType} ${t.toolCount} ${t.totalTokens} ${t.lastTool}',
  ]..sort(),
  'counts': [c.backgroundRunning, c.subAgentsRunning, c.activityLabel],
  'subAgent': c.subAgentRun('toolu_agent') != null,
  'queued': [for (final e in c.queued) _entry(e)],
  // Rows about a task that ended and cards already answered are the log's
  // alone: the transcript holds neither, so those before the tail are not
  // shown (the test says which).
  'entries': [
    for (final e in c.entries)
      if (e is! ChatNotice && !_answered(e)) _entry(e),
  ],
};

void main() {
  test('a tail attach stands as a whole replay does', () async {
    final whole = _Relay();
    final full = _make(whole);
    await full.connect();
    _replayWhole(whole);
    await _settle();

    final end = _Relay();
    final pages = _Pages(_transcript());
    final tail = _make(end, pages: pages);
    await tail.connect();
    _replayTail(end);
    await _settle();

    expect(end.commands.single, contains('--from 0'));
    expect(end.commands.single, endsWith('--tail $agentTailBytes'));
    expect(whole.commands.single, isNot(contains('--tail')));
    expect(pages.asked, ['open $_sid']);
    expect(_stands(tail), _stands(full));
    // What was recorded really is in there.
    expect(full.queued, isNotEmpty);
    expect(full.working, isTrue);
    expect(full.entries.whereType<ChatPermissionRequest>(), isNotEmpty);
    expect(full.backgroundTasks, hasLength(greaterThan(2)));
    // All that a tail leaves out.
    expect(full.entries.where(_answered).map((e) => _entry(e).split(' ')[1]), [
      'p0',
      'c1',
    ]);
    expect(tail.entries.where(_answered), isEmpty);
    full.dispose();
    tail.dispose();
  });

  test('a helper without the verbs is attached as before', () async {
    final relay = _Relay();
    final pages = _Pages(_transcript())..has = false;
    final chat = _make(relay, pages: pages, whole: _transcript());
    await chat.connect();
    expect(relay.commands.single, isNot(contains('--tail')));
    _replayWhole(relay);
    await _settle();
    expect(pages.asked, isEmpty);
    expect(chat.entries.whereType<ChatSaid>().first.text, 'first question');
    expect(chat.moreBefore, isFalse);
    chat.dispose();
  });

  test(
    'a relay too old for --tail gives the whole log, read as ever',
    () async {
      final relay = _Relay();
      final pages = _Pages(_transcript());
      final chat = _make(relay, pages: pages);
      await chat.connect();
      // Its `attached` says nothing of a tail.
      _replayWhole(relay);
      await _settle();
      expect(pages.asked, isEmpty);
      expect(chat.loading, isFalse);
      expect(chat.entries.whereType<ChatSaid>().first.text, 'first question');
      chat.dispose();
    },
  );

  test('a tail with no page to go with it is read whole instead', () async {
    final relay = _Relay();
    final pages = _Pages(_transcript())..fails = true;
    final chat = _make(relay, pages: pages);
    await chat.connect();
    _replayTail(relay);
    await _until(() => relay.commands.length > 1);
    expect(relay.commands, hasLength(2));
    expect(relay.commands.last, isNot(contains('--tail')));
    expect(relay.commands.last, contains('--from 0'));
    _replayWhole(relay);
    await _settle();
    expect(chat.loading, isFalse);
    expect(chat.entries.whereType<ChatSaid>().first.text, 'first question');
    expect(chat.working, isTrue);
    chat.dispose();
  });
}
