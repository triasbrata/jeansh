// Opening an agent's conversation: the relay's replay is not drawn line by
// line, and the list starts at its newest message rather than walking down to
// it, so the view does not move.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/ui/anchored_scroll_view.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/tui.dart';

class _Wire {
  final out = StreamController<Uint8List>();
  int seq = 0;

  CommandChannel get channel =>
      (output: out.stream, write: (_) {}, close: () {});

  void relay(String kind, [Map<String, dynamic> more = const {}]) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': ++seq,
        'ev': {'relay': kind, ...more},
      })}\n',
    ),
  );

  /// A permission card.
  void ask() => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': ++seq,
        'ev': {
          'type': 'control_request',
          'request_id': 'q1',
          'request': {
            'subtype': 'can_use_tool',
            'tool_name': 'Bash',
            'tool_use_id': 't1',
            'input': {'command': 'echo one\necho two\necho three'},
          },
        },
      })}\n',
    ),
  );

  /// One message of 80 paragraphs, taller than the view.
  void tall() => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': ++seq,
        'ev': {
          'type': 'assistant',
          'uuid': 'tall',
          'message': {
            'content': [
              {
                'type': 'text',
                'text': [for (var k = 0; k < 80; k++) 'para $k.'].join('\n\n'),
              },
            ],
          },
        },
      })}\n',
    ),
  );

  void line(Map<String, dynamic> ev) =>
      out.add(utf8.encode('${jsonEncode({'seq': ++seq, 'ev': ev})}\n'));

  /// A message sent while a turn runs, [uuid] its id.
  void midTurn(String uuid) {
    line({'type': 'system', 'subtype': 'init'});
    line({
      'relay': 'user',
      'by': 'mac',
      'message': {
        'type': 'user',
        'uuid': uuid,
        'message': {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'and this too'},
          ],
        },
      },
    });
  }

  /// Claude holds [uuid] until it can read it: it leaves the conversation.
  void held(String uuid) => line({
    'type': 'command_lifecycle',
    'state': 'queued',
    'command_uuid': uuid,
  });

  /// Messages [from] to [to], in one piece, as a chunk of the replay is.
  void say(int from, int to) => out.add(
    utf8.encode(
      [
        for (var i = from; i < to; i++)
          jsonEncode({'seq': ++seq, 'ev': _said(i)}),
        '',
      ].join('\n'),
    ),
  );
}

Map<String, dynamic> _said(int i) => {
  'type': 'assistant',
  'uuid': 'u$i',
  'message': {
    'content': [
      {
        'type': 'text',
        'text': [
          'msg $i',
          for (var k = 0; k < i % 4; k++) 'line $k of $i',
        ].join('\n\n'),
      },
    ],
  },
};

Future<(AgentChat, _Wire)> _chat({Future<List<String>>? history}) async {
  final wire = _Wire();
  final chat = AgentChat(
    open: (_) async => wire.channel,
    ws: 'w',
    tab: 'p-main',
    device: 'mac',
    sessionId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    reconnectDelay: const Duration(days: 1),
    history: history == null ? null : (_) => history,
  );
  await chat.connect();
  wire.relay('attached');
  return (chat, wire);
}

Widget _view(AgentChat chat) {
  final session = SessionManager().create(
    const HostProfile(id: 'b', label: 'box', host: 'h', username: 'me'),
  );
  const tab = AgentTab(id: 'p-main', name: 'main');
  const project = AgentProject(
    id: 'p',
    name: 'svc',
    path: '/srv/svc',
    tabs: [tab],
  );
  return MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: Scaffold(
      body: AgentTabView(
        tabContext: AgentTabContext(
          session: session,
          workspace: const Workspace(id: 'w', name: 'w', projects: [project]),
          project: project,
          tab: tab,
          chat: chat,
        ),
      ),
    ),
  );
}

ScrollPosition _list(WidgetTester tester) => tester
    .widget<CustomScrollView>(find.byType(AnchoredScrollView))
    .controller!
    .position;

Finder _msg(int i) => find.textContaining(
  RegExp('^msg $i\$', multiLine: true),
  findRichText: true,
);

int _rows(WidgetTester tester) => find
    .byWidgetPredicate(
      (w) => w is Container && w.padding == const EdgeInsets.only(bottom: 10),
    )
    .evaluate()
    .length;

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Where the list was in every frame painted from now on.
List<double> _offsets(WidgetTester tester) {
  final seen = <double>[];
  var on = true;
  addTearDown(() => on = false);
  tester.binding.addPersistentFrameCallback((_) {
    if (!on) return;
    for (final list in tester.widgetList<CustomScrollView>(
      find.byType(AnchoredScrollView),
    )) {
      final c = list.controller!;
      if (c.hasClients && _rows(tester) > 0) seen.add(c.position.pixels);
    }
  });
  return seen;
}

/// Every frame had the list in the same place.
void _still(List<double> offsets) => expect(
  offsets,
  everyElement(closeTo(offsets.first, 0.01)),
  reason: 'the view moved',
);

/// A message a reader can see now.
int _onScreen(WidgetTester tester) {
  for (var i = 299; i >= 0; i--) {
    if (_msg(i).hitTestable().evaluate().isNotEmpty) return i;
  }
  throw StateError('no message on screen');
}

/// The first message that starts on show, at least [under] down.
int _firstOnScreen(WidgetTester tester, {double under = 0}) {
  final top = tester.getTopLeft(find.byType(AnchoredScrollView)).dy + under;
  int? best;
  var at = double.infinity;
  for (var i = 0; i < 300; i++) {
    final found = _msg(i).hitTestable();
    if (found.evaluate().isEmpty) continue;
    final y = tester.getTopLeft(found).dy;
    if (y >= top && y < at) (best, at) = (i, y);
  }
  return best!;
}

Future<void> _end(WidgetTester tester, AgentChat chat) async {
  chat.dispose();
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 6));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  void big(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);
  }

  testWidgets('a long conversation is drawn once, at its end, and the view '
      'does not move', (tester) async {
    big(tester);
    final (chat, wire) = await _chat();
    var told = 0;
    await tester.pumpWidget(_view(chat));
    await _frames(tester);
    final offsets = _offsets(tester);
    chat.addListener(() => told++);

    for (var i = 0; i < 600; i += 60) {
      wire.say(i, i + 60);
      await tester.pump();
      expect(_rows(tester), 0, reason: 'drawn while the log replays');
      expect(find.text('Attaching to the agent…'), findsOneWidget);
    }
    expect(told, 0);
    wire.relay('live');
    await tester.pump();
    await _frames(tester);

    expect(told, 1);
    expect(_msg(599), findsOneWidget);
    expect(offsets, isNotEmpty);
    _still(offsets);
    final p = _list(tester);
    expect(p.pixels, p.maxScrollExtent);
    expect(_rows(tester), lessThan(100), reason: 'rows walked past were built');
    expect(find.text('Attaching to the agent…'), findsNothing);
    await _end(tester, chat);
  });

  testWidgets('a few long messages open at their end in one frame', (
    tester,
  ) async {
    big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    await _frames(tester);
    final offsets = _offsets(tester);
    for (var i = 0; i < 20; i++) {
      wire.say(i * 4 + 3, i * 4 + 4);
    }
    wire.relay('live');
    await tester.pump();
    await _frames(tester);

    expect(_list(tester).maxScrollExtent, greaterThan(0), reason: 'fits');
    expect(_msg(79), findsOneWidget);
    _still(offsets);
    expect(offsets.first, closeTo(_list(tester).maxScrollExtent, 0.5));
    await _end(tester, chat);
  });

  testWidgets('much arriving at once on a live conversation lands on its end '
      'in one frame', (tester) async {
    big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.relay('live');
    for (var i = 0; i < 25; i++) {
      wire.say(i, i + 1);
      await tester.pump();
    }
    await _frames(tester);
    expect(_list(tester).pixels, greaterThan(0), reason: 'all fits');
    final offsets = _offsets(tester);

    wire.say(25, 200);
    await tester.pump();
    await _frames(tester);

    expect(_msg(199), findsOneWidget);
    _still(offsets);
    await _end(tester, chat);
  });

  testWidgets('a view drawn again mid-replay still shows nothing of it', (
    tester,
  ) async {
    big(tester);
    final (chat, wire) = await _chat();
    wire.say(0, 50);
    await tester.pumpWidget(_view(chat));
    await tester.pump();
    await tester.pumpWidget(_view(chat));
    await _frames(tester);

    expect(_rows(tester), 0);
    expect(find.text('Attaching to the agent…'), findsOneWidget);
    await _end(tester, chat);
  });

  testWidgets('a replay cut short shows what came of it', (tester) async {
    big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.say(0, 50);
    await tester.pump();
    expect(_rows(tester), 0);

    await wire.out.close();
    await _frames(tester);

    expect(_msg(49), findsOneWidget);
    await _end(tester, chat);
  });

  testWidgets('a short conversation starts at the top, as before', (
    tester,
  ) async {
    big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.say(0, 3);
    wire.relay('live');
    await _frames(tester);

    final top = tester.getTopLeft(find.byType(AnchoredScrollView)).dy;
    final first = find.ancestor(
      of: _msg(0),
      matching: find.byType(TuiChatAnswer),
    );
    expect(tester.getTopLeft(first).dy - top, lessThan(40));
    await _end(tester, chat);
  });

  testWidgets('a reader scrolled up is not moved by what arrives, and the pill '
      'takes them to the end', (tester) async {
    big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.say(0, 300);
    wire.relay('live');
    await _frames(tester);

    _list(tester).jumpTo(-3000);
    await _frames(tester);
    final read = _onScreen(tester);
    double y() => tester.getTopLeft(_msg(read)).dy;
    final before = y();

    wire.say(300, 310);
    await _frames(tester);
    expect(y(), closeTo(before, 0.5));

    await tester.tap(find.textContaining('new message'));
    await _frames(tester);
    expect(_msg(309), findsOneWidget);
    await _end(tester, chat);
  });

  testWidgets('a reader scrolled up is not moved when the list is made '
      'shorter or taller, as a status line under it does', (tester) async {
    big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.say(0, 300);
    wire.relay('live');
    await _frames(tester);
    _list(tester).jumpTo(-3000);
    await _frames(tester);
    final read = _onScreen(tester);
    double y() => tester.getTopLeft(_msg(read)).dy;
    final before = y();

    for (final height in [860.0, 900.0]) {
      tester.view.physicalSize = Size(1200, height);
      await tester.pump();
      expect(y(), closeTo(before, 0.5), reason: 'in the first frame');
      await _frames(tester);
      expect(y(), closeTo(before, 0.5));
    }
    await _end(tester, chat);
  });

  // A permission card answered is a row that gets shorter. [after] messages
  // of the replay follow it and [live] ones arrive later, so it is in the half
  // of the list that grows up or the one that grows down, under or over the
  // reader.
  for (final (what, before, after, live, over) in [
    ('just under the reader', 100, 0, 0, false),
    ('just over the reader', 100, 30, 0, true),
    ('over a reader of what arrived since', 100, 0, 40, true),
    ('over the reader of a short conversation', 6, 14, 0, true),
  ]) {
    testWidgets('a card answered $what moves them in no painted frame', (
      tester,
    ) async {
      big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.say(0, before);
      if (live == 0) wire.ask();
      wire.say(before, before + after);
      wire.relay('live');
      await _frames(tester);
      if (live > 0) wire.ask();
      for (var i = 0; i < live; i++) {
        wire.say(before + i, before + i + 1);
        await tester.pump();
      }
      await _frames(tester);
      final p = _list(tester);
      final built = find.byType(PermissionCard, skipOffstage: false);
      if (over) {
        for (var i = 0; i < 40 && built.evaluate().isEmpty; i++) {
          p.jumpTo(p.pixels - 200);
          await tester.pump();
        }
        final top = tester.getTopLeft(find.byType(AnchoredScrollView)).dy;
        p.jumpTo(p.pixels + tester.getBottomLeft(built).dy - top + 80);
      } else {
        p.jumpTo(-250);
      }
      await _frames(tester);
      final card = chat.entries.whereType<ChatPermissionRequest>().single;
      expect(built, findsOneWidget, reason: 'not built: nothing to move');
      expect(
        p.maxScrollExtent - p.pixels,
        greaterThan(100),
        reason: 'at the end: following it',
      );
      final read = _firstOnScreen(tester);
      final seen = <double>[];
      var on = true;
      addTearDown(() => on = false);
      tester.binding.addPersistentFrameCallback((_) {
        if (on) seen.add(tester.getTopLeft(_msg(read)).dy);
      });
      final y = tester.getTopLeft(_msg(read)).dy;
      final tall = tester.getSize(built).height;

      chat.deny(card);
      await _frames(tester);

      expect(
        tester.getSize(built).height,
        lessThan(tall - 20),
        reason: 'the row did not change',
      );
      expect(seen, isNotEmpty);
      expect(seen, everyElement(closeTo(y, 0.5)));
      on = false;
      await _end(tester, chat);
    });
  }

  testWidgets('a card answered under a reader nearly at the end puts them '
      'there in one frame', (tester) async {
    big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.say(0, 100);
    wire.ask();
    wire.relay('live');
    await _frames(tester);
    // Less follows than the card gives up.
    _list(tester).jumpTo(-60);
    await _frames(tester);
    final read = _firstOnScreen(tester);
    final seen = <double>[];
    var on = true;
    addTearDown(() => on = false);
    tester.binding.addPersistentFrameCallback((_) {
      if (on) seen.add(tester.getTopLeft(_msg(read)).dy);
    });

    chat.deny(chat.entries.whereType<ChatPermissionRequest>().single);
    await _frames(tester);

    expect(_list(tester).pixels, _list(tester).maxScrollExtent);
    expect(seen, isNotEmpty);
    expect(seen, everyElement(closeTo(seen.last, 0.5)));
    on = false;
    await _end(tester, chat);
  });

  testWidgets('a card answered at the top of the view keeps its own top '
      'where it was', (tester) async {
    big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.say(0, 100);
    wire.ask();
    wire.say(100, 130);
    wire.relay('live');
    await _frames(tester);
    final p = _list(tester);
    final built = find.byType(PermissionCard, skipOffstage: false);
    for (var i = 0; i < 40 && built.evaluate().isEmpty; i++) {
      p.jumpTo(p.pixels - 200);
      await tester.pump();
    }
    final top = tester.getTopLeft(find.byType(AnchoredScrollView)).dy;
    p.jumpTo(p.pixels + tester.getTopLeft(built).dy - top - 8);
    await _frames(tester);
    final seen = <double>[];
    var on = true;
    addTearDown(() => on = false);
    tester.binding.addPersistentFrameCallback((_) {
      if (on) seen.add(tester.getTopLeft(built).dy);
    });
    final y = tester.getTopLeft(built).dy;

    chat.deny(chat.entries.whereType<ChatPermissionRequest>().single);
    await _frames(tester);

    expect(seen, isNotEmpty);
    expect(seen, everyElement(closeTo(y, 0.5)));
    on = false;
    await _end(tester, chat);
  });

  // Nothing starts or ends on screen: the message read fills the view.
  for (final (where, short) in [('under', false), ('over', true)]) {
    testWidgets('a card answered $where a reader inside one long message '
        'moves them in no painted frame', (tester) async {
      big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      if (short) {
        wire.say(0, 3);
        wire.ask();
        wire.tall();
      } else {
        wire.say(0, 60);
        wire.tall();
        wire.ask();
      }
      wire.relay('live');
      await _frames(tester);
      final p = _list(tester);
      final built = find.byType(PermissionCard, skipOffstage: false);
      final top = tester.getTopLeft(find.byType(AnchoredScrollView)).dy;
      for (var i = 0; i < 60 && built.evaluate().isEmpty; i++) {
        p.jumpTo(p.pixels - 100);
        await tester.pump();
      }
      // The card just off the view, the long message filling it.
      p.jumpTo(
        p.pixels +
            (short
                ? tester.getBottomLeft(built).dy - top + 80
                : tester.getTopLeft(built).dy - top - 839 - 80),
      );
      await _frames(tester);
      expect(built, findsOneWidget, reason: 'not built: nothing to move');
      final para = find.textContaining(short ? 'para 20.' : 'para 60.');
      final found = para.evaluate().isNotEmpty
          ? para
          : find.textContaining(
              short ? 'para 20.' : 'para 60.',
              findRichText: true,
            );
      final seen = <double>[];
      var on = true;
      addTearDown(() => on = false);
      tester.binding.addPersistentFrameCallback((_) {
        if (on) seen.add(tester.getTopLeft(found.first).dy);
      });
      final y = tester.getTopLeft(found.first).dy;
      final tallness = tester.getSize(built).height;

      chat.deny(chat.entries.whereType<ChatPermissionRequest>().single);
      await _frames(tester);

      expect(tester.getSize(built).height, lessThan(tallness - 20));
      expect(seen, isNotEmpty);
      expect(seen, everyElement(closeTo(y, 0.5)));
      on = false;
      await _end(tester, chat);
    });
  }

  // The list only learns of it when the reader comes back that far, and puts
  // itself right: that is not to be held a second time.
  testWidgets('a card answered while the reader is far from it moves them in '
      'no frame of the way back', (tester) async {
    big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.say(0, 100);
    wire.ask();
    wire.relay('live');
    await _frames(tester);
    final p = _list(tester);
    for (var i = 0; i < 6; i++) {
      p.jumpTo(p.pixels - 600);
      await _frames(tester);
    }
    expect(
      find.byType(PermissionCard, skipOffstage: false),
      findsNothing,
      reason: 'still built',
    );
    chat.deny(chat.entries.whereType<ChatPermissionRequest>().single);
    await _frames(tester);

    while (p.pixels < -300) {
      // Far enough down to still be on show after the step.
      final read = _firstOnScreen(tester, under: 150);
      final y = tester.getTopLeft(_msg(read)).dy;
      p.jumpTo(p.pixels + 100);
      await tester.pump();
      expect(tester.getTopLeft(_msg(read)).dy, closeTo(y - 100, 0.5));
      await tester.pump();
      expect(tester.getTopLeft(_msg(read)).dy, closeTo(y - 100, 0.5));
    }
    await _end(tester, chat);
  });

  testWidgets('a jump out of the half of the list a card is answered in, in '
      'one frame, goes where it was sent', (tester) async {
    big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.say(0, 100);
    wire.relay('live');
    await _frames(tester);
    wire.ask();
    for (var i = 100; i < 125; i++) {
      wire.say(i, i + 1);
      await tester.pump();
    }
    await _frames(tester);
    final p = _list(tester);
    // Among what arrived since, the card just over the top of the view.
    p.jumpTo(600);
    await _frames(tester);
    final top = tester.getTopLeft(find.byType(AnchoredScrollView)).dy;
    final built = find.byType(PermissionCard, skipOffstage: false);
    p.jumpTo(p.pixels + tester.getBottomLeft(built).dy - top + 2);
    await _frames(tester);
    expect(
      find.byType(PermissionCard, skipOffstage: false),
      findsOneWidget,
      reason: 'not built: nothing to move',
    );

    chat.deny(chat.entries.whereType<ChatPermissionRequest>().single);
    // Just far enough that half is off the view, its rows still laid out.
    p.jumpTo(-30);
    await _frames(tester);

    expect(p.pixels, -30);
    await _end(tester, chat);
  });

  // The message the list is anchored at can be taken back: a turn holds one
  // sent in the middle of it.
  for (final (what, since, to) in [
    ('the newest there is', 0, -250.0),
    ('read above, more having arrived since', 30, -250.0),
    ('read below, more having arrived since', 30, 500.0),
  ]) {
    testWidgets('the anchored message taken back, $what, moves the reader in '
        'no painted frame', (tester) async {
      big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.say(0, 100);
      wire.midTurn('held-1');
      wire.relay('live');
      await _frames(tester);
      for (var i = 100; i < 100 + since; i++) {
        wire.say(i, i + 1);
        await tester.pump();
      }
      await _frames(tester);
      _list(tester).jumpTo(to);
      await _frames(tester);
      final read = _firstOnScreen(tester);
      final seen = <double>[];
      var on = true;
      addTearDown(() => on = false);
      tester.binding.addPersistentFrameCallback((_) {
        if (on) seen.add(tester.getTopLeft(_msg(read)).dy);
      });
      final y = tester.getTopLeft(_msg(read)).dy;
      final entries = chat.entries.length;

      wire.held('held-1');
      await _frames(tester);

      expect(chat.entries.length, entries - 1, reason: 'not taken back');
      expect(seen, isNotEmpty);
      expect(seen, everyElement(closeTo(y, 0.5)));
      on = false;
      await _end(tester, chat);
    });

    testWidgets('a card answered just over a reader following the end leaves '
        'the end where it was in every frame', (tester) async {
      big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.say(0, 100);
      wire.ask();
      wire.say(100, 103);
      wire.relay('live');
      await _frames(tester);
      final seen = <double>[];
      var on = true;
      addTearDown(() => on = false);
      tester.binding.addPersistentFrameCallback((_) {
        if (on) seen.add(tester.getTopLeft(_msg(102)).dy);
      });
      final y = tester.getTopLeft(_msg(102)).dy;

      chat.deny(chat.entries.whereType<ChatPermissionRequest>().single);
      await _frames(tester);

      expect(seen, isNotEmpty);
      expect(seen, everyElement(closeTo(y, 0.5)));
      on = false;
      await _end(tester, chat);
    });
  }

  for (final reading in [false, true]) {
    testWidgets('history put above after a gap moves nothing'
        '${reading ? ' for a reader scrolled up' : ''}', (tester) async {
      big(tester);
      final history = Completer<List<String>>();
      final (chat, wire) = await _chat(history: history.future);
      await tester.pumpWidget(_view(chat));
      await _frames(tester);
      final offsets = _offsets(tester);
      wire.relay('gap', {'requested': 0, 'first_seq': 400});
      wire.say(200, 300);
      wire.relay('live');
      await tester.pump();
      await _frames(tester);
      if (reading) {
        _list(tester).jumpTo(-1000);
        await _frames(tester);
      }
      final read = _onScreen(tester);
      double y() => tester.getTopLeft(_msg(read)).dy;
      final before = y();
      offsets.clear();

      history.complete([for (var i = 0; i < 300; i++) jsonEncode(_said(i))]);
      await tester.pump();
      await _frames(tester);

      expect(chat.entries.whereType<ChatSaid>(), hasLength(300));
      expect(y(), closeTo(before, 0.5));
      _still(offsets);
      await _end(tester, chat);
    });
  }

  testWidgets('an exit the replayed log shows was got over is not shown; a '
      'live one is', (tester) async {
    big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.relay('exited', {'code': 143});
    wire.say(0, 3);
    wire.relay('started');
    wire.relay('live');
    await _frames(tester);
    expect(find.textContaining('exited with code 143'), findsNothing);

    wire.relay('exited', {'code': 1});
    wire.relay('started');
    await _frames(tester);
    expect(find.textContaining('exited with code 1'), findsOneWidget);
    await _end(tester, chat);
  });

  // What 1.0.173 did: within the list's padding at its top, the hold of the
  // reader's place took each move of its own for a move of the content, and
  // the view went up and down 14 px every frame.
  testWidgets(
    'a short conversation read at its top stays still, the pinned '
    'prompt coming and going',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(675, 700);
      addTearDown(tester.view.reset);
      final (chat, wire) = await _chat();
      wire.relay('user', {
        'by': 'phone',
        'message': {
          'type': 'user',
          'message': {
            'content': [
              {
                'type': 'image',
                'source': {'ref': 'r1'},
              },
              {'type': 'text', 'text': 'why is it broken [Image #1]'},
            ],
          },
        },
      });
      wire.say(1, 24);
      wire.relay('live');
      await tester.pumpWidget(_view(chat));
      await _frames(tester);
      // The list whatever draws it: 1.0.173's was a ListView.
      final view = find.byWidgetPredicate(
        (w) => w is ScrollView && w.controller != null,
      );
      await tester.drag(view, const Offset(0, 200));
      await _frames(tester);

      var pinned = 0, hidden = 0;
      // Through the top padding, and on past where the prompt leaves the view.
      for (final at in <double>[0, 3, 7, 12, 14, 20, 60, 120, 200, 0]) {
        final list = tester.widget<ScrollView>(view).controller!.position
          ..jumpTo(at);
        await tester.pump();
        var moves = 0;
        void count() => moves++;
        list.addListener(count);
        await _frames(tester);
        list.removeListener(count);
        expect((moves, list.pixels), (0, at), reason: 'moved at $at');
        find.byKey(const ValueKey('prompt-pin')).evaluate().isEmpty
            ? hidden++
            : pinned++;
      }
      expect(pinned, greaterThan(0));
      expect(hidden, greaterThan(0));
      await _end(tester, chat);
    },
  );
}
