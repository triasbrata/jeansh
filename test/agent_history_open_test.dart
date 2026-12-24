// Opening an agent's conversation: the relay's replay is not drawn line by
// line, and the list starts at its newest message rather than walking down to
// it, so the view does not move.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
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
    .widget<CustomScrollView>(find.byType(CustomScrollView))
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
      find.byType(CustomScrollView),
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

    final top = tester.getTopLeft(find.byType(CustomScrollView)).dy;
    expect(tester.getTopLeft(_msg(0)).dy - top, lessThan(40));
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
