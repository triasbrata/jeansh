import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/ui/anchored_scroll_view.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_history.dart' show ChatHole;
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/agent/prompt_pin.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

const _host = HostProfile(
  id: 'box',
  label: 'dev box',
  host: 'box.example',
  username: 'me',
);

class _Wire {
  final out = StreamController<Uint8List>();
  int seq = 0;

  CommandChannel get channel =>
      (output: out.stream, write: (_) {}, close: () {});

  void ev(Map<String, dynamic> ev) =>
      out.add(utf8.encode('${jsonEncode({'seq': ++seq, 'ev': ev})}\n'));

  void relay(String kind) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': kind},
      })}\n',
    ),
  );

  void say(String text) => ev({
    'relay': 'user',
    'by': 'mac',
    'message': {
      'type': 'user',
      'message': {'role': 'user', 'content': text},
    },
  });

  void answer(String name, {int lines = 12}) => ev({
    'type': 'assistant',
    'message': {
      'content': [
        {
          'type': 'text',
          'text': [
            name,
            for (var i = 0; i < lines; i++) 'line $i',
          ].join('\n\n'),
        },
      ],
    },
  });
}

Future<(AgentChat, _Wire)> _chat() async {
  final wire = _Wire();
  final chat = AgentChat(
    open: (_) async => wire.channel,
    ws: 'w',
    tab: 'p-main',
    device: 'mac',
    reconnectDelay: const Duration(days: 1),
  );
  await chat.connect();
  wire.relay('attached');
  wire.relay('live');
  return (chat, wire);
}

Widget _view(AgentChat chat, {String? reveal}) {
  final session = SessionManager().create(_host);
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
          revealUuid: reveal,
        ),
      ),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

const _second = 'second prompt\nover two lines';
const _secondLine = 'second prompt over two lines';

/// Three prompts, each answered at more than a screen's length (the last one
/// by [lastAnswers] of them), and the view at the end.
Future<(AgentChat, _Wire)> _three(
  WidgetTester tester, {
  Size size = const Size(1200, 700),
  int answers = 4,
  int lastAnswers = 4,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final (chat, wire) = await _chat();
  await tester.pumpWidget(_view(chat));
  for (final (n, prompt) in ['first prompt', _second, 'third prompt'].indexed) {
    wire.say(prompt);
    for (var i = 0; i < (n == 2 ? lastAnswers : answers); i++) {
      wire.answer('answer $n.$i', lines: n == 2 && lastAnswers == 1 ? 1 : 12);
    }
  }
  await _settle(tester);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    chat.dispose();
  });
  return (chat, wire);
}

ScrollController _scroll(WidgetTester tester) => tester
    .widget<CustomScrollView>(find.byType(AnchoredScrollView))
    .controller!;

double _listTop(WidgetTester tester) =>
    tester.getTopLeft(find.byType(AnchoredScrollView)).dy;

/// [text] in the list, not on the pin over it.
Finder _inList(String text) => find.descendant(
  of: find.byType(AnchoredScrollView),
  matching: find.textContaining(text, findRichText: true),
);

/// The row holding [text], as the list lays it out.
Finder _row(String text) => find
    .ancestor(
      of: _inList(text),
      matching: find.byWidgetPredicate(
        (w) => w is Container && w.padding == const EdgeInsets.only(bottom: 10),
      ),
    )
    .first;

double _rowTop(WidgetTester tester, String text) =>
    tester.getTopLeft(_row(text)).dy - _listTop(tester);

/// To the first message: the list may start below nought, and how far is
/// only guessed until it has been walked.
Future<void> _toTop(WidgetTester tester) async {
  final scroll = _scroll(tester);
  double? last;
  while (last != scroll.position.minScrollExtent) {
    last = scroll.position.minScrollExtent;
    scroll.jumpTo(last);
    await tester.pump();
  }
}

/// Scrolls until the row of [text] starts [at] below the top of the view.
Future<void> _put(WidgetTester tester, String text, double at) async {
  final scroll = _scroll(tester);
  final found = _inList(text);
  if (found.evaluate().isEmpty) {
    await _toTop(tester);
    while (found.evaluate().isEmpty &&
        scroll.offset < scroll.position.maxScrollExtent) {
      scroll.jumpTo(
        (scroll.offset + 300).clamp(
          scroll.position.minScrollExtent,
          scroll.position.maxScrollExtent,
        ),
      );
      await tester.pump();
    }
  }
  for (var i = 0; i < 4; i++) {
    scroll.jumpTo(
      (scroll.offset + _rowTop(tester, text) - at).clamp(
        scroll.position.minScrollExtent,
        scroll.position.maxScrollExtent,
      ),
    );
    await tester.pump();
  }
  await _settle(tester);
}

final _pin = find.byKey(const ValueKey('prompt-pin'));

/// The words on the pin, or null where there is no line.
String? _pinned(WidgetTester tester) => _pin.evaluate().isEmpty
    ? null
    : tester
          .widget<Text>(find.descendant(of: _pin, matching: find.byType(Text)))
          .data;

/// How far the pin's line sits above its place.
double _pushed(WidgetTester tester) =>
    tester.getTopLeft(_pin).dy - _listTop(tester);

Finder _arrow(String name) => find.byWidgetPredicate(
  (w) => w is SidebarAction && w.tooltip.startsWith(name),
);

bool _enabled(WidgetTester tester, String name) =>
    tester.widget<SidebarAction>(_arrow(name)).onPressed != null;

Future<void> _press(WidgetTester tester, String name) async {
  await tester.tap(_arrow(name));
  await _settle(tester);
}

Future<void> _alt(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await _settle(tester);
}

/// The row of [entry]: two prompts may say the very same.
Finder _of(ChatEntry entry) => find.byKey(ObjectKey(entry));

double _topOf(WidgetTester tester, ChatEntry entry) =>
    tester.getTopLeft(_of(entry)).dy - _listTop(tester);

/// Too long to be drawn as Markdown: shown whole at a tap, and its row is then
/// kept alive wherever the list goes.
final _long = 'x' * 9000;

/// A conversation of rows of very different heights, [prompts] in it: what
/// [say] puts on the wire, seen at its end.
Future<(AgentChat, _Wire, List<ChatEntry>)> _uneven(
  WidgetTester tester,
  void Function(_Wire wire) say,
) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1200, 700);
  addTearDown(tester.view.reset);
  final (chat, wire) = await _chat();
  await tester.pumpWidget(_view(chat));
  say(wire);
  await _settle(tester);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    chat.dispose();
  });
  return (
    chat,
    wire,
    [
      for (final e in chat.drawn)
        if (promptOf(e) != null) e,
    ],
  );
}

void _answers(_Wire wire, String name, int count, {int lines = 0}) {
  for (var i = 0; i < count; i++) {
    wire.answer('$name $i', lines: lines);
  }
}

/// A long answer above two prompts sent one right after the other, and a turn
/// of short rows after them.
void Function(_Wire) _twins(String first, String second) => (wire) {
  wire.say('first prompt');
  wire.answer(_long, lines: 0);
  _answers(wire, 'before', 40);
  wire.say(first);
  wire.say(second);
  _answers(wire, 'after', 10);
  wire.answer('tall', lines: 60);
  _answers(wire, 'later', 50);
};

/// Shows the long message whole and goes back to the end: its row, [entry],
/// is now kept alive off the list.
Future<void> _keepAlive(WidgetTester tester, ChatEntry entry) async {
  await _toTop(tester);
  await _settle(tester);
  final button = find.byKey(const ValueKey('show-all'));
  final scroll = _scroll(tester);
  while (button.evaluate().isEmpty &&
      scroll.offset < scroll.position.maxScrollExtent) {
    scroll.jumpTo(
      (scroll.offset + 300).clamp(
        scroll.position.minScrollExtent,
        scroll.position.maxScrollExtent,
      ),
    );
    await tester.pump();
  }
  await Scrollable.ensureVisible(tester.element(button), alignment: .5);
  await _settle(tester);
  await tester.tap(button);
  await _settle(tester);
  await tester.tap(find.byKey(const ValueKey('jump-latest')));
  await _settle(tester);
  expect(find.byKey(ObjectKey(entry)), findsNothing, reason: 'off the view');
  expect(
    find.byKey(ObjectKey(entry), skipOffstage: false),
    findsOneWidget,
    reason: 'and still built',
  );
}

Future<void> _walked(WidgetTester tester) async {
  await _settle(tester);
  await _settle(tester);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('what counts as a prompt, and the pin among rows', () {
    final said = ChatSaid('do it\nnow', mine: true);
    expect(promptOf(said), 'do it\nnow');
    expect(promptOf(ChatSaid('done', mine: false)), isNull);
    expect(promptOf(ChatSaid('  ', mine: true)), isNull);
    expect(promptOf(ChatSaid('<system>x</system>', mine: true)), isNull);
    expect(promptOf(ChatCommand('review', args: 'main')), '/review main');
    expect(promptOf(ChatCommand('compact')), '/compact');

    final answer = ChatSaid('ok', mine: false);
    final next = ChatCommand('compact');
    final entries = <ChatEntry>[said, answer, next, answer];
    // The first prompt fully on screen at the top: no pin, but ↓ knows where
    // to go.
    var pin = pinFor(entries, first: 0, firstTop: 0);
    expect((pin.shown, pin.pinned, pin.previous), (false, null, null));
    expect(pin.next, same(next));
    // Its top gone above the view: it is pinned.
    pin = pinFor(entries, first: 0, firstTop: -1);
    expect(pin.shown, isTrue);
    expect(pin.pinned, same(said));
    expect(pin.next, same(next));
    // An answer at the top, before any prompt is above.
    pin = pinFor([answer, said], first: 0, firstTop: -5);
    expect((pin.shown, pin.pinned, pin.previous), (false, null, null));
    expect(pin.next, same(said));
    // A jump to a prompt the list could not bring to the top: the one above
    // is named, the arrows go from where the jump went.
    pin = pinFor(entries, first: 1, firstTop: -5, jumped: next);
    expect(pin.pinned, same(said));
    expect(pin.previous, same(said));
    expect(pin.next, isNull);
  });

  test('pinFor stops at a ChatHole', () {
    final above = ChatSaid('early prompt', mine: true);
    final hole = ChatHole(from: 10, to: 50, afterId: 'u9', beforeId: 'u50');
    final answer = ChatSaid('ok', mine: false);
    final below = ChatSaid('late prompt', mine: true);

    // Prompt below a gap with another prompt loaded above it: ↑ looks back
    // into the gap instead of jumping over it.
    final entries = <ChatEntry>[above, hole, answer, below, answer];
    var pin = pinFor(entries, first: 4, firstTop: -5);
    expect(pin.pinned, same(below));
    expect(pin.previous, isNull);
    expect(pin.earlier, same(below));
    expect(pin.shown, isTrue);

    // Jumping to a prompt below a gap reports earlier, not previous.
    pin = pinFor(entries, first: 3, firstTop: 0, jumped: below);
    expect(pin.previous, isNull);
    expect(pin.earlier, same(below));

    // No prompt below the gap: pin does not cross the gap, and earlier is an
    // entry after the hole (not the hole itself).
    final noPromptBelow = <ChatEntry>[above, hole, answer];
    pin = pinFor(noPromptBelow, first: 2, firstTop: 0);
    expect(pin.pinned, isNull);
    expect(pin.previous, isNull);
    expect(pin.earlier, same(answer));
    expect(pin.shown, isTrue);

    // When the hole itself is scrolled past the top edge, earlier still points
    // to the entry after it.
    pin = pinFor(noPromptBelow, first: 1, firstTop: -5);
    expect(pin.pinned, isNull);
    expect(pin.previous, isNull);
    expect(pin.earlier, same(answer));
    expect(pin.shown, isTrue);
  });

  testWidgets('the pin names the prompt being answered, on one line', (
    tester,
  ) async {
    await _three(tester);
    expect(_pinned(tester), 'third prompt');
    await _put(tester, 'answer 1.1', -40);
    expect(_pinned(tester), _secondLine);
    expect(
      tester.widget<Text>(find.text(_secondLine)).maxLines,
      1,
      reason: 'one line, ellipsized',
    );
    await _put(tester, 'answer 0.2', 0);
    expect(_pinned(tester), 'first prompt');
    // The first prompt itself fully on screen at the top.
    await _toTop(tester);
    await _settle(tester);
    expect(_pinned(tester), isNull);
    expect(_arrow('Previous prompt'), findsNothing);
    // Its top gone under the edge: pinned.
    await _put(tester, 'first prompt', -20);
    expect(_pinned(tester), 'first prompt');
  });

  testWidgets('the next prompt pushes the pin up and takes its place', (
    tester,
  ) async {
    await _three(tester);
    await _put(tester, 'third prompt', 200);
    expect(_pinned(tester), _secondLine);
    expect(_pushed(tester), moreOrLessEquals(0, epsilon: 0.5));
    await _put(tester, 'third prompt', 12);
    expect(_pinned(tester), _secondLine);
    expect(_pushed(tester), moreOrLessEquals(12 - 30, epsilon: 0.5));
    await _put(tester, 'third prompt', 0);
    expect(
      _pushed(tester),
      moreOrLessEquals(-30, epsilon: 0.5),
      reason: 'the prompt is fully on screen at the top: no pin to see',
    );
    await _put(tester, 'third prompt', -10);
    expect(_pinned(tester), 'third prompt');
    expect(_pushed(tester), moreOrLessEquals(0, epsilon: 0.5));
  });

  testWidgets('a tap on the pin goes to that prompt', (tester) async {
    await _three(tester);
    await _put(tester, 'answer 1.2', -40);
    await tester.tap(find.text(_secondLine));
    await _settle(tester);
    expect(_rowTop(tester, 'second prompt'), moreOrLessEquals(0, epsilon: 1));
  });

  testWidgets('↑ and ↓ go to the prompts before and after, and stop at the '
      'ends', (tester) async {
    await _three(tester);
    expect(_enabled(tester, 'Next prompt'), isFalse, reason: 'the last one');
    await _press(tester, 'Previous prompt');
    expect(_rowTop(tester, 'second prompt'), moreOrLessEquals(0, epsilon: 1));
    // The prompt is at the top: the arrows stay with no line to read.
    expect(_pushed(tester), moreOrLessEquals(-30, epsilon: 1));
    expect(_enabled(tester, 'Previous prompt'), isTrue);
    expect(_enabled(tester, 'Next prompt'), isTrue);

    await _press(tester, 'Previous prompt');
    expect(_rowTop(tester, 'first prompt'), moreOrLessEquals(0, epsilon: 1));
    expect(_pinned(tester), isNull);
    expect(_enabled(tester, 'Previous prompt'), isFalse);

    await _press(tester, 'Next prompt');
    expect(_rowTop(tester, 'second prompt'), moreOrLessEquals(0, epsilon: 1));
    await _press(tester, 'Next prompt');
    expect(_rowTop(tester, 'third prompt'), moreOrLessEquals(0, epsilon: 1));
    expect(_enabled(tester, 'Next prompt'), isFalse);
  });

  testWidgets('the arrows left by a jump go once the reader scrolls', (
    tester,
  ) async {
    await _three(tester);
    await _press(tester, 'Previous prompt');
    await _press(tester, 'Previous prompt');
    _scroll(tester).jumpTo(_scroll(tester).offset + 100);
    await _settle(tester);
    expect(_pinned(tester), 'first prompt');
    await _toTop(tester);
    await _settle(tester);
    expect(_arrow('Next prompt'), findsNothing);
  });

  testWidgets('↑ pressed again on the way goes on from there', (tester) async {
    await _three(tester, answers: 30);
    await tester.tap(_arrow('Previous prompt'));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.tap(_arrow('Previous prompt'));
    await _settle(tester);
    await _settle(tester);
    expect(_rowTop(tester, 'first prompt'), moreOrLessEquals(0, epsilon: 1));
  });

  testWidgets('a last prompt too near the end to reach the top leaves the one '
      'above pinned, and the arrows go from the last', (tester) async {
    await _three(tester, lastAnswers: 1);
    await _put(tester, 'answer 1.1', -40);
    await _press(tester, 'Next prompt');
    final scroll = _scroll(tester);
    expect(scroll.offset, scroll.position.maxScrollExtent);
    expect(_pinned(tester), _secondLine);
    expect(_enabled(tester, 'Next prompt'), isFalse);
    await _press(tester, 'Previous prompt');
    expect(_rowTop(tester, 'second prompt'), moreOrLessEquals(0, epsilon: 1));
  });

  testWidgets('a long history is not all built to find the prompt', (
    tester,
  ) async {
    await _three(tester, answers: 4, lastAnswers: 150);
    final rows = find.byWidgetPredicate(
      (w) => w is Container && w.padding == const EdgeInsets.only(bottom: 10),
    );
    expect(_pinned(tester), 'third prompt');
    expect(rows.evaluate().length, lessThan(30));
    await tester.tap(find.text('third prompt'));
    await _settle(tester);
    await _settle(tester);
    expect(_rowTop(tester, 'third prompt'), moreOrLessEquals(0, epsilon: 1));
    expect(rows.evaluate().length, lessThan(30));
  });

  testWidgets('output streaming in moves neither the view nor the pin', (
    tester,
  ) async {
    final (_, wire) = await _three(tester);
    await _put(tester, 'answer 1.1', -40);
    final before = _rowTop(tester, 'answer 1.1');
    for (var i = 0; i < 6; i++) {
      wire.answer('later $i');
      await tester.pump(const Duration(milliseconds: 50));
      expect(_pinned(tester), _secondLine);
      expect(_rowTop(tester, 'answer 1.1'), before);
    }
  });

  testWidgets('a jump made from the end stays put as output arrives', (
    tester,
  ) async {
    final (_, wire) = await _three(tester);
    await _press(tester, 'Previous prompt');
    wire.answer('later 0');
    await _settle(tester);
    expect(_rowTop(tester, 'second prompt'), moreOrLessEquals(0, epsilon: 1));
    expect(_arrow('Previous prompt'), findsOneWidget);
  });

  testWidgets('⌥↑ and ⌥↓ jump, from the transcript and from a one line '
      'message', (tester) async {
    await _three(tester);
    await _alt(tester, LogicalKeyboardKey.arrowUp);
    expect(_rowTop(tester, 'second prompt'), moreOrLessEquals(0, epsilon: 1));
    await _alt(tester, LogicalKeyboardKey.arrowDown);
    expect(_rowTop(tester, 'third prompt'), moreOrLessEquals(0, epsilon: 1));

    await tester.tap(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'half a thought');
    await _alt(tester, LogicalKeyboardKey.arrowUp);
    expect(_rowTop(tester, 'second prompt'), moreOrLessEquals(0, epsilon: 1));
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'half a thought',
    );
  });

  testWidgets('a message of several lines keeps ⌥↑ for itself', (tester) async {
    await _three(tester);
    await tester.tap(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'two\nlines');
    await _settle(tester);
    final at = _scroll(tester).offset;
    await _alt(tester, LogicalKeyboardKey.arrowUp);
    expect(_scroll(tester).offset, at);
    expect(_pinned(tester), 'third prompt');
  });

  testWidgets('another field, and a dialog, keep ⌥↑ for themselves', (
    tester,
  ) async {
    await _three(tester);
    final at = _scroll(tester).offset;
    final context = tester.element(find.byType(AgentTabView));
    unawaited(
      showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(content: Text('over it')),
      ),
    );
    await _settle(tester);
    await _alt(tester, LogicalKeyboardKey.arrowUp);
    expect(_scroll(tester).offset, at);
    Navigator.of(context).pop();
    await _settle(tester);

    unawaited(
      showDialog<void>(
        context: context,
        useRootNavigator: false,
        barrierColor: null,
        builder: (_) => const AlertDialog(content: TextField(autofocus: true)),
      ),
    );
    await _settle(tester);
    await _alt(tester, LogicalKeyboardKey.arrowUp);
    expect(_scroll(tester).offset, at);
  });

  testWidgets('on a phone the pin and its arrows are thumb sized', (
    tester,
  ) async {
    await _three(tester, size: const Size(390, 700));
    expect(tester.getSize(_pin).height, SidebarRow.touchHeight);
    for (final name in ['Previous prompt', 'Next prompt']) {
      final size = tester.getSize(_arrow(name));
      expect(size.width, greaterThanOrEqualTo(SidebarRow.touchHeight));
      expect(size.height, greaterThanOrEqualTo(SidebarRow.touchHeight));
      expect(
        tester.widget<SidebarAction>(_arrow(name)).tooltip,
        name,
        reason: 'no keys to name',
      );
    }
    await _press(tester, 'Previous prompt');
    expect(_rowTop(tester, 'second prompt'), moreOrLessEquals(0, epsilon: 1));
  });

  for (final (what, second) in [
    ('the very same text', 'check the log'),
    ('nearly the same text', 'check the logs'),
  ]) {
    testWidgets('↑ and ↓ stop at each of two prompts with $what, past a row '
        'kept alive above them', (tester) async {
      final (chat, _, prompts) = await _uneven(
        tester,
        _twins('check the log', second),
      );
      final [first, one, two] = prompts;
      await _keepAlive(tester, chat.drawn[1]);
      expect(_pinned(tester), second);

      // The one before the pinned one: far up.
      await _press(tester, 'Previous prompt');
      await _walked(tester);
      expect(_topOf(tester, one), moreOrLessEquals(0, epsilon: 1));
      await _press(tester, 'Previous prompt');
      await _walked(tester);
      expect(_topOf(tester, first), moreOrLessEquals(0, epsilon: 1));
      await _press(tester, 'Next prompt');
      await _walked(tester);
      expect(_topOf(tester, one), moreOrLessEquals(0, epsilon: 1));
      await _press(tester, 'Next prompt');
      await _walked(tester);
      expect(_topOf(tester, two), moreOrLessEquals(0, epsilon: 1));
    });
  }

  testWidgets('a prompt kept alive far up is gone to, by ↑ and by a search '
      'match', (tester) async {
    final (chat, _, prompts) = await _uneven(tester, (wire) {
      wire.say('first prompt');
      _answers(wire, 'before', 30);
      wire.say(_long);
      _answers(wire, 'after', 60);
    });
    final long = prompts.last;
    await _keepAlive(tester, long);

    await tester.tap(_arrow('Previous prompt'));
    await _walked(tester);
    // It is the one pinned: ↑ is the one before, ⌥↓ comes back to it.
    expect(_topOf(tester, prompts.first), moreOrLessEquals(0, epsilon: 1));
    await _alt(tester, LogicalKeyboardKey.arrowDown);
    await _walked(tester);
    expect(_topOf(tester, long), moreOrLessEquals(0, epsilon: 1));

    await tester.tap(find.byKey(const ValueKey('jump-latest')));
    await _walked(tester);
    expect(_of(long), findsNothing);
    await tester.pumpWidget(_view(chat, reveal: chat.idOf(long)));
    await _walked(tester);
    // It is brought into view; taller than the view, it may start above it.
    expect(_of(long), findsOneWidget);
  });

  testWidgets('a search match is found past a row kept alive above it', (
    tester,
  ) async {
    final (chat, _, prompts) = await _uneven(
      tester,
      _twins('check the log', 'check the log'),
    );
    await _keepAlive(tester, chat.drawn[1]);
    await tester.pumpWidget(_view(chat, reveal: chat.idOf(prompts[1])));
    await _walked(tester);
    expect(_of(prompts[1]), findsOneWidget);
    expect(_topOf(tester, prompts[1]), inInclusiveRange(0, 300));
  });

  testWidgets('rows arriving while it walks do not stop it', (tester) async {
    final (chat, wire, prompts) = await _uneven(
      tester,
      _twins('check the log', 'check the log'),
    );
    await _keepAlive(tester, chat.drawn[1]);
    await tester.tap(_arrow('Previous prompt'));
    for (var i = 0; i < 6; i++) {
      wire.answer('arriving $i', lines: i.isEven ? 0 : 20);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await _walked(tester);
    expect(_topOf(tester, prompts[1]), moreOrLessEquals(0, epsilon: 1));
  });

  testWidgets('the place inside a tall message is kept with a row kept alive '
      'far above it', (tester) async {
    final (chat, _, _) = await _uneven(tester, (wire) {
      wire.say('first prompt');
      wire.answer(_long, lines: 0);
      _answers(wire, 'before', 40);
      wire.answer('tall', lines: 80);
      _answers(wire, 'later', 30);
    });
    await _keepAlive(tester, chat.drawn[1]);
    final tall = chat.drawn[42];
    await _put(tester, 'tall', -600);
    expect(_topOf(tester, tall), moreOrLessEquals(-600, epsilon: 2));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();

    await tester.pumpWidget(_view(chat));
    await _walked(tester);
    expect(_topOf(tester, tall), moreOrLessEquals(-600, epsilon: 2));
  });

  group('after a search match', () {
    double fromEnd(WidgetTester tester) =>
        _scroll(tester).position.maxScrollExtent - _scroll(tester).offset;

    /// A prompt far up, and much after it.
    Future<(AgentChat, _Wire, List<ChatEntry>)> found(
      WidgetTester tester,
    ) async {
      final r = await _uneven(tester, (wire) {
        wire.say('first prompt');
        _answers(wire, 'before', 10);
        wire.say('the match');
        _answers(wire, 'after', 40);
      });
      final (chat, _, prompts) = r;
      await tester.pumpWidget(_view(chat, reveal: chat.idOf(prompts[1])));
      await _walked(tester);
      expect(_topOf(tester, prompts[1]), inInclusiveRange(0, 300));
      return r;
    }

    testWidgets('“Jump to latest” follows the new output again', (
      tester,
    ) async {
      final (_, wire, _) = await found(tester);
      await tester.tap(find.byKey(const ValueKey('jump-latest')));
      await _settle(tester);
      expect(fromEnd(tester), lessThan(1));
      wire.answer('arriving', lines: 30);
      await _settle(tester);
      expect(fromEnd(tester), lessThan(1));
    });

    testWidgets('a scroll to the end follows the new output again', (
      tester,
    ) async {
      final (_, wire, _) = await found(tester);
      for (var i = 0; i < 40 && fromEnd(tester) > 1; i++) {
        await tester.drag(
          find.byType(AnchoredScrollView),
          const Offset(0, -500),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await _settle(tester);
      wire.answer('arriving', lines: 30);
      await _settle(tester);
      expect(fromEnd(tester), lessThan(1));
    });

    testWidgets('a message sent follows the new output again', (tester) async {
      final (_, wire, _) = await found(tester);
      await tester.enterText(find.byType(TextField), 'go on');
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Send'));
      await _settle(tester);
      wire.answer('arriving', lines: 30);
      await _settle(tester);
      expect(fromEnd(tester), lessThan(1));
    });

    testWidgets('the place saved is where the view is, not the end', (
      tester,
    ) async {
      final (chat, _, prompts) = await found(tester);
      final top = _topOf(tester, prompts[1]);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await tester.pumpWidget(_view(chat));
      await _walked(tester);
      expect(_topOf(tester, prompts[1]), moreOrLessEquals(top, epsilon: 2));
    });

    testWidgets('a match at the end is followed from there', (tester) async {
      final (chat, wire, _) = await _uneven(tester, (wire) {
        wire.say('first prompt');
        _answers(wire, 'before', 40);
        wire.say('the match');
      });
      await tester.pumpWidget(_view(chat, reveal: chat.idOf(chat.drawn.last)));
      await _walked(tester);
      wire.answer('arriving', lines: 30);
      await _settle(tester);
      expect(fromEnd(tester), lessThan(1));
    });

    /// A match the walk takes many frames to reach, the view at the end.
    Future<(AgentChat, ChatEntry)> walking(WidgetTester tester) async {
      final (chat, _, prompts) = await _uneven(tester, (wire) {
        wire.say('first prompt');
        _answers(wire, 'short', 10);
        wire.say('the match');
        _answers(wire, 'tall', 40, lines: 20);
        _answers(wire, 'end', 100);
      });
      await tester.pumpWidget(_view(chat, reveal: chat.idOf(prompts[1])));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_of(prompts[1]), findsNothing, reason: 'still on the way');
      return (chat, prompts[1]);
    }

    testWidgets('a touch on the way stops the walk', (tester) async {
      final (_, match) = await walking(tester);
      final touch = await tester.startGesture(
        tester.getCenter(find.byType(AnchoredScrollView)),
      );
      await touch.up();
      final at = _scroll(tester).offset;
      await _walked(tester);
      expect(_of(match), findsNothing);
      expect(_scroll(tester).offset, moreOrLessEquals(at, epsilon: 1));
    });

    testWidgets('a wheel on the way stops the walk', (tester) async {
      final (_, match) = await walking(tester);
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        pointer.hover(tester.getCenter(find.byType(AnchoredScrollView))),
      );
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, -20)));
      await _walked(tester);
      expect(_of(match), findsNothing);
    });

    testWidgets('“Jump to latest” on the way stops the walk', (tester) async {
      final (_, match) = await walking(tester);
      await tester.tap(find.byKey(const ValueKey('jump-latest')));
      await _walked(tester);
      expect(_of(match), findsNothing);
      expect(fromEnd(tester), lessThan(1));
    });

    testWidgets('a message sent on the way stops the walk', (tester) async {
      final (_, match) = await walking(tester);
      await tester.enterText(find.byType(TextField), 'go on');
      await tester.pump(const Duration(milliseconds: 16));
      await tester.tap(find.bySemanticsLabel('Send'));
      await _walked(tester);
      expect(_of(match), findsNothing);
      expect(fromEnd(tester), lessThan(1));
    });
  });

  testWidgets(
    'a place kept on the second text block of a message opens there',
    (tester) async {
      String block(String name) =>
          [name, for (var i = 0; i < 30; i++) 'line $i'].join('\n\n');
      final (chat, _, _) = await _uneven(tester, (wire) {
        wire.say('first prompt');
        wire.ev({
          'type': 'assistant',
          'uuid': 'a1',
          'message': {
            'content': [
              {'type': 'text', 'text': block('one block')},
              {'type': 'text', 'text': block('other block')},
            ],
          },
        });
        _answers(wire, 'later', 30);
      });
      final [one, other] = [chat.drawn[1], chat.drawn[2]];
      expect(chat.idOf(one), 'u:a1', reason: 'as places kept before read');
      expect(chat.idOf(other), isNot(chat.idOf(one)));
      await _put(tester, 'other block', -200);
      expect(_topOf(tester, other), moreOrLessEquals(-200, epsilon: 2));
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await tester.pumpWidget(_view(chat));
      await _walked(tester);
      expect(_topOf(tester, other), moreOrLessEquals(-200, epsilon: 2));
    },
  );
}
