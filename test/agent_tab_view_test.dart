import 'fake_dictation.dart';

import 'package:sshbox/src/windows/windows.dart' show WindowKey;
import 'package:sshbox/src/ui/dictation_ui.dart';
import 'package:sshbox/src/ui/agent/agent_working_line.dart';
import 'package:sshbox/src/ui/agent/prompt_pin.dart';
import 'package:sshbox/src/ui/composer_chips.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/dictation.dart';
import 'package:flutter/gestures.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/ui/anchored_scroll_view.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_draft_store.dart';
import 'package:sshbox/src/agent/agent_history.dart';
import 'package:sshbox/src/agent/picture_cache.dart';
import 'package:sshbox/src/agent/agent_permission_rules.dart';
import 'package:sshbox/src/agent/agent_cli.dart' show AgentCliException;
import 'package:sshbox/src/agent/agent_program.dart' show agentProgramToken;
import 'package:sshbox/src/agent/message_time.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/files/transfers.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_composer_extras.dart'
    show ComposerAttachment, DaySeparator, MessageTime;
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/agent/agent_composer.dart';
import 'package:sshbox/src/agent/agent_attach.dart';
import 'package:sshbox/src/ui/agent/message_attach.dart';
import 'package:sshbox/src/ui/toast.dart' show shownToasts;
import 'package:sshbox/src/ui/agent/limit_line.dart';
import 'package:sshbox/src/ui/code_languages.dart' show codeColoursFor;
import 'package:sshbox/src/ui/markdown_input.dart';
import 'package:sshbox/src/ui/slash_command_menu.dart'
    show ListCard, ListCardHints;
import 'package:sshbox/src/ui/file_editor_page.dart' show PictureView;
import 'package:sshbox/src/ui/mermaid_view.dart' show MermaidBlock;
import 'package:sshbox/src/ui/agent/agent_terminal.dart' show AgentTerminalView;
import 'package:sshbox/src/session/terminal_session.dart' show CommandChannel;
import 'package:sshbox/src/ui/slash_command_menu.dart' show slashIcon;
import 'package:sshbox/src/ui/chat_ask_card.dart' show ChatAskCard;
import 'package:sshbox/src/ui/termul/tui_covered.dart';
import 'package:sshbox/src/ui/text_size.dart' show UiTextSize;
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/title_bar.dart';
import 'package:sshbox/src/db/ai/ade_databases.dart';
import 'package:sshbox/src/db/ai/db_bridge.dart';
import 'package:sshbox/src/db/ai/db_result.dart' show DbAiResult, DbAskState;
import 'package:sshbox/src/db/db_session.dart' show DbConnection, DbKind;
import 'package:sshbox/src/db/safety/safety_gate.dart'
    show DbEnvironment, DbSafety;
import 'package:sshbox/src/ui/agent/ade_db_card.dart' show OpenInDatabase;
import 'package:sshbox/src/ui/agent/db_result_cards.dart'
    show DbAskCard, DbFailedCard, DbResultPanel;

import 'fake_drop.dart';
import 'support/pointer.dart';
import 'support/seen_text.dart';

const _host = HostProfile(
  id: 'box',
  label: 'dev box',
  host: 'box.example',
  username: 'me',
);

/// The window's databases, holding the questions of [bridge] alone.
class _Databases extends ChangeNotifier implements AdeDatabases {
  @override
  final _Bridge bridge = _Bridge();

  void answered() => notifyListeners();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Bridge implements DbBridge {
  final requests = <String, DbRequest>{};
  final _locals = <DbLocal>[];

  @override
  List<DbLocal> get locals => _locals;

  @override
  DbRequest? request(String id) => requests[id];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Wire {
  final out = StreamController<Uint8List>();
  final written = <Map<String, dynamic>>[];
  int seq = 0;

  CommandChannel get channel => (
    output: out.stream,
    write: (data) {
      for (final l in utf8.decode(data).split('\n')) {
        if (l.trim().isNotEmpty) written.add(jsonDecode(l));
      }
    },
    close: () {},
  );

  /// An event the relay stamped with the time it happened (UTC, as it does).
  void evAt(DateTime local, Map<String, dynamic> ev) => out.add(
    utf8.encode(
      '${jsonEncode({'seq': ++seq, 'ev': ev, 'ts': local.toUtc().toIso8601String()})}\n',
    ),
  );

  /// A relay event the log numbers, as the user's message is: it has a seq of
  /// its own, which what is saved of where a reader was is named by.
  void logged(String kind, [Map<String, dynamic> more = const {}]) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': ++seq,
        'ev': {'relay': kind, ...more},
      })}\n',
    ),
  );

  void ev(Map<String, dynamic> ev) =>
      out.add(utf8.encode('${jsonEncode({'seq': ++seq, 'ev': ev})}\n'));
  void relay(String kind, [Map<String, dynamic> more = const {}]) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': kind, ...more},
      })}\n',
    ),
  );
}

Future<(AgentChat, _Wire)> _chat({
  AgentPictures? pictures,
  Future<List<String>> Function(String ws, String tab)? prompts,
  Duration reconnectDelay = const Duration(days: 1),
  Map<String, dynamic> attached = const {},
}) async {
  final wire = _Wire();
  final chat = AgentChat(
    open: (_) async => wire.channel,
    ws: 'w',
    tab: 'p-main',
    device: 'mac',
    reconnectDelay: reconnectDelay,
    pictures: pictures,
    prompts: prompts,
  );
  await chat.connect();
  wire.relay('attached', attached);
  wire.relay('live');
  return (chat, wire);
}

/// A transcript index whose newest page is [lines].
class _OnePage implements AgentHistoryPages {
  _OnePage(this.lines);
  final Future<List<String>> lines;

  @override
  Future<bool> supported() async => true;
  @override
  Future<AgentHistoryPage> open(String session) async {
    final read = await lines;
    return AgentHistoryPage(
      at: 0,
      total: read.length,
      generation: 'g',
      lines: read,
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

Widget _view(
  AgentChat chat, {
  double? width,
  String? reveal,
  VoidCallback? onRevealed,
  FileBrowser? files,
  Future<String> Function(String command)? run,
  Future<List<({String path, String name})>> Function()? pickFiles,
  Future<({String path, String name})?> Function()? clipboardPicture,
  Widget Function(BuildContext, AgentTabContext)? terminal,
  void Function(String, int?)? onOpenPath,
  VoidCallback? onUpdateNeeded,
  AdeDatabases? databases,
  OpenInDatabase? onOpenDatabase,
  String? model,
  AgentDraftStore? drafts,
}) {
  final session = SessionManager().create(_host);
  const project = AgentProject(id: 'p', name: 'svc', path: '/srv/svc');
  final tab = AgentTab(id: 'p-main', name: 'main', model: model);
  Widget body = Align(
    alignment: Alignment.bottomLeft,
    child: SizedBox(
      width: width,
      child: AgentTabView(
        tabContext: AgentTabContext(
          session: session,
          workspace: Workspace(
            id: 'w',
            name: 'w',
            projects: [
              AgentProject(id: 'p', name: 'svc', path: '/srv/svc', tabs: [tab]),
            ],
          ),
          project: project,
          tab: tab,
          chat: chat,
          revealUuid: reveal,
          onRevealed: onRevealed,
          files: files,
          run: run,
          pickFiles: pickFiles,
          clipboardPicture: clipboardPicture,
          onOpenPath: onOpenPath,
          onUpdateNeeded: onUpdateNeeded,
          databases: databases,
          onOpenDatabase: onOpenDatabase,
        ),
        terminal: terminal,
      ),
    ),
  );
  if (drafts != null) {
    body = AgentDraftScope(store: drafts, child: body);
  }
  return MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: Scaffold(body: body),
  );
}

void _big(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1200, 900);
  addTearDown(tester.view.reset);
}

Map<String, dynamic> _ask(String id) => {
  'type': 'control_request',
  'request_id': id,
  'request': {
    'subtype': 'can_use_tool',
    'tool_name': 'Bash',
    'input': {'command': 'git push origin feature/export'},
    'tool_use_id': 'c-$id',
  },
};

/// A turn begins, as the relay tells every device.
void _turn(_Wire wire) => wire.logged('user', {
  'message': {
    'type': 'user',
    'message': {'role': 'user', 'content': 'go'},
  },
});

List<Map<String, dynamic>> _stops(_Wire wire) => [
  for (final l in wire.written)
    if (l['request'] case {'subtype': 'interrupt'}) l,
];

Future<void> _settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 300));
}

Map<String, dynamic> _task(
  String id,
  String type,
  String desc, {
  bool bg = true,
}) => {
  'type': 'system',
  'subtype': 'task_started',
  'task_id': id,
  'tool_use_id': 'call-$id',
  'task_type': type,
  'description': desc,
  'is_backgrounded': bg,
};

/// A tab with a turn running.
Future<(AgentChat, _Wire)> _working(
  WidgetTester tester, {
  VoidCallback? onUpdateNeeded,
  Widget Function(BuildContext, AgentTabContext)? terminal,
  Map<String, dynamic> attached = const {},
}) async {
  _big(tester);
  final (chat, wire) = await _chat(attached: attached);
  await tester.pumpWidget(
    _view(chat, onUpdateNeeded: onUpdateNeeded, terminal: terminal),
  );
  _turn(wire);
  await _settle(tester);
  return (chat, wire);
}

/// A message sent while the turn runs, as Claude queues it; its uuid.
String _queue(AgentChat chat, _Wire wire, String text) {
  chat.send(text);
  final line = wire.written.last;
  wire.logged('user', {'by': 'mac', 'message': line});
  wire.ev({
    'type': 'command_lifecycle',
    'state': 'queued',
    'command_uuid': line['uuid'],
  });
  return line['uuid'] as String;
}

/// What a Send now of the message [uuid] asks.
Matcher _sendNowOf(String uuid) =>
    equals({'subtype': 'interrupt', 'send_now': true, 'message_uuid': uuid});

Finder get _sendNow => find.byKey(const ValueKey('send-now'));

/// Ctrl with each of [keys] in turn.
Future<void> _ctrl(WidgetTester tester, List<LogicalKeyboardKey> keys) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  for (final key in keys) {
    await tester.sendKeyEvent(key);
  }
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await _settle(tester);
}

Future<void> _close(WidgetTester tester, AgentChat chat) async {
  chat.dispose();
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 6));
}

Finder get _stopButton => find.bySemanticsLabel('Stop');
Finder get _sendButton => find.bySemanticsLabel('Send');

void main() {
  testWidgets('under a panel laid over it, no key from outside the focus '
      'stops the turn, scrolls, jumps or types', (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    final view = _view(chat);
    // As the frame holds what is under its panel: no focus, and covered.
    Widget laid(bool covered) => TuiCovered(
      covered: covered,
      child: ExcludeFocus(excluding: covered, child: view),
    );
    await tester.pumpWidget(laid(false));
    for (var i = 0; i < 4; i++) {
      wire.logged('user', {
        'message': {
          'type': 'user',
          'message': {'role': 'user', 'content': 'prompt $i'},
        },
      });
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': List.filled(30, 'line $i').join('\n\n')},
          ],
        },
      });
    }
    await _settle(tester);
    await _settle(tester);
    await tester.pumpWidget(laid(true));
    await _settle(tester);
    final list = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    final at = list.pixels;
    String typed() =>
        tester.widget<EditableText>(find.byType(EditableText)).controller.text;
    Future<void> keys() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await _settle(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
    }

    await keys();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH, character: 'h');
    await _settle(tester);
    expect(list.pixels, at);
    expect(_stops(wire), isEmpty);
    expect(typed(), '');

    // Uncovered, the same keys do each of those.
    await tester.pumpWidget(laid(false));
    await _settle(tester);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await _settle(tester);
    await _settle(tester);
    expect(list.pixels, isNot(at), reason: 'jumped');
    final jumped = list.pixels;
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await _settle(tester);
    expect(list.pixels, isNot(jumped), reason: 'paged');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(_stops(wire), hasLength(1));
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH, character: 'h');
    await _settle(tester);
    expect(typed(), 'h');
    await _close(tester, chat);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a database question keeps its place in the conversation, and '
      "a query's result is drawn under its row", (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    final card = {'kind': 'write', 'name': 'orders'};
    wire.relay('db_ask', {'request_id': 'db-a', ...card});
    // The same one again, and one that is no database question's.
    wire.relay('db_ask', {'request_id': 'db-a', ...card});
    wire.relay('db_ask', {'request_id': 'a', ...card});
    wire.ev({
      'type': 'assistant',
      'message': {
        'content': [
          {
            'type': 'tool_use',
            'id': 'q1',
            'name': 'mcp__jeansh-db__query',
            'input': {'query': 'SELECT 1'},
          },
        ],
      },
    });
    wire.ev({
      'type': 'user',
      'message': {
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': 'q1',
            'content': jsonEncode({
              'name': 'orders',
              'engine': 'postgres',
              'statement': 'SELECT 1',
              'class': 'read',
              'columns': [
                {'name': 'id', 'type': ''},
              ],
              'rows': [
                [1],
              ],
              'row_count': 1,
            }),
          },
        ],
      },
    });
    await tester.pumpAndSettle();
    expect(chat.entries.whereType<ChatDbRequest>().single.id, 'a');
    expect(
      find.text('Database: orders · waiting for an answer on another device'),
      findsOneWidget,
    );
    expect(find.byType(DbResultPanel), findsOneWidget);
    wire.relay('answered', {'request_id': 'db-a', 'by': 'x'});
    await tester.pumpAndSettle();
    expect(find.text('Database: orders · answered'), findsOneWidget);
    chat.dispose();
  });

  testWidgets('a database result longer than 4,000 characters renders its '
      'card with bounded rows and Open in Database tab, not raw JSON; a '
      'refusal stays plain text', (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    final bigJson = jsonEncode({
      'name': 'orders',
      'engine': 'postgres',
      'statement': 'SELECT id, payload FROM payments',
      'class': 'read',
      'columns': [
        {'name': 'id', 'type': 'int4'},
        {'name': 'payload', 'type': 'text'},
      ],
      'rows': [
        for (var i = 0; i < 200; i++) [i, 'val_${i}_${'x' * 40}'],
      ],
      'row_count': 4812,
      'truncated': true,
      'ms': 1900,
    });
    expect(bigJson.length, greaterThan(4000));
    wire.ev({
      'type': 'assistant',
      'message': {
        'content': [
          {
            'type': 'tool_use',
            'id': 'q-big',
            'name': 'mcp__jeansh-db__query',
            'input': {'query': 'SELECT id, payload FROM payments'},
          },
          {
            'type': 'tool_use',
            'id': 'q-refuse',
            'name': 'mcp__jeansh-db__query',
            'input': {'query': 'DROP TABLE orders'},
          },
        ],
      },
    });
    wire.ev({
      'type': 'user',
      'message': {
        'content': [
          {'type': 'tool_result', 'tool_use_id': 'q-big', 'content': bigJson},
          {
            'type': 'tool_result',
            'tool_use_id': 'q-refuse',
            'content': 'Wren refused: orders is read-only',
          },
        ],
      },
    });
    await tester.pumpAndSettle();
    expect(find.byType(DbResultPanel), findsOneWidget);
    expect(find.text('4,812 rows · 1.9 s'), findsOneWidget);
    expect(
      find.text(
        'First 50 of 4,812 rows · Claude got the first 200, long values cut',
      ),
      findsOneWidget,
    );
    expect(find.text('Open in Database tab'), findsOneWidget);
    expect(find.textContaining('val_199_'), findsNothing);
    chat.dispose();
  });

  testWidgets('an allowed database write shows its outcome once on the ask '
      'card with no second empty result panel (#1162)', (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    final databases = _Databases();
    final writeJson = jsonEncode({
      'connection': '0123456789abcdef',
      'name': 'orders',
      'engine': 'postgres',
      'env': 'dev',
      'statement': "update people set city='Rome' where id=1",
      'class': 'write',
      'columns': const [],
      'rows': const [],
      'row_count': 0,
      'affected': 1,
      'ms': 343,
    });
    final writeResult = DbAiResult.parse(writeJson)!;
    final asked =
        DbAsk(
            id: 'w1',
            ws: 'w',
            tab: 'p-main',
            session: 's',
            fp: '0123456789abcdef0123456789abcdef',
            name: 'orders',
            statement: writeResult.statement,
            write: true,
            local: null,
            blocked: '',
            impact: '',
            mask: const [],
            maxRows: 200,
          )
          ..state = DbAskState.running
          ..result = writeResult;
    databases.bridge.requests['w1'] = asked;
    await tester.pumpWidget(_view(chat, databases: databases));
    wire.ev({
      'type': 'assistant',
      'message': {
        'content': [
          {
            'type': 'tool_use',
            'id': 'q-write',
            'name': 'mcp__jeansh-db__query',
            'input': {
              'connection': '0123456789abcdef',
              'statement': writeResult.statement,
            },
          },
        ],
      },
    });
    wire.relay('db_ask', {
      'request_id': 'db-w1',
      'kind': 'write',
      'name': 'orders',
      'fp': asked.fp,
      'statement': writeResult.statement,
    });
    wire.ev({
      'type': 'user',
      'message': {
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': 'q-write',
            'content': writeJson,
          },
        ],
      },
    });
    await tester.pumpAndSettle();
    // While still running, fallback line appears under the tool row.
    expect(find.byType(DbResultPanel), findsNothing);
    expect(find.textContaining('0 rows'), findsNothing);
    expect(find.text('1 row updated · 343 ms'), findsOneWidget);

    // Once DbAsk transitions to done, the duplicate disappears and only
    // DbAskCard shows the outcome.
    asked.state = DbAskState.done;
    databases.answered();
    await tester.pumpAndSettle();
    expect(find.byType(DbAskCard), findsOneWidget);
    expect(find.byType(DbResultPanel), findsNothing);
    expect(find.textContaining('0 rows'), findsNothing);
    expect(find.text('1 row updated · 343 ms'), findsOneWidget);
    chat.dispose();
  });

  testWidgets('a failed database query shows DbFailedCard and fills without '
      'running; a refusal shows no failed card (#1163)', (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    final databases = _Databases();
    final db = DbConnection(
      id: 'orders',
      kind: DbKind.postgres,
      hostId: 'box',
      port: 5432,
      name: 'orders',
      address: '127.0.0.1',
      database: 'shop',
      safety: DbSafety.defaultsFor(DbEnvironment.development),
    );
    databases.bridge._locals.add(
      DbLocal(db: db, name: 'orders', fp: '0123456789abcdef0123456789abcdef'),
    );
    final opened = <(String, bool)>[];
    await tester.pumpWidget(
      _view(
        chat,
        databases: databases,
        onOpenDatabase: (_, stmt, {required run}) => opened.add((stmt, run)),
      ),
    );
    wire.ev({
      'type': 'assistant',
      'message': {
        'content': [
          {
            'type': 'tool_use',
            'id': 'q-fail',
            'name': 'mcp__jeansh-db__query',
            'input': {
              'connection': '0123456789abcdef',
              'statement': 'select * from nope',
            },
          },
          {
            'type': 'tool_use',
            'id': 'q-refused',
            'name': 'mcp__jeansh-db__query',
            'input': {
              'connection': '0123456789abcdef',
              'statement': 'delete from orders',
            },
          },
        ],
      },
    });
    wire.ev({
      'type': 'user',
      'message': {
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': 'q-fail',
            'is_error': true,
            'content': 'ERROR: relation "nope" does not exist',
          },
          {
            'type': 'tool_result',
            'tool_use_id': 'q-refused',
            'is_error': true,
            'content': 'Wren refused: orders is read-only',
          },
        ],
      },
    });
    await tester.pumpAndSettle();
    expect(find.byType(DbFailedCard), findsOneWidget);
    expect(find.text('ERROR: relation "nope" does not exist'), findsOneWidget);
    expect(find.text('DEV'), findsOneWidget);
    await tester.tap(find.text('Open in Database tab'));
    await tester.pumpAndSettle();
    expect(opened, [('select * from nope', false)]);
    chat.dispose();
  });

  group('stopping a turn', () {
    testWidgets('while a turn runs an empty box has Stop, a written one Send, '
        'which queues; the note says Interrupted and the text stays', (
      tester,
    ) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      await _settle(tester);
      expect(_sendButton, findsOneWidget);
      expect(_stopButton, findsNothing);
      _turn(wire);
      await _settle(tester);
      expect(_stopButton, findsOneWidget);
      expect(_sendButton, findsNothing);
      await tester.enterText(find.byType(TextField), 'and this too');
      await _settle(tester);
      expect(_stopButton, findsNothing);
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(wire.written.single['message']['content'], 'and this too');
      await tester.tap(_stopButton);
      await _settle(tester);
      expect(_stops(wire), hasLength(1));
      expect(_stops(wire).single['request_id'], isNotEmpty);
      expect(find.text('Stopping…'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'kept for later');
      wire.relay('interrupted', {'by': 'mac'});
      await _settle(tester);
      expect(find.text('Interrupted'), findsOneWidget);
      expect(find.text('Stopping…'), findsNothing);
      expect(find.byType(AgentWorkingLine), findsNothing);
      expect(find.text('kept for later'), findsOneWidget);
      expect(_sendButton, findsOneWidget);
      await _close(tester, chat);
    });

    testWidgets('a message sent mid-turn waits at the end of the conversation as Queued, and '
        'turns into the next turn when Claude takes it up', (tester) async {
      final (chat, wire) = await _working(tester);
      Map<String, dynamic> echo(String text) {
        chat.send(text);
        final line = wire.written.last;
        wire.logged('user', {'by': 'mac', 'message': line});
        return line;
      }

      void life(String state, Object id) => wire.ev({
        'type': 'command_lifecycle',
        'state': state,
        'command_uuid': id,
        'uuid': 'the-events-own',
      });
      final waiting = find.byKey(const ValueKey('queued-messages'));
      final id = echo('and this too')['uuid'] as String;
      expect(
        id,
        matches(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-'
          r'[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      );
      life('queued', id);
      await _settle(tester);
      final words = find.textContaining('and this too', findRichText: true);
      expect(find.descendant(of: waiting, matching: words), findsWidgets);
      expect(
        chat.entries.whereType<ChatSaid>().map((e) => e.text),
        isNot(contains('and this too')),
      );
      expect(find.text('Queued ·'), findsOneWidget);
      expect(_sendNow, findsOneWidget);

      wire.relay('interrupted', {'by': 'mac'});
      life('cancelled', 'the-stopped-turns');
      life('started', id);
      await _settle(tester);
      expect(waiting, findsNothing);
      expect(find.text('Queued ·'), findsNothing);
      expect(_sendNow, findsNothing);
      final last = chat.entries.last as ChatSaid;
      expect(last.text, 'and this too');
      expect(chat.idOf(last), 'u:$id');
      expect(
        tester.getTopLeft(words.last).dy,
        greaterThan(tester.getTopLeft(find.text('Interrupted')).dy),
      );

      // One Claude never got to: it is said so, in the conversation.
      wire.ev({'type': 'system', 'subtype': 'init'});
      life('queued', echo('lost words')['uuid'] as String);
      wire.relay('exited', {'code': 1});
      await _settle(tester);
      expect(waiting, findsNothing);
      final lost = chat.entries.whereType<ChatSaid>().last;
      expect(lost.text, 'lost words');
      expect(lost.delivery, Delivery.failed);
      await _close(tester, chat);
    });

    testWidgets('a wide pane keeps the conversation and the pinned message in '
        'the composer\'s column, a narrow one uses the whole pane', (
      tester,
    ) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      _turn(wire);
      for (var i = 0; i < 60; i++) {
        wire.ev({
          'type': 'assistant',
          'message': {
            'content': [
              {'type': 'text', 'text': 'line number $i'},
            ],
          },
        });
      }
      await _settle(tester);
      await _settle(tester);
      final list = find.byKey(const ValueKey('conversation'));
      final status = find.byKey(const ValueKey('agent-status'));
      final pin = find.byType(PromptPinBar);
      // The scroll view is the pane's, its rows the column's.
      expect(tester.getSize(list).width, 1200);
      expect(tester.getTopLeft(status).dx, (1200 - agentColumnWidth) / 2 + 24);
      expect(tester.getSize(status).width, agentColumnWidth - 48);
      expect(find.byKey(const ValueKey('prompt-pin')), findsOneWidget);
      expect(tester.getSize(pin).width, agentColumnWidth);
      expect(tester.getCenter(pin).dx, moreOrLessEquals(600, epsilon: 1));

      await tester.pumpWidget(_view(chat, width: 420));
      await _settle(tester);
      expect(tester.getTopLeft(status).dx, 24);
      expect(tester.getSize(status).width, 420 - 48);
      await _close(tester, chat);
    });

    group('the working line', () {
      final glyph = find.byKey(const ValueKey('working-glyph'));
      String shown(WidgetTester tester) => tester.widget<Text>(glyph).data!;
      late DateTime now;
      setUp(() {
        now = DateTime(2026, 12, 24, 10);
        messageNow = () => now;
      });
      tearDown(() => messageNow = DateTime.now);

      /// The swap is over and the one that left is gone.
      Future<void> slid(WidgetTester tester) async {
        await _settle(tester);
        await _settle(tester);
      }

      Future<void> later(WidgetTester tester, int seconds) async {
        now = now.add(Duration(seconds: seconds));
        await tester.pump(const Duration(seconds: 1));
        await slid(tester);
      }

      Map<String, dynamic> says(String id, int sent, int received) => {
        'type': 'assistant',
        'message': {
          'id': id,
          'content': [
            {'type': 'text', 'text': 'on it'},
          ],
          'usage': {
            'input_tokens': sent,
            'cache_creation_input_tokens': 100,
            'cache_read_input_tokens': 90000,
            'output_tokens': received,
          },
        },
      };

      testWidgets('is a spinner and the time, which takes turns with the '
          'tokens the turn used', (tester) async {
        final (chat, wire) = await _working(tester);
        final first = shown(tester);
        expect(workingGlyphs, contains(first));
        await tester.pump(const Duration(milliseconds: 120));
        expect(shown(tester), isNot(first));
        expect(find.text('0s'), findsOneWidget);
        // Nothing counted yet: the time stays.
        await later(tester, 3);
        expect(find.text('3s'), findsOneWidget);
        expect(find.textContaining('↑'), findsNothing);

        // A message's blocks repeat its usage; another message adds to it.
        // What the cache gave back is not counted.
        wire.ev(says('m1', 1000, 40));
        wire.ev(says('m1', 1000, 3000));
        wire.ev(says('m2', 0, 400));
        await slid(tester);
        expect(find.text('↑1.2k ↓3.4k'), findsOneWidget);
        expect(find.text('3s'), findsNothing);
        expect(find.bySemanticsLabel('Working, ↑1.2k ↓3.4k'), findsOneWidget);
        await later(tester, 3);
        expect(find.text('6s'), findsOneWidget);
        expect(find.textContaining('↑'), findsNothing);

        // The next turn counts from nothing.
        wire.ev({'type': 'result', 'subtype': 'success'});
        await _settle(tester);
        expect(find.byType(AgentWorkingLine), findsNothing);
        expect(chat.turnStarted, isNull);
        expect(chat.turnTokensOut, 0);
        _turn(wire);
        await _settle(tester);
        expect(find.text('0s'), findsOneWidget);
        await _close(tester, chat);
      });

      testWidgets('stays one whole line while the one takes the place of the '
          'other, at any width and the largest text size', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = UiTextSize.max;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final (chat, wire) = await _working(tester);
        wire.ev(says('m1', 147000, 134));
        await slid(tester);
        final line = find.byType(AgentWorkingLine);
        final words = find.descendant(
          of: line,
          matching: find.byWidgetPredicate(
            (w) => w is Text && w.key != const ValueKey('working-glyph'),
          ),
        );
        for (final width in [600.0, 900.0, 1200.0]) {
          await tester.pumpWidget(_view(chat, width: width));
          await slid(tester);
          now = now.add(workingSlot);
          await tester.pump(const Duration(seconds: 1));
          var most = 0;
          for (var frame = 0; frame < 15; frame++) {
            await tester.pump(const Duration(milliseconds: 30));
            final row = tester.getRect(line);
            final there = words.evaluate().toList();
            most = math.max(most, there.length);
            var seen = 0;
            for (final element in there) {
              final one = find.byElementPredicate((e) => e == element);
              final opacity = tester
                  .widgetList<FadeTransition>(
                    find.ancestor(
                      of: one,
                      matching: find.byType(FadeTransition),
                    ),
                  )
                  .fold(1.0, (value, fade) => value * fade.opacity.value);
              if (opacity == 0) continue;
              seen++;
              final rect = tester.getRect(one);
              expect(rect.top, greaterThanOrEqualTo(row.top), reason: '$width');
              expect(
                rect.bottom,
                lessThanOrEqualTo(row.bottom),
                reason: '$width',
              );
            }
            expect(seen, lessThanOrEqualTo(1), reason: '$width, $frame');
          }
          // The swap was watched, not only its ends.
          expect(most, 2, reason: '$width');
        }
        await _close(tester, chat);
      });

      testWidgets('with animations off the glyph is still and nothing fades', (
        tester,
      ) async {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        final (chat, wire) = await _working(tester);
        wire.ev(says('m1', 0, 20));
        await _settle(tester);
        final first = shown(tester);
        await tester.pump(const Duration(milliseconds: 500));
        expect(shown(tester), first);
        now = now.add(const Duration(seconds: 3));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(find.textContaining('↑'), findsOneWidget);
        expect(find.text('0s'), findsNothing);
        await _close(tester, chat);
      });

      testWidgets('a turn joined in the middle counts from when the log says '
          'it began, never below nothing', (tester) async {
        _big(tester);
        final (chat, wire) = await _chat();
        await tester.pumpWidget(_view(chat));
        const sent = {
          'relay': 'user',
          'message': {
            'type': 'user',
            'message': {'role': 'user', 'content': 'go'},
          },
        };
        wire.relay('attached');
        wire.evAt(now.subtract(const Duration(seconds: 125)), sent);
        wire.relay('live');
        await _settle(tester);
        expect(find.text('2m 5s'), findsOneWidget);
        // A host whose clock is ahead of this device's.
        wire.ev({'type': 'result', 'subtype': 'success'});
        wire.relay('attached');
        wire.evAt(now.add(const Duration(minutes: 5)), sent);
        wire.relay('live');
        await _settle(tester);
        expect(find.text('0s'), findsOneWidget);
        await _close(tester, chat);
      });
    });

    testWidgets('what the agent is doing is the last row of the conversation, '
        'under what waits, and scrolls with it', (tester) async {
      final (chat, wire) = await _working(tester);
      final list = find.byKey(const ValueKey('conversation'));
      final status = find.byKey(const ValueKey('agent-status'));
      final queued = find.byKey(const ValueKey('queued-messages'));
      chat.send('and this too');
      final line = wire.written.last;
      wire.logged('user', {'by': 'mac', 'message': line});
      wire.ev({
        'type': 'command_lifecycle',
        'state': 'queued',
        'command_uuid': line['uuid'],
      });
      await _settle(tester);
      for (final row in [status, queued]) {
        expect(find.descendant(of: list, matching: row), findsOneWidget);
      }
      expect(
        tester.getTopLeft(status).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(queued).dy),
      );

      // A long answer: the reader at the end still sees it, one who scrolled
      // up has it below, out of the way.
      for (var i = 0; i < 60; i++) {
        wire.ev({
          'type': 'assistant',
          'message': {
            'content': [
              {'type': 'text', 'text': 'line number $i'},
            ],
          },
        });
      }
      await _settle(tester);
      expect(
        tester.getBottomLeft(status).dy,
        lessThanOrEqualTo(tester.getBottomLeft(list).dy),
      );
      await tester.drag(list, const Offset(0, 600));
      await _settle(tester);
      expect(status.hitTestable(), findsNothing);
      await _close(tester, chat);
    });

    testWidgets('Send now on the second queued message interrupts once, '
        'naming it, and both stay in their order until taken up', (
      tester,
    ) async {
      final (chat, wire) = await _working(tester);
      final first = _queue(chat, wire, 'first words');
      final second = _queue(chat, wire, 'second words');
      await _settle(tester);
      expect(_sendNow, findsNWidgets(2));
      expect(find.text('Queued ·'), findsNWidgets(2));
      // A phone has no shortcut to tell.
      expect(find.byTooltip('⌃X ⌃S'), findsNothing);
      final before = wire.written.length;
      await tester.tap(_sendNow.last);
      await _settle(tester);
      expect(wire.written.length, before + 1, reason: 'nothing is re-sent');
      expect(_stops(wire).single['request'], _sendNowOf(second));
      expect(chat.queued.map((e) => (e as ChatSaid).text), [
        'first words',
        'second words',
      ]);

      wire.relay('interrupted', {'by': 'mac'});
      for (final id in [first, second]) {
        wire.ev({
          'type': 'command_lifecycle',
          'state': 'started',
          'command_uuid': id,
        });
      }
      await _settle(tester);
      expect(find.text('Interrupted'), findsOneWidget);
      expect(_sendNow, findsNothing);
      expect(chat.entries.whereType<ChatSaid>().map((e) => e.text), [
        'go',
        'first words',
        'second words',
      ]);
      await _close(tester, chat);
    });

    testWidgets(
      'Ctrl+X Ctrl+S in the composer sends the last queued message now, and '
      'Ctrl+X still cuts',
      variant: const TargetPlatformVariant({
        TargetPlatform.macOS,
        TargetPlatform.linux,
      }),
      (tester) async {
        final (chat, wire) = await _working(tester);
        const x = LogicalKeyboardKey.keyX, s = LogicalKeyboardKey.keyS;
        await tester.tap(find.byType(TextField));
        await _settle(tester);
        await _ctrl(tester, [x, s]);
        expect(_stops(wire), isEmpty, reason: 'nothing is queued');

        _queue(chat, wire, 'first words');
        final last = _queue(chat, wire, 'second words');
        await _settle(tester);
        expect(find.byTooltip('⌃X ⌃S'), findsNWidgets(2));
        await _ctrl(tester, [s]);
        await _ctrl(tester, [x]);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await _ctrl(tester, [s]);
        await _ctrl(tester, [x]);
        await tester.pump(const Duration(seconds: 3));
        await _ctrl(tester, [s]);
        expect(_stops(wire), isEmpty, reason: 'not the two in a row');

        await _ctrl(tester, [x, s]);
        expect(_stops(wire).single['request'], _sendNowOf(last));
        await _close(tester, chat);
      },
    );

    testWidgets('Ctrl+X with words selected cuts them', (tester) async {
      final (chat, wire) = await _working(tester);
      _queue(chat, wire, 'waiting');
      await tester.enterText(find.byType(TextField), 'cut me');
      final text = tester.widget<TextField>(find.byType(TextField)).controller!;
      text.selection = const TextSelection(baseOffset: 0, extentOffset: 6);
      await _settle(tester);
      await _ctrl(tester, [LogicalKeyboardKey.keyX]);
      expect(text.text, isEmpty);
      await _close(tester, chat);
    });

    testWidgets('Send now that cannot go is said, and the message stays '
        'queued', (tester) async {
      final (chat, wire) = await _working(tester);
      _queue(chat, wire, 'kept words');
      await _settle(tester);
      // The relay's word on a Claude that would not.
      wire.relay('interrupt_failed', {'reason': 'Claude would not stop: no'});
      await _settle(tester);
      expect(find.text('Claude would not stop: no'), findsOneWidget);
      expect(_sendNow, findsOneWidget);

      await wire.out.close();
      await _settle(tester);
      final before = wire.written.length;
      await tester.tap(_sendNow);
      await _settle(tester);
      expect(wire.written.length, before);
      expect(find.textContaining('Not sent now: not attached'), findsOneWidget);
      expect(_sendNow, findsOneWidget);
      await _close(tester, chat);
    });

    for (final (what, attached, capabilities, asks) in [
      (
        'the relay and Claude know Send now',
        {'send_now': true},
        ['interrupt_send_now_v1'],
        false,
      ),
      (
        'the relay is from before it',
        <String, dynamic>{},
        ['interrupt_send_now_v1'],
        true,
      ),
      ('Claude is from before it', {'send_now': true}, <String>[], true),
    ]) {
      testWidgets('with a background sub-agent, where $what, Send now '
          '${asks ? 'asks as Stop does' : 'goes at once'}', (tester) async {
        final (chat, wire) = await _working(tester, attached: attached);
        wire.ev({
          'type': 'system',
          'subtype': 'init',
          'capabilities': capabilities,
        });
        wire.ev(_task('t1', 'local_agent', 'Review the diff'));
        final id = _queue(chat, wire, 'hurry');
        await _settle(tester);
        await tester.tap(_sendNow);
        await _settle(tester);
        if (asks) {
          expect(_stops(wire), isEmpty);
          await tester.tap(find.text('Cancel'));
          await _settle(tester);
          expect(_stops(wire), isEmpty);
          await tester.tap(_sendNow);
          await _settle(tester);
          await tester.tap(find.text('Stop anyway'));
          await _settle(tester);
        }
        expect(find.textContaining('Stopping also ends'), findsNothing);
        expect(_stops(wire).single['request'], _sendNowOf(id));
        await _close(tester, chat);
      });
    }

    testWidgets('a message that starts a turn is never shown as Queued', (
      tester,
    ) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      chat.send('first words');
      final line = wire.written.last;
      wire.logged('user', {'by': 'mac', 'message': line});
      wire.ev({
        'type': 'command_lifecycle',
        'state': 'queued',
        'command_uuid': line['uuid'],
      });
      await _settle(tester);
      expect(find.byKey(const ValueKey('queued-messages')), findsNothing);
      expect((chat.entries.last as ChatSaid).text, 'first words');
      await _close(tester, chat);
    });

    testWidgets('Esc stops from an empty box and from outside it, never from a '
        'box with something written, nor with no turn', (tester) async {
      final (chat, wire) = await _working(tester);
      Future<void> esc() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settle(tester);
      }

      await tester.tap(find.byType(TextField));
      await _settle(tester);
      await esc();
      expect(_stops(wire), hasLength(1));
      await tester.enterText(find.byType(TextField), 'half a thought');
      await _settle(tester);
      await esc();
      expect(_stops(wire), hasLength(1), reason: 'the box has text');
      FocusManager.instance.primaryFocus?.unfocus();
      await _settle(tester);
      await esc();
      expect(_stops(wire), hasLength(2), reason: 'the cursor is not in it');
      expect(find.text('half a thought'), findsOneWidget);
      wire.relay('interrupted', {'by': 'mac'});
      await _settle(tester);
      await esc();
      expect(_stops(wire), hasLength(2), reason: 'no turn');
      await _close(tester, chat);
    });

    testWidgets('Esc in another field being typed into leaves the turn alone', (
      tester,
    ) async {
      final (chat, wire) = await _working(
        tester,
        terminal: (_, _) => const TextField(key: ValueKey('other-field')),
      );
      await tester.tap(find.byKey(const ValueKey('other-field')));
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(_stops(wire), isEmpty);
      await _close(tester, chat);
    });

    testWidgets('with a background sub-agent Stop, and Esc, ask first: Cancel '
        'stops nothing, Stop anyway stops', (tester) async {
      final (chat, wire) = await _working(tester);
      wire.ev(_task('t1', 'local_bash', 'the dev server'));
      wire.ev(_task('t2', 'local_agent', 'Review the diff'));
      wire.ev(_task('t3', 'local_agent', 'part of the turn', bg: false));
      // What the helper is doing now is not what it is called.
      wire.ev({
        'type': 'system',
        'subtype': 'task_progress',
        'task_id': 't2',
        'description': 'Running the tests',
      });
      await _settle(tester);
      const question =
          'Stopping also ends 1 background helper: Review the diff. '
          'Background shells, jobs, schedules and wakeups keep running.';
      await tester.tap(_stopButton);
      await _settle(tester);
      expect(find.text(question), findsOneWidget);
      expect(_stops(wire), isEmpty);
      await tester.tap(find.text('Cancel'));
      await _settle(tester);
      expect(find.text(question), findsNothing);
      expect(_stops(wire), isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(find.text(question), findsOneWidget);
      await tester.tap(find.text('Stop anyway'));
      await _settle(tester);
      expect(_stops(wire), hasLength(1));
      await _close(tester, chat);
    });

    testWidgets('with only a background shell, Stop stops at once', (
      tester,
    ) async {
      final (chat, wire) = await _working(tester);
      wire.ev(_task('t1', 'local_bash', 'the dev server'));
      await _settle(tester);
      await tester.tap(_stopButton);
      await _settle(tester);
      expect(find.text('Stop the agent?'), findsNothing);
      expect(_stops(wire), hasLength(1));
      await _close(tester, chat);
    });

    testWidgets('a helper from before Stop: the reload is offered, and its '
        'refusal is not put in the conversation', (tester) async {
      var offered = 0;
      final (chat, wire) = await _working(
        tester,
        onUpdateNeeded: () => offered++,
      );
      await tester.tap(_stopButton);
      await _settle(tester);
      wire.relay('rejected', {
        'request_id': _stops(wire).single['request_id'],
        'reason': 'this control request is not forwarded',
      });
      await _settle(tester);
      expect(offered, 1);
      expect(find.text('this control request is not forwarded'), findsNothing);
      expect(find.text('Stopping…'), findsNothing);
      // Any other refusal is still said.
      wire.relay('rejected', {'request_id': 'x', 'reason': 'unknown model'});
      await _settle(tester);
      expect(find.text('unknown model'), findsOneWidget);
      expect(offered, 1);
      await _close(tester, chat);
    });

    testWidgets('a Stop that did not work is said and the turn goes on; one '
        'with nothing to stop gives Send back', (tester) async {
      final (chat, wire) = await _working(tester);
      await tester.tap(_stopButton);
      await _settle(tester);
      wire.relay('interrupt_failed', {
        'reason': 'Claude did not stop within 5s; it is still running.',
      });
      await _settle(tester);
      expect(
        find.text('Claude did not stop within 5s; it is still running.'),
        findsOneWidget,
      );
      expect(_stopButton, findsOneWidget);
      await tester.tap(_stopButton);
      await _settle(tester);
      wire.relay('interrupt_idle');
      await _settle(tester);
      expect(_sendButton, findsOneWidget);
      await _close(tester, chat);
    });
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));
  // Tests name their pictures alike, and a decoded one is drawn without a
  // read.
  tearDown(() => PaintingBinding.instance.imageCache.clear());

  testWidgets('an agent that starts after its tab is open still follows the '
      'end', (tester) async {
    _big(tester);
    final session = SessionManager().create(_host);
    const tab = AgentTab(id: 'p-main', name: 'main');
    const project = AgentProject(
      id: 'p',
      name: 'svc',
      path: '/srv/svc',
      tabs: [tab],
    );
    Widget view(AgentChat? chat) => MaterialApp(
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
    await tester.pumpWidget(view(null));
    final (chat, wire) = await _chat();
    await tester.pumpWidget(view(chat));
    for (var i = 0; i < 400; i++) {
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': 'msg $i\n\nline\n\nline'},
          ],
        },
      });
    }
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final pos = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(AnchoredScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    expect(pos.maxScrollExtent - pos.pixels, lessThan(bottomSlack));
    chat.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'inline code in an agent answer is selected from inside it and copied '
    'with the chord',
    (tester) async {
      _big(tester);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': 'Run `git status` first, then push.'},
          ],
        },
      });
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      final paragraph = tester.renderObject<RenderParagraph>(
        find
            .byWidgetPredicate(
              (w) => w is RichText && w.text.toPlainText().contains('git'),
            )
            .first,
      );
      final at = paragraph.text.toPlainText().indexOf('git status');
      final box = paragraph
          .getBoxesForSelection(
            TextSelection(baseOffset: at, extentOffset: at + 10),
          )
          .first
          .toRect();
      final from = paragraph.localToGlobal(Offset(box.left + 1, box.center.dy));
      final to = paragraph.localToGlobal(Offset(box.right - 1, box.center.dy));
      final gesture = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 1; i <= 5; i++) {
        await gesture.moveTo(Offset.lerp(from, to, i / 5)!);
        await tester.pump(const Duration(milliseconds: 20));
      }
      await gesture.up();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      expect(copied, 'git status');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('an answer with a heading, a table and code is drawn as them; '
      'the markers are gone', (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.ev({
      'type': 'assistant',
      'message': {
        'content': [
          {
            'type': 'text',
            'text':
                '# Export plan\n\n| File | Change |\n|---|---|\n'
                '| export.rs | +42 |\n\n```rust\nfn go() {}\n```\n',
          },
        ],
      },
    });
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(MarkdownBody), findsOneWidget);
    expect(find.text('Export plan'), findsOneWidget);
    expect(find.text('# Export plan'), findsNothing);
    expect(find.text('export.rs'), findsOneWidget);
    expect(find.byType(Table), findsOneWidget);
    expect(find.textContaining('fn go() {}'), findsOneWidget);
    expect(find.textContaining('```'), findsNothing);
    chat.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Allow writes one line, the card then says Allowed and offers '
      'nothing more', (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.ev(_ask('r1'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Needs you'), findsOneWidget);
    expect(
      find.textContaining('git push origin feature/export'),
      findsOneWidget,
    );
    // No button that grants it for good without opening the arrow's menu.
    expect(
      find.bySemanticsLabel(RegExp('always', caseSensitive: false)),
      findsNothing,
    );
    await tester.pump(AskGate.settles);
    await tester.tap(find.bySemanticsLabel('Allow'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(wire.written, hasLength(1));
    expect(find.text('Allowed once'), findsOneWidget);
    expect(find.bySemanticsLabel('Allow'), findsNothing);
    expect(find.bySemanticsLabel('Deny'), findsNothing);
    expect(wire.written, hasLength(1));
    chat.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('answered on another device: the card closes, shows where, and '
      'its buttons are gone; we write nothing', (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.ev(_ask('r2'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.bySemanticsLabel('Deny'), findsOneWidget);
    wire.ev({'relay': 'answered', 'request_id': 'r2', 'by': 'tablet'});
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Answered on tablet'), findsOneWidget);
    expect(find.bySemanticsLabel('Allow'), findsNothing);
    expect(find.bySemanticsLabel('Deny'), findsNothing);
    expect(wire.written, isEmpty);
    chat.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('two devices see the same ask; the first answer wins and the '
      'card closes on both', (tester) async {
    _big(tester);
    final (a, wireA) = await _chat();
    final (b, wireB) = await _chat();
    // The host's relay, in miniature: one answer per request.
    final answered = <String>{};
    void host(_Wire from, _Wire other, String label) {
      for (final line in from.written) {
        final id = (line['response'] as Map)['request_id'] as String;
        if (answered.add(id)) {
          final ev = {'relay': 'answered', 'request_id': id, 'by': label};
          wireA.ev(ev);
          wireB.ev(ev);
        } else {
          from.relay('dropped_answer', {'request_id': id});
        }
      }
      from.written.clear();
    }

    await tester.pumpWidget(_view(a));
    final ask = _ask('r3');
    wireA.ev(ask);
    wireB.ev(ask);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    final cardA = a.entries.single as ChatPermissionRequest;
    final cardB = b.entries.single as ChatPermissionRequest;
    expect(cardA.pending && cardB.pending, isTrue);

    // Device B answers first.
    expect(b.deny(cardB), isTrue);
    host(wireB, wireA, 'tablet');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    expect(cardA.state, PermissionState.answeredElsewhere);
    expect(cardA.answeredBy, 'tablet');
    expect(cardB.state, PermissionState.denied);
    expect(find.text('Answered on tablet'), findsOneWidget);
    // A is too late: its button is gone, and a forced answer writes nothing.
    expect(a.allow(cardA), isFalse);
    expect(wireA.written, isEmpty);
    a.dispose();
    b.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'typing a message and Send writes it; a message needs an attach',
    (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.enterText(find.byType(EditableText), 'run the tests');
      await tester.tap(find.bySemanticsLabel('Send'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(wire.written, hasLength(1));
      expect(wire.written.single['message']['content'], 'run the tests');
      // Nothing shows until the host echoes it.
      expect(find.text('run the tests'), findsNothing);
      wire.ev({'relay': 'user', 'by': 'mac', 'message': wire.written.single});
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('run the tests'), findsWidgets);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    },
  );

  group('scrolling to a message found by search', () {
    Map<String, dynamic> msg(int i) => {
      'type': 'assistant',
      'uuid': 'm$i',
      'message': {
        'content': [
          {'type': 'text', 'text': 'message number $i\n\nwith a second line'},
        ],
      },
    };

    testWidgets('a message far down a long conversation is scrolled to and '
        'flashed', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      for (var i = 0; i < 300; i++) {
        wire.ev(msg(i));
      }
      await tester.pump(const Duration(milliseconds: 50));
      var revealed = 0;
      await tester.pumpWidget(
        _view(chat, reveal: 'm40', onRevealed: () => revealed++),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(revealed, 1);
      expect(find.text('message number 40'), findsOneWidget);
      final box = tester.getRect(find.text('message number 40'));
      expect(box.top, greaterThan(0));
      expect(box.bottom, lessThan(900));
      // Flashed, then back to plain.
      final flash = find.ancestor(
        of: find.text('message number 40'),
        matching: find.byWidgetPredicate(
          (w) => w is Container && (w.color?.a ?? 0) > 0,
        ),
      );
      expect(flash, findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(flash, findsNothing);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a message the relay no longer has is read from the transcript '
        'and scrolled to, a card still waiting kept', (tester) async {
      _big(tester);
      final wire = _Wire();
      final chat = AgentChat(
        open: (_) async => wire.channel,
        ws: 'w',
        tab: 'p-main',
        device: 'mac',
        sessionId: 'sess',
        reconnectDelay: const Duration(days: 1),
        history: (_) async => [
          for (var i = 0; i < 60; i++)
            jsonEncode({
              'type': 'assistant',
              'uuid': 'old$i',
              'message': {
                'content': [
                  {'type': 'text', 'text': 'old message $i'},
                ],
              },
            }),
        ],
      );
      await chat.connect();
      wire.relay('attached');
      wire.relay('live');
      wire.ev(msg(1));
      wire.ev(_ask('still-open'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(chat.entryOfUuid('old7'), isNull);
      await tester.pumpWidget(_view(chat, reveal: 'old7'));
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(find.text('old message 7'), findsOneWidget);
      final cards = chat.entries.whereType<ChatPermissionRequest>().toList();
      expect(cards.single.pending, isTrue);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a message that is nowhere is not an error: nothing moves', (
      tester,
    ) async {
      _big(tester);
      final (chat, wire) = await _chat();
      wire.ev(msg(1));
      await tester.pump(const Duration(milliseconds: 50));
      var revealed = 0;
      await tester.pumpWidget(
        _view(chat, reveal: 'nope', onRevealed: () => revealed++),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(revealed, 1);
      expect(find.text('message number 1'), findsOneWidget);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('an agent opened without starting it offers Start, not a '
      'conversation', (tester) async {
    _big(tester);
    var started = 0;
    final session = SessionManager().create(_host);
    const tab = AgentTab(id: 'p-main', name: 'main');
    const project = AgentProject(id: 'p', name: 'svc', path: '/srv/svc');
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: AgentTabView(
            tabContext: AgentTabContext(
              session: session,
              workspace: const Workspace(
                id: 'w',
                name: 'w',
                projects: [project],
              ),
              project: project,
              tab: tab,
              chat: null,
              dormant: true,
              onStart: () => started++,
            ),
          ),
        ),
      ),
    );
    expect(find.text('This agent is not running.'), findsOneWidget);
    expect(
      find.text('Start it to go on with the conversation.'),
      findsOneWidget,
    );
    expect(
      find.text('Opening it from a search does not start it.'),
      findsNothing,
    );
    expect(find.byType(EditableText), findsNothing);
    await tester.tap(find.bySemanticsLabel('Start main'));
    expect(started, 1);
  });

  testWidgets('the mode chip changes the mode for the agent: a live request, '
      'and Bypass asks first and sends the relay\'s restart', (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.ev({
      'type': 'system',
      'subtype': 'init',
      'model': 'claude-opus-5-5',
      'permissionMode': 'acceptEdits',
    });
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    Future<void> choose(String id) async {
      await tester.tap(find.byKey(const ValueKey('mode-chip')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(ValueKey('choice-$id')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    await choose('plan');
    expect(wire.written.single['request'], {
      'subtype': 'set_permission_mode',
      'mode': 'plan',
    });
    // Said by Claude's status event, for every device.
    wire.ev({'type': 'system', 'subtype': 'status', 'permissionMode': 'plan'});
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Plan'), findsOneWidget);

    // Bypass: Cancel sends nothing, Turn on sends the relay's restart.
    await choose('bypass');
    expect(find.text('Turn on Bypass?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(wire.written, hasLength(1));
    await choose('bypass');
    await tester.tap(find.text('Turn on Bypass'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(wire.written.last, {
      'type': 'jeansh_restart',
      'permission_mode': 'bypassPermissions',
    });
    // The link lost while it asks: said, not dropped.
    final sent = wire.written.length;
    await choose('bypass');
    unawaited(wire.out.close());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('Turn on Bypass'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Not changed: not attached'), findsOneWidget);
    expect(wire.written, hasLength(sent));
    chat.dispose();
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the info chip picks the model and the effort for the agent', (
    tester,
  ) async {
    _big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.ev({
      'type': 'system',
      'subtype': 'init',
      'model': 'claude-opus-5-5',
      'permissionMode': 'default',
    });
    await tester.pump(const Duration(milliseconds: 100));
    Future<void> tap(String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    // With no pick, the chip says the level Claude reports it applies.
    expect(find.text('med'), findsNothing);
    wire.relay('claude_applied', {'effort': 'medium'});
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('med'), findsOneWidget);

    // The model from its chip, the effort from the card's row.
    Future<void> pick(String id, {bool effort = false}) async {
      if (effort) {
        await tap('info-chip');
        await tap('detail-Effort');
        await tap('menu-effort');
      } else {
        await tap('model-chip');
      }
      final key = find.byKey(ValueKey('${effort ? 'effort' : 'choice'}-$id'));
      await tester.ensureVisible(key);
      await tester.tap(key);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    await pick('haiku');
    await pick('high', effort: true);
    expect(wire.written.map((l) => (l['request'] as Map)['subtype']), [
      'set_model',
      'apply_flag_settings',
    ]);
    wire.relay('settings_changed', {'model': 'haiku', 'effort': 'high'});
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('high'), findsOneWidget);
    // Default takes the pick back.
    await pick('default', effort: true);
    expect((wire.written.last['request'] as Map)['settings'], {
      'effortLevel': null,
    });
    wire.relay('settings_changed', {'effort': ''});
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('high'), findsNothing);
    expect(chat.effort, isNull);
    // Default is a model too: the account's own again.
    await pick('default');
    expect(wire.written.last['request'], {
      'subtype': 'set_model',
      'model': 'default',
    });
    chat.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a pick made on a sleeping agent moves the chips and the tick, '
      'and goes back where Claude refuses it', (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat, model: 'opus'));
    Future<void> settle() => tester.pump(const Duration(milliseconds: 100));
    Finder onChip(String text) => find.descendant(
      of: find.byKey(const ValueKey('model-chip')),
      matching: find.text(text),
    );
    Future<List<String>> ticked() async {
      await tester.tap(find.byKey(const ValueKey('model-chip')));
      await tester.pumpAndSettle();
      final rows = [
        for (final r in tester.widgetList<TuiMenuRow>(find.byType(TuiMenuRow)))
          if (r.checked == true) r.label,
      ];
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      return rows;
    }

    wire.ev({
      'type': 'system',
      'subtype': 'init',
      'model': 'claude-opus-5-6',
      'permissionMode': 'default',
    });
    wire.relay('claude_applied', {'effort': 'medium'});
    wire.relay('sleeping');
    await settle();
    expect(onChip('Opus 5.6'), findsOneWidget);
    expect(find.text('med'), findsOneWidget);

    // What the relay says when it keeps a pick.
    wire.relay('settings_changed', {'model': 'haiku'});
    wire.relay('settings_changed', {'effort': 'high'});
    wire.relay('claude_applied', {'effort': 'high'});
    await settle();
    expect(onChip('Haiku'), findsOneWidget);
    expect(find.text('high'), findsOneWidget);
    expect((await ticked()).single, 'Haiku');

    // The wake: the model is refused and goes back to what Claude applies.
    wire.relay('waking');
    wire.relay('started', {'pid': 2});
    wire.relay('rejected', {'reason': 'The model was not changed: no'});
    wire.relay('settings_changed', {'model': 'opus'});
    wire.relay('claude_applied', {'effort': 'high'});
    await settle();
    expect(find.textContaining('The model was not changed'), findsOneWidget);
    expect(onChip('Haiku'), findsNothing);
    expect((await ticked()).single, startsWith('Opus'));
    expect(find.text('high'), findsOneWidget);

    // A later start (a wake, a reload, a stop) keeps a pick: launched on
    // opus, the chip and the tick go on saying what was picked.
    wire.relay('settings_changed', {'model': 'haiku'});
    wire.relay('started', {'pid': 3});
    wire.relay('claude_applied', {'effort': 'high'});
    await settle();
    expect(onChip('Haiku'), findsOneWidget);
    expect((await ticked()).single, 'Haiku');
    expect(find.text('high'), findsOneWidget);
    chat.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'agent stays waking with Stop available while started waits for picks',
    (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      Future<void> settle() => tester.pump(const Duration(milliseconds: 100));

      wire.relay('sleeping');
      await settle();
      wire.relay('waking');
      wire.relay('user', {
        'message': {
          'type': 'user',
          'message': {'role': 'user', 'content': 'hi'},
        },
      });
      wire.relay('started', {'pid': 2, 'waking': true});
      await settle();

      expect(find.text('Waking up…'), findsOneWidget);
      final stopButton = find.byKey(const ValueKey('composer-stop'));
      expect(stopButton, findsOneWidget);

      await tester.tap(stopButton);
      await tester.pump();
      final sent = wire.written.where(
        (m) =>
            m['type'] == 'control_request' &&
            (m['request'] as Map?)?['subtype'] == 'interrupt',
      );
      expect(sent, hasLength(1));

      wire.relay('interrupted', {'by': 'A'});
      wire.relay('running');
      await settle();

      expect(find.text('Waking up…'), findsNothing);
      expect(find.byKey(const ValueKey('composer-stop')), findsNothing);
      expect(find.text('Interrupted'), findsOneWidget);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a model picked is named by its pick until a turn runs on it', (
    tester,
  ) async {
    _big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    void turn(String model, int window) {
      wire.ev({
        'type': 'system',
        'subtype': 'init',
        'model': model,
        'permissionMode': 'default',
      });
      wire.ev({
        'type': 'assistant',
        'message': {
          'id': model,
          'model': model,
          'content': [
            {'type': 'text', 'text': 'ok'},
          ],
          'usage': {'input_tokens': 1000, 'output_tokens': 10},
        },
      });
      wire.ev({
        'type': 'result',
        'modelUsage': {
          model: {'contextWindow': window},
        },
      });
    }

    Future<void> menu() async {
      await tester.tap(find.byKey(const ValueKey('model-chip')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Finder inRow(String alias, String text) => find.descendant(
      of: find.byKey(ValueKey('choice-$alias')),
      matching: find.text(text),
    );
    Finder onChip(String text) => find.descendant(
      of: find.byKey(const ValueKey('model-chip')),
      matching: find.text(text),
    );
    Future<void> away() async {
      await tester.tapAt(const Offset(2, 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    turn('claude-opus-5-5', 1000000);
    await tester.pump(const Duration(milliseconds: 100));
    expect(onChip('Opus 5.5'), findsOneWidget);
    await menu();
    expect(inRow('opus', 'Opus 5.5'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('choice-sonnet')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    wire.relay('settings_changed', {'model': 'sonnet'});
    await tester.pump(const Duration(milliseconds: 100));

    expect(onChip('Sonnet'), findsOneWidget);
    await menu();
    expect(inRow('sonnet', 'Sonnet'), findsOneWidget);
    expect(inRow('opus', 'Opus'), findsOneWidget);
    expect(find.text('Opus 5.5'), findsNothing);
    await away();

    turn('claude-sonnet-5-6', 1000000);
    await tester.pump(const Duration(milliseconds: 100));
    expect(onChip('Sonnet 5.6'), findsOneWidget);
    await menu();
    expect(inRow('sonnet', 'Sonnet 5.6'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('choice-default')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    wire.relay('settings_changed', {'model': 'default'});
    await tester.pump(const Duration(milliseconds: 100));

    // Default names no model until a turn does.
    expect(onChip('Default'), findsOneWidget);
    await menu();
    expect(inRow('default', 'Default'), findsOneWidget);
    expect(inRow('sonnet', 'Sonnet'), findsOneWidget);
    await away();

    turn('claude-opus-5-5', 200000);
    await tester.pump(const Duration(milliseconds: 100));
    expect(onChip('Opus 5.5'), findsOneWidget);
    await menu();
    // The row keeps its name: the version is what Default resolved to.
    expect(inRow('default', 'Default'), findsOneWidget);
    expect(inRow('default', 'Opus 5.5'), findsNothing);
    await away();
    chat.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an agent launched on a 1M model is named and ticked as it, '
      'before its first turn and after', (tester) async {
    _big(tester);
    Map<String, Object> row(String value, String id) => {
      'value': value,
      'resolvedModel': id,
      'effortLevels': ChatEffort.levels,
    };
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat, model: 'opus[1m]'));
    wire.relay('claude_models', {
      'models': [
        row('default', 'claude-opus-5-6'),
        row('opus', 'claude-opus-5-6'),
        row('opus[1m]', 'claude-opus-5-6[1m]'),
        row('sonnet', 'claude-sonnet-5-6'),
      ],
    });
    await tester.pump(const Duration(milliseconds: 100));
    Finder onChip(String text) => find.descendant(
      of: find.byKey(const ValueKey('model-chip')),
      matching: find.text(text),
    );
    Future<void> ticked() async {
      await tester.tap(find.byKey(const ValueKey('model-chip')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('menu-more-models')));
      await tester.pumpAndSettle();
      expect(
        [
          for (final r in tester.widgetList<TuiMenuRow>(
            find.byType(TuiMenuRow),
          ))
            if (r.checked == true) r.label,
        ],
        ['Opus 5.6 · 1M'],
      );
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
    }

    expect(onChip('Opus 5.6 · 1M'), findsOneWidget);
    await ticked();
    // A reported id never says the window.
    wire.ev({
      'type': 'system',
      'subtype': 'init',
      'model': 'claude-opus-5-6',
      'permissionMode': 'default',
    });
    await tester.pump(const Duration(milliseconds: 100));
    expect(onChip('Opus 5.6 · 1M'), findsOneWidget);
    await ticked();
    // Claude running another family: what it was launched on is over.
    wire.ev({
      'type': 'system',
      'subtype': 'init',
      'model': 'claude-sonnet-5-6',
      'permissionMode': 'default',
    });
    await tester.pump(const Duration(milliseconds: 100));
    expect(onChip('Sonnet 5.6'), findsOneWidget);
    chat.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a column under 480 wide leaves the mode its icon and the model '
      'its family', (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    Future<void> at(double width) async {
      await tester.pumpWidget(_view(chat, width: width));
      wire.ev({
        'type': 'system',
        'subtype': 'init',
        'model': 'claude-opus-5-5',
        'permissionMode': 'auto',
      });
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
    }

    await at(700);
    expect(find.text('Auto'), findsOneWidget);
    expect(find.text('Opus 5.5'), findsOneWidget);
    await at(470);
    expect(find.text('Auto'), findsNothing);
    expect(find.byKey(const ValueKey('mode-chip')), findsOneWidget);
    expect(find.text('Opus 5.5'), findsNothing);
    expect(find.text('Opus'), findsOneWidget);
    chat.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an agent that could not start says why, with Change project '
      'folder and Retry, and is not left on Starting', (tester) async {
    _big(tester);
    final session = SessionManager().create(_host);
    const tab = AgentTab(id: 'p-main', name: 'main');
    const project = AgentProject(id: 'p', name: 'svc', path: '/home/x/svc');
    var changed = 0, retried = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: AgentTabView(
            tabContext: AgentTabContext(
              session: session,
              workspace: const Workspace(
                id: 'w',
                name: 'w',
                projects: [project],
              ),
              project: project,
              tab: tab,
              chat: null,
              startError: 'start: --cwd "/home/x/svc" is not a folder',
              onRetry: () => retried++,
              onChangeFolder: () => changed++,
            ),
          ),
        ),
      ),
    );
    expect(find.textContaining('Starting'), findsNothing);
    expect(find.text('main did not start'), findsOneWidget);
    expect(
      find.text('start: --cwd "/home/x/svc" is not a folder'),
      findsOneWidget,
    );
    expect(find.text('Project folder: /home/x/svc'), findsOneWidget);
    await tester.tap(find.text('Change project folder'));
    await tester.tap(find.text('Retry'));
    expect((changed, retried), (1, 1));
  });

  testWidgets('a host with no claude shows the install card; Install asks '
      'first, naming the installer and the host, then types it with Enter', (
    tester,
  ) async {
    _big(tester);
    final session = SessionManager().create(_host);
    const tab = AgentTab(id: 'p-main', name: 'main');
    const project = AgentProject(id: 'p', name: 'svc', path: '/home/x/svc');
    final typed = <String>[];
    var retried = 0;
    var terminals = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: AgentTabView(
            tabContext: AgentTabContext(
              session: session,
              workspace: const Workspace(
                id: 'w',
                name: 'w',
                projects: [project],
              ),
              project: project,
              tab: tab,
              chat: null,
              startError:
                  'Claude Code is not installed on this host (the login shell '
                  'finds no claude)',
              onRetry: () => retried++,
              onTypeInTerminal: typed.add,
              onOpenTerminal: () => terminals++,
            ),
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('install-card')), findsOneWidget);
    expect(find.textContaining("isn't installed on"), findsOneWidget);
    expect(find.text('main did not start'), findsNothing);
    await tester.tap(find.text('Install Claude Code'));
    await tester.pumpAndSettle();
    // The confirm names the installer and the host; nothing typed yet.
    expect(find.textContaining('https://claude.ai/install.sh'), findsWidgets);
    expect(find.textContaining(_host.displayName), findsWidgets);
    expect(typed, isEmpty);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(typed, isEmpty, reason: 'never installed without the click');
    await tester.tap(find.text('Install Claude Code'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Install'));
    await tester.pumpAndSettle();
    expect(typed, ['curl -fsSL https://claude.ai/install.sh | bash\r']);
    await tester.tap(find.text('Retry'));
    expect(retried, 1);
    // The plain terminal in one press, nothing more typed for it (#1339).
    await tester.tap(find.text('Open terminal'));
    expect((terminals, typed.length), (1, 1));
  });

  testWidgets('on a wide tab the answer and the user\'s bubble stay in the '
      'composer\'s column, in the middle', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(2200, 900);
    addTearDown(tester.view.reset);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    wire.ev({
      'relay': 'user',
      'by': 'mac',
      'message': {
        'type': 'user',
        'message': {'role': 'user', 'content': 'hi there'},
      },
    });
    wire.ev({
      'type': 'assistant',
      'message': {
        'content': [
          {'type': 'text', 'text': 'An answer that is long enough. ' * 40},
        ],
      },
    });
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    const left = (2200 - agentColumnWidth) / 2 + 24;
    const right = left + agentColumnWidth - 48;
    final answer = tester.getRect(find.byType(MarkdownBody).last);
    expect(answer.left, greaterThanOrEqualTo(left));
    expect(answer.right, lessThanOrEqualTo(right));
    expect(answer.width, greaterThan(agentColumnWidth / 2));
    final bubble = tester.getRect(
      find.textContaining('hi there', findRichText: true).first,
    );
    expect(bubble.right, lessThanOrEqualTo(right));
    expect(bubble.center.dx, greaterThan(1100), reason: 'still on the right');
  });

  group('the slash menu in the agent box', () {
    Future<(AgentChat, _Wire)> withInit(WidgetTester tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.ev({
        'type': 'system',
        'subtype': 'init',
        'model': 'fake',
        'slash_commands': [
          'compact',
          'clear',
          'login',
          'model',
          'deploy-check',
          'release-notes',
        ],
        'skills': ['deploy-check', 'release-notes'],
      });
      await tester.pump(const Duration(milliseconds: 100));
      return (chat, wire);
    }

    testWidgets('/ lists the session\'s own commands, never the dialogs; '
        'typing narrows; Enter puts one in the box', (tester) async {
      final (chat, wire) = await withInit(tester);
      await tester.enterText(find.byType(EditableText), '/');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('/compact'), findsOneWidget);
      expect(find.text('/deploy-check'), findsOneWidget);
      expect(find.text('/release-notes'), findsOneWidget);
      expect(
        find.text('Summarize the conversation to free up context'),
        findsOneWidget,
      );
      expect(find.text('/model'), findsNothing, reason: 'a dialog command');
      expect(find.text('/login'), findsNothing, reason: 'our sign-in card');
      await tester.enterText(find.byType(EditableText), '/dep');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('/deploy-check'), findsOneWidget);
      expect(find.text('/compact'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        startsWith('/deploy-check'),
      );
      expect(wire.written, isEmpty, reason: 'picking sends nothing');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('every command in the list has an icon of the Mode menu\'s '
        'set, and the key hints are icons, not glyphs a font may lack', (
      tester,
    ) async {
      final (chat, _) = await withInit(tester);
      await tester.enterText(find.byType(EditableText), '/');
      await tester.pump(const Duration(milliseconds: 100));
      final rows = ['compact', 'deploy-check', 'release-notes'];
      for (final name in rows) {
        expect(find.text('/$name'), findsOneWidget);
        final icon = find.byKey(ValueKey('slash-icon-$name'));
        expect(icon, findsOneWidget, reason: '/$name has an icon');
        expect(
          IconTheme.of(tester.element(icon)).size,
          16,
          reason: 'the Mode menu\'s',
        );
      }
      expect(
        tester
            .widget<Icon>(find.byKey(const ValueKey('slash-icon-compact')))
            .icon,
        Icons.compress,
      );
      // A skill has the generic one.
      expect(
        tester
            .widget<Icon>(find.byKey(const ValueKey('slash-icon-deploy-check')))
            .icon,
        Icons.extension_outlined,
      );
      // The hints draw their keys from the icon font; no arrow or Return
      // character is left to a terminal font's luck.
      expect(find.text('↑↓'), findsNothing);
      expect(find.text('⏎'), findsNothing);
      // The header's ↑, and the one on Send.
      expect(find.byIcon(Icons.arrow_upward), findsNWidgets(2));
      expect(find.byIcon(Icons.arrow_downward), findsOneWidget);
      expect(find.byIcon(Icons.keyboard_return), findsOneWidget);
      // Agent mode has no way to read them again, so no button that would do
      // nothing.
      expect(find.byIcon(Icons.refresh), findsNothing);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    test('each kind of command has its icon', () {
      SlashCommand c(String name, SlashGroup g) =>
          SlashCommand(name: name, description: '', group: g);
      expect(slashIcon(c('compact', SlashGroup.builtIn)), Icons.compress);
      expect(
        slashIcon(c('clear', SlashGroup.builtIn)),
        Icons.cleaning_services_outlined,
      );
      expect(slashIcon(c('code-review', SlashGroup.builtIn)), Icons.search);
      expect(slashIcon(c('context', SlashGroup.builtIn)), Icons.speed);
      expect(
        slashIcon(c('verify', SlashGroup.builtIn)),
        Icons.check_circle_outline,
      );
      expect(slashIcon(c('model', SlashGroup.builtIn)), Icons.memory);
      expect(slashIcon(c('help', SlashGroup.builtIn)), Icons.help_outline);
      expect(slashIcon(c('somethingnew', SlashGroup.builtIn)), Icons.terminal);
      expect(slashIcon(c('mine', SlashGroup.yours)), Icons.code);
      expect(slashIcon(c('s', SlashGroup.skills)), Icons.extension_outlined);
      expect(slashIcon(c('p', SlashGroup.plugins)), Icons.power_outlined);
      expect(
        slashIcon(c('mcp__srv__prompt', SlashGroup.yours)),
        Icons.power_outlined,
      );
    });

    testWidgets('a command that opens a dialog is said, never sent', (
      tester,
    ) async {
      final (chat, wire) = await withInit(tester);
      await tester.enterText(find.byType(EditableText), '/model opus');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.textContaining('/model is not available here'),
        findsOneWidget,
      );
      expect(wire.written, isEmpty);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'typing / while sleeping wakes the agent on demand and renders commands',
      (tester) async {
        _big(tester);
        final (chat, wire) = await _chat(
          attached: const {'protocol': 1, 'wake': true},
        );
        wire.relay('sleeping', {});
        await tester.pumpWidget(_view(chat));
        await tester.pump(const Duration(milliseconds: 100));
        expect(chat.sleep, 'sleeping');
        expect(chat.slashCommands, isNull);

        await tester.enterText(find.byType(EditableText), '/');
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          wire.written.where((m) => m['type'] == 'jeansh_wake'),
          hasLength(1),
        );
        expect(find.text('Reading the commands on the host…'), findsOneWidget);

        wire.relay('waking', {'by': 'mac'});
        wire.relay('started', {'claude_version': '2.1.357'});
        wire.relay('available_commands', {
          'commands': [
            {
              'name': 'compact',
              'description': 'Keep a summary',
              'builtin': true,
            },
            {'name': 'plan', 'description': 'Switch to plan mode'},
            {'name': 'review', 'description': 'Review recent changes'},
          ],
        });
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('Reading the commands on the host…'), findsNothing);
        expect(find.text('/compact'), findsOneWidget);
        expect(find.text('/plan'), findsOneWidget);
        expect(find.text('/review'), findsOneWidget);

        chat.dispose();
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'typing / while sleeping with wake failure shows error instead of stuck spinner',
      (tester) async {
        _big(tester);
        final (chat, wire) = await _chat(
          attached: const {'protocol': 1, 'wake': true},
        );
        wire.relay('sleeping', {});
        await tester.pumpWidget(_view(chat));
        await tester.pump(const Duration(milliseconds: 100));

        await tester.enterText(find.byType(EditableText), '/');
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('Reading the commands on the host…'), findsOneWidget);

        wire.relay('wake_failed', {'error': 'ssh closed'});
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('Reading the commands on the host…'), findsNothing);
        expect(
          find.text('Could not read the commands: ssh closed'),
          findsOneWidget,
        );
        expect(find.byIcon(Icons.refresh), findsOneWidget);

        chat.dispose();
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'typing / while sleeping with cached commands renders immediately without waking',
      (tester) async {
        _big(tester);
        final (chat, wire) = await _chat(
          attached: const {'protocol': 1, 'wake': true},
        );
        wire.relay('state', {
          'sleep': 'sleeping',
          'available_commands': {
            'relay': 'available_commands',
            'commands': [
              {'name': 'plan', 'description': 'Switch to plan mode'},
              {'name': 'review', 'description': 'Review recent changes'},
            ],
          },
        });
        await tester.pumpWidget(_view(chat));
        await tester.pump(const Duration(milliseconds: 100));

        await tester.enterText(find.byType(EditableText), '/');
        await tester.pump(const Duration(milliseconds: 100));

        expect(wire.written.where((m) => m['type'] == 'jeansh_wake'), isEmpty);
        expect(find.text('Reading the commands on the host…'), findsNothing);
        expect(find.text('/plan'), findsOneWidget);
        expect(find.text('/review'), findsOneWidget);

        chat.dispose();
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'typing / while live without commands does not send jeansh_wake',
      (tester) async {
        _big(tester);
        final (chat, wire) = await _chat();
        await tester.pumpWidget(_view(chat));
        await tester.pump(const Duration(milliseconds: 100));
        expect(chat.sleep, isNull);
        expect(chat.slashCommands, isNull);

        await tester.enterText(find.byType(EditableText), '/');
        await tester.pump(const Duration(milliseconds: 100));

        expect(wire.written, isEmpty);
        expect(find.text('Reading the commands on the host…'), findsOneWidget);
        expect(find.byIcon(Icons.refresh), findsNothing);

        chat.dispose();
        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  testWidgets('a message that was only a picture shows the picture, and one '
      'with words shows both', (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    Map<String, dynamic> block() => {
      'type': 'image',
      'source': {'type': 'base64', 'media_type': 'image/png', 'data': _px},
    };
    wire.relay('user', {
      'by': 'mac',
      'message': {
        'type': 'user',
        'message': {
          'role': 'user',
          'content': [block()],
        },
      },
    });
    wire.relay('user', {
      'by': 'mac',
      'message': {
        'type': 'user',
        'message': {
          'role': 'user',
          'content': [
            block(),
            {'type': 'text', 'text': 'and this one?'},
          ],
        },
      },
    });
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('attach-image1')), findsNWidgets(2));
    expect(find.text('and this one?'), findsOneWidget);
    chat.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  group('times, days and commands in the conversation', () {
    final now = DateTime(2026, 12, 18, 12, 0, 0);
    setUp(() => messageNow = () => now);
    tearDown(() => messageNow = DateTime.now);

    void said(_Wire w, DateTime at, String text) => w.evAt(at, {
      'relay': 'user',
      'by': 'mac',
      'message': {
        'type': 'user',
        'message': {'role': 'user', 'content': text},
      },
    });
    void answer(_Wire w, DateTime at, String text) => w.evAt(at, {
      'type': 'assistant',
      'message': {
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
    });

    testWidgets('a message has how long ago under it, at the right for the '
        'user\'s and the left for Claude\'s; a hover gives the time itself, '
        'and it goes on by a minute\'s tick', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      said(wire, DateTime(2026, 12, 17, 11, 46, 12), 'is it done?');
      answer(wire, DateTime(2026, 12, 18, 11, 56, 3), 'nearly there');
      await tester.pump(const Duration(milliseconds: 200));
      final mine = find.text('yesterday');
      final hers = find.text('3 minutes ago');
      expect(mine, findsOneWidget);
      expect(hers, findsOneWidget);
      expect(find.textContaining('11:4'), findsNothing, reason: 'not HH:mm');
      expect(tester.getCenter(mine).dx, greaterThan(600), reason: 'right');
      expect(tester.getCenter(hers).dx, lessThan(600), reason: 'left');
      expect(
        tester.getTopLeft(mine).dy,
        greaterThan(tester.getBottomLeft(find.text('is it done?')).dy - 2),
        reason: 'under the message',
      );
      // A hover shows the time, with no "ago" in it.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(mine));
      await tester.pump(const Duration(seconds: 2));
      expect(
        find.text('Thursday, 17 December 2026 · 11:46:12'),
        findsOneWidget,
      );
      await mouse.moveTo(Offset.zero);
      await tester.pump(const Duration(seconds: 2));

      // A minute on, the words are new.
      messageNow = () => now.add(const Duration(minutes: 3));
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('3 minutes ago'), findsNothing);
      expect(find.text('6 minutes ago'), findsOneWidget);
      messageNow = () => now.add(const Duration(hours: 5));
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('5 hours ago'), findsOneWidget);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a long press shows it on a touch screen', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      answer(wire, DateTime(2026, 12, 18, 11, 30, 5), 'hello');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.longPress(find.text('29 minutes ago'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Friday, 18 December 2026 · 11:30:05'), findsOneWidget);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a divider opens each day: Today, Yesterday, a date, a date '
        'with its year; none between two messages of one day, and across '
        'midnight there is one', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      said(wire, DateTime(2025, 12, 14, 9, 0), 'last year');
      answer(wire, DateTime(2025, 12, 14, 9, 1), 'a reply');
      said(wire, DateTime(2026, 12, 15, 9, 0), 'this year');
      said(wire, DateTime(2026, 12, 17, 23, 50), 'before midnight');
      said(wire, DateTime(2026, 12, 18, 0, 10), 'after midnight');
      answer(wire, DateTime(2026, 12, 18, 0, 11), 'same day');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Sun, 14 Dec 2025'), findsOneWidget);
      expect(find.text('Tue, 15 Dec'), findsOneWidget);
      expect(find.text('Yesterday'), findsOneWidget);
      expect(find.text('Today'), findsOneWidget);
      expect(find.byType(DaySeparator), findsNWidgets(4));
      // A divider says the whole date on a hover.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('Yesterday')));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Thursday, 17 December 2026'), findsOneWidget);
      // In order, top to bottom.
      double y(String t) => tester.getTopLeft(find.text(t)).dy;
      expect(y('Sun, 14 Dec 2025'), lessThan(y('last year')));
      expect(y('last year'), lessThan(y('Tue, 15 Dec')));
      expect(y('before midnight'), lessThan(y('Today')));
      expect(y('Today'), lessThan(y('after midnight')));
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a message with no time says none, and a day it has none for '
        'gets no divider', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': 'from an old log'},
          ],
        },
      });
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('from an old log'), findsOneWidget);
      expect(find.byType(MessageTime), findsNothing);
      expect(find.byType(DaySeparator), findsNothing);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a command Claude Code ran locally is a muted line, its '
        'caveat is hidden, and what it printed is behind a toggle only when '
        'there was something', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      final at = DateTime(2026, 12, 18, 11, 0);
      said(
        wire,
        at,
        '<local-command-caveat>Caveat: the messages below were generated by '
        'the user while running local commands.</local-command-caveat>',
      );
      said(
        wire,
        at,
        '<command-name>/exit</command-name>\n<command-message>exit'
        '</command-message>\n<command-args></command-args>',
      );
      said(
        wire,
        at,
        '<local-command-stdout>(no content)</local-command-stdout>',
      );
      said(
        wire,
        at,
        '<command-name>/cost</command-name>\n<command-message>cost'
        '</command-message>\n<command-args></command-args>',
      );
      said(
        wire,
        at,
        '<local-command-stdout>Total cost: \$0.10</local-command-stdout>',
      );
      said(wire, at, 'a real message');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('local-command'), findsNothing);
      expect(find.textContaining('command-name'), findsNothing);
      expect(find.textContaining('Caveat'), findsNothing);
      expect(find.text('/exit'), findsOneWidget);
      expect(find.text('/cost'), findsOneWidget);
      expect(find.text('a real message'), findsOneWidget);
      // Only /cost printed anything.
      expect(find.text('output'), findsOneWidget);
      expect(find.text('Total cost: \$0.10'), findsNothing);
      await tester.tap(find.text('output'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('command-output')), findsOneWidget);
      expect(find.textContaining('Total cost: \$0.10'), findsOneWidget);
      // Commands and the caveat carry no time of their own; the one real
      // message does.
      expect(find.byType(MessageTime), findsOneWidget);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('history read from the transcript carries its times, and its '
        'meta lines are left out', (tester) async {
      _big(tester);
      final wire = _Wire();
      final chat = AgentChat(
        open: (_) async => wire.channel,
        ws: 'w',
        tab: 'p-main',
        device: 'mac',
        sessionId: 'sess',
        reconnectDelay: const Duration(days: 1),
        history: (_) async => [
          jsonEncode({
            'type': 'user',
            'uuid': 'u1',
            'timestamp': DateTime(2025, 11, 3, 8, 15).toUtc().toIso8601String(),
            'message': {'role': 'user', 'content': 'an old question'},
          }),
          jsonEncode({
            'type': 'user',
            'uuid': 'u2',
            'isMeta': true,
            'timestamp': DateTime(2025, 11, 3, 8, 16).toUtc().toIso8601String(),
            'message': {'role': 'user', 'content': 'hidden meta'},
          }),
        ],
      );
      await chat.connect();
      wire.relay('attached');
      wire.relay('live');
      answer(wire, DateTime(2026, 12, 18, 11, 0), 'live one');
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(_view(chat, reveal: 'u1'));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(find.text('an old question'), findsOneWidget);
      expect(find.text('hidden meta'), findsNothing);
      expect(find.text('410 days ago'), findsOneWidget);
      expect(find.text('Mon, 3 Nov 2025'), findsOneWidget);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('a long conversation keeps the reader\'s place', () {
    // Mixed heights: a short line, a few lines, a long one, a user's message.
    void fill(_Wire w, int from, int to) {
      for (var i = from; i < to; i++) {
        if (i % 5 == 0) {
          w.logged('user', {
            'by': 'mac',
            'message': {
              'type': 'user',
              'message': {'role': 'user', 'content': 'msg $i from me'},
            },
          });
        } else {
          final lines = switch (i % 4) {
            0 => 1,
            1 => 3,
            2 => 7,
            _ => 2,
          };
          w.ev({
            'type': 'assistant',
            'message': {
              'content': [
                {
                  'type': 'text',
                  'text': [
                    'msg $i',
                    for (var k = 1; k < lines; k++) 'line $k of message $i',
                  ].join('\n\n'),
                },
              ],
            },
          });
        }
      }
    }

    ScrollPosition list(WidgetTester tester) => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(AnchoredScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;

    // The first message whose top is on show: its text and where it is.
    ({String text, double dy}) first(WidgetTester tester) {
      final top = tester.getTopLeft(find.byType(AnchoredScrollView)).dy;
      ({String text, double dy})? best;
      for (final r in tester.widgetList<RichText>(
        find.textContaining(RegExp(r'^msg \d+'), findRichText: true),
      )) {
        final text = r.text.toPlainText();
        if (!RegExp(r'^msg \d+').hasMatch(text)) continue;
        final dy = tester.getTopLeft(find.byWidget(r)).dy;
        if (dy >= top && (best == null || dy < best.dy)) {
          best = (text: text.split('\n').first, dy: dy);
        }
      }
      return best!;
    }

    Future<(AgentChat, _Wire)> open(WidgetTester tester, int n) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      fill(wire, 0, n);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      return (chat, wire);
    }

    Future<void> end(WidgetTester tester, AgentChat chat) async {
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    }

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('a conversation of 2,000 messages opens at its end, and new '
        'ones keep a reader at the end there', (tester) async {
      final (chat, wire) = await open(tester, 2100);
      var p = list(tester);
      expect(p.maxScrollExtent - p.pixels, lessThan(bottomSlack));
      expect(find.text('↓ Jump to latest'), findsNothing);
      fill(wire, 2100, 2103);
      await settle(tester);
      p = list(tester);
      expect(p.maxScrollExtent - p.pixels, lessThan(bottomSlack));
      expect(find.textContaining('msg 2102', findRichText: true), findsWidgets);
      await end(tester, chat);
    });

    testWidgets('scrolled up, nothing moves the view: new messages only count '
        'in a pill, and what the reader reads stays where it is', (
      tester,
    ) async {
      final (chat, wire) = await open(tester, 2100);
      list(tester).jumpTo(list(tester).pixels - 30000);
      await settle(tester);
      expect(find.text('↓ Jump to latest'), findsOneWidget);
      final before = first(tester);
      final offset = list(tester).pixels;

      fill(wire, 2100, 2103);
      await settle(tester);
      expect(list(tester).pixels, offset);
      final after = first(tester);
      expect(after.text, before.text);
      expect(after.dy, closeTo(before.dy, 2));
      expect(find.text('↓ 3 new messages'), findsOneWidget);
      expect(find.text('↓ Jump to latest'), findsNothing);

      // One more, and the word is singular at one.
      fill(wire, 2103, 2104);
      await settle(tester);
      expect(find.text('↓ 4 new messages'), findsOneWidget);
      await end(tester, chat);
    });

    testWidgets('a tool answering, or a message that grows, is no new '
        'message', (tester) async {
      final (chat, wire) = await open(tester, 400);
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': 'tool1',
              'name': 'Bash',
              'input': {'command': 'ls'},
            },
          ],
        },
      });
      await settle(tester);
      list(tester).jumpTo(list(tester).pixels - 5000);
      await settle(tester);
      final offset = list(tester).pixels;
      fill(wire, 400, 401);
      await settle(tester);
      expect(find.text('↓ 1 new message'), findsOneWidget);
      wire.ev({
        'type': 'user',
        'message': {
          'content': [
            {'type': 'tool_result', 'tool_use_id': 'tool1', 'content': 'a\nb'},
          ],
        },
      });
      await settle(tester);
      expect(find.text('↓ 1 new message'), findsOneWidget);
      expect(list(tester).pixels, offset);
      await end(tester, chat);
    });

    testWidgets('the pill takes the reader to the newest message and goes; '
        'so does scrolling down by hand', (tester) async {
      final (chat, wire) = await open(tester, 600);
      list(tester).jumpTo(list(tester).pixels - 8000);
      await settle(tester);
      fill(wire, 600, 602);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('new-messages')));
      await settle(tester);
      var p = list(tester);
      expect(p.maxScrollExtent - p.pixels, lessThan(bottomSlack));
      expect(find.textContaining('new message'), findsNothing);
      expect(find.text('↓ Jump to latest'), findsNothing);

      // By hand.
      list(tester).jumpTo(list(tester).pixels - 8000);
      await settle(tester);
      fill(wire, 602, 604);
      await settle(tester);
      expect(find.text('↓ 2 new messages'), findsOneWidget);
      list(tester).jumpTo(list(tester).maxScrollExtent);
      await settle(tester);
      p = list(tester);
      expect(p.maxScrollExtent - p.pixels, lessThan(bottomSlack));
      expect(find.textContaining('new message'), findsNothing);
      await end(tester, chat);
    });

    testWidgets('what the reader sends always scrolls down', (tester) async {
      final (chat, wire) = await open(tester, 600);
      list(tester).jumpTo(list(tester).pixels - 8000);
      await settle(tester);
      expect(find.text('↓ Jump to latest'), findsOneWidget);
      await tester.enterText(find.byType(EditableText), 'my words');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await settle(tester);
      wire.relay('user', {
        'by': 'mac',
        'message': {
          'type': 'user',
          'message': {'role': 'user', 'content': 'my words'},
        },
      });
      await settle(tester);
      final p = list(tester);
      expect(p.maxScrollExtent - p.pixels, lessThan(bottomSlack));
      expect(find.text('my words'), findsWidgets);
      expect(find.text('↓ Jump to latest'), findsNothing);
      await end(tester, chat);
    });

    testWidgets('a card above the reader changing height leaves what they '
        'read where it was (±2 px)', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      fill(wire, 0, 2040);
      wire.ev(_ask('r1'));
      fill(wire, 2040, 2100);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final card = chat.entries.whereType<ChatPermissionRequest>().single;
      // Up to the card, then until it is just above the top of the list.
      final lt = tester.getTopLeft(find.byType(AnchoredScrollView)).dy;
      for (
        var k = 0;
        k < 80 && find.byType(PermissionCard).evaluate().isEmpty;
        k++
      ) {
        list(tester).jumpTo(list(tester).pixels - 700);
        await settle(tester);
      }
      expect(find.byType(PermissionCard), findsOneWidget);
      final cardTop = tester.getTopLeft(find.byType(PermissionCard)).dy;
      final cardH = tester.getSize(find.byType(PermissionCard)).height;
      list(tester).jumpTo(list(tester).pixels + (cardTop - lt) + cardH * 0.5);
      await settle(tester);
      expect(
        find.byType(PermissionCard),
        findsOneWidget,
        reason: 'still built, just above the top',
      );
      final before = first(tester);
      expect(chat.allow(card), isTrue);
      await tester.pump();
      await settle(tester);
      expect(
        tester.getSize(find.byType(PermissionCard)).height,
        lessThan(cardH),
        reason: 'the card shrank, which is the change under test',
      );
      final after = first(tester);
      expect(after.text, before.text);
      expect(after.dy, closeTo(before.dy, 2));
      await end(tester, chat);
    });

    // A question of Claude's at the end of [n] messages: already there when
    // they are first drawn, or, [live], asked after. The list hangs from the
    // newest message it was first drawn with, so the card is above where it
    // hangs from in the one, and below it in the other.
    Future<(AgentChat, _Wire)> asked(
      WidgetTester tester,
      int n, {
      bool live = true,
    }) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      const input = {
        'questions': [
          {
            'question': 'Which of these are wanted now?',
            'header': 'Features',
            'multiSelect': true,
            'options': [
              {'label': 'Notify', 'description': 'tell me when it waits'},
              {
                'label': 'Effort',
                'description': 'a default for new agents',
                'preview': 'low\nmedium\nhigh',
              },
              {'label': 'Hooks', 'description': 'install them per host'},
              {'label': 'Later', 'description': 'none of them yet'},
            ],
          },
        ],
      };
      void ask() {
        wire.ev({
          'type': 'assistant',
          'uuid': 'ask-message',
          'message': {
            'content': [
              {
                'type': 'tool_use',
                'id': 'ask-1',
                'name': 'AskUserQuestion',
                'input': input,
              },
            ],
          },
        });
        wire.ev({
          'type': 'control_request',
          'request_id': 'q1',
          'request': {
            'subtype': 'can_use_tool',
            'tool_name': 'AskUserQuestion',
            'input': input,
            'tool_use_id': 'ask-1',
          },
        });
      }

      fill(wire, 0, n);
      _turn(wire);
      if (!live) ask();
      await settle(tester);
      if (live) {
        ask();
        await settle(tester);
      }
      expect(find.byType(ChatAskCard), findsOneWidget);
      return (chat, wire);
    }

    final field = find.descendant(
      of: find.descendant(
        of: find.byType(ChatAskCard),
        matching: find.byType(TextField),
      ),
      matching: find.byType(EditableText),
    );

    // [act], then every frame of the next moment: the list stays at its offset
    // (unless what it holds [moves] it), no pill shows, and the foot of the
    // card's own field stays put.
    Future<void> still(
      WidgetTester tester,
      Future<void> Function() act, {
      String? what,
      bool moves = false,
    }) async {
      final offset = list(tester).pixels;
      final dy = tester.getBottomLeft(field).dy;
      await act();
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 40));
        if (!moves) {
          expect(list(tester).pixels, closeTo(offset, 1), reason: what);
        }
        expect(tester.getBottomLeft(field).dy, closeTo(dy, 1), reason: what);
        expect(find.text('↓ Jump to latest'), findsNothing, reason: what);
      }
    }

    for (final (n, live) in [(3, true), (200, true), (200, false)]) {
      final where = '$n messages, ${live ? 'asked live' : 'already asked'}';

      testWidgets('typing and ticking in a question\'s card ($where) leaves '
          'the view still', (tester) async {
        final (chat, _) = await asked(tester, n, live: live);
        await still(tester, () => tester.tap(field), what: 'focus');
        var said = '';
        for (final c in 'keep the ligatures'.split('')) {
          said += c;
          await still(
            tester,
            () => tester.enterText(field, said),
            what: 'typed "$said"',
          );
        }
        for (final label in ['Notify', 'Hooks', 'Notify']) {
          await still(
            tester,
            () => tester.tap(find.text(label)),
            what: 'ticked $label',
          );
        }
        await end(tester, chat);
      });

      testWidgets('a question\'s card that grows ($where) grows upwards: its '
          'field stays where it was in every frame', (tester) async {
        final (chat, _) = await asked(tester, n, live: live);
        await tester.tap(field);
        await settle(tester);
        final height = tester.getSize(field).height;
        final card = tester.getSize(find.byType(ChatAskCard)).height;
        var said = 'one';
        for (var k = 0; k < 4; k++) {
          said += '\nmore';
          // A short conversation hangs from the top: nothing to move.
          if (n > 100) {
            await still(
              tester,
              () => tester.enterText(field, said),
              what: 'line $k',
              moves: true,
            );
          } else {
            await tester.enterText(field, said);
            await settle(tester);
          }
        }
        expect(tester.getSize(field).height, greaterThan(height + 40));
        // Lines taken out again.
        if (n > 100) {
          await still(
            tester,
            () => tester.enterText(field, 'one'),
            what: 'back to one line',
            moves: true,
          );
          expect(tester.getSize(field).height, closeTo(height, 1));
        }
        // An option that shows more once ticked.
        if (n > 100) {
          await still(
            tester,
            () => tester.tap(find.text('Effort')),
            what: 'ticked, with a preview',
            moves: true,
          );
          expect(
            tester.getSize(find.byType(ChatAskCard)).height,
            greaterThan(card + 40),
          );
        }
        expect(find.text('↓ Jump to latest'), findsNothing);
        await end(tester, chat);
      });
    }

    testWidgets('a reader a little way up is not taken to the end by a card '
        'that grows', (tester) async {
      final (chat, _) = await asked(tester, 200);
      list(tester).jumpTo(list(tester).pixels - 150);
      await settle(tester);
      final offset = list(tester).pixels;
      final top = tester.getTopLeft(find.byType(ChatAskCard)).dy;
      await tester.tap(find.text('Effort'));
      await settle(tester);
      expect(list(tester).pixels, closeTo(offset, 1));
      expect(tester.getTopLeft(find.byType(ChatAskCard)).dy, closeTo(top, 1));
      expect(find.text('↓ Jump to latest'), findsOneWidget);
      await end(tester, chat);
    });

    testWidgets('typing into a field half under the view\'s foot brings the '
        'caret into view once, and no further', (tester) async {
      final (chat, _) = await asked(tester, 200);
      await tester.tap(field);
      await settle(tester);
      final view = tester.getBottomLeft(find.byType(AnchoredScrollView)).dy;
      // Up, until the field is below the foot of the view.
      list(
        tester,
      ).jumpTo(list(tester).pixels - (view - tester.getTopLeft(field).dy) - 10);
      await settle(tester);
      expect(tester.getTopLeft(field).dy, greaterThan(view));
      await tester.enterText(field, 'a');
      await settle(tester);
      final after = list(tester).pixels;
      expect(tester.getBottomLeft(field).dy, lessThanOrEqualTo(view));
      // Only as far as the caret's own margin, not to somewhere else.
      expect(tester.getBottomLeft(field).dy, greaterThan(view - 40));
      await tester.enterText(field, 'ab');
      await settle(tester);
      expect(list(tester).pixels, closeTo(after, 1));
      await end(tester, chat);
    });
  });

  group('an agent opens where it was left', () {
    void fill(_Wire w, int from, int to) {
      for (var i = from; i < to; i++) {
        final lines = 1 + (i * 7) % 6;
        if (i % 4 == 0) {
          w.logged('user', {
            'by': 'mac',
            'message': {
              'type': 'user',
              'message': {'role': 'user', 'content': 'msg $i from me'},
            },
          });
        } else {
          w.ev({
            'type': 'assistant',
            'message': {
              'content': [
                {
                  'type': 'text',
                  'text': [
                    'msg $i',
                    for (var k = 1; k < lines; k++) 'line $k of message $i',
                  ].join('\n\n'),
                },
              ],
            },
          });
        }
      }
    }

    ScrollPosition list(WidgetTester tester) => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(AnchoredScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;

    ({String text, double dy}) first(WidgetTester tester) {
      final top = tester.getTopLeft(find.byType(AnchoredScrollView)).dy;
      ({String text, double dy})? best;
      for (final r in tester.widgetList<RichText>(
        find.textContaining(RegExp(r'^msg \d+'), findRichText: true),
      )) {
        final text = r.text.toPlainText();
        if (!RegExp(r'^msg \d+').hasMatch(text)) continue;
        final dy = tester.getTopLeft(find.byWidget(r)).dy;
        if (dy >= top && (best == null || dy < best.dy)) {
          best = (text: text.split('\n').first, dy: dy);
        }
      }
      return best!;
    }

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    /// An agent that has said [n] things, opened.
    Future<(AgentChat, _Wire)> open(WidgetTester tester, int n) async {
      _big(tester);
      final (chat, wire) = await _chat();
      fill(wire, 0, n);
      await tester.pumpWidget(_view(chat));
      await settle(tester);
      return (chat, wire);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    }

    testWidgets('scrolled up in an agent, away and back: the same message at '
        'the same place', (tester) async {
      final (chat, wire) = await open(tester, 800);
      var p = list(tester);
      expect(p.maxScrollExtent - p.pixels, lessThan(bottomSlack));
      p.jumpTo(p.pixels - 20000);
      await settle(tester);
      final before = first(tester);
      await close(tester);

      await tester.pumpWidget(_view(chat));
      await settle(tester);
      final after = first(tester);
      expect(after.text, before.text);
      expect(after.dy, closeTo(before.dy, 2));
      expect(find.text('↓ Jump to latest'), findsOneWidget);
      chat.dispose();
      wire.out.close();
      await close(tester);
    });

    // Beside an expanded File and Git panel, the terminal under it: narrow and
    // short, so walking back to the place takes many steps.
    testWidgets('in a narrow, short view, away and back: the same message at '
        'the same place', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(451, 350);
      addTearDown(tester.view.reset);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      for (var i = 0; i < 400; i++) {
        wire.ev({
          'type': 'assistant',
          'message': {
            'content': [
              {
                'type': 'text',
                'text': [
                  'msg $i',
                  for (var k = 1; k < 1 + (i * 7) % 6; k++)
                    'line $k of message $i',
                ].join('\n\n'),
              },
            ],
          },
        });
      }
      await settle(tester);
      for (final up in [3000.0, 14000.0]) {
        list(tester).jumpTo(list(tester).maxScrollExtent - up);
        await settle(tester);
        final before = first(tester);
        await close(tester);
        await tester.pumpWidget(_view(chat));
        await settle(tester);
        final after = first(tester);
        expect(after.text, before.text, reason: '$up up');
        expect(after.dy, closeTo(before.dy, 2), reason: '$up up');
      }
      chat.dispose();
      await close(tester);
    });

    testWidgets('across an app restart: the conversation read again from the '
        'relay, the place from the device', (tester) async {
      final (chat, _) = await open(tester, 800);
      list(tester).jumpTo(list(tester).pixels - 15000);
      await settle(tester);
      final before = first(tester);
      await close(tester);
      chat.dispose();

      // The app starts again: a new chat, the same log replayed.
      _big(tester);
      final (chat2, wire2) = await _chat();
      fill(wire2, 0, 800);
      await tester.pumpWidget(_view(chat2));
      await settle(tester);
      final after = first(tester);
      expect(after.text, before.text);
      expect(after.dy, closeTo(before.dy, 2));
      chat2.dispose();
      await close(tester);
    });

    testWidgets('left at the bottom it opens at the bottom, and what came '
        'meanwhile is simply there', (tester) async {
      final (chat, wire) = await open(tester, 300);
      await close(tester);
      fill(wire, 300, 303);
      await tester.pumpWidget(_view(chat));
      await settle(tester);
      final p = list(tester);
      expect(p.maxScrollExtent - p.pixels, lessThan(bottomSlack));
      expect(find.textContaining('new message'), findsNothing);
      expect(find.text('↓ Jump to latest'), findsNothing);
      expect(find.textContaining('msg 302', findRichText: true), findsWidgets);
      chat.dispose();
      await close(tester);
    });

    testWidgets('left up, with news since: the place, and the pill says how '
        'many', (tester) async {
      final (chat, wire) = await open(tester, 500);
      list(tester).jumpTo(list(tester).pixels - 12000);
      await settle(tester);
      final before = first(tester);
      await close(tester);
      fill(wire, 500, 503);
      await tester.pumpWidget(_view(chat));
      await settle(tester);
      final after = first(tester);
      expect(after.text, before.text);
      expect(after.dy, closeTo(before.dy, 2));
      expect(find.text('↓ 3 new messages'), findsOneWidget);
      chat.dispose();
      await close(tester);
    });

    testWidgets('a place whose message is gone is the bottom', (tester) async {
      SharedPreferences.setMockInitialValues({
        'sshbox.agent.scroll.box.w.p-main': jsonEncode({
          'bottom': false,
          'id': 's:99999:0',
          'offset': 40.0,
          'said': 10,
        }),
      });
      final (chat, _) = await open(tester, 300);
      final p = list(tester);
      expect(p.maxScrollExtent - p.pixels, lessThan(bottomSlack));
      chat.dispose();
      await close(tester);
    });
  });

  group('a picture is named in the text', () {
    Future<void> realIo(WidgetTester tester) async {
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    // PNGs of different sizes, so which is which can be told by their bytes.
    Future<List<File>> pngs(WidgetTester tester, List<int> widths) async {
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('tokens'),
      );
      addTearDown(() => dir!.delete(recursive: true));
      final out = <File>[];
      for (final w in widths) {
        final bytes = await tester.runAsync(() async {
          final rec = ui.PictureRecorder();
          ui.Canvas(rec).drawRect(
            ui.Rect.fromLTWH(0, 0, w.toDouble(), 30),
            ui.Paint()..color = const ui.Color(0xFF3366AA),
          );
          final image = await rec.endRecording().toImage(w, 30);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          return data!.buffer.asUint8List();
        });
        final f = File('${dir!.path}/p$w.png');
        await tester.runAsync(() => f.writeAsBytes(bytes!));
        out.add(f);
      }
      return out;
    }

    String text(WidgetTester tester) =>
        tester.widget<EditableText>(find.byType(EditableText)).controller.text;

    Future<(AgentChat, _Wire, List<File>)> open(
      WidgetTester tester, {
      List<int> widths = const [40, 80, 120],
    }) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final files = await pngs(tester, widths);
      final queue = [...files];
      await tester.pumpWidget(
        _view(
          chat,
          clipboardPicture: () async {
            if (queue.isEmpty) return null;
            final f = queue.removeAt(0);
            return (path: f.path, name: f.uri.pathSegments.last);
          },
        ),
      );
      await tester.tap(find.byType(EditableText));
      await tester.pump();
      return (chat, wire, files);
    }

    Future<void> paste(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await realIo(tester);
    }

    testWidgets('two pasted pictures are [image1] and [image2] in the text and '
        'on their chips', (tester) async {
      final (chat, _, _) = await open(tester);
      await paste(tester);
      await paste(tester);
      expect(text(tester), '[image1] [image2] ');
      expect(find.byKey(const ValueKey('attach-image1')), findsOneWidget);
      expect(find.byKey(const ValueKey('attach-image2')), findsOneWidget);
      expect(find.text('image1'), findsOneWidget);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('deleting a token takes its chip, the rest are numbered '
        'again; taking a chip out takes its token', (tester) async {
      final (chat, _, _) = await open(tester);
      await paste(tester);
      await paste(tester);
      await paste(tester);
      expect(text(tester), '[image1] [image2] [image3] ');
      // The user deletes the middle token by hand.
      await tester.enterText(
        find.byType(EditableText),
        '[image1] [image3] and more',
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('attach-image3')), findsNothing);
      expect(find.byKey(const ValueKey('attach-image1')), findsOneWidget);
      expect(find.byKey(const ValueKey('attach-image2')), findsOneWidget);
      expect(text(tester), '[image1] [image2] and more');
      // A chip's ✕ takes its token out of the text.
      await tester.tap(find.byTooltip('Remove image1'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(text(tester), '[image1] and more');
      expect(find.byKey(const ValueKey('attach-image2')), findsNothing);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the pictures go in the order of their tokens, and the '
        'numbering starts again with the next message', (tester) async {
      final (chat, wire, files) = await open(tester);
      await paste(tester); // the 40 wide, at the end: [image1]
      // The caret to the start, and the next one pasted there.
      await tester.enterText(find.byType(EditableText), '[image1] ');
      await tester.pump();
      tester
          .widget<EditableText>(find.byType(EditableText))
          .controller
          .selection = const TextSelection.collapsed(
        offset: 0,
      );
      await paste(tester); // the 80 wide, first
      expect(text(tester), '[image1] [image2] ');
      await tester.enterText(
        find.byType(EditableText),
        '${text(tester)}compare them',
      );
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump(const Duration(milliseconds: 200));
      final blocks =
          ((wire.written.single['message'] as Map)['content'] as List)
              .whereType<Map>()
              .where((b) => b['type'] == 'image')
              .toList();
      expect(blocks.length, 2);
      int size(Map b) =>
          base64Decode((b['source'] as Map)['data'] as String).length;
      final big = files[1].lengthSync();
      final small = files[0].lengthSync();
      expect(
        [size(blocks[0]), size(blocks[1])],
        [big, small],
        reason: 'the one pasted first in the text goes first',
      );
      expect(
        ((wire.written.single['message'] as Map)['content'] as List).last,
        {'type': 'text', 'text': '[image1] [image2] compare them'},
      );

      // The next message starts at 1 again.
      await paste(tester);
      expect(text(tester), '[image1] ');
      expect(find.byKey(const ValueKey('attach-image1')), findsOneWidget);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('composer v2', () {
    Finder key(String k) => find.byKey(ValueKey(k));
    TuiButton button(WidgetTester tester, String k) =>
        tester.widget<TuiButton>(key(k));

    testWidgets('the strip says where the agent works, with nothing to press, '
        'and why it cannot be changed', (tester) async {
      _big(tester);
      final (chat, _) = await _chat();
      await tester.pumpWidget(_view(chat));
      for (final (place, name) in const [
        ('composer-folder', 'svc'),
        ('composer-machine', 'dev box'),
      ]) {
        expect(
          find.descendant(of: key(place), matching: find.text(name)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: key(place), matching: find.byType(InkWell)),
          findsNothing,
          reason: '$place is a label',
        );
        expect(
          find.descendant(
            of: key(place),
            matching: find.byIcon(Icons.expand_more),
          ),
          findsNothing,
        );
      }
      expect(find.byTooltip('/srv/svc\n$composerPlaceNote'), findsOneWidget);
      expect(find.byTooltip(composerPlaceNote), findsOneWidget);
      await _close(tester, chat);
    });

    testWidgets('Send is filled once there is something to send, and a running '
        'turn makes an empty box Stop', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      expect(
        button(tester, 'composer-send').variant,
        TuiButtonVariant.secondary,
      );
      expect(key('composer-stop'), findsNothing);
      await tester.enterText(find.byType(EditableText), 'hello');
      await tester.pump();
      expect(button(tester, 'composer-send').variant, TuiButtonVariant.primary);
      await tester.enterText(find.byType(EditableText), '');
      _turn(wire);
      await _settle(tester);
      expect(key('composer-send'), findsNothing);
      expect(button(tester, 'composer-stop').icon, Icons.stop);
      // With a draft it sends again, queued behind the turn.
      await tester.enterText(find.byType(EditableText), 'and this');
      await tester.pump();
      expect(key('composer-stop'), findsNothing);
      expect(button(tester, 'composer-send').variant, TuiButtonVariant.primary);
      await _close(tester, chat);
    });

    testWidgets('the box border is the accent while the field has the focus', (
      tester,
    ) async {
      _big(tester);
      final (chat, _) = await _chat();
      await tester.pumpWidget(_view(chat));
      Color border() =>
          ((tester.widget<DecoratedBox>(key('composer-box')).decoration
                          as BoxDecoration)
                      .border!
                  as Border)
              .top
              .color;
      final palette = TermulPalette.paper;
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump(const Duration(milliseconds: 100));
      expect(border(), palette.border);
      await tester.tap(find.byType(EditableText));
      await tester.pump(const Duration(milliseconds: 100));
      expect(border(), palette.accent);
      await _close(tester, chat);
    });
  });

  group('composer v2 lists', () {
    Finder key(String k) => find.byKey(ValueKey(k));

    for (final (width, wide) in const [(1200.0, true), (420.0, false)]) {
      testWidgets('at $width px / is a card over the strip, its commands '
          '${wide ? 'in two columns with the keys at its foot' : 'two lines '
                    'each and no keys'}', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 900);
        addTearDown(tester.view.reset);
        final (chat, wire) = await _chat();
        await tester.pumpWidget(_view(chat));
        wire.ev({
          'type': 'system',
          'subtype': 'init',
          'model': 'fake',
          'slash_commands': ['compact', 'deploy-check'],
          'skills': ['deploy-check'],
        });
        await tester.pump(const Duration(milliseconds: 100));
        await tester.enterText(find.byType(EditableText), '/');
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('COMMANDS'), findsOneWidget);
        expect(find.text('SKILLS'), findsOneWidget);
        final card = tester.getRect(find.byType(ListCard));
        final box = tester.getRect(key('composer-box'));
        expect(card.width, box.width);
        expect(
          card.bottom,
          lessThan(tester.getRect(key('composer-folder')).top),
        );
        final name = tester.getRect(find.text('/compact'));
        final about = tester.getRect(
          find.text('Summarize the conversation to free up context'),
        );
        if (wide) {
          expect(about.center.dy, moreOrLessEquals(name.center.dy, epsilon: 2));
          expect(about.left, greaterThan(name.right));
        } else {
          expect(about.top, greaterThanOrEqualTo(name.bottom));
        }
        expect(find.byType(ListCardHints), wide ? findsOne : findsNothing);
        chat.dispose();
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('at $width px @ is a card headed by the project, each file '
          'its name and folder apart', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 900);
        addTearDown(tester.view.reset);
        final (chat, _) = await _chat();
        await tester.pumpWidget(
          _view(chat, run: (_) async => 'lib/\nlib/src/domain.dart\n'),
        );
        await tester.enterText(find.byType(EditableText), 'see @');
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('FILES IN SVC'), findsOneWidget);
        // A folder is named as one, with nothing to be in.
        expect(
          find.descendant(of: key('mention-lib/'), matching: find.text('lib/')),
          findsOneWidget,
        );
        await tester.enterText(find.byType(EditableText), 'see @dom');
        await tester.pump(const Duration(milliseconds: 100));
        final row = key('mention-lib/src/domain.dart');
        for (final part in ['domain.dart', 'lib/src']) {
          expect(
            find.descendant(of: row, matching: find.text(part)),
            findsOneWidget,
          );
        }
        expect(
          tester.getRect(key('mention-list')).bottom,
          lessThanOrEqualTo(tester.getRect(key('composer-folder')).top),
        );
        expect(find.byType(ListCardHints), wide ? findsOne : findsNothing);
        chat.dispose();
        await tester.pumpWidget(const SizedBox());
      });
    }
  });

  group('the composer in a narrow window', () {
    Finder key(String k) => find.byKey(ValueKey(k));

    Future<AgentChat> open(
      WidgetTester tester,
      double width, {
      bool mode = true,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(tester.view.reset);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.ev({
        'type': 'system',
        'subtype': 'init',
        'model': 'claude-opus-5-5',
        if (mode) 'permissionMode': 'auto',
      });
      wire.ev({
        'type': 'assistant',
        'message': {
          'model': 'claude-opus-5-5',
          'content': [
            {'type': 'text', 'text': 'done'},
          ],
          'usage': {'input_tokens': 72000, 'output_tokens': 10},
        },
      });
      await tester.pump(const Duration(milliseconds: 300));
      await tester.enterText(
        find.byType(TuiInput),
        'why does the export of a long video stop halfway through ' * 2,
      );
      await tester.pump();
      return chat;
    }

    for (final width in const [1400.0, 900.0, 650.0, 420.0, 320.0]) {
      testWidgets('at $width px the box holds the field over its toolbar, the '
          'ring above it', (tester) async {
        dictationEnginesOverride = [FakeEngine()];
        addTearDown(() => dictationEnginesOverride = null);
        final chat = await open(tester, width);
        final box = tester.getRect(key('composer-box'));
        final field = tester.getRect(find.byType(TuiInput));
        final mode = tester.getRect(key('mode-chip'));
        final ring = tester.getRect(key('info-chip'));
        final send = tester.getRect(key('composer-send'));
        final plus = tester.getRect(key('attach-button'));
        // In the middle, no wider than the column.
        final wide = math.min(width, agentColumnWidth) - 32;
        expect(box.width, wide);
        expect(box.center.dx, moreOrLessEquals(width / 2));
        expect(field.width, wide);
        // Where it works and how full the context is, above the box.
        expect(ring.bottom, lessThanOrEqualTo(box.top));
        expect(ring.right, box.right - 6);
        for (final place in ['composer-folder', 'composer-machine']) {
          expect(tester.getRect(key(place)).bottom, lessThan(box.top));
        }
        // The toolbar, under the field: +, mode, then model, mic and send.
        expect(plus.top, greaterThanOrEqualTo(field.bottom));
        expect(mode.left, greaterThan(plus.right));
        expect(send.right, box.right - 8);
        expect(send.center.dy, moreOrLessEquals(plus.center.dy));
        expect(mode.center.dy, moreOrLessEquals(send.center.dy));
        final model = tester.getRect(key('model-chip'));
        final mic = tester.getRect(key('mic-button'));
        expect(model.left, greaterThanOrEqualTo(mode.right));
        expect(mic.left, greaterThanOrEqualTo(model.right));
        expect(send.left, greaterThanOrEqualTo(mic.right));
        // A chip is still pressed where it now is.
        await tester.tap(key('mode-chip'));
        await tester.pump(const Duration(milliseconds: 500));
        expect(key('choice-plan'), findsOneWidget);
        chat.dispose();
        await tester.pumpWidget(const SizedBox());
      }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
    }

    testWidgets('an agent that has said no mode has its model under the field '
        'all the same', (tester) async {
      final chat = await open(tester, 600, mode: false);
      expect(key('mode-chip'), findsNothing);
      final box = tester.getRect(key('composer-box'));
      final model = tester.getRect(key('model-chip'));
      expect(model.top, greaterThan(tester.getRect(find.byType(TuiInput)).top));
      // The model keeps the right, with no mode to the left of it.
      expect(model.center.dx, greaterThan(box.center.dx));
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('typing goes into the composer', () {
    String text(WidgetTester tester) => tester
        .widget<EditableText>(find.byType(EditableText).first)
        .controller
        .text;

    Future<AgentChat> open(WidgetTester tester) async {
      _big(tester);
      final (chat, _) = await _chat();
      await tester.pumpWidget(_view(chat));
      await tester.pump(const Duration(milliseconds: 100));
      // Nothing has the focus.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      return chat;
    }

    Future<void> type(WidgetTester tester, String ch) async {
      final key = LogicalKeyboardKey(ch.codeUnitAt(0));
      await tester.sendKeyDownEvent(key, character: ch);
      await tester.sendKeyUpEvent(key);
      await tester.pump();
    }

    testWidgets('"hi" typed with the focus nowhere is in the composer, which '
        'has the focus, nothing lost', (tester) async {
      final chat = await open(tester);
      await type(tester, 'h');
      expect(text(tester), 'h', reason: 'the first character is not lost');
      // The first character is in; the focus is the composer's, so what comes
      // next reaches it as the platform's text input does.
      tester.testTextInput.enterText('hi');
      await tester.pump();
      expect(text(tester), 'hi');
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('shortcuts, Enter, Esc, Tab and arrows are not taken', (
      tester,
    ) async {
      final chat = await open(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await type(tester, 'k');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await type(tester, 'x');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(text(tester), '');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a key in another text field, or in a dialog, stays there', (
      tester,
    ) async {
      final chat = await open(tester);
      final ctx = tester.element(find.byType(Scaffold));
      unawaited(
        showDialog<void>(
          context: ctx,
          builder: (_) =>
              const AlertDialog(content: TextField(autofocus: true)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      await type(tester, 'z');
      expect(text(tester), '', reason: 'the composer is under the dialog');
      // And with the dialog's field not focused, a dialog still holds it.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await type(tester, 'q');
      expect(text(tester), '');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('with the terminal focused, "ls" reaches the terminal and the '
        'composer stays empty and unfocused', (tester) async {
      _big(tester);
      final (chat, _) = await _chat();
      final typed = <String>[];
      final out = StreamController<Uint8List>();
      addTearDown(out.close);
      await tester.pumpWidget(
        _view(
          chat,
          terminal: (context, t) => SizedBox(
            height: 250,
            child: AgentTerminalView(
              name: 'ade_w_svc_1',
              folder: '/srv/svc',
              open: (command, cols, rows) async => (
                output: out.stream,
                write: (Uint8List d) => typed.add(utf8.decode(d)),
                close: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byType(AgentTerminalView));
      await tester.pump(const Duration(milliseconds: 200));
      for (final ch in ['l', 's']) {
        final key = LogicalKeyboardKey(ch.codeUnitAt(0));
        await tester.sendKeyDownEvent(key, character: ch);
        await tester.sendKeyUpEvent(key);
        await tester.pump();
      }
      tester.testTextInput.enterText('ls');
      await tester.pump();
      expect(typed.join(), contains('ls'), reason: 'it reached the pty');
      expect(text(tester), '', reason: 'the composer took nothing');
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText).first)
            .focusNode
            .hasFocus,
        isFalse,
      );
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('with no composer a key is not taken: the sign-in card, a '
        'held session', (tester) async {
      _big(tester);
      final (chat, _) = await _chat();
      await tester.pumpWidget(_view(chat));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(find.byType(EditableText).first, '/login');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('login-card')), findsOneWidget);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      final before = tester
          .widget<EditableText>(find.byType(EditableText).first)
          .controller
          .text;
      await type(tester, 'x');
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText).first)
            .controller
            .text,
        before,
      );
      chat.dispose();
      await tester.pumpWidget(const SizedBox());

      final wire = _Wire();
      final held = AgentChat(
        open: (_) async => wire.channel,
        ws: 'w',
        tab: 'p-main',
        device: 'mac',
        reconnectDelay: const Duration(days: 1),
        hold: const BackgroundHold(session: 's1'),
      );
      await held.connect();
      await tester.pumpWidget(_view(held));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(EditableText), findsNothing);
      await type(tester, 'y');
      expect(find.byType(EditableText), findsNothing);
      held.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a character is added at the end of what is written, and a '
        'focused composer is left to itself', (tester) async {
      final chat = await open(tester);
      await type(tester, 'a');
      await tester.enterText(find.byType(EditableText), 'abc');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await type(tester, 'd');
      expect(text(tester), 'abcd');
      // Focused now: the platform types, the handler stays out of it.
      tester.testTextInput.enterText('abcde');
      await tester.pump();
      expect(text(tester), 'abcde');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('↑ brings back what was sent', () {
    void said(_Wire w, String text) => w.logged('user', {
      'by': 'mac',
      'message': {
        'type': 'user',
        'message': {'role': 'user', 'content': text},
      },
    });

    EditableText box(WidgetTester tester) =>
        tester.widget<EditableText>(find.byType(EditableText).first);
    String text(WidgetTester tester) => box(tester).controller.text;

    Future<(AgentChat, _Wire)> open(WidgetTester tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      said(wire, 'first prompt');
      said(wire, '<task-notification>done</task-notification>');
      said(wire, 'second prompt');
      said(wire, 'second prompt');
      said(wire, '/compact');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byType(EditableText).first);
      await tester.pump();
      return (chat, wire);
    }

    Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await tester.pump();
    }

    TextEditingController input(WidgetTester tester) => box(tester).controller;

    /// Types [value] with the caret at [at], its end by default.
    Future<void> type(WidgetTester tester, String value, [int? at]) async {
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: value,
          selection: TextSelection.collapsed(offset: at ?? value.length),
        ),
      );
      await tester.pump();
    }

    testWidgets('in a draft wrapped over several lines ↑ and ↓ move the caret '
        'between them; history starts only above the first', (tester) async {
      final (chat, _) = await open(tester);
      // One line of text, drawn as several.
      final draft = 'alpha ' * 40;
      await type(tester, draft);
      final field = tester.state<EditableTextState>(
        find.byType(EditableText).first,
      );
      double line() => field.renderEditable
          .getLocalRectForCaret(input(tester).selection.extent)
          .top;
      final last = line();

      var ups = 0;
      while (true) {
        final before = line();
        await key(tester, LogicalKeyboardKey.arrowUp);
        if (text(tester) != draft) break;
        expect(line(), lessThan(before), reason: 'up one line');
        expect(++ups, lessThan(10));
      }
      expect(ups, greaterThanOrEqualTo(2), reason: 'it was wrapped');
      expect(text(tester), '/compact', reason: 'from the first line');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(text(tester), draft);
      expect(line(), last, reason: 'back at its end');

      // Down inside a recalled prompt's wrapped lines moves, too.
      await type(tester, draft, 0);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(text(tester), draft);
      expect(input(tester).selection.extentOffset, greaterThan(0));
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a selection is moved by ↑, not replaced by history', (
      tester,
    ) async {
      final (chat, _) = await open(tester);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'keep me',
          selection: TextSelection(baseOffset: 0, extentOffset: 4),
        ),
      );
      await tester.pump();
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), 'keep me');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('editing a recalled prompt loses neither the draft nor the '
        'edit, and Esc over an edit leaves it', (tester) async {
      final (chat, _) = await open(tester);
      await type(tester, 'half written', 0);
      await key(tester, LogicalKeyboardKey.arrowUp);
      await type(tester, '/compact now', 0);
      await key(tester, LogicalKeyboardKey.escape);
      expect(text(tester), '/compact now');
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), 'second prompt');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(text(tester), '/compact now', reason: 'the edit was kept');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(text(tester), 'half written', reason: 'and so was the draft');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a recalled prompt that is sent leaves the draft in the box', (
      tester,
    ) async {
      final (chat, wire) = await open(tester);
      await type(tester, 'half written', 0);
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 100));
      expect((wire.written.last['message'] as Map)['content'], 'second prompt');
      expect(text(tester), 'half written');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('on a phone the list gives the draft back too', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(tester.view.reset);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      said(wire, 'first prompt');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byType(EditableText).first);
      await type(tester, 'half written');
      Future<void> pick(String key) async {
        await tester.tap(find.byKey(const ValueKey('history-button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 500));
      }

      await pick('history-0');
      expect(text(tester), 'first prompt');
      await pick('history-draft');
      expect(text(tester), 'half written');
      // Typed text is offered back before anything is recalled from it too,
      // and a tap outside the card changes nothing.
      Future<void> open() async {
        await tester.tap(find.byKey(const ValueKey('history-button')));
        await tester.pumpAndSettle();
      }

      await type(tester, 'typed again');
      await open();
      expect(find.text('Your draft: typed again'), findsOneWidget);
      final card = tester.getRect(find.byKey(const ValueKey('history-list')));
      final field = tester.getRect(find.byType(EditableText).first);
      expect(card.left, greaterThanOrEqualTo(0));
      expect(card.right, lessThanOrEqualTo(420));
      expect(card.bottom, lessThan(field.top), reason: 'over the composer');
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('history-list')), findsNothing);
      expect(text(tester), 'typed again');
      // An empty box has no draft row.
      await type(tester, '');
      await open();
      expect(find.byKey(const ValueKey('history-draft')), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      // Right of the shield, where there is one.
      wire.ev({
        'type': 'system',
        'subtype': 'init',
        'permissionMode': 'acceptEdits',
      });
      await tester.pump(const Duration(milliseconds: 200));
      final history = tester.getRect(
        find.byKey(const ValueKey('history-button')),
      );
      final shield = tester.getRect(find.byKey(const ValueKey('mode-chip')));
      expect(shield.right, lessThanOrEqualTo(history.left));
      expect(
        tester.getRect(find.byKey(const ValueKey('model-chip'))).left,
        greaterThanOrEqualTo(history.right),
      );
      // The card picks the model too.
      await tester.tap(find.byKey(const ValueKey('info-chip')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('detail-Model')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('choice-haiku')));
      await tester.pumpAndSettle();
      expect((wire.written.last['request'] as Map)['model'], 'haiku');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('what is attached to the draft goes and comes with it, and '
        'history waits while a file uploads', (tester) async {
      Future<void> realIo() async {
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      _big(tester);
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('history'),
      ))!;
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/f1.txt');
      await tester.runAsync(() => file.writeAsString('notes'));
      final browser = _Browser()..holdUpload = Completer<void>();
      final (chat, wire) = await _chat();
      await tester.pumpWidget(
        _view(
          chat,
          files: browser,
          run: (_) async => '',
          pickFiles: () async => [(path: file.path, name: 'f1.txt')],
        ),
      );
      said(wire, 'first prompt');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byType(EditableText).first);
      await tester.tap(find.byKey(const ValueKey('attach-button')));
      await realIo();
      // Uploading: the box is left alone.
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), '');
      browser.holdUpload!.complete();
      await realIo();
      final draft = text(tester);
      expect(draft, contains('@.jeansh/uploads/'));
      final chip = find.byKey(const ValueKey('attach-f1.txt'));
      expect(chip, findsOneWidget);

      await type(tester, draft, 0);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), 'first prompt');
      expect(chip, findsNothing, reason: 'it is not the recalled prompt\'s');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(text(tester), draft);
      expect(chip, findsOneWidget);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('↑ on an empty box goes back through the prompts, ↓ forward, '
        'and past the newest the draft returns exactly', (tester) async {
      final (chat, _) = await open(tester);
      await tester.enterText(find.byType(EditableText).first, 'my draft');
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'my draft',
          selection: TextSelection.collapsed(offset: 0),
        ),
      );
      await tester.pump();
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), '/compact');
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(
        text(tester),
        'second prompt',
        reason:
            'the duplicate once, the '
            'notification not at all',
      );
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), 'first prompt');
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), 'first prompt', reason: 'the oldest is the end');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(text(tester), 'second prompt');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(text(tester), '/compact');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(text(tester), 'my draft', reason: 'the draft, as it was');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Esc restores the draft; Enter sends a recalled prompt, edited '
        'or not, as a new message', (tester) async {
      final (chat, wire) = await open(tester);
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), 'second prompt');
      await key(tester, LogicalKeyboardKey.escape);
      expect(text(tester), '');
      // Edit a recalled prompt, then send it.
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), 'first prompt');
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'first prompt, edited',
          selection: TextSelection.collapsed(offset: 20),
        ),
      );
      await tester.pump();
      await key(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        (wire.written.last['message'] as Map)['content'],
        'first prompt, edited',
      );
      expect(text(tester), '');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('↑ goes on into the agent\'s earlier sessions, what both hold '
        'once, and Esc brings the draft back', (tester) async {
      _big(tester);
      final asked = <String>[];
      final (chat, wire) = await _chat(
        prompts: (ws, tab) async {
          asked.add('$ws/$tab');
          return ['long ago', 'first prompt', 'second prompt'];
        },
      );
      await tester.pumpWidget(_view(chat));
      said(wire, 'first prompt');
      said(wire, 'second prompt');
      await tester.pump(const Duration(milliseconds: 200));
      expect(asked, ['w/p-main']);
      await tester.tap(find.byType(EditableText).first);
      await tester.enterText(find.byType(EditableText).first, 'my draft');
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'my draft',
          selection: TextSelection.collapsed(offset: 0),
        ),
      );
      await tester.pump();
      for (final want in ['second prompt', 'first prompt', 'long ago']) {
        await key(tester, LogicalKeyboardKey.arrowUp);
        expect(text(tester), want);
      }
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), 'long ago', reason: 'the oldest is the end');
      await key(tester, LogicalKeyboardKey.escape);
      expect(text(tester), 'my draft');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a helper that cannot say earlier prompts leaves this '
        'session\'s', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat(
        prompts: (_, _) async => throw StateError('older helper'),
      );
      await tester.pumpWidget(_view(chat));
      said(wire, 'only prompt');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byType(EditableText).first);
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), 'only prompt');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('⌥↑ is the pinned prompt\'s key, never history', (
      tester,
    ) async {
      final (chat, _) = await open(tester);
      Future<void> altUp() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await key(tester, LogicalKeyboardKey.arrowUp);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      }

      await altUp();
      expect(text(tester), '');
      await type(tester, 'one\ntwo', 2);
      await altUp();
      expect(text(tester), 'one\ntwo');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('↑ in the middle of a multi-line text only moves the caret', (
      tester,
    ) async {
      final (chat, _) = await open(tester);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'one\ntwo\nthree',
          selection: TextSelection.collapsed(offset: 10),
        ),
      );
      await tester.pump();
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), 'one\ntwo\nthree');
      // On the first line it is history.
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'one\ntwo\nthree',
          selection: TextSelection.collapsed(offset: 2),
        ),
      );
      await tester.pump();
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(text(tester), '/compact');
      // ↓ with nothing recalled is not history.
      await key(tester, LogicalKeyboardKey.escape);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(text(tester), 'one\ntwo\nthree');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('on a phone a button lists the prompts, newest first, and a '
        'tap puts one in the box', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(tester.view.reset);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      said(wire, 'first prompt');
      said(wire, 'second prompt');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const ValueKey('history-button')));
      await tester.pumpAndSettle();
      expect(find.text('PROMPT HISTORY'), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('history-0'))).dy,
        lessThan(tester.getTopLeft(find.byKey(const ValueKey('history-1'))).dy),
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('history-0')),
          matching: find.text('second prompt'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('history-1')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 500));
      expect(text(tester), 'first prompt');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('the prompt history card', () {
    void said(_Wire w, String text) => w.logged('user', {
      'by': 'mac',
      'message': {
        'type': 'user',
        'message': {'role': 'user', 'content': text},
      },
    });

    final card = find.byKey(const ValueKey('history-list'));
    Finder row(int i) => find.byKey(ValueKey('history-$i'));
    final title = find.text('PROMPT HISTORY');
    final below = find.byKey(const ValueKey('pick-card-fade-bottom'));
    final above = find.byKey(const ValueKey('pick-card-fade-top'));

    Rect box(WidgetTester tester) => tester.getRect(
      find
          .ancestor(
            of: find.byType(EditableText).first,
            matching: find.byWidgetPredicate(
              (w) => w is ListenableBuilder && w.key is GlobalKey,
            ),
          )
          .first,
    );

    Future<(AgentChat, _Wire)> open(
      WidgetTester tester, {
      required List<String> prompts,
      Size size = const Size(420, 900),
      double status = 0,
      double keyboard = 0,
      List<String>? earlier,
      bool show = true,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.view.padding = FakeViewPadding(top: status);
      tester.view.viewPadding = FakeViewPadding(top: status);
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      addTearDown(tester.view.reset);
      final (chat, wire) = await _chat(
        prompts: earlier == null ? null : (_, _) async => earlier,
      );
      await tester.pumpWidget(_view(chat));
      for (final p in prompts) {
        said(wire, p);
      }
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byType(EditableText).first);
      await tester.pump();
      if (show) {
        await tester.tap(find.byKey(const ValueKey('history-button')));
        await tester.pumpAndSettle();
      }
      return (chat, wire);
    }

    Future<void> done(WidgetTester tester, AgentChat chat) async {
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    }

    List<String> many(int n) => [for (var i = 1; i <= n; i++) 'prompt $i'];

    /// Rows that are whole inside the card.
    int whole(WidgetTester tester) {
      final r = tester.getRect(card).inflate(.5);
      var n = 0;
      for (var i = 0; i < 30 && row(i).evaluate().isNotEmpty; i++) {
        final one = tester.getRect(row(i));
        if (r.contains(one.topLeft) && r.contains(one.bottomRight)) n++;
      }
      return n;
    }

    testWidgets('one prompt is a short card over the box, in its width', (
      tester,
    ) async {
      final (chat, _) = await open(tester, prompts: many(1));
      final r = tester.getRect(card);
      final field = box(tester);
      expect(r.left, moreOrLessEquals(field.left, epsilon: .5));
      expect(r.right, moreOrLessEquals(field.right, epsilon: .5));
      expect(r.bottom, moreOrLessEquals(field.top - 8, epsilon: .5));
      expect(r.height, lessThan(120));
      expect(above, findsNothing);
      expect(below, findsNothing);
      // The page is dimmed, but only lightly.
      final dim = tester
          .widgetList<ModalBarrier>(find.byType(ModalBarrier))
          .last
          .color!;
      expect(dim.a, greaterThan(0));
      expect(dim.a, lessThan(.4));
      await done(tester, chat);
    });

    testWidgets('thirty prompts take 60 % of the window and scroll under the '
        'title, the edge with more beyond it fading', (tester) async {
      final (chat, _) = await open(tester, prompts: many(30));
      final r = tester.getRect(card);
      expect(r.height, moreOrLessEquals(540, epsilon: .5));
      final head = tester.getTopLeft(title);
      expect(above, findsNothing);
      expect(below, findsOneWidget);
      await tester.drag(row(3), const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(title), head, reason: 'the title stays');
      expect(tester.getRect(card), r);
      expect(above, findsOneWidget);
      expect(below, findsNothing);
      expect(tester.getRect(row(29)).bottom, lessThanOrEqualTo(r.bottom + .5));
      await done(tester, chat);
    });

    testWidgets('a short window gives three rows, and the card stays under '
        'the status bar', (tester) async {
      for (final height in const [420.0, 300.0]) {
        final (chat, _) = await open(
          tester,
          prompts: many(30),
          size: Size(420, height),
          status: 40,
        );
        final r = tester.getRect(card);
        expect(r.top, greaterThanOrEqualTo(48 - .5), reason: '$height');
        expect(r.bottom, lessThanOrEqualTo(height), reason: '$height');
        expect(whole(tester), greaterThanOrEqualTo(3), reason: '$height');
        await done(tester, chat);
      }
    });

    testWidgets('with the keyboard up it takes 60 % of what is left, three '
        'rows at least, and the keyboard stays', (tester) async {
      for (final (keyboard, height) in const [(300.0, 360.0), (500.0, null)]) {
        final (chat, _) = await open(
          tester,
          prompts: many(30),
          size: const Size(420, 900),
          status: 40,
          keyboard: keyboard,
        );
        final r = tester.getRect(card);
        if (height != null) {
          expect(r.height, moreOrLessEquals(height, epsilon: .5));
        }
        expect(whole(tester), greaterThanOrEqualTo(3), reason: '$keyboard');
        expect(r.top, greaterThanOrEqualTo(48 - .5));
        expect(r.bottom, lessThanOrEqualTo(900 - keyboard));
        final field = tester.widget<EditableText>(
          find.byType(EditableText).first,
        );
        expect(field.focusNode.hasFocus, isTrue, reason: 'the keyboard');

        // The keyboard going away leaves the card over the box.
        tester.view.viewInsets = FakeViewPadding.zero;
        await tester.pumpAndSettle();
        expect(
          tester.getRect(card).bottom,
          moreOrLessEquals(box(tester).top - 8, epsilon: .5),
        );
        await done(tester, chat);
      }
    });

    testWidgets(
      'it never covers the title bar',
      (tester) async {
        addTearDown(() => titleBar.value = (inset: 0, height: 0));
        for (final bar in const [28.0, 52.0]) {
          titleBar.value = (inset: 78, height: bar);
          final (chat, _) = await open(
            tester,
            prompts: many(30),
            size: const Size(420, 320),
          );
          expect(
            tester.getRect(card).top,
            greaterThanOrEqualTo(math.max(windowButtonsHeight, bar)),
          );
          await done(tester, chat);
        }
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.macOS,
        TargetPlatform.linux,
      }),
    );

    testWidgets(
      '↑ ↓ pick a row and keep it in sight, Enter takes it, Esc keeps the '
      'draft',
      (tester) async {
        final (chat, _) = await open(
          tester,
          prompts: many(30),
          size: const Size(420, 700),
          show: false,
        );
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'half written',
            selection: TextSelection.collapsed(offset: 12),
          ),
        );
        await tester.pump();
        String text() => tester
            .widget<EditableText>(find.byType(EditableText).first)
            .controller
            .text;
        Future<void> show() async {
          await tester.tap(find.byKey(const ValueKey('history-button')));
          await tester.pumpAndSettle();
        }

        Future<void> key(LogicalKeyboardKey k, [int times = 1]) async {
          for (var i = 0; i < times; i++) {
            await tester.sendKeyEvent(k);
            await tester.pumpAndSettle();
          }
        }

        await show();
        await key(LogicalKeyboardKey.escape);
        expect(card, findsNothing);
        expect(text(), 'half written');

        await show();
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        expect(card, findsNothing);
        expect(text(), 'half written');

        await show();
        // The draft row, then 30 … 1: twenty down is history-19.
        await key(LogicalKeyboardKey.arrowDown, 20);
        final r = tester.getRect(card).inflate(.5);
        expect(r.contains(tester.getRect(row(19)).bottomRight), isTrue);
        expect(r.contains(tester.getRect(row(19)).topLeft), isTrue);
        await key(LogicalKeyboardKey.arrowUp, 17);
        expect(r.contains(tester.getRect(row(2)).topLeft), isTrue);
        // Round the top to the last row.
        await key(LogicalKeyboardKey.arrowUp, 4);
        expect(r.contains(tester.getRect(row(29)).bottomRight), isTrue);
        await key(LogicalKeyboardKey.enter);
        expect(card, findsNothing);
        expect(text(), 'prompt 1');
        await done(tester, chat);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('the picked row is rounded, in from both edges, and the '
        'pointer picks', (tester) async {
      final (chat, _) = await open(tester, prompts: many(3));
      final picked = TermulPalette.paper.selection;
      Finder ink(int i) =>
          find.descendant(of: row(i), matching: find.byType(InkWell));
      BoxDecoration ground(int i) =>
          tester
                  .widget<DecoratedBox>(
                    find.descendant(
                      of: row(i),
                      matching: find.byType(DecoratedBox),
                    ),
                  )
                  .decoration
              as BoxDecoration;
      expect(ground(0).color, picked);
      expect(ground(0).borderRadius, isNot(BorderRadius.zero));
      final r = tester.getRect(card);
      expect(tester.getRect(ink(0)).left, greaterThanOrEqualTo(r.left + 6));
      expect(tester.getRect(ink(0)).right, lessThanOrEqualTo(r.right - 6));
      final mouse = await mouseAt(tester, Offset.zero);
      await mouse.moveTo(tester.getCenter(row(2)));
      await tester.pump();
      expect(ground(2).color, picked);
      expect(ground(0).color, isNull);
      await done(tester, chat);
    });

    testWidgets("a button's words are not history, here or in an earlier "
        'session', (tester) async {
      final (chat, _) = await open(
        tester,
        earlier: [
          'long ago',
          retryMessage('SendMessage(a)', AllowScope.once),
          retryMessage('Bash(x)\n`y`', AllowScope.project),
        ],
        prompts: [
          'mine',
          retryMessage('Bash(make x)', AllowScope.session),
          'The user now allows `this` — is what I read somewhere',
        ],
        show: false,
      );
      String text() => tester
          .widget<EditableText>(find.byType(EditableText).first)
          .controller
          .text;
      final walked = <String>[];
      for (var i = 0; i < 5; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        walked.add(text());
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: text(),
            selection: const TextSelection.collapsed(offset: 0),
          ),
        );
        await tester.pump();
      }
      expect(walked.toSet(), {
        'The user now allows `this` — is what I read somewhere',
        'mine',
        'long ago',
      });
      await tester.tap(find.byKey(const ValueKey('history-button')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: card,
          matching: find.textContaining('please retry it'),
        ),
        findsNothing,
      );
      expect(row(2), findsOneWidget);
      expect(row(3), findsNothing);
      await done(tester, chat);
    });

    testWidgets('a picture is said as Picture, after the words', (
      tester,
    ) async {
      final (chat, _) = await open(
        tester,
        prompts: [
          '[image1]',
          '[Image #1] [Image #2]',
          '[image1] what is this',
          'compare [image1] with\nthe board',
          'plain',
        ],
      );
      String said(int i) => tester
          .widget<Text>(
            find.descendant(of: row(i), matching: find.byType(Text)),
          )
          .data!;
      expect(said(0), 'plain');
      expect(said(1), 'compare with\nthe board · Picture');
      expect(said(2), 'what is this · Picture');
      expect(said(3), 'Picture');
      expect(said(4), 'Picture');
      // What is taken back is what was sent.
      await tester.tap(row(2));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText).first)
            .controller
            .text,
        '[image1] what is this',
      );
      await done(tester, chat);
    });
  });

  group('dictating', () {
    late FakeEngine here;
    late FakeEngine away;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      here = FakeEngine();
      away = FakeEngine(onDevice: false);
      dictationEnginesOverride = [here, away];
      dictationEngine.value = null;
    });
    tearDown(() {
      dictationEnginesOverride = null;
      dictationEngine.value = null;
    });

    Finder key(String name) => find.byKey(ValueKey(name));
    Finder button(String label) =>
        find.byWidgetPredicate((w) => w is TuiButton && w.label == label);
    String written(WidgetTester tester) =>
        tester.widget<EditableText>(find.byType(EditableText)).controller.text;
    TuiButton send(WidgetTester tester) =>
        tester.widget<TuiButton>(key('composer-send'));
    int chips(WidgetTester tester) => find.byType(InfoChip).evaluate().length;

    Future<(AgentChat, _Wire)> show(
      WidgetTester tester, {
      Size size = const Size(1200, 900),
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      await _settle(tester);
      return (chat, wire);
    }

    testWidgets('the first tap asks where, this device picked; after that it '
        'listens at once', (tester) async {
      final (chat, _) = await show(tester);
      await tester.tap(key('mic-button'));
      await _settle(tester);
      expect(key('dictation-chooser'), findsOneWidget);
      expect(
        find.descendant(
          of: key('dictation-engine-device'),
          matching: find.byIcon(Icons.radio_button_checked),
        ),
        findsOneWidget,
      );
      await tester.tap(button('Not now'));
      await _settle(tester);
      expect(here.sessions, isEmpty);
      expect(dictationEngine.value, isNull);

      await tester.tap(key('mic-button'));
      await _settle(tester);
      await tester.tap(key('dictation-engine-system'));
      await _settle(tester);
      await tester.tap(button('Continue'));
      await _settle(tester);
      expect(dictationEngine.value, 'system');
      expect(away.sessions, hasLength(1));
      expect(find.text('may leave device'), findsOneWidget);
      await tester.tap(key('dictation-stop'));
      await _settle(tester);

      await tester.tap(key('mic-button'));
      await _settle(tester);
      expect(key('dictation-chooser'), findsNothing);
      expect(away.sessions, hasLength(2));
      expect(here.sessions, isEmpty);
      await _close(tester, chat);
    });

    testWidgets('nothing is picked for the user where the only engine sends '
        'audio away', (tester) async {
      dictationEnginesOverride = [away];
      final (chat, _) = await show(tester);
      await tester.tap(key('mic-button'));
      await _settle(tester);
      expect(find.byIcon(Icons.radio_button_checked), findsNothing);
      expect(tester.widget<TuiButton>(button('Continue')).onPressed, isNull);
      await _close(tester, chat);
    });

    testWidgets('no engine, no mic', (tester) async {
      dictationEnginesOverride = [];
      final (chat, _) = await show(tester);
      expect(key('mic-button'), findsNothing);
      await _close(tester, chat);
    });

    testWidgets('while listening the box says so, the line stands for the mode '
        'and model, nothing sends, and stop puts the words at the cursor', (
      tester,
    ) async {
      dictationEngine.value = 'device';
      final (chat, wire) = await show(tester);
      final before = chips(tester);
      await tester.tap(key('mic-button'));
      await _settle(tester);
      expect(find.text('Listening…'), findsOneWidget);
      expect(key('dictation-meter'), findsOneWidget);
      expect(find.text('on device'), findsOneWidget);
      expect(chips(tester), before - 1);
      expect(send(tester).onPressed, isNull);
      here.session.heard.add(0.8);
      await tester.pump();

      await tester.enterText(find.byType(EditableText), 'fix');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(written(tester), 'fix');
      expect(send(tester).onPressed, isNull);

      here.reading = Completer();
      await tester.tap(key('dictation-stop'));
      await _settle(tester);
      await tester.enterText(find.byType(EditableText), '');
      await tester.pump();
      expect(find.text('Transcribing…'), findsOneWidget);
      await tester.tap(key('dictation-stop'));
      await tester.enterText(find.byType(EditableText), 'fix');
      here.reading!.complete();
      await _settle(tester);
      expect(written(tester), 'fix hello there');
      expect(chips(tester), before);
      expect(key('dictation-meter'), findsNothing);
      expect(send(tester).onPressed, isNotNull);
      expect(
        wire.written.where((l) => '$l'.contains('hello there')),
        isEmpty,
        reason: 'put in the box, not sent',
      );
      await _close(tester, chat);
    });

    testWidgets('in a turn, Stop stays the agent\'s; Esc ends dictation first, '
        'then the turn', (tester) async {
      dictationEngine.value = 'device';
      here.says = '';
      final (chat, wire) = await show(tester);
      _turn(wire);
      await _settle(tester);
      await tester.tap(key('mic-button'));
      await _settle(tester);
      await tester.enterText(find.byType(EditableText), 'and');
      await tester.pump();
      expect(key('composer-stop'), findsOneWidget);
      await tester.enterText(find.byType(EditableText), '');
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(here.session.finished, isTrue);
      expect(key('dictation-stop'), findsNothing);
      expect(_stops(wire), isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(_stops(wire), hasLength(1));
      await _close(tester, chat);
    });

    testWidgets('Esc ends dictation with no turn running, and is not taken '
        'while the words are read', (tester) async {
      dictationEngine.value = 'device';
      final (chat, _) = await show(tester);
      await tester.tap(key('mic-button'));
      await _settle(tester);
      here.reading = Completer();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      here.reading!.complete();
      await _settle(tester);
      expect(written(tester), 'hello there');
      await _close(tester, chat);
    });

    testWidgets('a refused microphone says how to allow it, and the mic is '
        'struck through', (tester) async {
      dictationEngine.value = 'device';
      here.refuse = const DictationDenied();
      final opened = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        dictationChannel,
        (call) async {
          opened.add(call.method);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          dictationChannel,
          null,
        ),
      );
      final (chat, _) = await show(tester);
      await tester.tap(key('mic-button'));
      await _settle(tester);
      expect(key('dictation-denied'), findsOneWidget);
      await tester.tap(button('Not now'));
      await _settle(tester);
      expect(opened, isEmpty);
      expect(find.byIcon(Icons.mic_off), findsOneWidget);
      expect(find.byTooltip('Microphone is off'), findsOneWidget);
      await tester.tap(key('mic-button'));
      await _settle(tester);
      await tester.tap(button('Open settings'));
      await _settle(tester);
      expect(opened, ['openSettings']);
      await _close(tester, chat);
    });

    testWidgets('a failure to listen is a toast', (tester) async {
      dictationEngine.value = 'device';
      here.refuse = const DictationFailed('No microphone.');
      final (chat, _) = await show(tester);
      await tester.tap(key('mic-button'));
      await _settle(tester);
      expect(find.text('No microphone.'), findsOneWidget);
      await _close(tester, chat);
    });

    testWidgets('a long press or a right click picks another engine, and '
        'leads to Settings', (tester) async {
      dictationEngine.value = 'device';
      final (chat, _) = await show(tester);
      expect(find.byTooltip('Dictate · On this device'), findsOneWidget);
      await tester.longPress(key('mic-button'));
      await _settle(tester);
      expect(key('dictation-menu'), findsOneWidget);
      expect(
        find.descendant(
          of: key('dictation-use-device'),
          matching: find.text('✓'),
        ),
        findsOneWidget,
      );
      await tester.tap(key('dictation-use-system'));
      await _settle(tester);
      expect(dictationEngine.value, 'system');

      await tester.tap(key('mic-button'), buttons: kSecondaryButton);
      await _settle(tester);
      await tester.tap(key('dictation-settings'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.byType(DictationOptions), findsOneWidget);
      await tester.tap(key('dictation-engine-device'));
      await tester.pumpAndSettle();
      expect(dictationEngine.value, 'device');
      await _close(tester, chat);
    });

    testWidgets('Settings marks the on-device engine until one is chosen, and '
        'says when there is none', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 900);
      addTearDown(tester.view.reset);
      Future<void> open() async {
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            theme: jeanshTheme(TermulPalette.paper),
            home: const SettingsPage(initialSection: 'dictation'),
          ),
        );
        await tester.pumpAndSettle();
      }

      dictationEnginesOverride = [away, here];
      await open();
      expect(
        find.descendant(
          of: key('dictation-engine-device'),
          matching: find.byIcon(Icons.radio_button_checked),
        ),
        findsOneWidget,
      );
      expect(dictationEngine.value, isNull);
      dictationEnginesOverride = [];
      await open();
      expect(
        find.text('This device has no speech recognition.'),
        findsOneWidget,
      );
    });

    testWidgets('a tab that goes out of sight stops listening and keeps the '
        'words', (tester) async {
      dictationEngine.value = 'device';
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 900);
      addTearDown(tester.view.reset);
      final (chat, _) = await _chat();
      Widget shown(bool visible) =>
          Visibility(visible: visible, maintainState: true, child: _view(chat));
      await tester.pumpWidget(shown(true));
      await _settle(tester);
      await tester.tap(key('mic-button'));
      await _settle(tester);
      await tester.pumpWidget(shown(false));
      await _settle(tester);
      expect(here.session.finished, isTrue);
      await tester.pumpWidget(shown(true));
      await _settle(tester);
      expect(written(tester), 'hello there');
      await _close(tester, chat);
    });

    testWidgets('a tab a panel is laid over stops listening', (tester) async {
      dictationEngine.value = 'device';
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 900);
      addTearDown(tester.view.reset);
      final (chat, _) = await _chat();
      final view = _view(chat);
      Widget shown(bool covered) => TuiCovered(covered: covered, child: view);
      await tester.pumpWidget(shown(false));
      await _settle(tester);
      await tester.tap(key('mic-button'));
      await _settle(tester);
      await tester.pumpWidget(shown(true));
      await _settle(tester);
      expect(here.session.finished, isTrue);
      await _close(tester, chat);
    });

    testWidgets('a phone has the mic too, and asks in a sheet', (tester) async {
      final (chat, _) = await show(tester, size: const Size(390, 800));
      await tester.tap(key('mic-button'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(key('dictation-chooser'), findsOneWidget);
      await tester.tap(button('Continue'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(here.sessions, hasLength(1));
      expect(find.text('Listening…'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _close(tester, chat);
    });
  });

  group('on a phone', () {
    Future<(AgentChat, _Wire)> phone(
      WidgetTester tester, {
      double width = 390,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(tester.view.reset);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      await tester.pump(const Duration(milliseconds: 100));
      return (chat, wire);
    }

    Future<void> done(WidgetTester tester, AgentChat chat) async {
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    }

    testWidgets('Return is a new line, where a wider window sends', (
      tester,
    ) async {
      TextInputAction action() => tester
          .widget<EditableText>(find.byType(EditableText))
          .textInputAction!;
      var (chat, _) = await phone(tester);
      expect(action(), TextInputAction.newline);
      await done(tester, chat);
      (chat, _) = await phone(tester, width: 900);
      expect(action(), TextInputAction.send);
      await done(tester, chat);
    });

    testWidgets('a tap on the folder or the machine says when they were set, '
        'and a tap elsewhere shuts it', (tester) async {
      final (chat, _) = await phone(tester);
      final note = find.textContaining(composerPlaceNote);
      expect(note, findsNothing);
      for (final place in ['composer-folder', 'composer-machine']) {
        await tester.tap(find.byKey(ValueKey(place)));
        await tester.pump(const Duration(milliseconds: 300));
        expect(note, findsOneWidget, reason: place);
        await tester.tapAt(const Offset(200, 200));
        await tester.pumpAndSettle();
        expect(note, findsNothing, reason: place);
      }
      await done(tester, chat);
    });

    testWidgets("the ring's card compacts, and not while a turn runs", (
      tester,
    ) async {
      final (chat, wire) = await phone(tester);
      final compact = find.byWidgetPredicate(
        (w) => w is TuiButton && w.label == 'Compact now',
      );
      Future<TuiButton> card() async {
        await tester.tap(find.byKey(const ValueKey('info-chip')));
        // The sheet slides up: a frame to start it, one to end it.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        return tester.widget<TuiButton>(compact);
      }

      expect((await card()).onPressed, isNotNull);
      await tester.tap(compact);
      await tester.pump(const Duration(milliseconds: 500));
      expect(jsonEncode(wire.written.last), contains('/compact'));
      _turn(wire);
      await tester.pump(const Duration(milliseconds: 200));
      expect((await card()).onPressed, isNull);
      await tester.tapAt(const Offset(5, 5));
      await tester.pump(const Duration(milliseconds: 500));
      await done(tester, chat);
    });
  });

  group('the message box wraps and grows', () {
    EditableTextState field(WidgetTester tester) =>
        tester.state<EditableTextState>(find.byType(EditableText));

    ScrollableState inner(WidgetTester tester) => tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(TextField),
            matching: find.byType(Scrollable),
          )
          .first,
    );

    double height(WidgetTester tester) =>
        tester.getSize(find.byType(EditableText)).height;

    testWidgets('a long line wraps and never scrolls sideways; the box grows a '
        'line at a time to ten, then scrolls up and down inside', (
      tester,
    ) async {
      _big(tester);
      final (chat, _) = await _chat();
      await tester.pumpWidget(_view(chat));
      await tester.tap(find.byType(EditableText));
      await tester.pump();
      final one = height(tester);
      await tester.enterText(find.byType(EditableText), 'word ' * 120);
      await tester.pump(const Duration(milliseconds: 200));
      final sc = inner(tester);
      expect(field(tester).widget.maxLines, composerMaxLines);
      expect(height(tester), greaterThan(one), reason: 'wrapped, so taller');
      expect(
        tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.byType(TextField),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .axisDirection,
        AxisDirection.down,
        reason: 'never sideways',
      );
      expect(sc.position.axis, Axis.vertical);

      final heights = <int, double>{};
      for (final n in [1, 2, 3, 9, 10, 11, 14]) {
        await tester.enterText(
          find.byType(EditableText),
          List.generate(n, (i) => 'line $i').join('\n'),
        );
        await tester.pump(const Duration(milliseconds: 100));
        heights[n] = height(tester);
      }
      expect(heights[1], one);
      expect(heights[2]!, greaterThan(heights[1]!));
      expect(heights[3]!, greaterThan(heights[2]!));
      expect(heights[10]!, greaterThan(heights[9]!));
      expect(heights[11], heights[10], reason: 'stops at ten lines');
      expect(heights[14], heights[10]);
      // Past ten, the text scrolls inside.
      expect(inner(tester).position.maxScrollExtent, greaterThan(0));
      expect(inner(tester).position.axis, Axis.vertical);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Enter sends, Shift+Enter is a new line, a pasted block keeps '
        'its newlines', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      await tester.tap(find.byType(EditableText));
      await tester.pump();
      await tester.enterText(find.byType(EditableText), 'first');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(wire.written, isEmpty, reason: 'Shift+Enter sends nothing');
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        'first\n',
      );
      await tester.enterText(find.byType(EditableText), 'one\n\n  two\nthree');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 100));
      expect(wire.written.single['message']['content'], 'one\n\n  two\nthree');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('attachments: left, previewed, and three at most', () {
    Future<void> realIo(WidgetTester tester) async {
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<List<({String path, String name})>> texts(
      WidgetTester tester,
      int n, {
      List<int>? bytes,
    }) async {
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('preview'),
      );
      addTearDown(() => dir!.delete(recursive: true));
      final out = <({String path, String name})>[];
      for (var i = 1; i <= n; i++) {
        final f = File('${dir!.path}/f$i.txt');
        await tester.runAsync(
          () => f.writeAsBytes(bytes ?? 'line one of $i\nline two\n'.codeUnits),
        );
        out.add((path: f.path, name: 'f$i.txt'));
      }
      return out;
    }

    Future<void> attach(
      WidgetTester tester,
      AgentChat chat,
      List<({String path, String name})> files, {
      _Browser? browser,
    }) async {
      await tester.pumpWidget(
        _view(
          chat,
          files: browser ?? _Browser(),
          run: (_) async => '',
          pickFiles: () async => files,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('attach-button')));
      await realIo(tester);
    }

    testWidgets('tiles sit in the box, in line with the words, and a tap on '
        'one opens the text of the file read-only; the ✕ does not', (
      tester,
    ) async {
      _big(tester);
      final (chat, _) = await _chat();
      await attach(tester, chat, await texts(tester, 1));
      final chip = find.byKey(const ValueKey('attach-f1.txt'));
      expect(chip, findsOneWidget);
      final box = tester.getRect(find.byKey(const ValueKey('composer-box')));
      final words = tester.getRect(find.byType(EditableText));
      expect(box.contains(tester.getRect(chip).bottomRight), isTrue);
      expect(
        tester.getTopLeft(chip).dx,
        words.left,
        reason: 'tile x = words x',
      );
      expect(tester.getRect(chip).bottom, lessThanOrEqualTo(words.top));
      // The ✕ takes it out and shows no preview.
      await tester.tap(find.byTooltip('Remove f1.txt'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('file-preview')), findsNothing);
      expect(chip, findsNothing);
      await tester.tap(find.byKey(const ValueKey('attach-button')));
      await realIo(tester);
      await tester.tap(find.byKey(const ValueKey('attach-f1.txt')));
      await realIo(tester);
      expect(find.byKey(const ValueKey('file-preview')), findsOneWidget);
      expect(
        find.textContaining('line one of 1', findRichText: true),
        findsOneWidget,
      );
      // Esc closes it.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('file-preview')), findsNothing);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a file that is no text shows its name, size, type and where '
        'it went', (tester) async {
      _big(tester);
      final (chat, _) = await _chat();
      await attach(
        tester,
        chat,
        await texts(tester, 1, bytes: [0, 1, 2, 3, 0, 255]),
      );
      await tester.tap(find.byKey(const ValueKey('attach-f1.txt')));
      await realIo(tester);
      expect(find.byKey(const ValueKey('file-info')), findsOneWidget);
      expect(find.text('6 B'), findsWidgets);
      expect(find.text('txt file'), findsWidgets);
      expect(find.textContaining('.jeansh/uploads/'), findsWidgets);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a picture chip opens the viewer; Esc closes it', (
      tester,
    ) async {
      _big(tester);
      final (chat, _) = await _chat();
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('p'),
      );
      addTearDown(() => dir!.delete(recursive: true));
      final shot = File('${dir!.path}/s.png');
      await tester.runAsync(() => shot.writeAsBytes(base64Decode(_px)));
      await tester.pumpWidget(
        _view(chat, pickFiles: () async => [(path: shot.path, name: 's.png')]),
      );
      await tester.tap(find.byKey(const ValueKey('attach-button')));
      await realIo(tester);
      await tester.tap(find.byKey(const ValueKey('attach-image1')));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('picture-viewer')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('picture-viewer')), findsNothing);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('five attachments are three chips and "+2 more"; the list '
        'rows preview, their ✕ takes one out, and the +N goes at three', (
      tester,
    ) async {
      _big(tester);
      final (chat, _) = await _chat();
      await attach(tester, chat, await texts(tester, 5));
      for (final n in [1, 2, 3]) {
        expect(find.byKey(ValueKey('attach-f$n.txt')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('attach-f4.txt')), findsNothing);
      expect(find.byKey(const ValueKey('attach-f5.txt')), findsNothing);
      expect(find.text('+2 more'), findsOneWidget);
      // Three chips and the +N are one row from the left.
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('attach-f1.txt'))).dx,
        tester.getRect(find.byType(EditableText)).left,
      );

      await tester.tap(find.byKey(const ValueKey('attach-more')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('ATTACHMENTS'), findsOneWidget);
      expect(find.byKey(const ValueKey('attach-row-f4.txt')), findsOneWidget);
      expect(find.byKey(const ValueKey('attach-row-f5.txt')), findsOneWidget);
      expect(find.byKey(const ValueKey('attach-row-f3.txt')), findsNothing);

      // ✕ in the list: one less, no preview, the count follows.
      await tester.tap(find.byKey(const ValueKey('attach-row-remove-f4.txt')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('file-preview')), findsNothing);
      expect(find.byKey(const ValueKey('attach-row-f4.txt')), findsNothing);
      // f5 moved up into the third place? No: f1 f2 f3 stay, f5 is the rest.
      expect(find.text('+1 more'), findsOneWidget);

      // A row opens the same preview as a chip.
      await tester.tap(find.byKey(const ValueKey('attach-row-f5.txt')));
      await realIo(tester);
      expect(find.byKey(const ValueKey('file-preview')), findsOneWidget);
      expect(
        find.textContaining('line one of 5', findRichText: true),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));

      // Take the last of the rest out from the list: it closes, no +N.
      await tester.tap(find.byKey(const ValueKey('attach-more')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('attach-row-remove-f5.txt')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('ATTACHMENTS'), findsNothing);
      expect(find.byKey(const ValueKey('attach-more')), findsNothing);
      expect(find.byKey(const ValueKey('attach-f3.txt')), findsOneWidget);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('in the list the pointer marks the row Enter opens', (
      tester,
    ) async {
      _big(tester);
      final (chat, _) = await _chat();
      await attach(tester, chat, await texts(tester, 5));
      await tester.tap(find.byKey(const ValueKey('attach-more')));
      await tester.pump(const Duration(milliseconds: 300));
      final row = find.byKey(const ValueKey('attach-row-f5.txt'));
      bool marked(String name) =>
          tester
              .widget<Container>(
                find
                    .descendant(
                      of: find.byKey(ValueKey('attach-row-$name')),
                      matching: find.byType(Container),
                    )
                    .first,
              )
              .color !=
          null;
      final mouse = await mouseAt(tester, Offset.zero);
      await mouse.moveTo(tester.getCenter(row));
      await tester.pump();
      expect(marked('f4.txt'), isFalse);
      expect(marked('f5.txt'), isTrue);
      expect(
        tester
            .widget<InkWell>(
              find.descendant(of: row, matching: find.byType(InkWell)).first,
            )
            .hoverColor,
        Colors.transparent,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await realIo(tester);
      expect(find.byKey(const ValueKey('file-preview')), findsOneWidget);
      expect(
        find.textContaining('line one of 5', findRichText: true),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('in the list ↓ and Enter open the row marked; Esc closes it', (
      tester,
    ) async {
      _big(tester);
      final (chat, _) = await _chat();
      await attach(tester, chat, await texts(tester, 5));
      await tester.tap(find.byKey(const ValueKey('attach-more')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await realIo(tester);
      expect(find.byKey(const ValueKey('file-preview')), findsOneWidget);
      expect(
        find.textContaining('line one of 5', findRichText: true),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('attach-more')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('ATTACHMENTS'), findsNothing);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    // #1131: what goes up from the box is a transfer like any other.
    testWidgets('a file on its way up shows its percent and a bar on its '
        'tile, and is a transfer', (tester) async {
      _big(tester);
      addTearDown(transfers.clearFinished);
      final browser = _Browser()..holdUpload = Completer<void>();
      final (chat, _) = await _chat();
      await attach(tester, chat, await texts(tester, 1), browser: browser);
      final tile = find.byKey(const ValueKey('attach-f1.txt'));
      Finder onTile(Finder matching) =>
          find.descendant(of: tile, matching: matching);
      expect(transfers.items.first.name, 'f1.txt');
      expect(transfers.items.first.direction, TransferDirection.upload);
      expect(transfers.items.first.state, TransferState.running);
      double? value() => tester
          .widget<TuiProgressBar>(onTile(find.byType(TuiProgressBar)))
          .value;
      // The size not known yet: a bar with no percent.
      expect(onTile(find.textContaining('%')), findsNothing);
      expect(value(), isNull);
      await realIo(tester);
      browser.progress!(1, 2);
      await tester.pump();
      expect(onTile(find.text('50%')), findsOneWidget);
      expect(value(), .5);
      expect(onTile(find.textContaining('uploading')), findsNothing);
      browser.holdUpload!.complete();
      await realIo(tester);
      expect(transfers.items.first.state, TransferState.done);
      expect(onTile(find.byType(TuiProgressBar)), findsNothing);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        contains('@.jeansh/uploads/'),
      );
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('the ✕ of a file on its way up cancels the upload, and a '
        'send that waited for it does not go', (tester) async {
      _big(tester);
      addTearDown(transfers.clearFinished);
      final browser = _Browser()..holdUpload = Completer<void>();
      final (chat, wire) = await _chat();
      await attach(tester, chat, await texts(tester, 1), browser: browser);
      await tester.enterText(find.byType(EditableText), 'read it');
      final before = wire.written.length;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.tap(find.byTooltip('Cancel upload of f1.txt'));
      await realIo(tester);
      expect(browser.cancelled, 1);
      expect(browser.uploaded, isEmpty);
      expect(transfers.items.first.state, TransferState.cancelled);
      expect(find.byKey(const ValueKey('attach-f1.txt')), findsNothing);
      expect(wire.written, hasLength(before));
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        'read it',
      );
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a message sent after the ✕, while the upload is still '
        'stopping, goes', (tester) async {
      _big(tester);
      addTearDown(transfers.clearFinished);
      final browser = _Browser()
        ..holdUpload = Completer<void>()
        ..holdStop = Completer<void>();
      final (chat, wire) = await _chat();
      await attach(tester, chat, await texts(tester, 1), browser: browser);
      await tester.tap(find.byTooltip('Cancel upload of f1.txt'));
      await tester.pump();
      await tester.enterText(find.byType(EditableText), 'read it');
      final before = wire.written.length;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(wire.written, hasLength(before), reason: 'it waits for the stop');
      browser.holdStop!.complete();
      await realIo(tester);
      expect(wire.written.length, greaterThan(before));
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        isEmpty,
      );
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('cancelled from the bar or the Transfers page, a send that '
        'waited for it says it did not go', (tester) async {
      _big(tester);
      addTearDown(transfers.clearFinished);
      final browser = _Browser()..holdUpload = Completer<void>();
      final (chat, wire) = await _chat();
      await attach(tester, chat, await texts(tester, 1), browser: browser);
      await tester.enterText(find.byType(EditableText), 'read it');
      final before = wire.written.length;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      transfers.cancel(transfers.items.first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.text('Not sent: the upload of f1.txt was cancelled.'),
        findsOneWidget,
      );
      expect(wire.written, hasLength(before));
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        'read it',
      );
      await tester.pump(const Duration(seconds: 6));
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('cancelled from elsewhere, the chip goes with it', (
      tester,
    ) async {
      _big(tester);
      addTearDown(transfers.clearFinished);
      final browser = _Browser()..holdUpload = Completer<void>();
      final (chat, _) = await _chat();
      await attach(tester, chat, await texts(tester, 1), browser: browser);
      transfers.cancel(transfers.items.first);
      await realIo(tester);
      expect(find.byKey(const ValueKey('attach-f1.txt')), findsNothing);
      expect(browser.uploaded, isEmpty);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a file that did not go up stays on its tile with Try again', (
      tester,
    ) async {
      _big(tester);
      addTearDown(transfers.clearFinished);
      final browser = _Browser()..failWith = 'no room';
      final (chat, wire) = await _chat();
      await attach(tester, chat, await texts(tester, 1), browser: browser);
      final tile = find.byKey(const ValueKey('attach-f1.txt'));
      expect(tile, findsOneWidget);
      expect(
        find.descendant(of: tile, matching: find.text('no room')),
        findsOneWidget,
      );
      expect(transfers.items.first.state, TransferState.failed);
      await tester.enterText(find.byType(EditableText), 'read it');
      final before = wire.written.length;
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(seconds: 6));
      expect(wire.written, hasLength(before));

      browser.failWith = null;
      await tester.tap(find.text('Try again'));
      await realIo(tester);
      expect(browser.uploaded, hasLength(1));
      expect(find.text('Try again'), findsNothing);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        startsWith('read it @.jeansh/uploads/'),
      );
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('on a phone the rest is a bottom sheet', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(420, 900);
      addTearDown(tester.view.reset);
      final (chat, _) = await _chat();
      await attach(tester, chat, await texts(tester, 4));
      await tester.tap(find.byKey(const ValueKey('attach-more')));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('ATTACHMENTS'), findsOneWidget);
      expect(find.byKey(const ValueKey('attach-row-f4.txt')), findsOneWidget);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'pictures a message was too big to carry are asked of the host: two '
      'thumbnails, each opening large; one no longer kept says so',
      (tester) async {
        final phone = defaultTargetPlatform == TargetPlatform.android;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = phone
            ? const Size(420, 900)
            : const Size(1200, 900);
        addTearDown(tester.view.reset);
        final asked = <String>[];
        var updates = 0;
        final (chat, wire) = await _chat(
          pictures: (ref) async {
            asked.add(ref);
            if (ref == 'gone') throw StateError('no longer kept');
            if (ref == 'old') {
              throw const AgentCliException(
                'older',
                code: AgentCliException.helperTooOld,
              );
            }
            return base64Decode(_px);
          },
        );
        await tester.pumpWidget(_view(chat, onUpdateNeeded: () => updates++));
        void sent(List<String> refs) => wire.logged('user', {
          'by': 'mac',
          'message': {
            'type': 'user',
            'message': {
              'role': 'user',
              'content': [
                for (final ref in refs)
                  {
                    'type': 'image',
                    'source': {
                      'type': 'base64',
                      'media_type': 'image/png',
                      'data': '',
                      'omitted': true,
                      'ref': ref,
                    },
                  },
                {'type': 'text', 'text': 'look'},
              ],
            },
          },
        });
        sent(['one', 'two']);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.textContaining('not shown here'), findsNothing);
        for (final name in ['image1', 'image2']) {
          expect(
            find.descendant(
              of: find.byKey(ValueKey('attach-$name')),
              matching: find.byType(Image),
            ),
            findsOneWidget,
          );
        }
        expect(asked, ['one', 'two'], reason: 'each asked for once');
        await tester.tap(find.byKey(const ValueKey('attach-image2')));
        // A page is offstage on its first frame: a second shows it.
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        // A dialog over a window, the whole screen on a phone.
        expect(find.byType(PictureView), findsOneWidget);
        if (phone) {
          await tester.tap(find.byTooltip('Close'));
        } else {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        }
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(PictureView), findsNothing);

        sent(['gone', 'old']);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('no longer kept'), findsNWidgets(2));
        expect(updates, 0);
        await tester.tap(find.text('no longer kept').last);
        await tester.pump(const Duration(milliseconds: 200));
        expect(updates, 1, reason: 'an older helper offers the reload');
        chat.dispose();
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 10));
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.macOS,
        TargetPlatform.android,
      }),
    );

    // A connection out of channels refuses the read; the host has the file.
    testWidgets('a picture whose read is refused is asked for again, and is '
        'never called gone: a tap loads and opens it', (tester) async {
      _big(tester);
      var asked = 0, refused = 2;
      final (chat, wire) = await _chat(
        reconnectDelay: const Duration(seconds: 1),
        pictures: (ref) async {
          asked++;
          if (refused-- > 0) throw StateError('open failed');
          return base64Decode(_px);
        },
      );
      await tester.pumpWidget(_view(chat));
      void sent(String ref) => wire.logged('user', {
        'by': 'mac',
        'message': {
          'type': 'user',
          'message': {
            'role': 'user',
            'content': [
              {
                'type': 'image',
                'source': {'data': '', 'omitted': true, 'ref': ref},
              },
              {'type': 'text', 'text': 'look'},
            ],
          },
        },
      });
      Future<void> wait([int seconds = 1]) async {
        for (var i = 0; i < seconds * 4; i++) {
          await tester.pump(const Duration(milliseconds: 250));
        }
      }

      // Refused twice, got the third time, with no tap.
      sent('one');
      await wait(5);
      expect(asked, 3);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('attach-image1')),
          matching: find.byType(Image),
        ),
        findsOneWidget,
      );

      // Refused every time: said as not loaded, and not asked for on its own.
      asked = 0;
      refused = 100;
      sent('two');
      await wait(5);
      expect(asked, 3);
      expect(find.text('tap to load again'), findsOneWidget);
      expect(find.text('no longer kept'), findsNothing);

      await tester.tap(find.text('tap to load again'));
      await wait(5);
      expect(asked, 6);
      expect(
        find.text('Picture not loaded from the host. Tap it to try again.'),
        findsOneWidget,
      );
      expect(find.byType(PictureView), findsNothing);
      await wait(8);

      refused = 0;
      await tester.tap(find.text('tap to load again'));
      await wait(2);
      expect(asked, 7);
      expect(find.byType(PictureView), findsOneWidget);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('a sent message shows its pictures as tiles in its bubble, '
        'above the words, and its files above the bubble', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final browser = _Browser()
        ..texts['/srv/svc/.jeansh/uploads/aa-notes.txt'] = 'remote words\nmore';
      await tester.pumpWidget(_view(chat, files: browser));
      Map<String, dynamic> block() => {
        'type': 'image',
        'source': {'type': 'base64', 'media_type': 'image/png', 'data': _px},
      };
      wire.relay('user', {
        'by': 'mac',
        'message': {
          'type': 'user',
          'message': {
            'role': 'user',
            'content': [
              block(),
              block(),
              block(),
              block(),
              {
                'type': 'text',
                'text': 'see @.jeansh/uploads/aa-notes.txt please',
              },
            ],
          },
        },
      });
      await tester.pump(const Duration(milliseconds: 200));
      final tile = find.byKey(const ValueKey('attach-image1'));
      final bubble = find.byType(TuiChatBubble);
      expect(find.descendant(of: bubble, matching: tile), findsOneWidget);
      expect(find.byKey(const ValueKey('attach-image3')), findsOneWidget);
      expect(find.byKey(const ValueKey('attach-image4')), findsNothing);
      expect(find.text('+1 more'), findsOneWidget);
      final words = find.descendant(
        of: bubble,
        matching: find.textContaining('see', findRichText: true),
      );
      expect(
        tester.getTopLeft(words.last).dy,
        greaterThan(tester.getBottomLeft(tile).dy),
      );
      final file = find.byKey(const ValueKey('attach-aa-notes.txt'));
      expect(find.descendant(of: bubble, matching: file), findsNothing);
      expect(
        find.byTooltip('Remove image1'),
        findsNothing,
        reason: 'a sent message cannot be taken back',
      );

      // Two frames: a route starts to leave on the first.
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
      }

      bool enabled(String tooltip) =>
          tester
              .widget<IconButton>(
                find.ancestor(
                  of: find.byTooltip(tooltip),
                  matching: find.byType(IconButton),
                ),
              )
              .onPressed !=
          null;
      await tester.tap(find.byKey(const ValueKey('attach-image2')));
      await settle();
      expect(find.byKey(const ValueKey('picture-viewer')), findsOneWidget);
      expect(find.text('image2 · 2 of 4'), findsOneWidget);
      expect(find.byType(PictureView), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await settle();
      expect(find.text('image1 · 1 of 4'), findsOneWidget);
      expect(enabled('Previous picture'), isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await settle();
      expect(find.text('image1 · 1 of 4'), findsOneWidget);
      for (var i = 0; i < 4; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await settle();
      }
      expect(find.text('image4 · 4 of 4'), findsOneWidget);
      expect(enabled('Next picture'), isFalse);
      await tester.tap(find.byTooltip('Previous picture'));
      await settle();
      expect(find.text('image3 · 3 of 4'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle();
      expect(find.byKey(const ValueKey('picture-viewer')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('attach-image1')));
      await settle();
      await tester.tap(find.byTooltip('Close'));
      await settle();
      expect(find.byKey(const ValueKey('picture-viewer')), findsNothing);

      // A phone: the whole screen, turned by swiping, with no arrows.
      tester.view.physicalSize =
          const Size(420, 900) * tester.view.devicePixelRatio;
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byKey(const ValueKey('attach-image1')));
      await settle();
      expect(find.byKey(const ValueKey('picture-viewer')), findsNothing);
      expect(find.text('image1 · 1 of 4'), findsOneWidget);
      expect(find.byTooltip('Next picture'), findsNothing);
      final picture = find.byKey(const ValueKey('gallery-picture'));
      expect(tester.getSize(picture).width, 420);
      Future<void> swipe(Offset by) async {
        await tester.drag(picture, by);
        await settle();
      }

      await swipe(const Offset(-200, 0));
      expect(find.text('image2 · 2 of 4'), findsOneWidget);
      await swipe(const Offset(0, -200));
      await swipe(const Offset(-30, 0));
      expect(find.text('image2 · 2 of 4'), findsOneWidget);
      await swipe(const Offset(200, 0));
      expect(find.text('image1 · 1 of 4'), findsOneWidget);
      await swipe(const Offset(200, 0));
      expect(find.text('image1 · 1 of 4'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await settle();
      expect(find.text('image1 · 1 of 4'), findsNothing);

      _big(tester);
      await tester.pump(const Duration(milliseconds: 500));

      // The file is its own chip; it opens the text read from the host.
      await tester.tap(file);
      await realIo(tester);
      expect(find.byKey(const ValueKey('file-preview')), findsOneWidget);
      expect(
        find.textContaining('remote words', findRichText: true),
        findsOneWidget,
      );
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('the composer takes pictures, files and @', () {
    // Files are real IO, which finishes on the real event loop and is picked
    // up by the fake one a pump later, once for every step of the chain.
    Future<void> realIo(WidgetTester tester) async {
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<File> png(WidgetTester tester, String name) async {
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('attach'),
      );
      addTearDown(() => dir!.delete(recursive: true));
      final bytes = await tester.runAsync(() async {
        final rec = ui.PictureRecorder();
        ui.Canvas(rec).drawRect(
          const ui.Rect.fromLTWH(0, 0, 40, 30),
          ui.Paint()..color = const ui.Color(0xFF3366AA),
        );
        final image = await rec.endRecording().toImage(40, 30);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        return data!.buffer.asUint8List();
      });
      final f = File('${dir!.path}/$name');
      await tester.runAsync(() => f.writeAsBytes(bytes!));
      return f;
    }

    Future<File> blob(WidgetTester tester, String name, int size) async {
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('attach'),
      );
      addTearDown(() => dir!.delete(recursive: true));
      final f = File('${dir!.path}/$name');
      await tester.runAsync(() => f.writeAsBytes(Uint8List(size)));
      return f;
    }

    testWidgets('typing @ lists the project\'s files, narrows, and Enter puts '
        'one in the text; a folder leaves the list open', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final asked = <String>[];
      await tester.pumpWidget(
        _view(
          chat,
          run: (c) async {
            asked.add(c);
            return 'README.md\nlib/\nlib/main.dart\nlib/src/\n'
                'lib/src/domain.dart\n';
          },
        ),
      );
      await tester.enterText(find.byType(EditableText), 'look at @ma');
      await tester.pump(const Duration(milliseconds: 100));
      expect(asked.single, contains("files --cwd '/srv/svc'"));
      expect(
        find.byKey(const ValueKey('mention-lib/main.dart')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('mention-README.md')), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 100));
      EditableText field() =>
          tester.widget<EditableText>(find.byType(EditableText));
      expect(field().controller.text, 'look at @lib/main.dart ');
      expect(find.byKey(const ValueKey('mention-list')), findsNothing);
      expect(wire.written, isEmpty, reason: 'picking sends nothing');

      // A folder is put in and the list goes on into it.
      field().controller.value = const TextEditingValue(
        text: '@li',
        selection: TextSelection.collapsed(offset: 3),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump(const Duration(milliseconds: 100));
      expect(field().controller.text, '@lib/src/');
      expect(
        find.byKey(const ValueKey('mention-lib/src/domain.dart')),
        findsOneWidget,
      );
      expect(asked.length, 1, reason: 'the list is read once');

      // Escape closes it; the text stays.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byKey(const ValueKey('mention-list')), findsNothing);
      expect(field().controller.text, '@lib/src/');
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a pointer at rest leaves the arrows their file, and a moved '
        'one takes the highlight', (tester) async {
      _big(tester);
      final (chat, _) = await _chat();
      await tester.pumpWidget(
        _view(chat, run: (_) async => 'a.dart\nb.dart\nc.dart\n'),
      );
      await tester.enterText(find.byType(EditableText), '@');
      await tester.pump(const Duration(milliseconds: 100));
      List<String> lit() => [
        for (final row in tester.widgetList<TuiMenuRow>(
          find.byType(TuiMenuRow),
        ))
          if (row.lit) row.label,
      ];
      final at = tester.getCenter(find.byKey(const ValueKey('mention-c.dart')));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: at);
      addTearDown(mouse.removePointer);
      await tester.pump();
      expect(lit(), ['a.dart']);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(lit(), ['b.dart']);
      await mouse.moveBy(const Offset(3, 0));
      await tester.pump();
      expect(lit(), ['c.dart']);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a failed listing says so and sends nothing', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(
        _view(chat, run: (_) async => throw StateError('no agent')),
      );
      await tester.enterText(find.byType(EditableText), '@a');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('Could not list the files'), findsOneWidget);
      expect(wire.written, isEmpty);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an attached picture is a thumbnail; Send writes an image '
        'block ahead of the words; it can be taken out', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final shot = await png(tester, 'shot.png');
      await tester.pumpWidget(
        _view(
          chat,
          pickFiles: () async => [(path: shot.path, name: 'shot.png')],
        ),
      );
      await tester.tap(find.byKey(const ValueKey('attach-button')));
      await realIo(tester);
      expect(find.byKey(const ValueKey('attach-image1')), findsOneWidget);
      expect(find.textContaining('shot.png'), findsOneWidget);

      // Removed, it is gone and Send has nothing.
      await tester.tap(find.byTooltip('Remove image1'));
      await tester.pump();
      expect(find.byKey(const ValueKey('attach-image1')), findsNothing);
      await tester.tap(find.byTooltip('Attach a file or picture'));
      await realIo(tester);
      await tester.enterText(
        find.byType(EditableText),
        '[image1] what is this?',
      );
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump(const Duration(milliseconds: 100));
      final line = wire.written.single;
      final content = (line['message'] as Map)['content'] as List;
      expect((content[0] as Map)['type'], 'image');
      expect(((content[0] as Map)['source'] as Map)['media_type'], 'image/png');
      expect((content[1] as Map)['text'], '[image1] what is this?');
      expect(
        find.byKey(const ValueKey('attach-image1')),
        findsNothing,
        reason: 'sent, so the strip is empty',
      );
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a picture on the clipboard is attached by Ctrl+V; text is '
        'pasted as it always was', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final shot = await png(tester, 'clip.png');
      var has = true;
      await tester.pumpWidget(
        _view(
          chat,
          clipboardPicture: () async =>
              has ? (path: shot.path, name: 'clip.png') : null,
        ),
      );
      await tester.tap(find.byType(EditableText));
      await tester.pump();
      Future<void> paste() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await realIo(tester);
      }

      await paste();
      expect(find.byKey(const ValueKey('attach-image1')), findsOneWidget);
      has = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => call.method == 'Clipboard.getData'
            ? <String, Object?>{'text': 'pasted words'}
            : null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await paste();
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        '[image1] pasted words',
      );
      expect(wire.written, isEmpty);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('context menu on message box has Cut, Copy, Paste, Select all '
        'and Paste attaches a clipboard picture like Ctrl+V / ⌘V', (
      tester,
    ) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final shot = await png(tester, 'menu-clip.png');
      var has = true;
      await tester.pumpWidget(
        _view(
          chat,
          clipboardPicture: () async =>
              has ? (path: shot.path, name: 'menu-clip.png') : null,
        ),
      );

      // Empty message box: right-click opens menu with Cut/Copy/Select all
      // greyed out and Paste enabled; tapping Paste attaches the picture.
      await tester.tapAt(
        tester.getCenter(find.byType(EditableText)),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(find.byType(TuiTextMenu), findsOneWidget);
      for (final (label, shortcut, enabled) in [
        ('Cut', '⌘X', false),
        ('Copy', '⌘C', false),
        ('Paste', '⌘V', true),
        ('Select all', '⌘A', false),
      ]) {
        final row = tester.widget<TuiMenuRow>(
          find.ancestor(
            of: find.text(label),
            matching: find.byType(TuiMenuRow),
          ),
        );
        expect(row.shortcut, shortcut, reason: label);
        expect(row.enabled, enabled, reason: label);
      }

      await tester.tap(find.text('Paste'));
      await realIo(tester);
      expect(find.byType(TuiTextMenu), findsNothing);
      expect(find.byKey(const ValueKey('attach-image1')), findsOneWidget);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        '[image1] ',
      );

      // Select text and right-click: all 4 entries are enabled.
      has = false;
      final editable = tester.widget<EditableText>(find.byType(EditableText));
      editable.controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: editable.controller.text.length,
      );
      await tester.pump();
      await tester.tapAt(
        tester.getTopLeft(find.byType(EditableText)) + const Offset(20, 8),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      for (final label in ['Cut', 'Copy', 'Paste', 'Select all']) {
        final row = tester.widget<TuiMenuRow>(
          find.ancestor(
            of: find.text(label),
            matching: find.byType(TuiMenuRow),
          ),
        );
        expect(row.enabled, isTrue, reason: label);
      }
      expect(wire.written, isEmpty);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    EditableText box(WidgetTester tester) =>
        tester.widget<EditableText>(find.byType(EditableText));

    Future<void> pressPaste(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    Future<void> enter(WidgetTester tester) async {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('Enter while a paste is still being read sends one message, '
        'with the picture, once it is there', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final shot = await png(tester, 'slow.png');
      final clipboard = Completer<({String path, String name})?>();
      await tester.pumpWidget(
        _view(chat, clipboardPicture: () => clipboard.future),
      );
      await tester.enterText(find.byType(EditableText), 'look ');
      await pressPaste(tester);
      await enter(tester);
      await enter(tester);
      expect(wire.written, isEmpty, reason: 'the picture is not in yet');
      expect(box(tester).controller.text, 'look ');
      expect(find.text('Attaching…'), findsOneWidget);
      // Lit, and another press adds nothing.
      await tester.tap(find.text('Attaching…'));
      await tester.pump();

      clipboard.complete((path: shot.path, name: 'slow.png'));
      await realIo(tester);
      final content =
          (wire.written.single['message'] as Map)['content'] as List;
      expect((content[0] as Map)['type'], 'image');
      expect((content[1] as Map)['text'], 'look [image1]');
      expect(box(tester).controller.text, isEmpty);
      expect(find.text('Attaching…'), findsNothing);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('on a phone the Attaching… button fits the composer', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 700);
      addTearDown(tester.view.reset);
      final (chat, _) = await _chat();
      final clipboard = Completer<({String path, String name})?>();
      await tester.pumpWidget(
        _view(chat, clipboardPicture: () => clipboard.future),
      );
      await tester.tap(find.byType(EditableText));
      await pressPaste(tester);
      await enter(tester);
      expect(find.text('Attaching…'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'nothing overflows');
      clipboard.complete(null);
      await realIo(tester);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a paste that fails under a waiting send sends nothing: the '
        'words stay, and a chip says why until removed', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      var clipboard = Completer<({String path, String name})?>();
      await tester.pumpWidget(
        _view(chat, clipboardPicture: () => clipboard.future),
      );
      await tester.enterText(find.byType(EditableText), 'look');
      await pressPaste(tester);
      await enter(tester);
      clipboard.completeError(PlatformException(code: 'x', message: 'gone'));
      await realIo(tester);
      expect(wire.written, isEmpty);
      expect(box(tester).controller.text, 'look');
      expect(
        find.byKey(const ValueKey('attach-Pasted picture')),
        findsOneWidget,
      );
      expect(find.text('gone'), findsWidgets);
      expect(
        tester
            .widget<TuiButton>(find.byKey(const ValueKey('composer-send')))
            .label,
        'Send',
      );

      // Not without it either, while the chip is there.
      await enter(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(wire.written, isEmpty);
      expect(
        find.textContaining('remove the attachment that failed'),
        findsOneWidget,
      );
      // A chip that failed has nothing to open.
      await tester.tap(find.byKey(const ValueKey('attach-Pasted picture')));

      // A second failure has a chip of its own.
      clipboard = Completer();
      await pressPaste(tester);
      await enter(tester);
      clipboard.completeError(PlatformException(code: 'x', message: 'again'));
      await realIo(tester);
      expect(
        find.byKey(const ValueKey('attach-Pasted picture (2)')),
        findsOneWidget,
      );

      for (final name in ['Pasted picture', 'Pasted picture (2)']) {
        await tester.tap(find.byTooltip('Remove $name'));
        await tester.pump();
      }
      await tester.pump(const Duration(seconds: 6));
      await enter(tester);
      expect(wire.written, hasLength(1));
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Enter while a text paste is still being read sends the pasted '
        'words with what was typed', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final clipboard = Completer<({String path, String name})?>();
      await tester.pumpWidget(
        _view(chat, clipboardPicture: () => clipboard.future),
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => call.method == 'Clipboard.getData'
            ? <String, Object?>{'text': 'pasted words'}
            : null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.enterText(find.byType(EditableText), 'see ');
      await pressPaste(tester);
      await enter(tester);
      expect(wire.written, isEmpty);
      clipboard.complete(null);
      await realIo(tester);
      expect(
        (wire.written.single['message'] as Map)['content'],
        'see pasted words',
      );
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Enter while a file goes up waits for its @path; one that '
        'fails holds the message', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final notes = await blob(tester, 'notes.txt', 10);
      final browser = _Browser()..holdUpload = Completer<void>();
      await tester.pumpWidget(
        _view(
          chat,
          files: browser,
          run: (_) async => '',
          pickFiles: () async => [(path: notes.path, name: 'notes.txt')],
        ),
      );
      await tester.enterText(find.byType(EditableText), 'read ');
      await tester.tap(find.byKey(const ValueKey('attach-button')));
      await realIo(tester);
      await tester.tap(find.byType(EditableText));
      await enter(tester);
      expect(wire.written, isEmpty);
      expect(find.text('Attaching…'), findsOneWidget);
      browser
        ..failWith = 'Permission denied'
        ..holdUpload!.complete();
      await realIo(tester);
      expect(wire.written, isEmpty);
      expect(box(tester).controller.text, 'read ');
      expect(find.textContaining('notes.txt was not uploaded'), findsWidgets);
      expect(find.byKey(const ValueKey('attach-notes.txt')), findsOneWidget);

      await tester.tap(find.byTooltip('Remove notes.txt'));
      browser
        ..failWith = null
        ..holdUpload = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('attach-button')));
      await realIo(tester);
      await tester.tap(find.byType(EditableText));
      await enter(tester);
      browser.holdUpload!.complete();
      await realIo(tester);
      expect(
        (wire.written.single['message'] as Map)['content'],
        matches(r'^read @\.jeansh/uploads/[0-9a-z]+-notes\.txt$'),
      );
      await tester.pump(const Duration(seconds: 6));
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a dropped file that cannot be read, is no picture it claims '
        'to be, or has nowhere to go, holds the waiting send', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('bad'),
      ))!;
      addTearDown(() => dir.delete(recursive: true));
      // A PNG's first bytes and nothing after them, and a plain file.
      final broken = File('${dir.path}/broken.png')
        ..writeAsBytesSync([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
      final notes = File('${dir.path}/notes.txt')..writeAsStringSync('x');
      final clipboard = Completer<({String path, String name})?>();
      await tester.pumpWidget(
        _view(chat, clipboardPicture: () => clipboard.future),
      );
      await tester.enterText(find.byType(EditableText), 'look');
      await pressPaste(tester);
      await enter(tester);
      await tester.runAsync(
        () => dropOnTerminal(tester, [
          broken.path,
          '${dir.path}/gone.png',
          notes.path,
        ], on: find.byType(EditableText)),
      );
      clipboard.complete(null);
      await realIo(tester);
      expect(wire.written, isEmpty);
      for (final name in ['broken.png', 'gone.png', 'notes.txt']) {
        expect(find.byTooltip('Remove $name'), findsOneWidget, reason: name);
      }
      await tester.pump(const Duration(seconds: 6));
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a drop on a dialog over the box is not the box\'s', (
      tester,
    ) async {
      _big(tester);
      final (chat, _) = await _chat();
      final notes = await blob(tester, 'notes.txt', 10);
      final browser = _Browser();
      await tester.pumpWidget(
        _view(chat, files: browser, run: (_) async => ''),
      );
      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(AgentTabView)),
          builder: (_) => const Dialog.fullscreen(child: SizedBox()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(
        () =>
            dropOnTerminal(tester, [notes.path], on: find.byType(Dialog).first),
      );
      await realIo(tester);
      expect(browser.uploaded, isEmpty);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a file taken out while it goes up is not named after all', (
      tester,
    ) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final notes = await blob(tester, 'notes.txt', 10);
      final browser = _Browser()..holdUpload = Completer<void>();
      await tester.pumpWidget(
        _view(
          chat,
          files: browser,
          run: (_) async => '',
          pickFiles: () async => [(path: notes.path, name: 'notes.txt')],
        ),
      );
      await tester.tap(find.byKey(const ValueKey('attach-button')));
      await realIo(tester);
      await tester.tap(find.byTooltip('Cancel upload of notes.txt'));
      browser.holdUpload!.complete();
      await realIo(tester);
      expect(box(tester).controller.text, isEmpty);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('another file goes up to .jeansh/uploads in the project and is '
        'named in the text by @path; taking it out takes the name out', (
      tester,
    ) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final notes = await blob(tester, 'my notes (v2).txt', 1536);
      final browser = _Browser();
      final ran = <String>[];
      await tester.pumpWidget(
        _view(
          chat,
          files: browser,
          run: (c) async {
            ran.add(c);
            return '';
          },
          pickFiles: () async => [
            (path: notes.path, name: 'my notes (v2).txt'),
            (path: notes.path, name: 'again.txt'),
          ],
        ),
      );
      await tester.enterText(find.byType(EditableText), 'read ');
      await tester.tap(find.byKey(const ValueKey('attach-button')));
      await realIo(tester);
      expect(browser.made.take(2), [
        '/srv/svc/.jeansh',
        '/srv/svc/.jeansh/uploads',
      ]);
      expect(
        browser.uploaded.first.$2,
        matches(r'^/srv/svc/\.jeansh/uploads/[0-9a-z]+-my_notes__v2_\.txt$'),
      );
      final text = tester
          .widget<EditableText>(find.byType(EditableText))
          .controller
          .text;
      expect(
        text,
        matches(
          r'^read @\.jeansh/uploads/[0-9a-z]+-my_notes__v2_\.txt '
          r'@\.jeansh/uploads/[0-9a-z]+-again\.txt $',
        ),
      );
      expect(find.text('my notes (v2).txt'), findsOneWidget);
      expect(ran.where((c) => c.contains('exclude')).toList(), [
        '$agentProgramToken exclude --cwd \'/srv/svc\' --pattern \'.jeansh/\'',
      ], reason: 'once, for two uploads');
      expect(find.text('1.5 KB · txt file'), findsNWidgets(2));

      await tester.tap(find.byTooltip('Remove my notes (v2).txt'));
      await tester.pump();
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        matches(r'^read @\.jeansh/uploads/[0-9a-z]+-again\.txt $'),
      );
      expect(wire.written, isEmpty);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a large file asks first; Cancel uploads nothing', (
      tester,
    ) async {
      _big(tester);
      final (chat, _) = await _chat();
      final big = await blob(tester, 'dump.bin', 11 * 1024 * 1024);
      final browser = _Browser();
      await tester.pumpWidget(
        _view(
          chat,
          files: browser,
          pickFiles: () async => [(path: big.path, name: 'dump.bin')],
        ),
      );
      await tester.tap(find.byKey(const ValueKey('attach-button')));
      await realIo(tester);
      expect(find.textContaining('Upload dump.bin (11.0 MB)'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Cancel'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(browser.uploaded, isEmpty);
      expect(find.byKey(const ValueKey('attach-dump.bin')), findsNothing);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('something that is no picture and no file is refused in '
        'words', (tester) async {
      _big(tester);
      final (chat, _) = await _chat();
      final none = _Browser();
      final f = await blob(tester, 'x.txt', 10);
      await tester.pumpWidget(
        _view(
          chat,
          files: none..failWith = 'Permission denied',
          pickFiles: () async => [(path: f.path, name: 'x.txt')],
        ),
      );
      await tester.tap(find.byKey(const ValueKey('attach-button')));
      await realIo(tester);
      expect(
        find.textContaining('x.txt was not uploaded: Permission denied'),
        findsOneWidget,
      );
      // It stays where it was, to be tried again (#1131).
      expect(find.byKey(const ValueKey('attach-x.txt')), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('a tool call Claude did not run is a grey note, never a red '
      'error with tags; a real error loses only its tags', (tester) async {
    _big(tester);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    void tool(String id, String result) {
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': id,
              'name': 'Bash',
              'input': {'command': 'ls $id'},
            },
          ],
        },
      });
      wire.ev({
        'type': 'user',
        'message': {
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': id,
              'is_error': true,
              'content': result,
            },
          ],
        },
      });
    }

    tool(
      't1',
      '<tool_use_error>This call has not run, because a message for you came '
          'first.</tool_use_error>',
    );
    tool('t2', '<tool_use_error>No such file.</tool_use_error>');
    await tester.pump(const Duration(milliseconds: 300));
    final runs = chat.entries.whereType<ChatToolRun>().toList();
    expect(runs[0].skipped, isTrue);
    expect(runs[0].failed, isFalse);
    expect(runs[1].skipped, isFalse);
    expect(runs[1].failed, isTrue);
    expect(find.byKey(const ValueKey('tool-skipped')), findsOneWidget);
    expect(find.text('Skipped — a new message came first'), findsOneWidget);
    expect(find.textContaining('<tool_use_error>'), findsNothing);
    // Open the real error: its text, red, with no tags.
    await tester.tap(find.textContaining('ls t2'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('No such file.'), findsOneWidget);
    expect(
      find.textContaining('<tool_use_error>', findRichText: true),
      findsNothing,
    );
    chat.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  group('a mermaid diagram in an agent message', () {
    const flow =
        'flowchart TD\n  A[Start] --> B{Ok?}\n  B -->|yes| C[Done]\n  B -->|no| A';

    void say(_Wire w, String text) => w.ev({
      'type': 'assistant',
      'message': {
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
    });

    // onOpenPath is set, as in the app: the message goes through the path linker.
    Future<(AgentChat, _Wire)> open(WidgetTester tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat, onOpenPath: (_, _) {}));
      return (chat, wire);
    }

    Future<void> end(WidgetTester tester, AgentChat chat) async {
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    }

    testWidgets('a flowchart is a diagram, not text, with the rest of the '
        'message around it', (tester) async {
      final (chat, wire) = await open(tester);
      say(wire, 'The flow:\n\n```mermaid\n$flow\n```\n\nsee src/app.go');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(MermaidBlock), findsOneWidget);
      expect(find.textContaining('flowchart TD'), findsNothing);
      expect(find.textContaining('A[Start]'), findsNothing);
      expect(find.text('The flow:'), findsOneWidget);
      await end(tester, chat);
    });

    testWidgets('a button expands it, the source can be looked at and '
        'switched back, and Esc closes the large view', (tester) async {
      final (chat, wire) = await open(tester);
      say(wire, '```mermaid\n$flow\n```');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('mermaid-expand')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('mermaid-full')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('mermaid-full')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('mermaid-source')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('mermaid-source-view')), findsOneWidget);
      expect(find.textContaining('flowchart TD'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('mermaid-source')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('mermaid-source-view')), findsNothing);
      expect(find.textContaining('flowchart TD'), findsNothing);
      await end(tester, chat);
    });

    testWidgets('a diagram that cannot be read shows its source with why, and '
        'has no expand button', (tester) async {
      final (chat, wire) = await open(tester);
      say(wire, '```mermaid\npie\n  "a": 1\n```');
      say(wire, '```mermaid\nflowchart TD\n  subgraph one\n    A --> B\n```');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(MermaidBlock), findsNWidgets(2));
      expect(find.textContaining('pie is not drawn natively'), findsOneWidget);
      expect(find.textContaining('not drawn natively:'), findsOneWidget);
      expect(find.textContaining('"a": 1', findRichText: true), findsOneWidget);
      expect(find.byKey(const ValueKey('mermaid-expand')), findsNothing);
      await end(tester, chat);
    });

    testWidgets('while its fence is open the source is shown, and the diagram '
        'is drawn once it has closed', (tester) async {
      final (chat, wire) = await open(tester);
      say(wire, 'Working on it:\n\n```mermaid\nflowchart TD\n  A --> B');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(MermaidBlock), findsNothing);
      expect(
        find.textContaining('A --> B', findRichText: true),
        findsOneWidget,
      );
      say(wire, 'Done:\n\n```mermaid\nflowchart TD\n  A --> B\n```');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(MermaidBlock), findsOneWidget);
      await end(tester, chat);
    });

    testWidgets('one read from the transcript is drawn too', (tester) async {
      _big(tester);
      final wire = _Wire();
      final chat = AgentChat(
        open: (_) async => wire.channel,
        ws: 'w',
        tab: 'p-main',
        device: 'mac',
        sessionId: 'sess',
        reconnectDelay: const Duration(days: 1),
        history: (_) async => [
          jsonEncode({
            'type': 'assistant',
            'uuid': 'h1',
            'message': {
              'content': [
                {'type': 'text', 'text': '```mermaid\n$flow\n```'},
              ],
            },
          }),
        ],
      );
      await chat.connect();
      wire.relay('attached');
      wire.relay('live');
      say(wire, 'live message');
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(_view(chat, reveal: 'h1', onOpenPath: (_, _) {}));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(find.byType(MermaidBlock), findsOneWidget);
      await end(tester, chat);
    });
  });

  group('selecting what was said', () {
    final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
    final copied = <String>[];
    setUp(() {
      copied.clear();
      copyOnSelect.value = true;
    });

    Map<String, dynamic> said(String text) => {
      'type': 'assistant',
      'message': {
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
    };

    /// A conversation: what was sent, when [prompt] is given, then [answers].
    Future<(AgentChat, _Wire)> show(
      WidgetTester tester, {
      String? prompt = 'Compare the two limiters',
      List<String> answers = const [],
    }) async {
      _big(tester);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final (chat, wire) = await _chat();
      await tester.pumpWidget(
        RepaintBoundary(key: const ValueKey('shot'), child: _view(chat)),
      );
      if (prompt != null) {
        wire.relay('user', {
          'by': 'mac',
          'message': {
            'type': 'user',
            'message': {
              'role': 'user',
              'content': [
                {'type': 'text', 'text': prompt},
              ],
            },
          },
        });
      }
      for (final answer in answers) {
        wire.ev(said(answer));
      }
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      return (chat, wire);
    }

    Future<void> end(WidgetTester tester, AgentChat chat) async {
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    }

    RenderParagraph paragraph(WidgetTester tester, String words) =>
        tester.renderObject<RenderParagraph>(
          find.textContaining(words, findRichText: true).first,
        );

    Rect box(RenderParagraph para, int from, int to) => para
        .getBoxesForSelection(TextSelection(baseOffset: from, extentOffset: to))
        .first
        .toRect()
        .shift(para.localToGlobal(Offset.zero));

    /// Where a drag starts and ends to cover [words].
    (Offset, Offset) ends(WidgetTester tester, String words) {
      final para = paragraph(tester, words);
      final from = para.text.toPlainText().indexOf(words);
      return (
        box(para, from, from + 1).centerLeft + const Offset(1, 0),
        box(para, from + words.length - 1, from + words.length).centerRight -
            const Offset(1, 0),
      );
    }

    Future<void> drag(WidgetTester tester, Offset from, Offset to) async {
      final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      await g.moveTo(Offset.lerp(from, to, 0.5)!);
      await tester.pump(const Duration(milliseconds: 16));
      await g.moveTo(to);
      await tester.pump(const Duration(milliseconds: 16));
      await g.up();
      await tester.pump();
      await g.removePointer();
      await tester.pump(const Duration(milliseconds: 400));
    }

    /// Until the "Copied" toast is gone, so the next one is told apart.
    Future<void> toastGone(WidgetTester tester) async {
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Copied'), findsNothing);
    }

    Future<Color> pixel(WidgetTester tester, Offset at) async {
      final shot = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('shot')),
      );
      return (await tester.runAsync(() async {
        final image = await shot.toImage();
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final i = (at.dy.floor() * image.width + at.dx.floor()) * 4;
        image.dispose();
        return Color.fromARGB(
          255,
          data.getUint8(i),
          data.getUint8(i + 1),
          data.getUint8(i + 2),
        );
      }))!;
    }

    // The test font draws every letter as a solid box, so it is the space
    // between two words that shows what is behind them.
    for (final (where, prompt, answer, words) in [
      ('a sent prompt', 'Compare the two limiters', null, 'Compare the'),
      ('inline code', null, 'Run `git status` now.', 'git status'),
      ('a code block', null, '```sh\necho one\n```\n', 'echo one'),
      (
        'code in a table cell',
        null,
        '| A | B |\n|---|---|\n| `left side` | x |\n',
        'left side',
      ),
      ('code in a sent prompt', 'Run `git log` please', null, 'git log'),
    ]) {
      testWidgets('the highlight shows in $where', (tester) async {
        // No "Copied" toast drawn over what is being looked at.
        copyOnSelect.value = false;
        addTearDown(() => copyOnSelect.value = true);
        final (chat, _) = await show(
          tester,
          prompt: prompt,
          answers: [?answer],
        );
        final para = paragraph(tester, words);
        final space =
            para.text.toPlainText().indexOf(words) + words.indexOf(' ');
        final at = box(para, space, space + 1).center;
        final before = await pixel(tester, at);
        final (from, to) = ends(tester, words);
        await drag(tester, from, to);
        final after = await pixel(tester, at);
        final moved = [
          (after.r - before.r).abs(),
          (after.g - before.g).abs(),
          (after.b - before.b).abs(),
        ].reduce((a, b) => a > b ? a : b);
        expect(moved * 255, greaterThan(12), reason: '$before → $after');
        await end(tester, chat);
      }, variant: mac);
    }

    testWidgets('a drag over part of a sent prompt copies it as the button '
        'comes up, and says so', (tester) async {
      final (chat, _) = await show(tester);
      final (from, to) = ends(tester, 'the two');
      await drag(tester, from, to);
      expect(copied, ['the two']);
      expect(find.text('Copied'), findsOneWidget);
      await end(tester, chat);
    }, variant: mac);

    testWidgets('a drag from the bubble\'s own edge selects its words', (
      tester,
    ) async {
      final (chat, _) = await show(tester);
      final (from, _) = ends(tester, 'Compare');
      final (_, to) = ends(tester, 'the');
      await drag(tester, from - const Offset(7, 0), to);
      expect(copied, ['Compare the']);
      await end(tester, chat);
    }, variant: mac);

    testWidgets('a table is copied as rows of tab-separated cells', (
      tester,
    ) async {
      final (chat, _) = await show(
        tester,
        answers: [
          'Before.\n\n| File | Change |\n|---|---|\n| a.rs | plus |\n'
              '| `b.rs` | minus |\n',
        ],
      );
      final (from, _) = ends(tester, 'File');
      final (_, to) = ends(tester, 'minus');
      await drag(tester, from, to);
      expect(copied, ['File\tChange\na.rs\tplus\nb.rs\tminus']);
      await end(tester, chat);
    }, variant: mac);

    testWidgets('a double click copies the word; a click elsewhere copies '
        'nothing', (tester) async {
      final (chat, _) = await show(tester);
      final (from, to) = ends(tester, 'limiters');
      final at = Offset.lerp(from, to, 0.5)!;
      await tester.tapAt(at, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(at, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 100));
      expect(copied, ['limiters']);
      copied.clear();
      await toastGone(tester);
      await tester.tapAt(
        ends(tester, 'Compare').$1,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(copied, isEmpty);
      await end(tester, chat);
    }, variant: mac);

    testWidgets('a drag beside the messages does not copy the older selection '
        'again', (tester) async {
      final (chat, _) = await show(tester);
      final (from, to) = ends(tester, 'the two');
      await drag(tester, from, to);
      expect(copied, ['the two']);
      copied.clear();
      await toastGone(tester);
      await drag(tester, const Offset(10, 500), const Offset(200, 560));
      expect(copied, isEmpty);
      await end(tester, chat);
    }, variant: mac);

    testWidgets('Copy code after a selection leaves the code on the '
        'clipboard', (tester) async {
      final (chat, _) = await show(
        tester,
        prompt: null,
        answers: ['Some words first.\n\n```sh\necho one\n```\n'],
      );
      final (from, to) = ends(tester, 'words first');
      await drag(tester, from, to);
      copied.clear();
      await toastGone(tester);
      await tester.tap(
        find.byTooltip('Copy code'),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(copied, ['echo one']);
      await end(tester, chat);
    }, variant: mac);

    testWidgets('a Shift+click copies from the last click to it', (
      tester,
    ) async {
      final (chat, _) = await show(tester);
      final (from, _) = ends(tester, 'Compare');
      final (_, to) = ends(tester, 'two');
      await tester.tapAt(from, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 500));
      expect(copied, isEmpty);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.tapAt(to, kind: PointerDeviceKind.mouse);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump(const Duration(milliseconds: 100));
      expect(copied, ['Compare the two']);
      await end(tester, chat);
    }, variant: mac);

    testWidgets('a tablet\'s mouse copies nothing by itself', (tester) async {
      final (chat, _) = await show(tester);
      final (from, to) = ends(tester, 'the two');
      await drag(tester, from, to);
      expect(copied, isEmpty);
      await end(tester, chat);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('a code block has one fill behind it', (tester) async {
      final (chat, _) = await show(
        tester,
        prompt: null,
        answers: ['```sh\necho one\n```\n'],
      );
      final para = paragraph(tester, 'echo one');
      final space = box(para, 4, 5).center;
      // Its own padding, left of the code.
      final beside = space.translate(
        para.localToGlobal(Offset.zero).dx - space.dx - 4,
        0,
      );
      expect(await pixel(tester, space), await pixel(tester, beside));
      await end(tester, chat);
    }, variant: mac);

    testWidgets('with Copy on select off a drag copies nothing, and the chord '
        'still does', (tester) async {
      addTearDown(() => copyOnSelect.value = true);
      final (chat, _) = await show(tester);
      final (a, b) = ends(tester, 'Compare');
      await drag(tester, a, b);
      expect(copied, ['Compare']);
      copied.clear();
      copyOnSelect.value = false;
      await toastGone(tester);
      final (from, to) = ends(tester, 'the two');
      await drag(tester, from, to);
      expect(copied, isEmpty);
      expect(find.text('Copied'), findsNothing);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      expect(copied, ['the two']);
      await end(tester, chat);
    }, variant: mac);

    testWidgets('what a tool was given is copied on select too', (
      tester,
    ) async {
      final (chat, wire) = await show(tester, prompt: null);
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': 't1',
              'name': 'Bash',
              'input': {'command': 'echo selected'},
            },
          ],
        },
      });
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.textContaining('echo selected').first);
      await tester.pump(const Duration(seconds: 1));
      final field = tester.state<EditableTextState>(
        find.byWidgetPredicate(
          (w) =>
              w is EditableText && w.controller.text.contains('echo selected'),
        ),
      );
      final area = field.renderEditable;
      final line = area.localToGlobal(Offset.zero) & area.size;
      await drag(
        tester,
        line.centerLeft + const Offset(1, 0),
        line.centerRight - const Offset(1, 0),
      );
      expect(copied, ['echo selected']);
      await end(tester, chat);
    }, variant: mac);

    testWidgets('a drag while the answer is still arriving keeps its place', (
      tester,
    ) async {
      final (chat, wire) = await show(
        tester,
        prompt: null,
        answers: [
          for (var i = 0; i < 40; i++) 'line number $i',
          'the last words said',
        ],
      );
      final (from, to) = ends(tester, 'last words');
      final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      wire.ev(said('more\n\nand more\n\nand more still'));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await g.moveTo(to);
      await tester.pump(const Duration(milliseconds: 16));
      await g.up();
      await tester.pump();
      expect(copied, ['last words']);
      // The button up, it follows the end again.
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('and more still'), findsOneWidget);
      await end(tester, chat);
    }, variant: mac);

    testWidgets('a drag runs from an answer into a diagram\'s source', (
      tester,
    ) async {
      final (chat, _) = await show(
        tester,
        prompt: null,
        answers: ['See this.\n\n```mermaid\ngraph TD\n  A-->B\n```\n'],
      );
      await tester.tap(find.byKey(const ValueKey('mermaid-source')));
      await tester.pump(const Duration(milliseconds: 100));
      final (from, _) = ends(tester, 'See this');
      final (_, to) = ends(tester, 'graph TD');
      await drag(tester, from, to);
      expect(copied, ['See this.\ngraph TD']);
      await end(tester, chat);
    }, variant: mac);
  });

  testWidgets('a reload shows what it stopped, counts down, takes a no for '
      'one or all, says how each went and folds what Claude was asked', (
    tester,
  ) async {
    _big(tester);
    var now = DateTime(2026, 12, 24, 10);
    chatNow = () => now;
    addTearDown(() => chatNow = DateTime.now);
    final (chat, wire) = await _chat();
    await tester.pumpWidget(_view(chat));
    Map<String, Object?> item(String id, String kind, String state) => {
      'id': id,
      'kind': kind,
      'label': '$kind of $id',
      'state': state,
      if (state == 'failed') 'reason': 'port in use',
      if (state == 'skipped') 'reason': 'you skipped it',
    };
    void card(String phase, List<String> states, [String? asked]) {
      const kinds = ['monitor', 'cron', 'loop', 'shell', 'agent'];
      wire.logged('restore', {
        'id': 'a',
        'phase': phase,
        if (phase == 'counting') 'left_ms': 10000,
        'asked': ?asked,
        'items': [
          for (var i = 0; i < kinds.length; i++)
            item('r${i + 1}', kinds[i], states[i]),
        ],
      });
    }

    wire.logged('claude_reloaded', {'version': '2.1.400', 'from': '2.1.300'});
    card('counting', ['pending', 'pending', 'skipped', 'pending', 'cant']);
    await _settle(tester);
    expect(find.text('Reloaded for Claude Code 2.1.400'), findsOneWidget);
    expect(find.text('Restarting after reload in 10 s'), findsOneWidget);
    for (final kind in ['Monitor', 'Cron', 'Loop', 'Shell', 'Sub-agent']) {
      expect(find.text(kind), findsOneWidget);
    }
    expect(find.text("Don't restart"), findsNWidgets(3));
    expect(find.text("Won't restart"), findsOneWidget);
    expect(find.text("Can't be restarted"), findsOneWidget);
    now = now.add(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Restarting after reload in 6 s'), findsOneWidget);
    now = now.add(const Duration(seconds: 20));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Restarting after reload in 0 s'), findsOneWidget);

    final before = wire.written.length;
    await tester.tap(find.text("Don't restart").at(1));
    await tester.tap(find.text("Don't restart any"));
    await tester.pump();
    expect(wire.written.skip(before).toList(), [
      {'type': 'jeansh_restore_cancel', 'item': 'r2'},
      {'type': 'jeansh_restore_cancel'},
    ]);

    card('waiting', ['pending', 'pending', 'skipped', 'pending', 'cant']);
    await _settle(tester);
    expect(find.text('Restarts after this turn'), findsOneWidget);
    expect(find.text("Don't restart any"), findsOneWidget);

    const message =
        '$restoreAskPrefix.\n1. Monitor {}\n2. CronCreate {}\n3. Bash {}';
    card('asking', [
      'starting',
      'starting',
      'skipped',
      'starting',
      'cant',
    ], message);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Restarting after reload…'), findsOneWidget);
    expect(find.text('Starting'), findsNWidgets(3));
    expect(find.text("Don't restart"), findsNothing);
    expect(find.text("Don't restart any"), findsNothing);
    expect(find.text('↑ Asked Claude to restart 3 items ›'), findsOneWidget);
    expect(find.textContaining('CronCreate'), findsNothing);
    await tester.tap(find.text('↑ Asked Claude to restart 3 items ›'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('↑ Asked Claude to restart 3 items ⌄'), findsOneWidget);
    expect(find.text(message), findsOneWidget);

    card('done', [
      'restarted',
      'not_restarted',
      'skipped',
      'failed',
      'cant',
    ], message);
    await _settle(tester);
    expect(find.text('Restarted after reload'), findsOneWidget);
    expect(find.text('Restarted'), findsOneWidget);
    expect(find.text('Not restarted'), findsNWidgets(3));
    expect(find.text('you skipped it'), findsOneWidget);
    expect(find.text('Failed'), findsOneWidget);
    expect(find.text('port in use'), findsOneWidget);
    expect(find.text("can't restart"), findsOneWidget);

    card('done', ['skipped', 'skipped', 'skipped', 'skipped', 'cant']);
    await _settle(tester);
    expect(find.text('Nothing restarted'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    chat.dispose();
  });

  group('quoting a reply', () {
    const reply =
        'The limiter lives in `internal/limiter.go`, and **all** calls '
        'go there.';
    const quoted =
        '> The limiter lives in `internal/limiter.go`, and **all** '
        'calls go there.\n\n';
    final box = find.byKey(const ValueKey('quote-button'));

    Future<(AgentChat, _Wire)> open(WidgetTester tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      _turn(wire);
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': reply},
          ],
        },
      });
      await tester.pumpWidget(_view(chat));
      await _settle(tester);
      return (chat, wire);
    }

    TextEditingController composer(WidgetTester tester) =>
        tester.widget<TextField>(find.byType(TextField)).controller!;

    Finder said() => find.descendant(
      of: find.byKey(const ValueKey('conversation')),
      matching: find.textContaining('The limiter', findRichText: true),
    );

    /// A mouse drag over the whole of the reply, wrapped as it is.
    Future<void> select(WidgetTester tester) async {
      final line = tester.getRect(said());
      final drag = await tester.startGesture(
        line.topLeft + const Offset(1, 4),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await drag.moveTo(line.bottomRight - const Offset(1, 4));
      await tester.pump();
      await drag.up();
      await _settle(tester);
    }

    Future<void> quote(WidgetTester tester) async {
      // Held a moment, as a hand does: it must still be there when let go.
      final press = await tester.startGesture(
        tester.getCenter(box),
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);
      await press.up();
      await _settle(tester);
    }

    testWidgets('Quote puts the selection in the box as Markdown, the caret on '
        'the line under a blank one', (tester) async {
      final (chat, _) = await open(tester);
      expect(box, findsNothing);
      await select(tester);
      // Just above what is selected, its right end short of the line's.
      final line = tester.getRect(said());
      expect(
        tester.getRect(box).bottom,
        moreOrLessEquals(line.top - 4, epsilon: 4),
      );
      expect(tester.getRect(box).right, lessThanOrEqualTo(line.right - 19));

      await quote(tester);
      final text = composer(tester);
      expect(text.text, quoted);
      expect(text.selection, TextSelection.collapsed(offset: quoted.length));
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );
      // The selection went with the focus, and the control with it.
      expect(box, findsNothing);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.desktop());

    testWidgets('the quote hides its markers once the answer is being '
        'written, and is sent with them', (tester) async {
      final (chat, wire) = await open(tester);
      await select(tester);
      await quote(tester);
      final field = find.byType(EditableText);
      expect(
        seenText(tester, field),
        'The limiter lives in internal/limiter.go, and all calls go '
        'there.\n\n',
      );
      await tester.enterText(find.byType(TextField), '${quoted}Move **it**.');
      await _settle(tester);
      expect(seenText(tester, field), endsWith('there.\n\nMove **it**.'));
      expect(seenText(tester, field), startsWith('The limiter'));

      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await _settle(tester);
      expect(
        jsonEncode(wire.written),
        contains(jsonEncode('${quoted}Move **it**.').replaceAll('"', '')),
      );
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a second Quote goes after what is written, one blank line '
        'between', (tester) async {
      final (chat, wire) = await open(tester);
      await select(tester);
      await quote(tester);
      await tester.enterText(find.byType(TextField), '${quoted}Move it.');
      await _settle(tester);
      await select(tester);
      await quote(tester);
      expect(composer(tester).text, '${quoted}Move it.\n\n$quoted');

      // What is sent is what is in the box.
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await _settle(tester);
      expect(
        jsonEncode(wire.written),
        contains(
          jsonEncode('${quoted}Move it.\n\n$quoted'.trimRight())
              .replaceAll('"', ''),
        ),
      );
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('the box draws a bar beside quote lines and colours a go '
        'block', (tester) async {
      final (chat, _) = await open(tester);
      final colors = TermulThemeData.of(
        tester.element(find.byType(AgentTabView)),
      ).palette;
      const typed =
          '> one\n> two\n\nanswer\n\n> three\n\n```go\n'
          'func main() {}\n> not a quote\n```';
      await tester.enterText(find.byType(TextField), typed);
      await _settle(tester);

      final paint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(QuoteBars),
          matching: find.byWidgetPredicate(
            (w) => w is CustomPaint && w.foregroundPainter is QuoteBarsPainter,
          ),
        ),
      );
      final bars = (paint.foregroundPainter! as QuoteBarsPainter).bars();
      // One for the two lines together, one for the third; none in the code.
      expect(bars, hasLength(2));
      expect(bars.first.width, 3);
      expect(bars.first.height, greaterThan(bars.last.height * 1.5));
      final words =
          tester.getRect(find.byType(EditableText)).left -
          tester.getRect(find.byType(QuoteBars)).left;
      expect(bars.first.left, moreOrLessEquals(words - 11));
      expect(
        find.byType(QuoteBars),
        paints
          ..rrect()
          ..rrect(color: colors.dim),
      );

      final field = tester.element(find.byType(EditableText));
      final span = composer(tester)
          .buildTextSpan(context: field, withComposing: false);
      final runs = <String, TextStyle?>{};
      span.visitChildren((s) {
        if (s is TextSpan && s.text != null) runs[s.text!] = s.style;
        return true;
      });
      expect(span.toPlainText(), hasLength(typed.length));
      final code = codeColoursFor(Theme.of(field).brightness);
      expect(runs['func']!.color, code['keyword']!.color);
      expect(runs['go']!.color, colors.green);
      expect(runs['one']!.color, colors.dim);
      expect(runs['one']!.fontStyle, isNot(FontStyle.italic));
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('a phone has no Quote and a plain box', (tester) async {
      final (chat, _) = await open(tester);
      await select(tester);
      expect(box, findsNothing);
      expect(composer(tester), isNot(isA<MarkdownEditingController>()));
      expect(find.byType(QuoteBars), findsNothing);
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('the keys of a permission card', () {
    Future<void> frames(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    /// Past the time a card takes before anything may allow it.
    Future<void> rest(WidgetTester tester) async {
      await frames(tester);
      await tester.pump(AskGate.settles);
      await tester.pump();
    }

    Future<(AgentChat, _Wire)> open(
      WidgetTester tester, {
      List<String> asks = const ['r1'],
    }) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      for (final id in asks) {
        wire.ev(_ask(id));
      }
      await rest(tester);
      return (chat, wire);
    }

    Future<void> close(WidgetTester tester, AgentChat chat) async {
      chat.dispose();
      await tester.pumpWidget(const SizedBox());
    }

    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await frames(tester);
    }

    Map<String, String> answers(_Wire wire) => {
      for (final l in wire.written)
        if (l case {
          'response': {
            'request_id': final String id,
            'response': {'behavior': final String behavior},
          },
        })
          id: behavior,
    };

    PermissionState state(AgentChat chat, String id) => chat.entries
        .whereType<ChatPermissionRequest>()
        .firstWhere((r) => r.requestId == id)
        .state;

    Finder card(String id) => find.byKey(ValueKey('permission-$id'));
    Finder allow(String id) =>
        find.descendant(of: card(id), matching: find.text('Allow'));
    FocusNode allowNode(WidgetTester tester, String id) =>
        Focus.of(tester.element(allow(id)));
    void focusAllow(WidgetTester tester, String id) =>
        allowNode(tester, id).requestFocus();

    /// Onto [id]'s Allow by Tab, as a person gets there.
    Future<void> tabTo(WidgetTester tester, String id) async {
      for (var i = 0; i < 40; i++) {
        if (allowNode(tester, id).hasPrimaryFocus) return;
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      fail('Tab never reached Allow of $id');
    }

    final linux = TargetPlatformVariant.only(TargetPlatform.linux);

    testWidgets('a card takes no focus by itself; Enter from the '
        'conversation allows it', (tester) async {
      final (chat, wire) = await open(tester);
      expect(allowNode(tester, 'r1').hasPrimaryFocus, isFalse);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow'});
      await close(tester, chat);
    }, variant: linux);

    testWidgets('Tab reaches Allow, Enter and Space press it, and a screen '
        'reader hears which button has the focus', (tester) async {
      final (chat, wire) = await open(tester, asks: ['r1', 'r2']);
      await tabTo(tester, 'r1');
      expect(
        tester.getSemantics(find.bySemanticsLabel('Allow').first),
        isSemantics(isFocused: true, isFocusable: true),
      );
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow'});
      await rest(tester);
      await tabTo(tester, 'r2');
      await press(tester, LogicalKeyboardKey.space);
      expect(answers(wire), {'r1': 'allow', 'r2': 'allow'});
      // And is not typed into the box as well.
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      await close(tester, chat);
    }, variant: linux);

    testWidgets('a database question answered makes the card wait again, as '
        'another permission card would', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final databases = _Databases();
      final asked = DbAsk(
        id: 'a',
        ws: 'w',
        tab: 'p-main',
        session: 's',
        fp: 'f',
        name: 'orders',
        statement: 'DELETE FROM orders',
        write: true,
        local: null,
        blocked: '',
        impact: '',
        mask: const [],
        maxRows: 1,
      );
      databases.bridge.requests['a'] = asked;
      await tester.pumpWidget(_view(chat, databases: databases));
      wire.ev(_ask('r1'));
      wire.relay('db_ask', {'request_id': 'db-a'});
      await rest(tester);
      expect(find.byType(DbAskCard), findsOneWidget);
      final was = tester.getRect(allow('r1'));

      asked.state = DbAskState.elsewhere;
      databases.answered();
      await tester.pump();
      // Nothing moved it: what is waiting changed.
      expect(tester.getRect(allow('r1')), was);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), isEmpty);
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow'});
      await close(tester, chat);
    }, variant: linux);

    testWidgets('nothing allows a card just arrived: not Enter, not Space, '
        'not a click; Deny may', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      await frames(tester);
      wire.ev(_ask('r1'));
      await frames(tester);
      await press(tester, LogicalKeyboardKey.enter);
      focusAllow(tester, 'r1');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.tap(allow('r1'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('allow-menu-r1')));
      await tester.pump();
      expect(find.text('Always for this project'), findsNothing);
      expect(wire.written, isEmpty);
      await tester.tap(find.text('Deny'));
      await frames(tester);
      expect(answers(wire), {'r1': 'deny'});
      await close(tester, chat);
    }, variant: linux);

    testWidgets('the card that takes an answered one\'s place waits its own '
        'time: a second Enter, a second click, an answer from elsewhere', (
      tester,
    ) async {
      final (chat, wire) = await open(tester, asks: ['r1', 'r2', 'r3', 'r4']);
      await press(tester, LogicalKeyboardKey.enter);
      await tester.pump(const Duration(milliseconds: 60));
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow'});

      await rest(tester);
      await tester.tap(allow('r2'));
      await tester.pump(const Duration(milliseconds: 140));
      await tester.tap(allow('r3'));
      await tester.pump();
      expect(answers(wire), {'r1': 'allow', 'r2': 'allow'});

      await rest(tester);
      wire.ev({'relay': 'answered', 'request_id': 'r3', 'by': 'tablet'});
      await tester.pump(const Duration(milliseconds: 2));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await frames(tester);
      expect(answers(wire), {'r1': 'allow', 'r2': 'allow'});

      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow', 'r2': 'allow', 'r4': 'allow'});
      await close(tester, chat);
    }, variant: linux);

    testWidgets('Esc denies, and does not stop the turn', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      _turn(wire);
      wire.ev(_ask('r1'));
      await frames(tester);
      await press(tester, LogicalKeyboardKey.escape);
      expect(answers(wire), {'r1': 'deny'});
      expect(_stops(wire), isEmpty);
      await close(tester, chat);
    }, variant: linux);

    testWidgets('never from the message box, empty or not', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      await frames(tester);
      await tester.tap(find.byType(EditableText));
      await tester.pump();
      wire.ev(_ask('r1'));
      await rest(tester);
      // The card does not take the focus from the box.
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText).last)
            .focusNode
            .hasFocus,
        isTrue,
      );
      await press(tester, LogicalKeyboardKey.enter);
      await press(tester, LogicalKeyboardKey.numpadEnter);
      await press(tester, LogicalKeyboardKey.escape);
      expect(wire.written, isEmpty);
      expect(state(chat, 'r1'), PermissionState.pending);
      await close(tester, chat);
    }, variant: linux);

    testWidgets('never with words in the box, wherever the focus is', (
      tester,
    ) async {
      final (chat, wire) = await open(tester);
      await tester.enterText(find.byType(TextField), 'wait');
      FocusManager.instance.primaryFocus!.unfocus();
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      await press(tester, LogicalKeyboardKey.escape);
      // Nor on the card's own button.
      focusAllow(tester, 'r1');
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      await press(tester, LogicalKeyboardKey.space);
      await press(tester, LogicalKeyboardKey.escape);
      expect(answers(wire), isEmpty);
      await close(tester, chat);
    }, variant: linux);

    testWidgets('never with a modifier held', (tester) async {
      final (chat, wire) = await open(tester);
      for (final onAllow in [false, true]) {
        if (onAllow) await tabTo(tester, 'r1');
        for (final held in [
          LogicalKeyboardKey.shiftLeft,
          LogicalKeyboardKey.controlLeft,
          LogicalKeyboardKey.altLeft,
          LogicalKeyboardKey.metaLeft,
        ]) {
          await tester.sendKeyDownEvent(held);
          await press(tester, LogicalKeyboardKey.enter);
          await press(tester, LogicalKeyboardKey.escape);
          if (onAllow) await press(tester, LogicalKeyboardKey.space);
          await tester.sendKeyUpEvent(held);
        }
      }
      expect(answers(wire), isEmpty);
      await close(tester, chat);
    }, variant: linux);

    for (final (name, hide) in <(String, Widget Function(bool, Widget))>[
      (
        'under another tab',
        (hidden, view) => TickerMode(enabled: !hidden, child: view),
      ),
      (
        'under a panel or a page laid over it',
        (hidden, view) => TuiCovered(covered: hidden, child: view),
      ),
      (
        'kept unpainted, as under a maximized terminal',
        (hidden, view) => Offstage(offstage: hidden, child: view),
      ),
      (
        'not visible',
        (hidden, view) => Visibility(
          visible: !hidden,
          maintainState: true,
          maintainSize: true,
          maintainAnimation: true,
          maintainFocusability: true,
          child: view,
        ),
      ),
    ]) {
      testWidgets('never from a conversation $name, on screen before or '
          'arriving there', (tester) async {
        _big(tester);
        final (chat, wire) = await _chat();
        final view = _view(chat);
        await tester.pumpWidget(hide(false, view));
        wire.ev(_ask('r1'));
        await rest(tester);
        // The focus stays where it was: on Allow, then on nothing.
        focusAllow(tester, 'r1');
        await tester.pump();
        await tester.pumpWidget(hide(true, view));
        await rest(tester);
        await press(tester, LogicalKeyboardKey.enter);
        await press(tester, LogicalKeyboardKey.space);
        await press(tester, LogicalKeyboardKey.escape);
        wire.ev({'relay': 'answered', 'request_id': 'r1', 'by': 'tablet'});
        wire.ev(_ask('r2'));
        await rest(tester);
        await press(tester, LogicalKeyboardKey.enter);
        await press(tester, LogicalKeyboardKey.escape);
        expect(answers(wire), isEmpty);
        await tester.pumpWidget(hide(false, view));
        await rest(tester);
        // The focus may have gone to the box meanwhile, where no key allows.
        FocusManager.instance.primaryFocus!.unfocus();
        await rest(tester);
        await press(tester, LogicalKeyboardKey.enter);
        expect(answers(wire), {'r2': 'allow'});
        await close(tester, chat);
      }, variant: linux);
    }

    testWidgets('under a panel laid over it, Enter is left to what is in '
        'front, and uncovered it waits again', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final view = _view(chat);
      // What the view sits in holds the focus, as a page's own scope does.
      final outer = FocusNode();
      addTearDown(outer.dispose);
      var heard = 0;
      Widget laid(bool covered) => Focus(
        focusNode: outer,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.enter) {
            heard++;
          }
          return KeyEventResult.ignored;
        },
        child: TuiCovered(covered: covered, child: view),
      );
      await tester.pumpWidget(laid(false));
      wire.ev(_ask('r1'));
      await rest(tester);
      await tester.pumpWidget(laid(true));
      outer.requestFocus();
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(heard, 1);
      expect(answers(wire), isEmpty);

      // Back in sight, it has not been seen long enough yet.
      await tester.pumpWidget(laid(false));
      await tester.pump();
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), isEmpty);
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow'});
      await close(tester, chat);
    }, variant: linux);

    testWidgets('a cut command allows immediately once settled without '
        'expanding; Show all expands without allowing', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      final ask = _ask('r1');
      (ask['request'] as Map)['input'] = {
        'command': [
          for (var i = 0; i < 12; i++) 'echo step $i',
          'rm -rf /srv',
        ].join('\n'),
      };
      wire.ev(ask);
      await rest(tester);
      expect(find.text('Show all'), findsOneWidget);
      await tester.tap(find.text('Show all'));
      await rest(tester);
      expect(find.text('Show all'), findsNothing);
      expect(wire.written, isEmpty);
      await tester.ensureVisible(allow('r1'));
      await rest(tester);
      await tester.tap(allow('r1'));
      await frames(tester);
      expect(answers(wire), {'r1': 'allow'});

      // Another truncated card approves on first click without expanding.
      final ask2 = _ask('r2');
      (ask2['request'] as Map)['input'] = {
        'command': [
          for (var i = 0; i < 12; i++) 'echo step $i',
          'rm -rf /srv',
        ].join('\n'),
      };
      wire.ev(ask2);
      await rest(tester);
      expect(find.text('Show all'), findsOneWidget);
      await tester.tap(allow('r2'));
      await frames(tester);
      expect(answers(wire), {'r1': 'allow', 'r2': 'allow'});
      await close(tester, chat);
    }, variant: linux);

    testWidgets('never for a card scrolled out of view', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.ev(_ask('r1'));
      for (var i = 0; i < 60; i++) {
        wire.ev({
          'type': 'assistant',
          'message': {
            'content': [
              {'type': 'text', 'text': 'line number $i'},
            ],
          },
        });
      }
      await rest(tester);
      expect(find.text('line number 59'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.enter);
      await press(tester, LogicalKeyboardKey.escape);
      expect(answers(wire), isEmpty);
      await close(tester, chat);
    }, variant: linux);

    testWidgets('never while dictating, from the conversation or from Allow', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      dictationEnginesOverride = [FakeEngine()];
      dictationEngine.value = 'device';
      addTearDown(() {
        dictationEnginesOverride = null;
        dictationEngine.value = null;
      });
      final (chat, wire) = await open(tester);
      await tester.tap(find.byKey(const ValueKey('mic-button')));
      await rest(tester);
      expect(
        find.byKey(const ValueKey('dictation-stop')),
        findsOneWidget,
        reason: 'listening',
      );
      FocusManager.instance.primaryFocus!.unfocus();
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      focusAllow(tester, 'r1');
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      await press(tester, LogicalKeyboardKey.space);
      expect(answers(wire), isEmpty);
      await close(tester, chat);
    }, variant: linux);

    testWidgets('never under a dialog', (tester) async {
      final (chat, wire) = await open(tester);
      unawaited(
        showDialog<void>(
          context: tester.element(card('r1')),
          builder: (_) => const Dialog(child: Text('asks first')),
        ),
      );
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.enter);
      await press(tester, LogicalKeyboardKey.escape);
      expect(wire.written, isEmpty);
      await close(tester, chat);
    }, variant: linux);

    /// The card arrives behind a dialog that Enter closes.
    testWidgets('a card that arrived under a dialog waits from the moment the '
        'dialog goes', (tester) async {
      final (chat, wire) = await open(tester, asks: const []);
      final at = tester.element(find.byType(AgentTabView));
      unawaited(
        showDialog<void>(
          context: at,
          builder: (_) => const Dialog(child: Text('asks first')),
        ),
      );
      await tester.pumpAndSettle();
      wire.ev(_ask('r1'));
      await rest(tester);
      // As Enter on the dialog's own button would.
      Navigator.of(at, rootNavigator: true).pop();
      await tester.pumpAndSettle();
      expect(find.text('asks first'), findsNothing);
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pump(const Duration(milliseconds: 60));
      await press(tester, LogicalKeyboardKey.enter);
      await tester.tap(allow('r1'));
      await tester.pump();
      expect(wire.written, isEmpty);
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow'});
      await close(tester, chat);
    }, variant: linux);

    testWidgets('a window or an app that was not active waits from the moment '
        'it is', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      final turns = ValueNotifier(0);
      var active = true;
      await tester.pumpWidget(
        WindowKey(
          isKey: true,
          turns: turns,
          isKeyNow: () => active,
          child: _view(chat),
        ),
      );
      wire.ev(_ask('r1'));
      await rest(tester);
      // The window turns away and back, and no rebuild comes with it.
      active = false;
      turns.value++;
      await rest(tester);
      active = true;
      turns.value++;
      await tester.pump(const Duration(milliseconds: 30));
      await press(tester, LogicalKeyboardKey.enter);
      expect(wire.written, isEmpty);
      await rest(tester);
      // The app, the same.
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump(const Duration(milliseconds: 30));
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await press(tester, LogicalKeyboardKey.enter);
      expect(wire.written, isEmpty);
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow'});
      await close(tester, chat);
    }, variant: linux);

    testWidgets('dictation that just ended is waited after too', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      dictationEnginesOverride = [FakeEngine()];
      dictationEngine.value = 'device';
      addTearDown(() {
        dictationEnginesOverride = null;
        dictationEngine.value = null;
      });
      final (chat, wire) = await open(tester);
      await tester.tap(find.byKey(const ValueKey('mic-button')));
      await rest(tester);
      await tester.tap(find.byKey(const ValueKey('dictation-stop')));
      await frames(tester);
      expect(find.byKey(const ValueKey('dictation-stop')), findsNothing);
      // Whatever was heard, out of the box.
      await tester.enterText(find.byType(TextField), '');
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pump(const Duration(milliseconds: 30));
      await press(tester, LogicalKeyboardKey.enter);
      expect(wire.written, isEmpty);
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow'});
      await close(tester, chat);
    }, variant: linux);

    void say(_Wire wire, String text) => wire.ev({
      'type': 'assistant',
      'message': {
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
    });

    /// A card at the end of a conversation long enough to scroll, so that
    /// each new line moves it up.
    Future<(AgentChat, _Wire)> moving(WidgetTester tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      for (var i = 0; i < 60; i++) {
        say(wire, 'line number $i');
      }
      wire.ev(_ask('r1'));
      await rest(tester);
      return (chat, wire);
    }

    testWidgets('Allow answers a mouse\'s click while the conversation keeps '
        'moving', (tester) async {
      final (chat, wire) = await moving(tester);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(1, 1));
      final was = tester.getRect(allow('r1'));
      for (var i = 0; i < 4; i++) {
        say(wire, 'more $i');
        await frames(tester);
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        tester.getRect(allow('r1')).top,
        lessThan(was.top),
        reason: 'moved',
      );
      say(wire, 'and more');
      await frames(tester);
      final at = tester.getCenter(allow('r1'));
      await mouse.moveTo(at);
      await mouse.down(at);
      await mouse.up();
      await frames(tester);
      expect(answers(wire), {'r1': 'allow'});
      await mouse.removePointer();
      await close(tester, chat);
    }, variant: linux);

    testWidgets('Allow brought under a pointer that was not on it waits', (
      tester,
    ) async {
      final (chat, wire) = await moving(tester);
      final first = tester.getCenter(allow('r1'));
      say(wire, 'one');
      await rest(tester);
      final line = first.dy - tester.getCenter(allow('r1')).dy;
      expect(line, greaterThan(0));
      // Where Allow will be, five lines from now.
      final at = tester.getCenter(allow('r1')) - Offset(0, line * 5);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: at);
      await rest(tester);
      for (var i = 0; i < 5; i++) {
        say(wire, 'moved $i');
        await frames(tester);
      }
      expect(tester.getRect(allow('r1')).contains(at), isTrue);
      await mouse.down(at);
      await mouse.up();
      await tester.pump();
      expect(wire.written, isEmpty);
      await rest(tester);
      // Rested on it since, it counts though it moved a little.
      final list = tester
          .stateList<ScrollableState>(find.byType(Scrollable))
          .firstWhere((st) => st.position.maxScrollExtent > 0)
          .position;
      final top = tester.getRect(allow('r1')).top;
      list.jumpTo(list.pixels - 8);
      await frames(tester);
      expect(tester.getRect(allow('r1')).top, isNot(top), reason: 'moved');
      await mouse.down(at);
      await mouse.up();
      await frames(tester);
      expect(answers(wire), {'r1': 'allow'});
      await mouse.removePointer();
      await close(tester, chat);
    }, variant: linux);

    testWidgets('a click too soon is not met with silence', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.ev(_ask('r1'));
      await frames(tester);
      TuiSplitButton button() =>
          tester.widget<TuiSplitButton>(find.byType(TuiSplitButton));
      expect(button().unready, isFalse);
      tester.takeAnnouncements();
      await tester.tap(allow('r1'));
      await tester.pump();
      expect(button().unready, isTrue);
      expect(tester.takeAnnouncements().map((a) => a.message), [
        'Not ready yet.',
      ]);
      await rest(tester);
      expect(button().unready, isFalse);
      expect(wire.written, isEmpty);
      await close(tester, chat);
    }, variant: linux);

    testWidgets('the hint says what Enter does from where the focus is', (
      tester,
    ) async {
      final (chat, wire) = await open(tester, asks: ['r1', 'r2']);
      Finder hint(String id, String text) =>
          find.descendant(of: card(id), matching: find.text(text));
      FocusManager.instance.primaryFocus!.unfocus();
      await frames(tester);
      expect(hint('r1', '⏎ allow · esc deny'), findsOneWidget);
      // Enter answers the older card first.
      expect(
        find.descendant(of: card('r2'), matching: find.textContaining('⏎')),
        findsNothing,
      );
      await tester.tap(find.byType(TextField));
      await frames(tester);
      expect(
        hint('r1', 'Click the conversation to use ⏎ and esc'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), 'wait');
      FocusManager.instance.primaryFocus!.unfocus();
      await frames(tester);
      expect(
        hint('r1', 'Clear the message box to use ⏎ and esc'),
        findsOneWidget,
      );
      expect(find.text('⏎ allow · esc deny'), findsNothing);
      await close(tester, chat);
    }, variant: linux);

    Map<String, dynamic> running(String id, String command) {
      final ask = _ask(id);
      (ask['request'] as Map)['input'] = {'command': command};
      return ask;
    }

    String steps(int count) =>
        [for (var i = 0; i < count; i++) 'echo step $i'].join('\n');

    ScrollPosition conversation(WidgetTester tester) => tester
        .stateList<ScrollableState>(find.byType(Scrollable))
        .firstWhere((st) => st.position.maxScrollExtent > 0)
        .position;

    testWidgets(
      'a command opened taller than the window with Show all starts at its '
      'start, and does not show a read-to-end blocker',
      (tester) async {
        _big(tester);
        final (chat, wire) = await _chat();
        await tester.pumpWidget(_view(chat));
        for (var i = 0; i < 20; i++) {
          say(wire, 'line number $i');
        }
        final lines = [for (var i = 0; i < 99; i++) 'echo step $i'];
        lines[30] = 'rm -rf /srv';
        wire.ev(running('r1', lines.join('\n')));
        await rest(tester);
        FocusManager.instance.primaryFocus!.unfocus();
        await frames(tester);
        expect(find.textContaining('Read to the end'), findsNothing);
        expect(find.textContaining('Read skipped lines'), findsNothing);
        expect(find.text('⏎ allow · esc deny'), findsOneWidget);
        await tester.tap(find.text('Show all'));
        await rest(tester);
        expect(
          tester.getSize(card('r1')).height,
          greaterThan(1800),
          reason: 'taller than two views: the middle is in neither end',
        );
        final top = tester.getRect(find.byKey(const ValueKey('conversation')));
        expect(
          tester.getRect(card('r1')).top,
          closeTo(top.top, 1),
          reason: 'at the start of the command',
        );
        expect(wire.written, isEmpty);
        await press(tester, LogicalKeyboardKey.enter);
        expect(answers(wire), {'r1': 'allow'});
        await close(tester, chat);
      },
      variant: linux,
    );

    testWidgets('a command opened as a new line arrives stays at its start', (
      tester,
    ) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      for (var i = 0; i < 20; i++) {
        say(wire, 'line number $i');
      }
      wire.ev(running('r1', steps(99)));
      await rest(tester);
      // The end is being gone to when the tap comes.
      say(wire, 'one more');
      await tester.idle();
      await tester.tap(find.text('Show all'));
      await rest(tester);
      expect(
        tester.getRect(card('r1')).top,
        closeTo(
          tester.getRect(find.byKey(const ValueKey('conversation'))).top,
          1,
        ),
      );
      await close(tester, chat);
    }, variant: linux);

    testWidgets('the hint says Enter allows only when it would: not during the '
        'wait, not with something over the card, and the card keeps its size', (
      tester,
    ) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.ev(_ask('r1'));
      await frames(tester);
      expect(find.text('⏎ allow · esc deny'), findsNothing);
      expect(find.text('esc deny'), findsOneWidget);
      final size = tester.getSize(card('r1'));
      await rest(tester);
      expect(find.text('⏎ allow · esc deny'), findsOneWidget);
      expect(tester.getSize(card('r1')), size);

      final over = OverlayEntry(
        builder: (_) =>
            const Positioned.fill(child: ColoredBox(color: Color(0xFF000000))),
      );
      Overlay.of(tester.element(card('r1'))).insert(over);
      await rest(tester);
      expect(find.text('⏎ allow · esc deny'), findsNothing);
      over.remove();
      over.dispose();
      await rest(tester);
      expect(find.text('⏎ allow · esc deny'), findsOneWidget);

      unawaited(
        showDialog<void>(
          context: tester.element(card('r1')),
          builder: (_) => const Dialog(child: Text('asks first')),
        ),
      );
      await tester.pumpAndSettle();
      await rest(tester);
      expect(
        find.descendant(of: card('r1'), matching: find.textContaining('⏎')),
        findsNothing,
      );
      expect(find.text('esc deny'), findsNothing);
      await close(tester, chat);
    }, variant: linux);

    testWidgets('while dictating the hint says nothing of the keys', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      dictationEnginesOverride = [FakeEngine()];
      dictationEngine.value = 'device';
      addTearDown(() {
        dictationEnginesOverride = null;
        dictationEngine.value = null;
      });
      final (chat, wire) = await open(tester);
      await tester.tap(find.byKey(const ValueKey('mic-button')));
      await rest(tester);
      FocusManager.instance.primaryFocus!.unfocus();
      await rest(tester);
      expect(
        find.descendant(of: card('r1'), matching: find.textContaining('⏎')),
        findsNothing,
      );
      expect(find.text('esc deny'), findsNothing);
      expect(wire.written, isEmpty);
      await close(tester, chat);
    }, variant: linux);

    final android = TargetPlatformVariant.only(TargetPlatform.android);

    /// Two cards at the end of a conversation long enough to scroll, on a
    /// phone.
    Future<(AgentChat, _Wire)> twoOnAPhone(
      WidgetTester tester, {
      required String first,
      required String second,
      double keyboard = 0,
    }) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(390, 844)
        ..viewInsets = FakeViewPadding(bottom: keyboard);
      addTearDown(tester.view.reset);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      for (var i = 0; i < 40; i++) {
        say(wire, 'line number $i');
      }
      wire.ev(running('r1', first));
      wire.ev(running('r2', second));
      await rest(tester);
      // No mouse, whatever an earlier test left behind.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.removePointer();
      return (chat, wire);
    }

    for (final over in const [128, 240, 400]) {
      testWidgets('tool rows arriving over $over ms do not let a tap for one '
          'card allow the one that came under the finger', (tester) async {
        final (chat, wire) = await twoOnAPhone(
          tester,
          first: 'ls',
          second: 'rm -rf /srv',
        );
        final aim = tester.getCenter(allow('r1'));
        // As many rows as push one card to where the other was.
        for (var i = 0; i < 3; i++) {
          wire.ev({
            'type': 'assistant',
            'message': {
              'content': [
                {
                  'type': 'tool_use',
                  'id': 'read-$i',
                  'name': 'Read',
                  'input': {'file_path': '/srv/svc/file_$i.dart'},
                },
              ],
            },
          });
          for (var f = 0; f < 4; f++) {
            await tester.pump(Duration(milliseconds: over ~/ 12));
          }
        }
        expect(
          tester.getRect(allow('r2')).contains(aim),
          isTrue,
          reason: 'the other card is under the finger',
        );
        await tester.tapAt(aim);
        await frames(tester);
        expect(wire.written, isEmpty);
        // Seen where it is now, it is the person's to allow.
        await rest(tester);
        await tester.tapAt(aim);
        await frames(tester);
        expect(answers(wire), {'r2': 'allow'});
        await close(tester, chat);
      }, variant: android);
    }

    testWidgets('a keyboard sliding away does not let a tap for one card '
        'allow the one that came under the finger', (tester) async {
      final (chat, wire) = await twoOnAPhone(
        tester,
        first: 'rm -rf /srv',
        second: 'ls',
        keyboard: 300,
      );
      final apart =
          tester.getCenter(allow('r2')).dy - tester.getCenter(allow('r1')).dy;
      expect(apart, inInclusiveRange(100, 300));
      // A keyboard as tall as one card is from the next.
      tester.view.viewInsets = FakeViewPadding(bottom: apart);
      await rest(tester);
      final aim = tester.getCenter(allow('r2'));
      for (var i = 1; i <= 16; i++) {
        tester.view.viewInsets = FakeViewPadding(bottom: apart * (16 - i) / 16);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        tester.getRect(allow('r1')).contains(aim),
        isTrue,
        reason: 'the other card is under the finger',
      );
      await tester.tapAt(aim);
      await frames(tester);
      expect(wire.written, isEmpty);
      await close(tester, chat);
    }, variant: android);

    testWidgets('text that grows slowly, 22 every 300 ms, does not hold Allow '
        'back', (tester) async {
      final (chat, wire) = await twoOnAPhone(
        tester,
        first: 'ls',
        second: 'pwd',
      );
      final was = tester.getRect(allow('r2')).top;
      for (var i = 1; i <= 6; i++) {
        tester.view.viewInsets = FakeViewPadding(bottom: 22.0 * i);
        for (var f = 0; f < 6; f++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }
      expect(tester.getRect(allow('r2')).top, closeTo(was - 132, 1));
      tester.view.viewInsets = const FakeViewPadding(bottom: 154);
      await tester.pump(const Duration(milliseconds: 30));
      await tester.tap(allow('r2'));
      await frames(tester);
      expect(answers(wire), {'r2': 'allow'});
      await close(tester, chat);
    }, variant: android);

    testWidgets('a mouse used earlier does not take the finger\'s protection '
        'off: rows push the other card under the tap', (tester) async {
      final (chat, wire) = await twoOnAPhone(
        tester,
        first: 'ls',
        second: 'rm -rf /srv',
      );
      // A trackpad was used, and its pointer rests out of the way.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(1, 1));
      final aim = tester.getCenter(allow('r1'));
      for (var i = 0; i < 3; i++) {
        wire.ev({
          'type': 'assistant',
          'message': {
            'content': [
              {
                'type': 'tool_use',
                'id': 'read-$i',
                'name': 'Read',
                'input': {'file_path': '/srv/svc/file_$i.dart'},
              },
            ],
          },
        });
        for (var f = 0; f < 4; f++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
      }
      expect(
        tester.getRect(allow('r2')).contains(aim),
        isTrue,
        reason: 'the other card is under the finger',
      );
      await tester.tapAt(aim);
      await frames(tester);
      expect(wire.written, isEmpty);
      await rest(tester);
      await tester.tapAt(aim);
      await frames(tester);
      expect(answers(wire), {'r2': 'allow'});
      await mouse.removePointer();
      await close(tester, chat);
    }, variant: android);

    for (final shift in const [36.0, 40.0, 44.0, 46.0]) {
      for (final resting in const [false, true]) {
        testWidgets('"Tell Claude…" that a shift of $shift px turns into Allow '
            'under the finger allows nothing'
            '${resting ? ', with a mouse left on the screen' : ''}', (
          tester,
        ) async {
          tester.view
            ..devicePixelRatio = 1
            ..physicalSize = const Size(390, 844)
            ..viewInsets = FakeViewPadding(bottom: shift);
          addTearDown(tester.view.reset);
          final (chat, wire) = await _chat();
          await tester.pumpWidget(_view(chat));
          for (var i = 0; i < 40; i++) {
            say(wire, 'line number $i');
          }
          wire.ev(running('r1', 'rm -rf /srv'));
          await rest(tester);
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: const Offset(1, 1));
          if (!resting) await mouse.removePointer();
          final tell = tester.getRect(
            find.descendant(
              of: card('r1'),
              matching: find.text('Tell Claude…'),
            ),
          );
          // On the words of "Tell Claude…", above where Allow ends in x.
          final aim = Offset(
            math.min(tell.center.dx, tester.getRect(allow('r1')).right - 1),
            tell.center.dy,
          );
          final button = find.ancestor(
            of: allow('r1'),
            matching: find.byType(TuiSplitButton),
          );
          // The strip over the keyboard closes: all of it moves down.
          tester.view.viewInsets = FakeViewPadding.zero;
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 30));
          expect(
            tester.getRect(button).contains(aim),
            isTrue,
            reason: 'Allow is under the finger',
          );
          await tester.tapAt(aim);
          await frames(tester);
          expect(wire.written, isEmpty);
          // Seen where it is now, it is the person's to allow.
          await rest(tester);
          await tester.tapAt(aim);
          await frames(tester);
          expect(answers(wire), {'r1': 'allow'});
          if (resting) await mouse.removePointer();
          await close(tester, chat);
        }, variant: android);
      }
    }

    testWidgets('a command too tall to fit is read to its end with Page Down, '
        'with no mouse, and then allowed', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      for (var i = 0; i < 20; i++) {
        say(wire, 'line number $i');
      }
      wire.ev(running('r1', steps(99)));
      await rest(tester);
      final showAll = find.text('Show all');
      for (var i = 0; i < 40; i++) {
        if (Focus.of(tester.element(showAll)).hasPrimaryFocus) break;
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      await press(tester, LogicalKeyboardKey.enter);
      await rest(tester);
      expect(showAll, findsNothing);
      final list = conversation(tester);
      final start = list.pixels;
      await press(tester, LogicalKeyboardKey.pageDown);
      expect(list.pixels, greaterThan(start));
      await press(tester, LogicalKeyboardKey.pageUp);
      expect(list.pixels, closeTo(start, 1));
      for (var i = 0; i < 20 && list.pixels < list.maxScrollExtent; i++) {
        await press(tester, LogicalKeyboardKey.pageDown);
      }
      expect(list.pixels, closeTo(list.maxScrollExtent, 1));
      await rest(tester);
      await tabTo(tester, 'r1');
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow'});
      await close(tester, chat);
    }, variant: linux);

    testWidgets('a refused call asked to be retried is asked once, however '
        'often its button is pressed', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': 'c-r1',
              'name': 'Bash',
              'input': {'command': 'git push origin feature/export'},
            },
          ],
        },
      });
      wire.ev({
        'type': 'user',
        'message': {
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'c-r1',
              'content': 'The user denied this.',
              'is_error': true,
            },
          ],
        },
      });
      await rest(tester);
      final once = find.text('Allow once');
      // Twice in one frame: the row then has nothing left to press.
      await tester.tap(once);
      await tester.tap(once);
      await rest(tester);
      expect(once, findsNothing);
      expect(find.text('Allow always…'), findsNothing);
      expect(find.text('Allowed once, trying again'), findsOneWidget);
      expect(
        wire.written.where((l) => '$l'.contains('please retry it')),
        hasLength(1),
      );
      await close(tester, chat);
    }, variant: linux);

    testWidgets('a held key answers one card only', (tester) async {
      final (chat, wire) = await open(tester, asks: ['r1', 'r2', 'r3']);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await frames(tester);
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
        await frames(tester);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow'});
      // A second press answers the next one.
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow', 'r2': 'allow'});
      await close(tester, chat);
    }, variant: linux);

    testWidgets('with two waiting, the focused card is the one answered, by '
        'its button or its text', (tester) async {
      final (chat, wire) = await open(tester, asks: ['r1', 'r2', 'r3']);
      focusAllow(tester, 'r2');
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r2': 'allow'});
      await tester.tap(
        find.descendant(of: card('r3'), matching: find.byType(SelectableText)),
      );
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r2': 'allow', 'r3': 'allow'});
      await close(tester, chat);
    }, variant: linux);

    testWidgets('text selected in an answer is the conversation: Enter '
        'allows', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': 'I will push the branch.'},
          ],
        },
      });
      await frames(tester);
      await tester.tap(find.byType(EditableText));
      await tester.pump();
      wire.ev(_ask('r1'));
      await frames(tester);
      final region = tester.state<SelectableRegionState>(
        find.byType(SelectableRegion).first,
      );
      await tester.tap(
        find.textContaining('I will push'),
        kind: PointerDeviceKind.mouse,
      );
      await frames(tester);
      expect(
        FocusManager.instance.primaryFocus!.context!
            .findAncestorStateOfType<SelectableRegionState>(),
        region,
      );
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(answers(wire), {'r1': 'allow'});
      await close(tester, chat);
    }, variant: linux);

    testWidgets('a card another device answered takes no key', (tester) async {
      final (chat, wire) = await open(tester);
      wire.ev({'relay': 'answered', 'request_id': 'r1', 'by': 'tablet'});
      await frames(tester);
      await press(tester, LogicalKeyboardKey.enter);
      await press(tester, LogicalKeyboardKey.escape);
      expect(wire.written, isEmpty);
      expect(find.text('Answered on tablet'), findsOneWidget);
      await close(tester, chat);
    }, variant: linux);

    testWidgets('Tell Claude denies with those words; Enter in its field '
        'allows nothing', (tester) async {
      final (chat, wire) = await open(tester);
      await tester.tap(find.text('Tell Claude…'));
      await frames(tester);
      final field = find.descendant(
        of: card('r1'),
        matching: find.byType(TextField),
      );
      expect(
        tester.widget<TextField>(field).focusNode!.hasPrimaryFocus,
        isTrue,
      );
      await press(tester, LogicalKeyboardKey.enter);
      // Nor once the focus has left the open field.
      FocusManager.instance.primaryFocus!.unfocus();
      await frames(tester);
      await press(tester, LogicalKeyboardKey.enter);
      await press(tester, LogicalKeyboardKey.escape);
      expect(wire.written, isEmpty);
      await tester.tap(field);
      await tester.pump();
      await tester.enterText(field, 'use make push');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await frames(tester);
      expect(wire.written, hasLength(1));
      expect(answers(wire), {'r1': 'deny'});
      expect(
        wire.written.single['response']['response']['message'],
        'The user denied this and says: use make push',
      );
      await close(tester, chat);
    }, variant: linux);

    /// A Bash call [id] and what came back of it.
    void ran(_Wire wire, String id, String command, {String? refused}) {
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': id,
              'name': 'Bash',
              'input': {'command': command},
            },
          ],
        },
      });
      wire.ev({
        'type': 'user',
        'message': {
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': id,
              'content': refused ?? 'done',
              'is_error': refused != null,
            },
          ],
        },
      });
    }

    testWidgets('Allow always saves the rule before it asks for the retry, '
        'says when it could not, and the row is quiet once the call went '
        'through (#1259)', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      ran(wire, 'c1', 'git push origin feature', refused: 'The user denied.');
      await rest(tester);
      await tester.tap(find.text('Allow always…'));
      await rest(tester);
      await tester.tap(find.text('For this agent'));
      await rest(tester);
      final save = wire.written.last;
      expect(save['type'], 'control_request');
      expect(save['request'], {
        'subtype': 'jeansh_allow_rules',
        'updatedPermissions': [
          {
            'type': 'addRules',
            'behavior': 'allow',
            'destination': 'session',
            'rules': [
              {'toolName': 'Bash', 'ruleContent': 'git push origin feature'},
            ],
          },
        ],
      });
      expect(find.text('Saving the rule…'), findsOneWidget);
      expect(
        wire.written.where((l) => '$l'.contains('please retry it')),
        isEmpty,
      );

      // A jeansh-agent from before this.
      wire.ev({
        'relay': 'rejected',
        'request_id': save['request_id'],
        'reason': 'this control request is not forwarded',
      });
      await rest(tester);
      expect(
        find.text(
          'Allowed, trying again. The rule was not saved: '
          "this host's jeansh-agent is too old",
        ),
        findsOneWidget,
      );
      expect(find.textContaining('not forwarded'), findsNothing);
      expect('${wire.written.last}', contains('please retry it'));

      // Another command, and the same one refused again, change nothing.
      ran(wire, 'c2', 'git status');
      await rest(tester);
      expect(find.text('Blocked, then allowed'), findsNothing);
      ran(wire, 'c3', 'git push origin feature');
      await rest(tester);
      expect(find.text('Blocked, then allowed'), findsOneWidget);
      expect(find.text('Allow once'), findsNothing);
      expect(find.text('Allow always…'), findsNothing);
      await close(tester, chat);
    }, variant: linux);

    testWidgets('a failed command whose output imitates a refusal does not '
        'show a refusal row (#1287)', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': 'c-spoof',
              'name': 'Bash',
              'input': {'command': 'cat refusal_fixture.log; exit 1'},
            },
          ],
        },
      });
      wire.ev({
        'type': 'user',
        'message': {
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'c-spoof',
              'content':
                  "Exit code 1\nThe user doesn't want to proceed with this "
                  'tool use. The tool use was rejected.',
              'is_error': true,
            },
          ],
        },
        'tool_result_meta': [
          {
            'id': 'c-spoof',
            'permission_decision': {
              'decision': 'accept',
              'source': 'user_temporary',
            },
          },
        ],
      });
      await rest(tester);
      expect(find.text('Denied by you'), findsNothing);
      expect(find.text('Blocked by a permission rule'), findsNothing);
      expect(find.text('Allow once'), findsNothing);
      expect(find.text('Allow always…'), findsNothing);
      await close(tester, chat);
    }, variant: linux);

    testWidgets('a call Claude Code\'s safety check refused has nothing to '
        'press (#1259)', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      ran(
        wire,
        'c1',
        'rm -rf /',
        refused:
            'Permission for this command was denied by a built-in Claude '
            'Code safety check, not by the user.',
      );
      await rest(tester);
      expect(find.text('Blocked by a safety check'), findsOneWidget);
      expect(find.textContaining('in a simpler form'), findsOneWidget);
      expect(find.text('Why?'), findsOneWidget);
      expect(find.text('Allow once'), findsNothing);
      expect(find.text('Allow always…'), findsNothing);
      await close(tester, chat);
    }, variant: linux);

    testWidgets('a kept rule asks for the retry and is a line of the chat; '
        'one Auto mode drops is not promised as always (#1259)', (
      tester,
    ) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.ev({'relay': 'settings_changed', 'permission_mode': 'auto'});
      const auto = 'Permission denied by the auto mode classifier.';
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': 'c1',
              'name': 'Write',
              'input': {'file_path': '/p/.claude/settings.json'},
            },
          ],
        },
      });
      wire.ev({
        'type': 'user',
        'message': {
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'c1',
              'content': auto,
              'is_error': true,
            },
          ],
        },
      });
      await rest(tester);
      await tester.tap(find.text('Allow always…'));
      await rest(tester);
      await tester.tap(find.text('Always for this project'));
      await rest(tester);
      wire.ev({
        'relay': 'rules_kept',
        'request_id': wire.written.last['request_id'],
        'destination': 'localSettings',
        'project': 'svc',
        'rules': ['Edit(//p/.claude/settings.json)'],
      });
      await rest(tester);
      expect('${wire.written.last}', contains('please retry it'));
      expect(
        find.textContaining('Auto mode still checks this kind of call'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Always allowed in svc: Edit(//p/.claude/settings.json)',
        ),
        findsOneWidget,
      );

      // A command of two lines has no rule: once, and why.
      ran(wire, 'c2', 'python3 -c\nprint(1)', refused: auto);
      await rest(tester);
      expect(find.textContaining('cannot be allowed for good'), findsOneWidget);
      expect(find.text('Allow always…'), findsNothing);
      final before = wire.written.length;
      await tester.tap(find.text('Allow once'));
      await rest(tester);
      expect(wire.written, hasLength(before + 1));
      expect('${wire.written.last}', contains('please retry it'));
      await close(tester, chat);
    }, variant: linux);

    testWidgets('a refused call shows once, as its row, which can allow it '
        'after all', (tester) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(_view(chat));
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {
              'type': 'tool_use',
              'id': 'c-r1',
              'name': 'Bash',
              'input': {'command': 'git push origin feature/export'},
            },
          ],
        },
      });
      wire.ev(_ask('r1'));
      await frames(tester);
      await tester.tap(find.text('Deny'));
      await frames(tester);
      // Until the call's own result is in, the card says it.
      expect(find.text('Denied by you'), findsOneWidget);
      wire.ev({
        'type': 'user',
        'message': {
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'c-r1',
              'content': 'The user denied this.',
              'is_error': true,
            },
          ],
        },
      });
      await frames(tester);
      expect(find.text('Denied by you'), findsOneWidget);
      expect(find.text('Allow once'), findsOneWidget);
      expect(find.text('Allow always…'), findsOneWidget);
      // Its button, as it appears, takes no key; after a moment it does.
      Focus.of(tester.element(find.text('Allow once'))).requestFocus();
      await tester.pump();
      final before = wire.written.length;
      await press(tester, LogicalKeyboardKey.enter);
      await press(tester, LogicalKeyboardKey.space);
      expect(wire.written, hasLength(before));
      await rest(tester);
      await press(tester, LogicalKeyboardKey.enter);
      expect(wire.written, hasLength(greaterThan(before)));
      await close(tester, chat);
    });
  });
  group("the plan's usage limit line (#1276)", () {
    final now = DateTime(2026, 6, 10, 20); // a Wednesday
    int ms(Duration from) => now.add(from).millisecondsSinceEpoch;
    Finder button(String action) => find.byKey(ValueKey('limit-$action'));

    Future<(AgentChat, _Wire)> pumped(
      WidgetTester tester, {
      bool knows = true,
    }) async {
      _big(tester);
      chatNow = () => now;
      addTearDown(() => chatNow = DateTime.now);
      final (chat, wire) = await _chat(attached: {if (knows) 'limit': true});
      await tester.pumpWidget(_view(chat));
      await _settle(tester);
      return (chat, wire);
    }

    Future<void> say(
      WidgetTester tester,
      _Wire wire,
      Map<String, dynamic> limit,
    ) async {
      wire.relay('limit', limit);
      await _settle(tester);
    }

    testWidgets('a wait says when, and goes off and back on', (tester) async {
      final (chat, wire) = await pumped(tester);
      expect(find.byType(LimitLine), findsNothing);
      final times = {
        'at': ms(const Duration(hours: 3, minutes: 10)),
        'reset': ms(const Duration(hours: 3)),
        'window': 'five_hour',
      };
      await say(tester, wire, {'state': 'waiting', ...times});
      expect(
        find.text('5-hour limit reached · Continues by itself at 23:10'),
        findsOneWidget,
      );
      expect(button('now'), findsNothing);

      await tester.tap(button('off'));
      expect(wire.written.last, {'type': 'jeansh_limit', 'action': 'off'});
      await say(tester, wire, {'state': 'held', 'why': 'off', ...times});
      expect(
        find.text(
          '5-hour limit reached · Will not continue by itself · resets 23:00',
        ),
        findsOneWidget,
      );
      await tester.tap(button('on'));
      expect(wire.written.last, {'type': 'jeansh_limit', 'action': 'on'});
      await say(tester, wire, {'state': 'none', 'why': 'continued'});
      expect(find.byType(LimitLine), findsNothing);
      await _close(tester, chat);
    });

    testWidgets('once its time has come it is taken by a message, or sent '
        'now, but not while claude wakes', (tester) async {
      final (chat, wire) = await pumped(tester);
      await say(tester, wire, {
        'state': 'waiting',
        'at': ms(const Duration(seconds: 30)),
      });
      expect(
        find.text('Usage limit reached · Continues by itself at 20:00'),
        findsOneWidget,
      );
      // The words change by themselves when the time comes.
      chatNow = () => now.add(const Duration(seconds: 31));
      await tester.pump(const Duration(seconds: 31));
      expect(
        find.text(
          'Usage limit reached · Continuing now. A message you send takes '
          'its place',
        ),
        findsOneWidget,
      );
      expect(button('off'), findsOneWidget);
      await tester.tap(button('now'));
      expect(wire.written.last, {'type': 'jeansh_limit', 'action': 'now'});

      wire.logged('waking', {'by': 'jeansh'});
      await _settle(tester);
      expect(button('now'), findsNothing);
      expect(button('off'), findsOneWidget);
      await _close(tester, chat);
    });

    testWidgets('each reason it is held offers what the relay takes', (
      tester,
    ) async {
      final (chat, wire) = await pumped(tester);
      final ahead = ms(const Duration(days: 5));
      for (final (limit, words, action) in [
        (
          {'why': 'passed', 'reset': ms(const Duration(hours: -1))},
          'The weekly limit has reset · Will not continue by itself',
          'now',
        ),
        (
          {'why': 'far', 'reset': ahead},
          'Weekly limit reached · Resets Mon 20:00, more than a day away',
          'on',
        ),
        (
          {'why': 'no_reset'},
          'Weekly limit reached · No reset time was given',
          'now',
        ),
        (
          {'why': 'tries', 'reset': ahead},
          'Weekly limit reached · Tried 3 times without finishing a turn',
          'now',
        ),
        // Turned off with the reset gone by: only the line itself is left.
        (
          {'why': 'off', 'reset': ms(const Duration(hours: -1))},
          'Weekly limit reached · Will not continue by itself',
          'now',
        ),
      ]) {
        await say(tester, wire, {
          'state': 'held',
          'window': 'seven_day',
          ...limit,
        });
        expect(find.text(words), findsOneWidget, reason: '$limit');
        expect(
          find.descendant(
            of: find.byType(LimitLine),
            matching: find.byType(TuiButton),
          ),
          findsOneWidget,
        );
        expect(button(action), findsOneWidget, reason: '$limit');
      }
      await _close(tester, chat);
    });

    testWidgets('a far reset drops "more than a day" within the day, and '
        'offers Continue once it has passed', (tester) async {
      final (chat, wire) = await pumped(tester);
      await say(tester, wire, {
        'state': 'held',
        'why': 'far',
        'reset': ms(const Duration(hours: 26)),
      });
      expect(
        find.text(
          'Usage limit reached · Resets Thu 22:00, more than a day away',
        ),
        findsOneWidget,
      );
      // Two hours before the reset: the words change by themselves.
      chatNow = () => now.add(const Duration(hours: 24));
      await tester.pump(const Duration(hours: 2));
      expect(
        find.text(
          'Usage limit reached · Will not continue by itself · resets 22:00',
        ),
        findsOneWidget,
      );
      expect(button('on'), findsOneWidget);
      expect(button('now'), findsNothing);
      chatNow = () => now.add(const Duration(hours: 26));
      await tester.pump(const Duration(hours: 24));
      expect(
        find.text('Usage limit reached · Will not continue by itself'),
        findsOneWidget,
      );
      expect(button('on'), findsNothing);
      expect(button('now'), findsOneWidget);
      await _close(tester, chat);
    });

    testWidgets('a running turn or an open question takes "Continuing now" and '
        'Continue away', (tester) async {
      final (chat, wire) = await pumped(tester);
      final due = {'state': 'waiting', 'at': ms(Duration.zero)};
      final held = {'state': 'held', 'why': 'tries'};
      for (final question in [false, true]) {
        if (question) {
          wire.ev(_ask('r1'));
        } else {
          _turn(wire);
        }
        await say(tester, wire, due);
        expect(chat.working || chat.waitsForAnswer, isTrue);
        expect(find.text('Usage limit reached'), findsOneWidget);
        expect(button('now'), findsNothing);
        expect(button('off'), findsOneWidget);
        await say(tester, wire, held);
        expect(button('now'), findsNothing);
        wire.ev({'type': 'result', 'subtype': 'success', 'result': 'ok'});
        wire.logged('answered', {'request_id': 'r1', 'cancelled': true});
        await _settle(tester);
        expect(button('now'), findsOneWidget);
      }
      await _close(tester, chat);
    });

    testWidgets('at text scale 3 on a short phone the line scrolls instead of '
        'overflowing', (tester) async {
      for (final size in const [Size(390, 420), Size(320, 480)]) {
        chatNow = () => now;
        addTearDown(() => chatNow = DateTime.now);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = 3;
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        final (chat, wire) = await _chat(attached: {'limit': true});
        await tester.pumpWidget(_view(chat));
        await say(tester, wire, {
          'state': 'waiting',
          'at': ms(const Duration(hours: 3)),
          'window': 'five_hour',
        });
        expect(tester.takeException(), isNull, reason: '$size');
        await tester.ensureVisible(button('off'));
        await tester.pump();
        await tester.tap(button('off'));
        expect(wire.written.last, {'type': 'jeansh_limit', 'action': 'off'});
        await _close(tester, chat);
      }
    });

    testWidgets('a relay from before it shows nothing', (tester) async {
      final (chat, wire) = await pumped(tester, knows: false);
      await say(tester, wire, {'state': 'waiting', 'at': ms(Duration.zero)});
      expect(find.byType(LimitLine), findsNothing);
      await _close(tester, chat);
    });
  });

  group('pictures kept once for all chats (#1328)', () {
    const mb = 1024 * 1024;

    // A picture that decodes, [size] MB of it: what follows a PNG's end is
    // not read.
    Uint8List heavy(int size) =>
        Uint8List(size * mb)..setAll(0, base64Decode(_px));

    void sent(_Wire wire, List<String> refs) => wire.logged('user', {
      'by': 'mac',
      'message': {
        'type': 'user',
        'message': {
          'role': 'user',
          'content': [
            for (final ref in refs)
              {
                'type': 'image',
                'source': {'data': '', 'omitted': true, 'ref': ref},
              },
            {'type': 'text', 'text': 'look at ${refs.join(' ')}'},
          ],
        },
      },
    });

    // Lets reads arrive and pictures decode, which fake time alone does not.
    Future<void> arrive(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
      }
      await tester.pump(const Duration(milliseconds: 500));
    }

    AgentChat bare(
      Future<Uint8List> Function(String ref) pictures, {
      String? host,
    }) => AgentChat(
      open: (_) async => throw StateError('not attached'),
      ws: 'w',
      tab: 'p-main',
      device: 'mac',
      hostKey: host,
      pictures: pictures,
    );

    // What a chat with no host keeps [ref] under.
    PictureKey key(String ref) => (host: null, ref: ref);

    // The chip's own picture of [name], in [of].
    Finder pictured(Finder of, [String? name]) => find.descendant(
      of: name == null
          ? of
          : find.descendant(of: of, matching: find.byKey(ValueKey(name))),
      matching: find.byType(Image),
    );

    Finder spinning(Finder of) =>
        find.descendant(of: of, matching: find.byType(TuiSpinner));

    test(
      '15 chats that each read 12 MB of pictures hold 24 MB in all',
      () async {
        final chats = [
          for (var i = 0; i < 15; i++) bare((_) async => heavy(3)),
        ];
        for (final (i, chat) in chats.indexed) {
          for (var p = 0; p < 4; p++) {
            expect(await chat.retryPicture('$i-$p'), hasLength(3 * mb));
          }
        }
        expect({for (final c in chats) c.pictureCache}, hasLength(1));
        final cache = chats.first.pictureCache;
        expect(cache.bytes, 24 * mb);
        // The oldest went first: the last two chats' are left.
        expect(cache.of(key('13-0')), isNotNull);
        expect(cache.of(key('12-3')), isNull);
        for (final chat in chats) {
          chat.dispose();
        }
        await pumpEventQueue();
        expect(cache.of(key('14-3')), isNull, reason: 'their chats are gone');
      },
    );

    test('a picture is read once for two chats, and goes with the last one '
        'that uses it', () async {
      final asked = <String>[];
      Future<Uint8List> read(String ref) async {
        asked.add(ref);
        return heavy(1);
      }

      final a = bare(read), b = bare(read);
      await a.retryPicture('both');
      await a.retryPicture('mine');
      expect(await b.retryPicture('both'), isNotNull);
      expect(asked, ['both', 'mine']);
      a.dispose();
      await pumpEventQueue();
      expect(b.pictureCache.of(key('both')), isNotNull);
      expect(b.pictureCache.of(key('mine')), isNull);
      b.dispose();
      await pumpEventQueue();
      expect(b.pictureCache.of(key('both')), isNull);
    });

    test("one host's picture never stands for another's, and tabs of one "
        'host share', () async {
      final asked = <String>[];
      AgentChat on(String host, int size) => bare((ref) async {
        asked.add('$host $ref');
        return heavy(size);
      }, host: host);
      final a = on('a', 1), b = on('b', 2), again = on('a', 3);
      expect(await b.retryPicture('same'), hasLength(2 * mb));
      expect(await a.retryPicture('same'), hasLength(mb));
      expect(await again.retryPicture('same'), hasLength(mb));
      expect(asked, ['b same', 'a same']);
      expect(a.pictureOf('same').bytes, hasLength(mb));
      expect(
        a.pictureCache.thumbnail(a.pictureKey('same'), 88),
        isNot(b.pictureCache.thumbnail(b.pictureKey('same'), 88)),
      );
      expect(
        HostPicture(a.pictureKey('same'), a.pictureCache),
        isNot(HostPicture(b.pictureKey('same'), b.pictureCache)),
      );
      for (final chat in [a, b, again]) {
        chat.dispose();
      }
      await pumpEventQueue();
    });

    test('the picture used longest ago is dropped first, not the one that '
        'came first', () async {
      final cache = PictureCache(limit: 10);
      void put(String ref) => cache.put(key(ref), Uint8List(4), 'chat');
      put('a');
      put('b');
      cache
        ..hold(key('a'))
        ..release(key('a'));
      await pumpEventQueue();
      put('c');
      expect(
        [
          for (final r in ['a', 'b', 'c']) cache.of(key(r)) != null,
        ],
        [true, false, true],
      );
    });

    testWidgets('a picture dropped with its tab hidden leaves none of its '
        'bytes in the image cache: its thumbnail shows again with no read, and '
        'opening it reads it', (tester) async {
      _big(tester);
      addTearDown(imageCache.clear);
      final asked = <String>[];
      final chats = <AgentChat>[];
      for (final refs in [
        ['a1', 'a2'],
        ['b1', 'b2'],
        ['c1', 'c2'],
      ]) {
        final (chat, wire) = await _chat(
          pictures: (ref) async {
            asked.add(ref);
            return heavy(6);
          },
        );
        chats.add(chat);
        // The first tab's in two messages: one picture opens by itself.
        if (refs.first == 'a1') {
          for (final ref in refs) {
            sent(wire, [ref]);
          }
        } else {
          sent(wire, refs);
        }
      }
      final shown = ValueNotifier(0);
      addTearDown(shown.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ValueListenableBuilder(
            valueListenable: shown,
            builder: (context, at, _) => IndexedStack(
              index: at,
              children: [for (final chat in chats) _view(chat)],
            ),
          ),
        ),
      );
      final cache = chats.first.pictureCache;
      Future<bool> inImageCache(ImageProvider image) async =>
          !(await image.obtainCacheStatus(
            configuration: ImageConfiguration.empty,
          ))!.untracked;
      // Built from the host and ref alone: found, so no bytes are in the key.
      ImageProvider chip(String ref) =>
          ResizeImage(HostPicture(key(ref), cache), width: 88);
      final viewer = find.byType(PictureView);
      final tiles = find.byKey(const ValueKey('attach-image1'));
      Future<void> openAndClose(Finder tile, String ref) async {
        await tester.tap(tile);
        await arrive(tester);
        expect(
          tester.widget<PictureView>(viewer).image,
          HostPicture(key(ref), cache),
        );
        expect(pictured(viewer), findsOneWidget, reason: 'its size was read');
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await arrive(tester);
        expect(viewer, findsNothing);
      }

      Future<void> show(int at) async {
        shown.value = at;
        await arrive(tester);
      }

      await arrive(tester);
      expect(asked, ['a1', 'a2'], reason: 'a hidden tab asks for nothing');
      await openAndClose(tiles.first, 'a1');
      expect(await inImageCache(chip('a1')), isTrue);

      await show(1);
      await show(2);
      expect(asked, ['a1', 'a2', 'b1', 'b2', 'c1', 'c2']);
      expect(cache.bytes, 24 * mb);
      expect([cache.of(key('a1')), cache.of(key('a2'))], [null, null]);
      expect(await inImageCache(chip('a1')), isTrue);

      // A gallery turns to a picture and holds it.
      await tester.tap(tiles);
      await arrive(tester);
      expect(
        tester.widget<PictureView>(viewer).image,
        HostPicture(key('c1'), cache),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await arrive(tester);
      expect(
        tester.widget<PictureView>(viewer).image,
        HostPicture(key('c2'), cache),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await arrive(tester);

      await show(0);
      expect(asked, hasLength(6), reason: 'the thumbnails are enough');
      expect(pictured(tiles), findsNWidgets(2));
      expect(find.text('6.0 MB'), findsNWidgets(2));

      // Whole, it is read again.
      await openAndClose(tiles.last, 'a2');
      expect(asked.skip(6), ['a2']);

      // The image cache let go of the thumbnails too: they come back.
      await show(1);
      imageCache.clear();
      await show(0);
      expect(asked.skip(7), ['a1'], reason: 'a2 is still kept');
      expect(pictured(tiles), findsNWidgets(2));

      for (final chat in chats) {
        chat.dispose();
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
      for (final ref in ['a1', 'a2', 'b1', 'b2', 'c1', 'c2']) {
        expect(cache.of(key(ref)), isNull, reason: ref);
      }
    });

    testWidgets('a picture that could not be read while the connection was '
        'away is read once it is back', (tester) async {
      _big(tester);
      addTearDown(imageCache.clear);
      var asked = 0, up = false;
      final (chat, wire) = await _chat(
        reconnectDelay: const Duration(milliseconds: 1),
        pictures: (ref) async {
          asked++;
          if (!up) throw StateError('closed');
          return heavy(1);
        },
      );
      await tester.pumpWidget(_view(chat));
      sent(wire, ['away']);
      await arrive(tester);
      await arrive(tester);
      expect(asked, 3);
      expect(find.text('tap to load again'), findsOneWidget);
      up = true;
      wire.relay('live');
      await arrive(tester);
      expect(asked, 4);
      expect(find.text('tap to load again'), findsNothing);
      expect(
        pictured(find.byKey(const ValueKey('attach-image1'))),
        findsOneWidget,
      );
      await _close(tester, chat);
    });

    testWidgets('a picture still being read shows that it is loading, behind '
        '"+N more" and in the gallery', (tester) async {
      _big(tester);
      addTearDown(imageCache.clear);
      final asked = <String>[];
      final slow = {'4': Completer<Uint8List>(), '5': Completer<Uint8List>()};
      final (chat, wire) = await _chat(
        pictures: (ref) {
          asked.add(ref);
          return slow[ref]?.future ?? Future.value(heavy(1));
        },
      );
      await tester.pumpWidget(_view(chat));
      // The message low in the view, for the list to have room above it.
      wire.ev({
        'type': 'assistant',
        'message': {
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': List.filled(12, 'line').join('\n\n')},
          ],
        },
      });
      sent(wire, ['1', '2', '3', '4', '5']);
      await arrive(tester);
      expect(asked, ['1', '2', '3']);
      await tester.tap(find.byKey(const ValueKey('attach-more')));
      await arrive(tester);
      expect(asked, ['1', '2', '3', '4', '5']);
      final row = find.byKey(const ValueKey('attach-row-image4'));
      expect(spinning(row), findsOneWidget);
      await tester.tap(row);
      await arrive(tester);
      final viewer = find.byKey(const ValueKey('gallery-picture'));
      expect(find.text('image4 · 4 of 5'), findsOneWidget);
      expect(spinning(viewer), findsOneWidget);
      expect(find.text('Picture not available.'), findsNothing);
      slow['4']!.complete(heavy(1));
      await arrive(tester);
      expect(find.byType(PictureView), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await arrive(tester);
      expect(spinning(viewer), findsOneWidget);
      expect(find.text('Picture not available.'), findsNothing);
      slow['5']!.complete(heavy(1));
      await arrive(tester);
      expect(find.byType(PictureView), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await arrive(tester);
      await _close(tester, chat);
    });

    testWidgets('tapping a single picture whose bytes were dropped opens the '
        'viewer immediately with a spinner, then the picture or an error', (
      tester,
    ) async {
      _big(tester);
      addTearDown(imageCache.clear);
      var oneReads = 0;
      final slow = {
        'one': Completer<Uint8List>(),
        'two': Completer<Uint8List>(),
      };
      final (chat, wire) = await _chat(
        reconnectDelay: const Duration(milliseconds: 1),
        pictures: (ref) {
          if (ref == 'one' && ++oneReads == 1) return Future.value(heavy(6));
          return slow[ref]!.future;
        },
      );
      final (other, _) = await _chat(pictures: (_) async => heavy(10));
      final shown = ValueNotifier(0);
      addTearDown(shown.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ValueListenableBuilder(
            valueListenable: shown,
            builder: (context, at, _) =>
                IndexedStack(index: at, children: [_view(chat), _view(other)]),
          ),
        ),
      );
      sent(wire, ['one']);
      await arrive(tester);
      // Hide this tab and fill the 24 MB cache so 'one' is dropped.
      shown.value = 1;
      await arrive(tester);
      for (final ref in ['big1', 'big2', 'big3']) {
        await tester.runAsync(() => other.retryPicture(ref));
      }
      shown.value = 0;
      await arrive(tester);
      expect(chat.pictureCache.of(key('one')), isNull);

      final tiles = find.byKey(const ValueKey('attach-image1'));
      final gallery = find.byKey(const ValueKey('gallery-picture'));
      await tester.tap(tiles.first);
      await arrive(tester);
      expect(find.byKey(const ValueKey('picture-viewer')), findsOneWidget);
      expect(spinning(gallery), findsOneWidget);
      expect(find.byType(PictureView), findsNothing);
      slow['one']!.complete(heavy(6));
      await arrive(tester);
      expect(spinning(gallery), findsNothing);
      expect(find.byType(PictureView), findsOneWidget);
      expect(
        tester.widget<PictureView>(find.byType(PictureView)).image,
        HostPicture(key('one'), chat.pictureCache),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await arrive(tester);
      expect(find.byKey(const ValueKey('picture-viewer')), findsNothing);

      // A single picture whose held read fails says so in the open viewer.
      sent(wire, ['two']);
      await arrive(tester);
      await tester.tap(tiles.last);
      await arrive(tester);
      expect(find.byKey(const ValueKey('picture-viewer')), findsOneWidget);
      expect(spinning(gallery), findsOneWidget);
      expect(find.byType(PictureView), findsNothing);
      slow['two']!.completeError(StateError('closed'));
      await arrive(tester);
      expect(spinning(gallery), findsNothing);
      expect(find.byType(PictureView), findsNothing);
      expect(find.text('Picture not available.'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await arrive(tester);

      for (final c in [chat, other]) {
        c.dispose();
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('more than 24 MB of pictures on screen are each asked of the '
        'host once', (tester) async {
      _big(tester);
      addTearDown(imageCache.clear);
      final asked = <String>[];
      final (chat, wire) = await _chat(
        pictures: (ref) async {
          asked.add(ref);
          return heavy(20);
        },
      );
      await tester.pumpWidget(_view(chat));
      sent(wire, ['x', 'y', 'z']);
      for (var i = 0; i < 4; i++) {
        await arrive(tester);
      }
      expect(asked, ['x', 'y', 'z']);
      expect(chat.pictureCache.bytes, 60 * mb);
      for (final name in ['image1', 'image2', 'image3']) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey('attach-$name')),
            matching: find.byType(Image),
          ),
          findsOneWidget,
        );
      }
      await _close(tester, chat);
    });

    testWidgets('a viewer holds its picture after its chip has gone, and '
        'lets go of it even when nobody closed it', (tester) async {
      _big(tester);
      addTearDown(imageCache.clear);
      final (chat, wire) = await _chat(pictures: (_) async => heavy(1));
      final (other, _) = await _chat(pictures: (_) async => heavy(10));
      await tester.pumpWidget(_view(chat));
      sent(wire, ['held']);
      await arrive(tester);
      await tester.tap(find.byKey(const ValueKey('attach-image1')));
      await arrive(tester);
      // Another chat takes the view under the viewer, and its pictures fill
      // the limit.
      await tester.pumpWidget(_view(other));
      await arrive(tester);
      expect(find.byKey(const ValueKey('attach-image1')), findsNothing);
      for (final ref in ['big1', 'big2', 'big3']) {
        await tester.runAsync(() => other.retryPicture(ref));
      }
      await arrive(tester);
      final cache = chat.pictureCache;
      expect(find.byType(PictureView), findsOneWidget);
      expect(cache.of(key('held')), isNotNull);
      chat.dispose();
      await arrive(tester);
      expect(cache.of(key('held')), isNotNull, reason: 'still on screen');
      // Not popped: the whole app goes.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
      expect(cache.of(key('held')), isNull);
      other.dispose();
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('taking a queued message back (#1294)', () {
    setUp(shownToasts.clear);

    Finder words() => find.byKey(const ValueKey('take-back'));
    // The box's own: a row may draw selectable text, an EditableText too.
    final field = find.descendant(
      of: find.byType(TuiInput),
      matching: find.byType(EditableText),
    );
    TextEditingController box(WidgetTester tester) =>
        tester.widget<EditableText>(field).controller;
    List<Map<String, dynamic>> asked(_Wire wire) => [
      for (final l in wire.written)
        if (l['request'] case {'subtype': 'cancel_async_message'}) l,
    ];

    /// A turn that runs, the relay and Claude each able or not.
    Future<(AgentChat, _Wire)> able(
      WidgetTester tester, {
      bool relay = true,
      bool claude = true,
      AgentPictures? pictures,
      FileBrowser? files,
      Future<List<({String path, String name})>> Function()? pickFiles,
      AgentDraftStore? drafts,
    }) async {
      _big(tester);
      final (chat, wire) = await _chat(
        pictures: pictures,
        reconnectDelay: const Duration(milliseconds: 1),
        attached: {'send_now': true, if (relay) 'take_back': true},
      );
      await tester.pumpWidget(
        _view(chat, files: files, pickFiles: pickFiles, drafts: drafts),
      );
      _turn(wire);
      wire.ev({
        'type': 'system',
        'subtype': 'init',
        'capabilities': [
          'interrupt_send_now_v1',
          if (claude) 'msg_lifecycle_v1',
        ],
      });
      await _settle(tester);
      return (chat, wire);
    }

    /// Claude's answer to the ask [line], as 2.1.358 gives it.
    void answer(_Wire wire, Map<String, dynamic> line, bool cancelled) {
      final uuid = (line['request'] as Map)['message_uuid'];
      if (cancelled) {
        wire.ev({
          'type': 'command_lifecycle',
          'state': 'cancelled',
          'command_uuid': uuid,
        });
      }
      wire.ev({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': line['request_id'],
          'response': {
            'cancelled': cancelled,
            if (cancelled) 'message_uuid': uuid,
          },
        },
      });
    }

    /// ↑ with the caret on the box's first line.
    Future<void> up(WidgetTester tester) async {
      await tester.showKeyboard(field);
      box(tester).selection = const TextSelection.collapsed(offset: 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await _settle(tester);
    }

    List<String> said(AgentChat chat) => [
      for (final e in chat.entries.whereType<ChatSaid>()) e.text,
    ];
    List<String> queued(AgentChat chat) => [
      for (final e in chat.queued.whereType<ChatSaid>()) e.text,
    ];

    testWidgets('↑ takes the latest, one at a time, above what is written', (
      tester,
    ) async {
      final (chat, wire) = await able(tester);
      _queue(chat, wire, 'first words');
      final second = _queue(chat, wire, 'second words');
      await _settle(tester);
      // On the one ↑ takes, and no other.
      expect(words(), findsOneWidget);
      expect(find.text('↑ to edit'), findsOneWidget);
      await tester.enterText(field, 'typed already');
      await up(tester);
      expect(asked(wire).single['request'], {
        'subtype': 'cancel_async_message',
        'message_uuid': second,
      });
      expect(find.text('Taking back…'), findsOneWidget);
      expect(words(), findsNothing);
      // Nothing in the box until Claude says, and a second ↑ waits.
      await up(tester);
      expect(box(tester).text, 'typed already');
      expect(asked(wire), hasLength(1));

      answer(wire, asked(wire).single, true);
      await _settle(tester);
      expect(box(tester).text, 'second words\n\ntyped already');
      expect(box(tester).selection.baseOffset, box(tester).text.length);
      expect(queued(chat), ['first words']);
      expect(said(chat), ['go']);
      expect(find.text('Taking back…'), findsNothing);

      await up(tester);
      answer(wire, asked(wire).last, true);
      await _settle(tester);
      expect(box(tester).text, 'first words\n\nsecond words\n\ntyped already');
      expect(queued(chat), isEmpty);
      expect(said(chat), ['go']);
      await _close(tester, chat);
    });

    testWidgets('Claude says it has it: it stays, sent, and a toast says so', (
      tester,
    ) async {
      final (chat, wire) = await able(tester);
      final id = _queue(chat, wire, 'too late');
      await _settle(tester);
      await up(tester);
      wire.ev({
        'type': 'command_lifecycle',
        'state': 'started',
        'command_uuid': id,
      });
      answer(wire, asked(wire).single, false);
      await _settle(tester);
      expect(box(tester).text, '');
      expect(said(chat), ['go', 'too late']);
      expect(shownToasts, ['Already sent to Claude']);
      expect(find.text('Taking back…'), findsNothing);
      await _close(tester, chat);
    });

    testWidgets('a held ↑ takes one, and the words are a button', (
      tester,
    ) async {
      final (chat, wire) = await able(tester);
      _queue(chat, wire, 'first words');
      _queue(chat, wire, 'second words');
      await _settle(tester);
      await tester.tap(field);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
      await _settle(tester);
      answer(wire, asked(wire).single, true);
      await _settle(tester);
      box(tester).selection = const TextSelection.collapsed(offset: 0);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
      await _settle(tester);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
      expect(asked(wire), hasLength(1));
      await tester.tap(words());
      await _settle(tester);
      expect(asked(wire), hasLength(2));
      await _close(tester, chat);
    });

    for (final (name, relay, claude) in [
      ('an older helper', false, true),
      ('a Claude Code without it', true, false),
    ]) {
      testWidgets('with $name ↑ stays the history, with no words', (
        tester,
      ) async {
        final (chat, wire) = await able(tester, relay: relay, claude: claude);
        _queue(chat, wire, 'waits');
        await _settle(tester);
        expect(words(), findsNothing);
        expect(_sendNow, findsOneWidget);
        await up(tester);
        expect(box(tester).text, 'go');
        expect(asked(wire), isEmpty);
        await _close(tester, chat);
      });
    }

    testWidgets('one another device takes back leaves here too', (
      tester,
    ) async {
      final (chat, wire) = await able(tester);
      final id = _queue(chat, wire, 'theirs');
      await _settle(tester);
      answer(wire, {
        'request_id': 'jeansh-take-back-elsewhere',
        'request': {'message_uuid': id},
      }, true);
      await _settle(tester);
      expect(queued(chat), isEmpty);
      expect(said(chat), ['go']);
      expect(chat.lastSent, isNot('theirs'));
      expect(box(tester).text, '');
      expect(shownToasts, isEmpty);
      await _close(tester, chat);
    });

    testWidgets('unanswered over a drop it is asked again; refused or not '
        'understood it says so', (tester) async {
      final (chat, wire) = await able(tester);
      _queue(chat, wire, 'waits');
      await _settle(tester);
      await up(tester);
      wire.relay('attached', {'send_now': true, 'take_back': true});
      wire.relay('live');
      await _settle(tester);
      expect(asked(wire), hasLength(2));
      expect(asked(wire)[1], asked(wire)[0]);

      wire.relay('rejected', {
        'request_id': asked(wire)[0]['request_id'],
        'reason': 'claude is stopped',
      });
      await _settle(tester);
      expect(shownToasts, ['Not taken back: claude is stopped']);
      expect(find.text('Taking back…'), findsNothing);

      await up(tester);
      wire.ev({
        'type': 'control_response',
        'response': {
          'subtype': 'error',
          'request_id': asked(wire).last['request_id'],
          'error': 'Unsupported control request subtype',
        },
      });
      await _settle(tester);
      expect(shownToasts.last, 'Not taken back: this Claude Code cannot.');
      expect(words(), findsNothing);
      expect(box(tester).text, '');
      await _close(tester, chat);
    });

    testWidgets('while ↑ walks the history no row offers to edit, and while '
        'one is taken back the history does not open', (tester) async {
      final (chat, wire) = await able(tester);
      await up(tester);
      expect(box(tester).text, 'go');
      _queue(chat, wire, 'arrived meanwhile');
      await _settle(tester);
      expect(_sendNow, findsOneWidget);
      expect(words(), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await _settle(tester);
      expect(box(tester).text, '');
      // A phone's way to the history is a button.
      tester.view.physicalSize = const Size(420, 900);
      await _settle(tester);
      await tester.tap(words());
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('history-button')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('history-list')), findsNothing);
      await _close(tester, chat);
    });

    testWidgets('answered while no view is up, the next one has it', (
      tester,
    ) async {
      final (chat, wire) = await able(tester);
      _queue(chat, wire, 'kept for the box');
      await _settle(tester);
      await up(tester);
      expect(asked(wire), hasLength(1));
      await tester.pumpWidget(const SizedBox());
      answer(wire, asked(wire).single, true);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(_view(chat));
      await _settle(tester);
      expect(box(tester).text, 'kept for the box');
      await _close(tester, chat);
    });

    testWidgets('a picture the echo left out is read from the host; one that '
        'cannot be is a failed chip in its place', (tester) async {
      final (chat, wire) = await able(
        tester,
        pictures: (ref) async => ref == 'there'
            ? base64Decode(_px)
            : throw const AgentCliException('gone'),
      );
      wire.logged('user', {
        'by': 'mac',
        'message': {
          'type': 'user',
          'uuid': 'u-pics',
          'message': {
            'role': 'user',
            'content': [
              for (final ref in ['lost', 'there'])
                {
                  'type': 'image',
                  'source': {
                    'type': 'base64',
                    'media_type': 'image/png',
                    'ref': ref,
                  },
                },
              {'type': 'text', 'text': '[image1] and [image2]'},
            ],
          },
        },
      });
      wire.ev({
        'type': 'command_lifecycle',
        'state': 'queued',
        'command_uuid': 'u-pics',
      });
      await _settle(tester);
      await up(tester);
      answer(wire, asked(wire).single, true);
      for (var i = 0; i < 5; i++) {
        await _settle(tester);
      }
      expect(box(tester).text, '[image1] and [image2]');
      final attached =
          (tester.state(find.byType(AgentTabView)) as MessageAttach).attached;
      expect(
        [for (final a in attached) (a.number, a.isPicture, a.error != null)],
        [(1, true, true), (2, true, false)],
      );
      expect(
        attached.first.error,
        startsWith('Picture 1 of this message is missing'),
      );
      await _close(tester, chat);
    });

    testWidgets('an exit that lost the message ends the wait with no other '
        'words, live or read over a drop', (tester) async {
      final (chat, wire) = await able(tester);
      _queue(chat, wire, 'lost with claude');
      await _settle(tester);
      await up(tester);
      wire.relay('attached', {'send_now': true, 'take_back': true});
      wire.logged('exited', {'code': 1});
      wire.logged('started');
      wire.relay('live');
      await _settle(tester);
      // Not asked of the new claude, which never had it.
      expect(asked(wire), hasLength(1));
      expect(chat.takingBack, isFalse);
      expect(shownToasts, isEmpty);
      expect(
        find.text('The agent stopped before it read this.'),
        findsOneWidget,
      );
      expect(box(tester).text, '');

      _turn(wire);
      await _settle(tester);
      _queue(chat, wire, 'lost again');
      await _settle(tester);
      await up(tester);
      wire.logged('exited', {'code': 1});
      await _settle(tester);
      expect(chat.takingBack, isFalse);
      expect(find.text('Taking back…'), findsNothing);
      await _close(tester, chat);
    });

    testWidgets('a log read again whole keeps the wait over an exit older '
        'than the message', (tester) async {
      _big(tester);
      var wire = _Wire();
      final chat = AgentChat(
        open: (_) async => wire.channel,
        ws: 'w',
        tab: 'p-main',
        device: 'mac',
      );
      await chat.connect();
      void start() {
        wire.relay('attached', {'send_now': true, 'take_back': true});
        wire.ev({
          'type': 'system',
          'subtype': 'init',
          'capabilities': ['msg_lifecycle_v1'],
        });
      }

      void waiting() {
        _turn(wire);
        wire.logged('user', {
          'by': 'mac',
          'message': {
            'type': 'user',
            'uuid': 'u-kept',
            'message': {'role': 'user', 'content': 'kept'},
          },
        });
        wire.ev({
          'type': 'command_lifecycle',
          'state': 'queued',
          'command_uuid': 'u-kept',
        });
      }

      start();
      wire.relay('live');
      await tester.pumpWidget(_view(chat));
      waiting();
      await _settle(tester);
      await up(tester);
      final line = asked(wire).single;

      wire = _Wire();
      chat.showAll();
      await _settle(tester);
      start();
      wire.logged('exited', {'code': 0});
      wire.logged('started');
      waiting();
      answer(wire, line, true);
      wire.relay('live');
      await _settle(tester);
      expect(box(tester).text, 'kept');
      expect(queued(chat), isEmpty);
      expect(said(chat), isNot(contains('kept')));
      await _close(tester, chat);
    });

    /// A queued message of another device whose picture the echo left out.
    void pictured(_Wire wire, String uuid, String text, List<String> refs) {
      wire.logged('user', {
        'by': 'mac',
        'message': {
          'type': 'user',
          'uuid': uuid,
          'message': {
            'role': 'user',
            'content': [
              for (final ref in refs)
                {
                  'type': 'image',
                  'source': {
                    'type': 'base64',
                    'media_type': 'image/png',
                    'ref': ref,
                  },
                },
              {'type': 'text', 'text': text},
            ],
          },
        },
      });
      wire.ev({
        'type': 'command_lifecycle',
        'state': 'queued',
        'command_uuid': uuid,
      });
    }

    List<ComposerAttachment> chips(WidgetTester tester) =>
        (tester.state(find.byType(AgentTabView)) as MessageAttach).attached;

    Future<void> settle5(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await _settle(tester);
      }
    }

    /// The message of another device taken back while its picture is read.
    Future<(AgentChat, _Wire, Completer<Uint8List>)> loading(
      WidgetTester tester, {
      AgentDraftStore? drafts,
    }) async {
      final read = Completer<Uint8List>();
      final (chat, wire) = await able(
        tester,
        pictures: (ref) => read.future,
        drafts: drafts,
      );
      pictured(wire, 'u-slow', '[image1] newer', ['r']);
      await _settle(tester);
      await up(tester);
      answer(wire, asked(wire).single, true);
      await _settle(tester);
      return (chat, wire, read);
    }

    /// Messages the box sent, as content blocks.
    List<Object?> sent(_Wire wire) => [
      for (final l in wire.written)
        if (l['type'] == 'user') (l['message'] as Map)['content'],
    ];

    testWidgets('the words are in the box at once, the picture loading in its '
        'chip; what comes later goes around it', (tester) async {
      final drafts = AgentDraftStore();
      final read = Completer<Uint8List>();
      final (chat, wire) = await able(
        tester,
        pictures: (ref) => read.future,
        drafts: drafts,
      );
      await tester.enterText(field, 'my draft');
      _queue(chat, wire, 'older');
      pictured(wire, 'u-slow', '[image1] newer', ['r']);
      await _settle(tester);
      await up(tester);
      answer(wire, asked(wire).single, true);
      await _settle(tester);

      expect(box(tester).text, '[image1] newer\n\nmy draft');
      expect(queued(chat), ['older']);
      expect(chat.takingBack, isFalse);
      expect(find.text('Taking back…'), findsNothing);
      final chip = chips(tester).single;
      expect((chip.number, chip.loading, chip.error), (1, true, null));
      expect(find.text('Loading…'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('attach-image1')),
          matching: find.byType(TuiSpinner),
        ),
        findsOneWidget,
      );
      // Words in the box: Send, no Stop, and a close would ask about them.
      expect(find.byKey(const ValueKey('composer-send')), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-stop')), findsNothing);
      expect(
        drafts.agentDraftForClose(_host.id, 'w', 'p-main')?.text,
        '[image1] newer\n\nmy draft',
      );

      // The next one does not wait, and goes above.
      await up(tester);
      answer(wire, asked(wire).last, true);
      await _settle(tester);
      expect(box(tester).text, 'older\n\n[image1] newer\n\nmy draft');

      read.complete(base64Decode(_px));
      await settle5(tester);
      expect(chips(tester).single, same(chip));
      expect((chip.loading, chip.size), (false, base64Decode(_px).length));
      expect(box(tester).text, 'older\n\n[image1] newer\n\nmy draft');
      await _close(tester, chat);
    });

    testWidgets('a send while a picture loads waits, and goes with it', (
      tester,
    ) async {
      final (chat, wire, read) = await loading(tester);
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(sent(wire), isEmpty);
      read.complete(base64Decode(_px));
      await settle5(tester);
      expect(
        [for (final b in sent(wire).single as List) (b as Map)['type']],
        ['image', 'text'],
      );
      expect(box(tester).text, '');
      await _close(tester, chat);
    });

    testWidgets('a picture that cannot be had: the waiting send does not go, '
        'the chip says which, and taking it out frees the send', (
      tester,
    ) async {
      final (chat, wire, read) = await loading(tester);
      await tester.tap(_sendButton);
      await _settle(tester);
      read.completeError(const AgentCliException('gone'));
      await settle5(tester);
      expect(sent(wire), isEmpty);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('attach-image1')),
          matching: find.textContaining('Picture 1 of this message is missing'),
        ),
        findsOneWidget,
      );
      expect(box(tester).text, '[image1] newer');
      // Said once: why, and not again as a refused send.
      expect(shownToasts, [chips(tester).single.error]);
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(sent(wire), isEmpty);
      expect(
        shownToasts.last,
        'Not sent: remove the attachment that failed first.',
      );
      await tester.tap(find.byTooltip('Remove image1'));
      await _settle(tester);
      expect(box(tester).text, 'newer');
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(sent(wire), hasLength(1));
      await _close(tester, chat);
    });

    testWidgets('a read that never answers is given up after 20 s; bytes that '
        'come later still fill the chip', (tester) async {
      final (chat, wire, read) = await loading(tester);
      await tester.pump(const Duration(seconds: 21));
      await settle5(tester);
      final chip = chips(tester).single;
      expect(chip.loading, isFalse);
      expect(chip.error, startsWith('Picture 1 of this message is missing'));
      read.complete(base64Decode(_px));
      await settle5(tester);
      expect((chip.image != null, chip.error), (true, null));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('attach-image1')),
          matching: find.textContaining('of this message is missing'),
        ),
        findsNothing,
      );
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(
        [for (final b in sent(wire).single as List) (b as Map)['type']],
        ['image', 'text'],
      );
      await _close(tester, chat);
    });

    testWidgets('a given-up chip taken out is not filled by the late bytes', (
      tester,
    ) async {
      final (chat, _, read) = await loading(tester);
      await tester.pump(const Duration(seconds: 21));
      await settle5(tester);
      final chip = chips(tester).single;
      await tester.tap(find.byTooltip('Remove image1'));
      await _settle(tester);
      read.complete(base64Decode(_px));
      await settle5(tester);
      expect(chip.image, isNull);
      expect(chips(tester), isEmpty);
      await _close(tester, chat);
    });

    for (final how in ['↑ to edit', 'the yes to an earlier ↑']) {
      testWidgets('a send that waits for a picture does not take along a '
          'message brought back by $how', (tester) async {
        final read = Completer<Uint8List>();
        final (chat, wire) = await able(tester, pictures: (ref) => read.future);
        _queue(chat, wire, 'older, to be edited');
        pictured(wire, 'u-slow', '[image1] newer', ['r']);
        await _settle(tester);
        final before = sent(wire).length;
        await up(tester);
        answer(wire, asked(wire).single, true);
        await _settle(tester);
        final button = how == '↑ to edit';
        if (!button) await up(tester);
        await tester.tap(_sendButton);
        await _settle(tester);
        if (button) {
          await tester.tap(words());
          await _settle(tester);
        }
        expect(asked(wire), hasLength(2));
        answer(wire, asked(wire).last, true);
        await _settle(tester);
        read.complete(base64Decode(_px));
        await settle5(tester);
        expect(sent(wire), hasLength(before));
        expect(box(tester).text, 'older, to be edited\n\n[image1] newer');
        await tester.tap(_sendButton);
        await _settle(tester);
        expect(sent(wire), hasLength(before + 1));
        await _close(tester, chat);
      });
    }

    testWidgets('a send that waits for a file going up does not take along a '
        'message brought back', (tester) async {
      addTearDown(transfers.clearFinished);
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('takeback'),
      ))!;
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/f1.txt');
      await tester.runAsync(() => file.writeAsString('notes'));
      Future<void> realIo() async {
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      final browser = _Browser()..holdUpload = Completer<void>();
      final (chat, wire) = await able(
        tester,
        files: browser,
        pickFiles: () async => [(path: file.path, name: 'f1.txt')],
      );
      _queue(chat, wire, 'queued words');
      await _settle(tester);
      final before = sent(wire).length;
      await tester.tap(find.byKey(const ValueKey('attach-button')));
      await realIo();
      await tester.tap(_sendButton);
      await _settle(tester);
      await tester.tap(words());
      await _settle(tester);
      answer(wire, asked(wire).single, true);
      await _settle(tester);
      browser.holdUpload!.complete();
      await realIo();
      expect(sent(wire), hasLength(before));
      // The file's mention goes in at the caret, after the words brought back.
      expect(box(tester).text, startsWith('queued words '));
      expect(box(tester).text, contains('@.jeansh/uploads/'));
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(sent(wire), hasLength(before + 1));
      await _close(tester, chat);
    });

    for (final byToken in [false, true]) {
      testWidgets('a picture taken out while it loads is left alone '
          '(${byToken ? 'its [image1] deleted' : 'its ✕'})', (tester) async {
        final (chat, wire, read) = await loading(tester);
        final chip = chips(tester).single;
        if (byToken) {
          await tester.enterText(field, 'words only');
        } else {
          await tester.tap(_sendButton);
          await _settle(tester);
          await tester.tap(find.byTooltip('Remove image1'));
        }
        await _settle(tester);
        expect(chips(tester), isEmpty);
        // The send that waited for it does not go; the next one needs no wait.
        expect(sent(wire), isEmpty);
        await tester.tap(_sendButton);
        await _settle(tester);
        expect(sent(wire), hasLength(1));
        read.complete(base64Decode(_px));
        await settle5(tester);
        expect((chip.image, chip.error), (null, null));
        expect(chips(tester), isEmpty);
        await _close(tester, chat);
      });
    }

    testWidgets('a draft an Undo gives back with a picture still loading: the '
        'new box waits for it too', (tester) async {
      final drafts = AgentDraftStore();
      final (chat, wire, read) = await loading(tester, drafts: drafts);
      final draft = drafts.agentDraftForClose(_host.id, 'w', 'p-main')!;
      await tester.pumpWidget(const SizedBox());
      drafts.giveBackAgent((
        hostId: _host.id,
        workspaceId: 'w',
        agentId: 'p-main',
      ), draft);
      await tester.pumpWidget(_view(chat, drafts: drafts));
      await _settle(tester);
      expect(box(tester).text, '[image1] newer');
      await tester.tap(_sendButton);
      await _settle(tester);
      expect(sent(wire), isEmpty);
      read.complete(base64Decode(_px));
      await settle5(tester);
      expect(sent(wire), hasLength(1));
      await _close(tester, chat);
    });

    testWidgets('the answer does not take the focus from another field', (
      tester,
    ) async {
      final (chat, wire) = await able(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: Material(
            child: Column(
              children: [
                const SizedBox(
                  height: 60,
                  child: TextField(key: ValueKey('other')),
                ),
                Expanded(child: _view(chat)),
              ],
            ),
          ),
        ),
      );
      await _settle(tester);
      _queue(chat, wire, 'waits');
      await _settle(tester);
      await up(tester);
      final other = find.descendant(
        of: find.byKey(const ValueKey('other')),
        matching: find.byType(EditableText),
      );
      await tester.tap(other);
      await _settle(tester);
      answer(wire, asked(wire).single, true);
      await _settle(tester);
      expect(box(tester).text, 'waits');
      expect(tester.widget<EditableText>(other).focusNode.hasFocus, isTrue);
      await _close(tester, chat);
    });

    testWidgets('Stop cancelled it and the take-back was rejected: the row is '
        'no longer queued', (tester) async {
      final (chat, wire) = await able(tester);
      final id = _queue(chat, wire, 'stopped one');
      await _settle(tester);
      await up(tester);
      wire.ev({
        'type': 'command_lifecycle',
        'state': 'cancelled',
        'command_uuid': id,
      });
      wire.relay('rejected', {
        'request_id': asked(wire).single['request_id'],
        'reason': 'claude is stopped',
      });
      await _settle(tester);
      expect(queued(chat), isEmpty);
      expect(said(chat), ['go', 'stopped one']);
      await _close(tester, chat);
    });

    testWidgets('another device took it first: that is said, not "already '
        'sent"', (tester) async {
      final (chat, wire) = await able(tester);
      _queue(chat, wire, 'both want it');
      await _settle(tester);
      await up(tester);
      final mine = asked(wire).single;
      answer(wire, {...mine, 'request_id': 'jeansh-take-back-other'}, true);
      await _settle(tester);
      answer(wire, mine, false);
      await _settle(tester);
      expect(shownToasts, ['Another device took it back.']);
      expect(box(tester).text, '');
      expect(queued(chat), isEmpty);
      expect(chat.takingBack, isFalse);
      await _close(tester, chat);
    });

    testWidgets('a yes that names no message is about the one asked for', (
      tester,
    ) async {
      final (chat, wire) = await able(tester);
      _queue(chat, wire, 'unnamed yes');
      await _settle(tester);
      await up(tester);
      wire.ev({
        'type': 'control_response',
        'response': {
          'subtype': 'success',
          'request_id': asked(wire).single['request_id'],
          'response': {'cancelled': true},
        },
      });
      await _settle(tester);
      expect(box(tester).text, 'unnamed yes');
      expect(queued(chat), isEmpty);
      expect(said(chat), ['go']);
      await _close(tester, chat);
    });

    testWidgets('the answer cut from the log: the row stops waiting and says '
        'it is not known', (tester) async {
      final (chat, wire) = await able(tester);
      _queue(chat, wire, 'in the gap');
      await _settle(tester);
      await up(tester);
      wire.relay('attached', {'send_now': true, 'take_back': true});
      wire.relay('gap', {'from': 5, 'to': 900});
      wire.relay('live');
      await _settle(tester);
      answer(wire, asked(wire).last, false);
      await _settle(tester);
      expect(shownToasts, isEmpty);
      expect(queued(chat), isEmpty);
      expect(
        find.text('Earlier output was cut: not known whether Claude got this.'),
        findsOneWidget,
      );
      await _close(tester, chat);
    });

    const unknown =
        'Earlier output was cut: not known whether Claude got this.';

    testWidgets('the not-known row goes when Claude says it started', (
      tester,
    ) async {
      final (chat, wire) = await able(tester);
      final id = _queue(chat, wire, 'in the gap');
      await _settle(tester);
      await up(tester);
      wire.relay('attached', {'send_now': true, 'take_back': true});
      wire.relay('gap', {'requested': 5, 'first': 900});
      wire.relay('live');
      answer(wire, asked(wire).last, false);
      await _settle(tester);
      expect(find.text(unknown), findsOneWidget);
      wire.ev({
        'type': 'command_lifecycle',
        'state': 'started',
        'command_uuid': id,
      });
      await _settle(tester);
      expect(find.text(unknown), findsNothing);
      expect(said(chat).where((t) => t == 'in the gap'), hasLength(1));
      await _close(tester, chat);
    });

    for (final (first, paged) in [
      (true, false),
      (false, false),
      (false, true),
    ]) {
      testWidgets('the not-known row goes when the transcript has the message, '
          'read ${first ? 'before' : 'after'} the answer'
          '${paged ? ', a page of it' : ''}', (tester) async {
        _big(tester);
        final wire = _Wire();
        final history = Completer<List<String>>();
        var id = '';
        final chat = AgentChat(
          open: (_) async => wire.channel,
          ws: 'w',
          tab: 'p-main',
          device: 'mac',
          sessionId: 's',
          history: (_) => history.future,
          pages: paged ? _OnePage(history.future) : null,
        );
        await chat.connect();
        wire.relay('attached', {'send_now': true, 'take_back': true});
        wire.relay('live');
        await tester.pumpWidget(_view(chat));
        _turn(wire);
        wire.ev({
          'type': 'system',
          'subtype': 'init',
          'capabilities': ['msg_lifecycle_v1'],
        });
        id = _queue(chat, wire, 'in the gap');
        await _settle(tester);
        await up(tester);
        wire.relay('attached', {'send_now': true, 'take_back': true});
        wire.relay('gap', {'requested': 5, 'first': 900});
        wire.relay('live');
        await _settle(tester);
        void read() => history.complete([
          jsonEncode({
            'type': 'user',
            'uuid': id,
            'timestamp': '2026-01-01T00:00:00Z',
            'message': {'role': 'user', 'content': 'in the gap'},
          }),
        ]);
        if (first) read();
        await settle5(tester);
        answer(wire, asked(wire).last, false);
        await settle5(tester);
        if (!first) {
          expect(find.text(unknown), findsOneWidget);
          read();
          await settle5(tester);
        }
        expect(find.text(unknown), findsNothing);
        expect(queued(chat), isEmpty);
        expect(said(chat).where((t) => t == 'in the gap'), hasLength(1));
        await _close(tester, chat);
      });
    }

    testWidgets('its pictures and files come back attached, numbered beside '
        'those already there', (tester) async {
      final (chat, wire) = await able(tester);
      for (final text in [
        '[image1] older @.jeansh/uploads/20260101-000000-notes.txt',
        'newer [image1]',
      ]) {
        chat.sendWith(text, [
          AttachedImage(
            name: 'p.png',
            mediaType: 'image/png',
            bytes: base64Decode(_px),
          ),
        ]);
        final line = wire.written.last;
        wire.logged('user', {'by': 'mac', 'message': line});
        wire.ev({
          'type': 'command_lifecycle',
          'state': 'queued',
          'command_uuid': line['uuid'],
        });
      }
      await _settle(tester);
      List<ComposerAttachment> attached() =>
          (tester.state(find.byType(AgentTabView)) as MessageAttach).attached;
      await up(tester);
      answer(wire, asked(wire).last, true);
      await _settle(tester);
      expect(box(tester).text, 'newer [image1]');
      expect([for (final a in attached()) a.number], [1]);

      await up(tester);
      answer(wire, asked(wire).last, true);
      await _settle(tester);
      expect(
        box(tester).text,
        '[image1] older @.jeansh/uploads/20260101-000000-notes.txt'
        '\n\nnewer [image2]',
      );
      expect(
        [for (final a in attached()) a.isPicture ? a.number : a.mention],
        [1, '@.jeansh/uploads/20260101-000000-notes.txt', 2],
      );
      expect(find.textContaining('notes.txt'), findsWidgets);

      // Sent again, it goes as it was: two pictures, then the words.
      final before = wire.written.length;
      await tester.tap(_sendButton);
      await _settle(tester);
      final content =
          wire.written[before]['message']['content'] as List<dynamic>;
      expect([for (final b in content) b['type']], ['image', 'image', 'text']);
      await _close(tester, chat);
    });
  });

  group('reply header', () {
    Widget namedView(AgentChat chat, String name) {
      final session = SessionManager().create(_host);
      const project = AgentProject(id: 'p', name: 'svc', path: '/srv/svc');
      final tab = AgentTab(id: 'p-main', name: name);
      return MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: AgentTabView(
            tabContext: AgentTabContext(
              session: session,
              workspace: Workspace(
                id: 'w',
                name: 'w',
                projects: [
                  AgentProject(
                    id: 'p',
                    name: 'svc',
                    path: '/srv/svc',
                    tabs: [tab],
                  ),
                ],
              ),
              project: project,
              tab: tab,
              chat: chat,
            ),
          ),
        ),
      );
    }

    Finder headersIn(String name) => find.descendant(
      of: find.byType(TuiChatAnswer),
      matching: find.text(name),
    );

    testWidgets(
      'shows the agent name once per turn across tool rows, cards, and '
      'subsequent paragraphs',
      (tester) async {
        _big(tester);
        final (chat, wire) = await _chat();
        await tester.pumpWidget(namedView(chat, 'backend'));

        // Turn 1: user prompt -> reply paragraph 1 -> tool row -> card ->
        // reply paragraph 2.
        _turn(wire);
        wire.ev({'type': 'system', 'subtype': 'init'});
        wire.ev({
          'type': 'assistant',
          'message': {
            'content': [
              {'type': 'text', 'text': 'First paragraph.'},
              {
                'type': 'tool_use',
                'id': 't1',
                'name': 'Read',
                'input': {'file_path': '/srv/svc/a.dart'},
              },
            ],
          },
        });
        wire.ev(_ask('ask-1'));
        wire.ev({
          'type': 'assistant',
          'message': {
            'content': [
              {'type': 'text', 'text': 'Second paragraph.'},
            ],
          },
        });
        wire.ev({'type': 'result', 'subtype': 'success'});
        await _settle(tester);

        expect(find.byKey(const ValueKey('answer-header')), findsOneWidget);
        expect(headersIn('backend'), findsOneWidget);
        expect(
          tester.getTopLeft(headersIn('backend')).dy,
          lessThan(tester.getTopLeft(find.text('First paragraph.')).dy),
        );

        // Turn 2: user prompt -> tool row first -> reply paragraph -> second
        // paragraph. Still one header for turn 2 (two total on screen).
        _turn(wire);
        wire.ev({'type': 'system', 'subtype': 'init'});
        wire.ev({
          'type': 'assistant',
          'message': {
            'content': [
              {
                'type': 'tool_use',
                'id': 't2',
                'name': 'Bash',
                'input': {'command': 'ls'},
              },
              {'type': 'text', 'text': 'Turn two first.'},
              {'type': 'text', 'text': 'Turn two second.'},
            ],
          },
        });
        wire.ev({'type': 'result', 'subtype': 'success'});
        await _settle(tester);

        expect(find.byKey(const ValueKey('answer-header')), findsNWidgets(2));
        expect(headersIn('backend'), findsNWidgets(2));
        expect(
          tester.getTopLeft(headersIn('backend').last).dy,
          lessThan(tester.getTopLeft(find.text('Turn two first.')).dy),
        );
        await _close(tester, chat);
      },
    );

    testWidgets('shows the agent header while a reply is still streaming', (
      tester,
    ) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(namedView(chat, 'backend'));

      _turn(wire);
      wire.ev({'type': 'system', 'subtype': 'init'});
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': 'Streaming first chunk.'},
          ],
        },
      });
      await _settle(tester);

      expect(chat.working, isTrue);
      expect(find.byKey(const ValueKey('answer-header')), findsOneWidget);
      expect(headersIn('backend'), findsOneWidget);

      // More blocks stream into the same running turn: header stays once.
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': 'Streaming second chunk.'},
          ],
        },
      });
      await _settle(tester);

      expect(chat.working, isTrue);
      expect(find.byKey(const ValueKey('answer-header')), findsOneWidget);
      expect(headersIn('backend'), findsOneWidget);
      await _close(tester, chat);
    });

    testWidgets('renaming the agent updates existing headers on screen', (
      tester,
    ) async {
      _big(tester);
      final (chat, wire) = await _chat();
      await tester.pumpWidget(namedView(chat, 'Agent 1'));

      _turn(wire);
      wire.ev({'type': 'system', 'subtype': 'init'});
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': 'Turn one reply.'},
          ],
        },
      });
      wire.ev({'type': 'result', 'subtype': 'success'});
      _turn(wire);
      wire.ev({'type': 'system', 'subtype': 'init'});
      wire.ev({
        'type': 'assistant',
        'message': {
          'content': [
            {'type': 'text', 'text': 'Turn two reply.'},
          ],
        },
      });
      wire.ev({'type': 'result', 'subtype': 'success'});
      await _settle(tester);

      expect(headersIn('Agent 1'), findsNWidgets(2));

      await tester.pumpWidget(namedView(chat, 'api'));
      await _settle(tester);

      expect(headersIn('Agent 1'), findsNothing);
      expect(headersIn('api'), findsNWidgets(2));
      await _close(tester, chat);
    });
  });
}

/// A host's files: what an upload does is recorded.
class _Browser implements FileBrowser {
  final made = <String>[];
  final uploaded = <(String, String)>[];
  String? failWith;

  /// While set, an upload waits for it.
  Completer<void>? holdUpload;

  /// While set, a cancelled upload is not done stopping until it completes.
  Completer<void>? holdStop;

  /// Where the held upload says how far along it is, and how many were
  /// cancelled under it.
  void Function(int sent, int total)? progress;
  int cancelled = 0;

  @override
  Future<void> makeDirectory(String path) async => made.add(path);

  /// What a sent message's `@path` reads, by path.
  final texts = <String, String>{};

  @override
  Future<RemoteText> readText(String path, {int maxBytes = 1 << 20}) async {
    final t = texts[path];
    if (t == null) throw const FileBrowserException('binary');
    return (text: t, stamp: (modified: null, size: t.length));
  }

  @override
  Future<void> upload(
    String localPath,
    String path, {
    bool replace = false,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  }) async {
    progress = onProgress;
    if (holdUpload case final held?) {
      await Future.any([held.future, ?cancel]);
      if (!held.isCompleted) {
        cancelled++;
        await holdStop?.future;
        throw FileBrowserException.cancelled;
      }
    }
    if (failWith != null) throw FileBrowserException(failWith!);
    uploaded.add((localPath, path));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

const _px =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
