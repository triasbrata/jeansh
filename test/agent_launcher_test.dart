import 'fake_dictation.dart';

import 'package:sshbox/src/dictation.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_attach.dart' show ProjectFiles;
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_import.dart';
import 'package:sshbox/src/agent/agent_search.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/chat/claude_chat.dart'
    show ChatEffort, ChatPermission;
import 'package:sshbox/src/chat/claude_models.dart';
import 'package:sshbox/src/chat/slash_commands.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/files/transfers.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_defaults.dart';
import 'package:sshbox/src/ui/agent/agent_launcher.dart';
import 'package:sshbox/src/ui/agent/agent_shell.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart'
    show agentPickFilesOverride;
import 'package:sshbox/src/ui/composer_chips.dart' show ContextGauge;
import 'package:sshbox/src/ui/markdown_input.dart';
import 'package:sshbox/src/ui/termul/tui_on_colour.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'fake_agent_host.dart';
import 'fake_drop.dart';
import 'fake_file_picker.dart';
import 'support/pointer.dart';
import 'support/seen_text.dart';

const _projects = [
  AgentProject(id: 'dev', name: 'dev', path: '/srv/dev'),
  AgentProject(id: 'ops', name: 'ops', path: '/srv/ops'),
];
const _agents = [
  LauncherAgent(
    ws: 'w',
    tab: 'dev-ui',
    name: 'ui work',
    where: 'Dev › dev',
    status: 'running',
  ),
  LauncherAgent(ws: 'w', tab: 'ops-db', name: 'db migrate', where: 'Dev › ops'),
];
final _sessions = [
  const ImportSession(
    sessionId: 'aaaaaaaa-0000-4000-8000-000000000001',
    cwd: '/srv/dev',
    name: 'old refactor',
    startedAt: 1700000000000,
  ),
  const ImportSession(
    sessionId: 'bbbbbbbb-0000-4000-8000-000000000002',
    cwd: '/srv/other',
    name: 'billing probe',
    startedAt: 1700000100000,
  ),
];

/// What the host was asked to find, in order.
final _asked = <String>[];

/// The host knows one conversation that says "zebra", and nothing else.
AgentSearch _search() => AgentSearch((command) async {
  final out = StreamController<Uint8List>();
  _asked.add(command);
  scheduleMicrotask(() {
    if (command.endsWith("-- 'zebra'")) {
      out.add(
        utf8.encode(
          '${jsonEncode({'ws': 'w', 'tab': 'zoo', 'tab_name': 'stripes', 'role': 'user', 'snippet': 'a zebra'})}\n',
        ),
      );
    }
    out.add(utf8.encode('${jsonEncode({'done': true})}\n'));
    out.close();
  });
  return (output: out.stream, write: (_) {}, close: () {});
});

Finder _key(String k) => find.byKey(ValueKey(k));

/// A 1×1 PNG.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwAD'
    'hgGAWjR9awAAAABJRU5ErkJggg==';

void main() {
  late AgentDefaults defaults;

  /// False while the host's connection is not up.
  var reachable = true;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    defaults = AgentDefaults();
    forgetModelCatalogs();
    _asked.clear();
    reachable = true;
  });

  /// What the panel returned, once it has closed.
  LauncherChoice? got;
  var closed = false;

  /// Opens the panel over a fresh page.
  Future<void> open(
    WidgetTester tester, {
    bool sessionsOnly = false,
    List<LauncherAgent> agents = _agents,
    (String, String)? current,
    bool openers = false,
    Size size = const Size(1000, 900),
    Future<List<SlashCommand>> Function(String cwd)? loadCommands,
    Future<ProjectFiles> Function(String cwd)? loadFiles,
    Map<String, Color> colours = const {},
    List<AgentProject> projects = _projects,
    String host = '',
    FileBrowser? files,
    Future<String> Function(String command)? run,
    Future<({String path, String name})?> Function()? clipboardPicture,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    got = null;
    closed = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              got = await showAgentLauncher(
                context,
                projects: projects,
                colours: colours,
                agents: agents,
                search: _search(),
                loadSessions: () async => _sessions,
                defaults: defaults,
                sessionsOnly: sessionsOnly,
                openers: openers,
                machine: 'dev-box',
                host: host,
                current: current,
                loadCommands: loadCommands,
                loadFiles: loadFiles,
                files: files == null
                    ? null
                    : () => reachable
                          ? files
                          : throw const SshSessionException('Not connected.'),
                run: run,
                connected: () => reachable,
                clipboardPicture: clipboardPicture,
              );
              closed = true;
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await tester.pumpAndSettle();
  }

  /// The search answers after its debounce.
  Future<void> searched(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(_key('launcher-field'), text);
    await tester.pumpAndSettle();
  }

  String written(WidgetTester tester) =>
      tester.widget<EditableText>(find.byType(EditableText)).controller.text;

  Color? fill(WidgetTester tester, String row) {
    final light = find.descendant(
      of: _key(row),
      matching: find.byType(TuiRowLight),
    );
    if (!tester.widget<TuiRowLight>(light).selected) return null;
    final box = find.descendant(of: light, matching: find.byType(DecoratedBox));
    if (box.evaluate().isEmpty) return null;
    return (tester.widget<DecoratedBox>(box.first).decoration as BoxDecoration)
        .color;
  }

  final composer = _key('launcher-send');

  group('the launcher', () {
    testWidgets('an empty box starts with New agent, then the agents and '
        'sessions; typing puts the matches first and New agent last', (
      tester,
    ) async {
      await open(tester);
      expect(
        find.descendant(
          of: _key('launcher-row-0'),
          matching: find.text('New agent'),
        ),
        findsOneWidget,
      );
      expect(_key('launcher-terminal'), findsNothing);
      expect(find.text('ui work'), findsOneWidget);
      expect(find.text('billing probe'), findsOneWidget);
      await type(tester, 'db');
      expect(find.text('New agent · db'), findsOneWidget);
      expect(find.text('Write the first message, then start'), findsOneWidget);
      // Its project is the row's choice.
      expect(
        find.descendant(of: _key('launcher-row-1'), matching: find.text('dev')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: _key('launcher-row-0'),
          matching: find.text('db migrate'),
        ),
        findsOneWidget,
      );
      await searched(tester);
    });

    Finder inRow(String row, String text) =>
        find.descendant(of: _key(row), matching: find.text(text));

    testWidgets('it starts with New agent, New terminal and Open database, a '
        'project on the first two, the terminal\'s always none', (
      tester,
    ) async {
      await open(tester, openers: true);
      expect(inRow('launcher-row-0', 'New agent'), findsOneWidget);
      expect(inRow('launcher-row-1', 'New terminal'), findsOneWidget);
      expect(inRow('launcher-row-2', 'Open database'), findsOneWidget);
      // The project picked is the agent's to begin with, not the terminal's.
      expect(inRow('launcher-new', 'dev'), findsOneWidget);
      expect(inRow('launcher-terminal', 'No project'), findsOneWidget);
      await tester.tap(_key('launcher-row-1'));
      await tester.pumpAndSettle();
      expect((got! as LaunchTerminal).projectId, '');
    });

    testWidgets('a click or Tab on a row changes its project, and only the '
        'terminal may have none', (tester) async {
      await open(tester, openers: true);
      await tester.tap(_key('launcher-chip-agent-project'));
      await tester.pumpAndSettle();
      expect(find.text('No project'), findsOneWidget, reason: 'the chip alone');
      await tester.tap(find.text('ops').last);
      await tester.pumpAndSettle();
      expect(inRow('launcher-new', 'ops'), findsOneWidget);

      // Tab, on the row picked.
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.tab);
      expect(inRow('launcher-terminal', 'dev'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchTerminal).projectId, 'dev');
    });

    testWidgets('a project choice shows the folder in the project\'s colour', (
      tester,
    ) async {
      const teal = Color(0xFF3FE6F2);
      await open(tester, openers: true, colours: {'dev': teal});
      Icon folder(Finder of) => tester.widget<Icon>(
        find.descendant(of: of, matching: find.byIcon(Icons.folder_outlined)),
      );
      final chip = _key('launcher-chip-agent-project');
      final at = tester.element(chip);
      expect(
        folder(chip).color,
        tuiProjectInk(at, teal, on: TermulPalette.paper.panel),
      );
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(
        [
          for (final icon in tester.widgetList<TuiProjectIcon>(
            find.byType(TuiProjectIcon),
          ))
            icon.picked,
        ],
        [teal, null],
      );
    });

    testWidgets('a terminal\'s project is picked from its chip', (
      tester,
    ) async {
      await open(tester, openers: true);
      await tester.tap(_key('launcher-chip-terminal-project'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ops').last);
      await tester.pumpAndSettle();
      expect(closed, isFalse, reason: 'picking opens nothing');
      expect(inRow('launcher-new', 'dev'), findsOneWidget);
      await tester.tap(_key('launcher-row-1'));
      await tester.pumpAndSettle();
      expect((got! as LaunchTerminal).projectId, 'ops');
    });

    testWidgets('New agent goes on to its composer with its row\'s project', (
      tester,
    ) async {
      await open(tester, openers: true);
      await key(tester, LogicalKeyboardKey.tab);
      await key(tester, LogicalKeyboardKey.enter);
      expect(composer, findsOneWidget);
      await type(tester, 'go');
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchNew).projectId, 'ops');
    });

    testWidgets('New terminal and Open database are offered for their names, '
        'above the agent the words would start', (tester) async {
      await open(tester, openers: true);
      Finder row(int i, String text) => find.descendant(
        of: _key('launcher-row-$i'),
        matching: find.textContaining(text),
      );
      for (final (typed, name) in const [
        ('term', 'New terminal'),
        ('new ter', 'New terminal'),
        ('data', 'Open database'),
        ('DATA', 'Open database'),
      ]) {
        await type(tester, typed);
        expect(row(0, name), findsOneWidget, reason: typed);
        expect(row(1, 'New agent · $typed'), findsOneWidget, reason: typed);
      }
      await type(tester, 'term');
      await key(tester, LogicalKeyboardKey.enter);
      expect(got, isA<LaunchTerminal>());
    });

    for (final typed in const ['erm', 'open a terminal']) {
      testWidgets('"$typed" asks for no terminal or database', (tester) async {
        await open(tester, openers: true);
        await type(tester, typed);
        expect(find.text('New terminal'), findsNothing);
        expect(find.text('Open database'), findsNothing);
      });
    }

    testWidgets('Open database asks for one', (tester) async {
      await open(tester, openers: true, size: const Size(400, 800));
      expect(tester.takeException(), isNull, reason: 'a phone\'s rows fit');
      await tester.tap(_key('launcher-row-2'));
      await tester.pumpAndSettle();
      expect(got, isA<LaunchDatabase>());
    });

    testWidgets('New agent turns the panel into the composer: the project and '
        'the machine above the box, the text in it; Escape goes back with the '
        'text, Escape again closes', (tester) async {
      await open(tester);
      await type(tester, 'ui work');
      // New agent is one up from the match.
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.enter);
      expect(composer, findsOneWidget);
      expect(written(tester), 'ui work');
      expect(find.text('New agent'), findsOneWidget);
      expect(find.text('dev'), findsOneWidget);
      expect(find.text('dev-box'), findsOneWidget);
      // A new agent has no context to show, and its one machine no menu.
      expect(find.byType(ContextGauge), findsNothing);
      expect(
        tester.getRect(_key('launcher-chip-machine')).bottom,
        lessThanOrEqualTo(tester.getRect(_key('composer-box')).top),
      );
      await key(tester, LogicalKeyboardKey.escape);
      expect(composer, findsNothing);
      expect(written(tester), 'ui work');
      expect(find.text('New agent · ui work'), findsOneWidget);
      expect(closed, isFalse);
      // Into it again, and back with the header's own button.
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.enter);
      await tester.tap(_key('launcher-back'));
      await tester.pumpAndSettle();
      expect(composer, findsNothing);
      await key(tester, LogicalKeyboardKey.escape);
      expect(closed, isTrue);
      expect(got, isNull);
      await searched(tester);
    });

    testWidgets('text that matches nothing opens the composer by itself once '
        'the search has answered; it stays until Escape, and then until the '
        'text changes', (tester) async {
      await open(tester);
      await tester.enterText(_key('launcher-field'), 'rewrite the parser');
      await tester.pump();
      expect(composer, findsNothing, reason: 'still searching');
      await searched(tester);
      expect(composer, findsOneWidget);
      await type(tester, '');
      await searched(tester);
      expect(composer, findsOneWidget, reason: 'deleting does not go back');
      await type(tester, 'rewrite the parser');
      await key(tester, LogicalKeyboardKey.escape);
      await searched(tester);
      expect(composer, findsNothing);
      expect(written(tester), 'rewrite the parser');
      await type(tester, 'rewrite the parsers');
      await searched(tester);
      expect(composer, findsOneWidget);
    });

    testWidgets('a match keeps the list open', (tester) async {
      await open(tester);
      await type(tester, 'migrate');
      await searched(tester);
      expect(composer, findsNothing);
    });

    testWidgets('on a desktop the composer draws Markdown and hides the '
        'markers of the lines away from the caret, the search field apart', (
      tester,
    ) async {
      await open(tester);
      final field = find.byType(EditableText);
      // A search is drawn as typed; looked at before it has answered, with
      // nothing, which would open the composer.
      await tester.enterText(_key('launcher-field'), '**zeb**');
      await tester.pump();
      tester.state<EditableTextState>(field).renderEditable.text!.visitChildren(
        (span) {
          expect(span.style?.fontWeight, isNot(FontWeight.bold));
          return true;
        },
      );
      expect(find.byType(QuoteBars), findsNothing);

      const typed = '> **quoted** words\nanswer';
      await type(tester, typed);
      await searched(tester);
      expect(find.byType(QuoteBars), findsOneWidget);
      expect(seenText(tester, field), 'quoted words\nanswer');
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchNew).text, typed);
      await searched(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('Enter in the composer sends what is written, Shift+Enter is '
        'a new line, and nothing written sends nothing', (tester) async {
      await open(tester);
      await type(tester, 'fix the login');
      await searched(tester);
      await type(tester, '');
      await key(tester, LogicalKeyboardKey.enter);
      expect(closed, isFalse);
      expect(tester.widget<TuiButton>(composer).onPressed, isNull);
      await type(tester, 'fix the login');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await key(tester, LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(written(tester), 'fix the login\n');
      await type(tester, 'fix the login\nand test it');
      await key(tester, LogicalKeyboardKey.enter);
      final made = got! as LaunchNew;
      expect(made.text, 'fix the login\nand test it');
      expect(made.projectId, 'dev');
      expect(made.model, 'default');
      expect(made.permission, 'default');
      await searched(tester);
    });

    testWidgets("the model chip opens the message box's menu: a level "
        "picked there is this agent's, and Default takes Settings' back", (
      tester,
    ) async {
      await defaults.setEffort('high');
      Future<void> menu() async {
        await tester.tap(_key('launcher-chip-model'));
        await tester.pumpAndSettle();
        await tester.tap(_key('menu-effort'));
        await tester.pumpAndSettle();
      }

      Future<LaunchNew> started(String? level) async {
        await open(tester);
        await type(tester, 'x');
        await searched(tester);
        expect(find.text('Default model · High'), findsOneWidget);
        if (level != null) {
          await menu();
          await tester.tap(_key('effort-$level'));
          await tester.pumpAndSettle();
        }
        await tester.tap(composer);
        await tester.pumpAndSettle();
        return got! as LaunchNew;
      }

      expect((await started(null)).effort, 'high');
      expect((await started('max')).effort, 'max');
      expect((await started('default')).effort, isNull);
      expect(defaults.effort.value, 'high');
    });

    testWidgets("the model chip offers its own host's models, names the "
        "account's default, and gives no effort to a model without one", (
      tester,
    ) async {
      reportModelCatalog(
        ModelCatalog.parse([
          {
            'value': 'default',
            'resolvedModel': 'claude-opus-5-6',
            'effortLevels': ChatEffort.levels,
          },
          {
            'value': 'opus',
            'resolvedModel': 'claude-opus-5-6',
            'effortLevels': ChatEffort.levels,
          },
          {
            'value': 'haiku',
            'resolvedModel': 'claude-haiku-5-5',
            'effortLevels': <String>[],
          },
        ])!,
        host: 'a',
      );
      await defaults.setEffort('high');
      Future<void> pick(String host, String key) async {
        await open(tester, host: host);
        await type(tester, 'x');
        await searched(tester);
        await tester.tap(_key('launcher-chip-model'));
        await tester.pumpAndSettle();
        await tester.tap(_key(key));
        await tester.pumpAndSettle();
      }

      Future<LaunchNew> start() async {
        await tester.tap(composer);
        await tester.pumpAndSettle();
        return got! as LaunchNew;
      }

      await pick('a', 'choice-opus');
      expect(find.text('Opus 5.6 model · High'), findsOneWidget);
      expect(find.textContaining('Default model'), findsNothing);
      var made = await start();
      expect((made.model, made.effort), ('default', 'high'));

      await pick('a', 'choice-haiku');
      expect(find.text('Haiku 5.5 model'), findsOneWidget);
      made = await start();
      expect((made.model, made.effort), ('haiku', null));

      // Another host has said nothing: the built-in table, not host a's list.
      await pick('b', 'choice-haiku');
      expect(find.text('Haiku model · High'), findsOneWidget);
      expect((await start()).effort, 'high');
    });

    testWidgets("the model chip follows its host's list as it arrives", (
      tester,
    ) async {
      await open(tester, host: 'late');
      await type(tester, 'x');
      await searched(tester);
      expect(find.text('Default model'), findsOneWidget);
      reportModelCatalog(
        ModelCatalog.parse([
          {
            'value': 'default',
            'resolvedModel': 'claude-opus-5-6',
            'effortLevels': ChatEffort.levels,
          },
        ])!,
        host: 'late',
      );
      await tester.pumpAndSettle();
      expect(find.text('Opus 5.6 model'), findsOneWidget);
    });

    testWidgets('the composer starts from what Settings says, and what is '
        'picked there goes with this agent only', (tester) async {
      await defaults.setModel('sonnet');
      await defaults.setPermission('plan');
      await open(tester);
      // The list sets nothing: the chips are the composer's.
      for (final chip in ['project', 'model', 'permission', 'machine']) {
        expect(_key('launcher-chip-$chip'), findsNothing);
      }
      await type(tester, 'x');
      await searched(tester);
      expect(find.text('Sonnet model'), findsOneWidget);
      expect(find.text('Plan'), findsOneWidget);
      await tester.tap(_key('launcher-chip-model'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Opus').last);
      await tester.pumpAndSettle();
      await tester.tap(_key('launcher-chip-project'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ops').last);
      await tester.pumpAndSettle();
      expect(find.text('Opus model'), findsOneWidget);
      expect(find.text('ops'), findsOneWidget);
      await tester.tap(_key('launcher-chip-permission'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Accept edits').last);
      await tester.pumpAndSettle();
      await tester.tap(composer);
      await tester.pumpAndSettle();
      final made = got! as LaunchNew;
      expect(
        (made.model, made.permission, made.projectId),
        ('opus', 'acceptEdits', 'ops'),
      );
      // The setting is as it was, and the next launcher starts from it.
      expect(defaults.value, (model: 'sonnet', permission: 'plan'));
      await open(tester);
      await type(tester, 'x');
      await searched(tester);
      expect(find.text('Sonnet model'), findsOneWidget);
      expect(find.text('Opus model'), findsNothing);
    });

    testWidgets('typing narrows to the agents and sessions that match, by '
        'name and by folder', (tester) async {
      await open(tester);
      await type(tester, 'migrate');
      expect(find.text('db migrate'), findsOneWidget);
      expect(find.text('Switch to agent'), findsOneWidget);
      expect(find.text('ui work'), findsNothing);
      expect(find.text('old refactor'), findsNothing);
      await type(tester, '/srv/other');
      expect(find.text('billing probe'), findsOneWidget);
      expect(find.text('Import & resume'), findsOneWidget);
      expect(find.text('db migrate'), findsNothing);
      await searched(tester);
    });

    testWidgets('Enter on an agent row switches to it, on a session row '
        'imports it, and the arrows move the fill', (tester) async {
      await open(tester);
      await type(tester, 'migrate');
      await key(tester, LogicalKeyboardKey.enter);
      final sw = got! as LaunchSwitch;
      expect((sw.ws, sw.tab), ('w', 'ops-db'));
      await searched(tester);
      await open(tester);
      await type(tester, 'billing');
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchImport).session.sessionId, startsWith('bbbbbbbb'));
      await searched(tester);
      // A tap runs the row tapped.
      await open(tester);
      await tester.tap(find.text('db migrate'));
      await tester.pumpAndSettle();
      expect((got! as LaunchSwitch).tab, 'ops-db');
    });

    testWidgets('the row picked is filled, and to begin with it is New agent', (
      tester,
    ) async {
      await open(tester, current: ('w', 'dev-ui'));
      final picked = TermulInputs.lit(TermulPalette.paper);
      expect(fill(tester, 'launcher-row-0'), picked);
      expect(fill(tester, 'launcher-row-1'), isNull);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(fill(tester, 'launcher-row-0'), isNull);
      expect(fill(tester, 'launcher-row-1'), picked);
      await tester.tap(_key('launcher-go'));
      await tester.pumpAndSettle();
      expect((got! as LaunchSwitch).tab, 'dev-ui');
    });

    testWidgets('after a chip is picked the field has the focus again', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'x');
      await searched(tester);
      await tester.tap(_key('launcher-chip-permission'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Accept edits').last);
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchNew).permission, 'acceptEdits');
    });

    for (final height in [900.0, 600.0]) {
      testWidgets('the project menu opens where there is room, with the one in '
          'use in view: $height high', (tester) async {
        final many = [
          for (var i = 1; i <= 15; i++)
            AgentProject(id: 'p$i', name: 'project $i', path: '/srv/p$i'),
        ];
        await open(tester, size: Size(1000, height), projects: many);
        await type(tester, 'x');
        await searched(tester);
        await tester.tap(_key('launcher-chip-project'));
        await tester.pumpAndSettle();
        final list = find.ancestor(
          of: find.byType(TuiMenuList<String>),
          matching: find.byType(SingleChildScrollView),
        );
        final chip = tester.getRect(_key('launcher-chip-project'));
        final room = math.max(chip.top, height - chip.bottom) - 14;
        // All fifteen, or all the room the bigger side has.
        final shown = tester.getSize(list.first).height;
        expect(shown, closeTo(math.min(room, 15 * 32 + 12), 1));
        expect(shown, greaterThan(250));
        // The last one picked shows ticked when the menu opens again.
        await key(tester, LogicalKeyboardKey.end);
        await key(tester, LogicalKeyboardKey.enter);
        await tester.tap(_key('launcher-chip-project'));
        await tester.pumpAndSettle();
        expect(
          find.widgetWithText(TuiMenuRow, 'project 15').hitTestable(),
          findsOneWidget,
        );
      });
    }

    testWidgets('a chip\'s menu is picked from by keys, and Esc leaves it as '
        'it was', (tester) async {
      await open(tester);
      await type(tester, 'x');
      await searched(tester);
      await tester.tap(_key('launcher-chip-permission'));
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.byType(TuiMenuRow), findsNothing);
      expect(closed, isFalse, reason: 'Esc closed the menu alone');
      await tester.tap(_key('launcher-chip-model'));
      await tester.pumpAndSettle();
      // Type-ahead, then Enter.
      await key(tester, LogicalKeyboardKey.keyH);
      await key(tester, LogicalKeyboardKey.enter);
      expect(find.byType(TuiMenuRow), findsNothing);
      await key(tester, LogicalKeyboardKey.enter);
      final made = got! as LaunchNew;
      expect((made.model, made.permission), ('haiku', 'default'));
    });

    testWidgets('Escape closes it with nothing chosen', (tester) async {
      await open(tester);
      await key(tester, LogicalKeyboardKey.escape);
      expect(closed, isTrue);
      expect(got, isNull);
      expect(_key('launcher-field'), findsNothing);
    });

    testWidgets('the back gesture leaves the composer before the panel', (
      tester,
    ) async {
      await open(tester, size: const Size(400, 800));
      await type(tester, 'x');
      await searched(tester);
      expect(composer, findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(composer, findsNothing);
      expect(closed, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      await searched(tester);
    });

    testWidgets('Import several… is offered wherever sessions show, and not '
        'elsewhere', (tester) async {
      await open(tester);
      expect(find.text('Import several…'), findsOneWidget);
      await type(tester, 'migrate');
      expect(find.text('Import several…'), findsNothing);
      await type(tester, 'billing');
      await tester.tap(find.text('Import several…'));
      await tester.pumpAndSettle();
      expect(got, isA<LaunchImportSeveral>());
      await searched(tester);
    });

    testWidgets('on the sessions only there is no new agent, no agents and '
        'nothing to set', (tester) async {
      await open(tester, sessionsOnly: true);
      expect(find.text('ui work'), findsNothing);
      expect(find.text('billing probe'), findsOneWidget);
      expect(find.text('old refactor'), findsOneWidget);
      await type(tester, 'zzz');
      await searched(tester);
      expect(_key('launcher-new'), findsNothing);
      expect(composer, findsNothing);
      await type(tester, '');
      // The chip turns the agents back.
      await tester.tap(_key('launcher-filter-sessions'));
      await tester.pumpAndSettle();
      expect(find.text('ui work'), findsOneWidget);
    });

    testWidgets('a phone gets a full screen sheet', (tester) async {
      await open(tester, size: const Size(400, 800));
      expect(
        tester.getSize(find.byType(Dialog).first).width,
        400,
        reason: 'full width',
      );
      expect(tester.takeException(), isNull);
      // Its rows are two lines, the bar at the foot of the screen.
      expect(
        tester.getRect(find.text('billing probe')).bottom,
        lessThan(
          tester.getRect(find.textContaining('Import & resume').first).bottom,
        ),
      );
      expect(tester.getRect(_key('launcher-go')).bottom, greaterThan(760));
      expect(find.text('Import'), findsOneWidget);
      await type(tester, 'x');
      await searched(tester);
      expect(find.text('‹ Back'), findsOneWidget);
      expect(find.text('Default'), findsOneWidget);
      await tester.tap(find.text('‹ Back'));
      await tester.pumpAndSettle();
      expect(composer, findsNothing);
      await searched(tester);
    });
  });

  group('the pointer', () {
    final wash = TermulInputs.lit(TermulPalette.paper);

    /// The rows filled, by their place.
    List<int> filled(WidgetTester tester) => [
      for (var i = 0; _key('launcher-row-$i').evaluate().isNotEmpty; i++)
        if (fill(tester, 'launcher-row-$i') != null) i,
    ];

    Offset middle(WidgetTester tester, String row) =>
        tester.getCenter(_key(row));

    testWidgets('over a row picks it: it alone is lit, Enter runs it and '
        'arrow down goes on from it', (tester) async {
      await open(tester, openers: true);
      expect(filled(tester), [0]);
      final mouse = await mouseAt(tester, Offset.zero);
      await mouse.moveTo(middle(tester, 'launcher-row-1'));
      await tester.pumpAndSettle();
      expect(filled(tester), [1]);
      expect(fills(tester, _key('launcher-go'), wash), 1);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(filled(tester), [2]);
      expect(fills(tester, _key('launcher-go'), wash), 1);
      await mouse.moveTo(middle(tester, 'launcher-row-1') + const Offset(8, 0));
      await tester.pumpAndSettle();
      expect(filled(tester), [1]);
      await key(tester, LogicalKeyboardKey.enter);
      expect(got, isA<LaunchTerminal>());
    });

    testWidgets('over a row picks it for Go too', (tester) async {
      await open(tester, openers: true);
      final mouse = await mouseAt(tester, Offset.zero);
      await mouse.moveTo(middle(tester, 'launcher-row-2'));
      await tester.pumpAndSettle();
      await tester.tap(_key('launcher-go'));
      await tester.pumpAndSettle();
      expect(got, isA<LaunchDatabase>());
    });

    testWidgets('at rest, a list that opens or scrolls under it moves nothing '
        'and lights no second row', (tester) async {
      const short = Size(1000, 420);
      await open(tester, openers: true, size: short);
      final at = middle(tester, 'launcher-row-2');
      await key(tester, LogicalKeyboardKey.escape);
      final mouse = await mouseAt(tester, at);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(filled(tester), [0]);
      expect(fills(tester, _key('launcher-go'), wash), 1);
      // The wheel, then the keys, bring other rows under it.
      final top = middle(tester, 'launcher-row-0').dy;
      await tester.sendEventToBinding(
        PointerScrollEvent(position: at, scrollDelta: const Offset(0, 120)),
      );
      await tester.pumpAndSettle();
      expect(middle(tester, 'launcher-row-0').dy, lessThan(top));
      expect(filled(tester), [0]);
      for (var i = 1; i <= 6; i++) {
        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(filled(tester), [i]);
        expect(fills(tester, _key('launcher-go'), wash), 1);
      }
      // A move is what picks.
      await mouse.moveTo(at + const Offset(8, 0));
      await tester.pumpAndSettle();
      expect(filled(tester), isNot([6]));
      expect(filled(tester), hasLength(1));
    });

    testWidgets('over the project of a row picks the row, which stays picked '
        'while the menu is open', (tester) async {
      await open(tester, openers: true);
      final mouse = await mouseAt(tester, Offset.zero);
      final chip = _key('launcher-chip-terminal-project');
      await mouse.moveTo(tester.getCenter(chip));
      await tester.pumpAndSettle();
      expect(filled(tester), [1]);
      final other = middle(tester, 'launcher-row-0') - const Offset(300, 0);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(find.text('ops'), findsOneWidget);
      await mouse.moveTo(other);
      await tester.pumpAndSettle();
      expect(filled(tester), [1]);
    });

    testWidgets('over a text of several lines, arrow up goes on from the row '
        'pointed at', (tester) async {
      await open(tester);
      await type(tester, 'db\ndb');
      await searched(tester);
      // No match holds both lines' words apart: the rows are the two that do
      // and New agent.
      final rows = filled(tester);
      expect(rows, hasLength(1));
      final mouse = await mouseAt(tester, Offset.zero);
      await mouse.moveTo(middle(tester, 'launcher-new'));
      await tester.pumpAndSettle();
      final last = filled(tester).single;
      expect(last, greaterThan(rows.single));
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(filled(tester).single, last - 1);
    });
  });

  group("the list's box", () {
    final field = find.byType(EditableText);
    double tall(WidgetTester tester) => tester.getSize(field).height;
    int caret(WidgetTester tester) =>
        tester.widget<EditableText>(field).controller.selection.extentOffset;

    /// The index of the row filled.
    int lit(WidgetTester tester) => [
      for (var i = 0; _key('launcher-row-$i').evaluate().isNotEmpty; i++)
        if (fill(tester, 'launcher-row-$i') != null) i,
    ].single;

    Future<void> shiftEnter(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
    }

    testWidgets('wraps and grows with its text to 8 lines, then scrolls '
        'inside', (tester) async {
      await open(tester);
      await type(tester, 'ui');
      final one = tall(tester);
      // Words of an agent, so that the list stays.
      await type(tester, 'ui work ' * 30);
      expect(tall(tester), greaterThan(one * 1.5));
      await type(tester, List.filled(8, 'ui').join('\n'));
      final eight = tall(tester);
      expect(eight, closeTo(one * 8, 1));
      await type(tester, List.filled(14, 'ui').join('\n'));
      expect(tall(tester), eight);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Shift+Enter is a new line, Enter runs the picked row', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'ui');
      await searched(tester);
      await shiftEnter(tester);
      expect(written(tester), 'ui\n');
      expect(closed, isFalse);
      expect(composer, findsNothing);
      // The line break was typed: what is picked goes by the words.
      expect(find.text('ui work'), findsOneWidget);
      await searched(tester);
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchSwitch).tab, 'dev-ui');
    });

    testWidgets('⌘Enter over several lines makes the agent with them', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'ui\nwork');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      expect(composer, findsOneWidget);
      expect(written(tester), 'ui\nwork');
    });

    testWidgets('↑ ↓ move the picked row over one line; over several they '
        'move the caret, and the rows only from the last line down', (
      tester,
    ) async {
      await open(tester);
      await type(tester, 'ui work');
      await searched(tester);
      expect(lit(tester), 0);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(lit(tester), 1);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(lit(tester), 0);

      await type(tester, 'ui\nwork');
      await searched(tester);
      expect(caret(tester), 7);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(caret(tester), lessThan(3));
      expect(lit(tester), 0);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(caret(tester), greaterThan(2));
      expect(lit(tester), 0);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(lit(tester), 1);
      // Back up the rows first, then into the text.
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(lit(tester), 0);
      expect(caret(tester), greaterThan(2));
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(caret(tester), lessThan(3));
    });

    testWidgets('a line that only wraps counts as its own, and typing puts ↑ '
        'back on the caret', (tester) async {
      await open(tester);
      final long = List.filled(20, 'ui work').join(' ');
      await type(tester, long);
      await searched(tester);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(caret(tester), lessThan(long.length));
      expect(lit(tester), 0);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(lit(tester), 1);
      await type(tester, '$long ui');
      await searched(tester);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(caret(tester), lessThan(long.length + 3));
    });

    testWidgets('"Tab · project" has a place of its own, the text never under '
        'it', (tester) async {
      await open(tester);
      await type(tester, 'ui work ' * 12);
      await searched(tester);
      final before = tester.getRect(field);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowDown);
      final hint = tester.getRect(find.text('Tab · project'));
      expect(tester.getRect(field).width, before.width);
      expect(tester.getRect(field).right, lessThanOrEqualTo(hint.left));
    });

    for (final (name, size, keyboard) in const [
      ('a short window', Size(640, 400), 0.0),
      ('a phone with its keyboard up', Size(390, 750), 330.0),
    ]) {
      testWidgets('on $name it leaves two rows and the pinned New agent', (
        tester,
      ) async {
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await open(
          tester,
          size: size,
          agents: [
            for (var i = 0; i < 6; i++)
              LauncherAgent(ws: 'w', tab: '$i', name: 'job $i', where: 'Dev'),
          ],
        );
        await type(tester, List.filled(12, 'job').join('\n'));
        await searched(tester);
        expect(tester.takeException(), isNull);
        expect(tall(tester), greaterThan(30));
        for (final row in ['agent-w-0', 'agent-w-1', 'new']) {
          expect(_key('launcher-$row').hitTestable(), findsOneWidget);
        }
        final pinned = tester.getRect(_key('launcher-new'));
        expect(
          tester.getRect(_key('launcher-agent-w-1')).bottom,
          lessThanOrEqualTo(pinned.top),
        );
        expect(
          tester.getRect(_key('launcher-go')).bottom,
          lessThanOrEqualTo(size.height - keyboard),
        );
      });
    }
  });

  group('the defaults', () {
    test(
      'are saved and read back, and what is unknown is the default',
      () async {
        await defaults.setModel('haiku');
        await defaults.setPermission('acceptEdits');
        final back = AgentDefaults();
        await back.load();
        expect(back.value, (model: 'haiku', permission: 'acceptEdits'));
        SharedPreferences.setMockInitialValues({
          'sshbox.agent.defaultModel': 'gpt 9; rm',
          'sshbox.agent.defaultPermission': 'yolo',
        });
        final odd = AgentDefaults();
        await odd.load();
        expect(odd.value, (model: 'default', permission: 'default'));
        await odd.setModel('not a model');
        expect(odd.value.model, 'default');
        // A name from Claude's own list is kept.
        await odd.setModel('sonnet[1m]');
        final listed = AgentDefaults();
        await listed.load();
        expect(listed.value.model, 'sonnet[1m]');
      },
    );
  });

  group('dictating', () {
    late FakeEngine engine;

    setUp(() {
      engine = FakeEngine(says: 'zzz nothing');
      dictationEnginesOverride = [engine];
      dictationEngine.value = 'device';
    });
    tearDown(() {
      dictationEnginesOverride = null;
      dictationEngine.value = null;
    });

    // The stop button pulses: nothing settles while it listens.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> mic(WidgetTester tester) async {
      await tester.tap(_key('mic-button'));
      await settle(tester);
    }

    Future<void> press(WidgetTester tester, LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await settle(tester);
    }

    testWidgets('the list is filtered by what was said; the line stands for '
        'the chips, and Esc ends it before it closes', (tester) async {
      engine.says = 'db';
      await open(tester);
      await mic(tester);
      expect(find.text('Listening…'), findsOneWidget);
      expect(_key('dictation-meter'), findsOneWidget);
      expect(_key('launcher-filter-sessions'), findsNothing);
      expect(tester.widget<TuiButton>(_key('launcher-go')).onPressed, isNull);
      await press(tester, LogicalKeyboardKey.enter);
      expect(closed, isFalse);
      engine.reading = Completer();
      await press(tester, LogicalKeyboardKey.escape);
      expect(find.text('Transcribing…'), findsOneWidget);
      engine.reading!.complete();
      await searched(tester);
      expect(closed, isFalse);
      expect(written(tester), 'db');
      expect(_key('launcher-back'), findsNothing);
      expect(find.text('db migrate'), findsOneWidget);
      expect(find.text('ui work'), findsNothing);
      expect(_key('launcher-filter-sessions'), findsOneWidget);
    });

    testWidgets('words that match nothing open the new agent, as typing does; '
        'there the box listens and nothing is sent', (tester) async {
      await open(tester);
      await mic(tester);
      await tester.tap(_key('dictation-stop'));
      await searched(tester);
      expect(_key('launcher-back'), findsOneWidget);
      expect(written(tester), 'zzz nothing');

      await mic(tester);
      expect(_key('dictation-meter'), findsOneWidget);
      expect(tester.widget<TuiButton>(_key('launcher-send')).onPressed, isNull);
      await press(tester, LogicalKeyboardKey.enter);
      expect(closed, isFalse);
      engine.says = 'more';
      await press(tester, LogicalKeyboardKey.escape);
      expect(_key('launcher-back'), findsOneWidget);
      expect(written(tester), 'zzz nothing more');
      await press(tester, LogicalKeyboardKey.escape);
      expect(_key('launcher-back'), findsNothing);
    });

    testWidgets('a failure to listen is a toast over the panel', (
      tester,
    ) async {
      engine.refuse = const DictationFailed('No microphone.');
      await open(tester);
      await mic(tester);
      expect(find.text('No microphone.'), findsOneWidget);
      // The toast's own timer.
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a panel closed while listening lets go of the microphone', (
      tester,
    ) async {
      await open(tester);
      await mic(tester);
      await tester.tapAt(const Offset(5, 5));
      await settle(tester);
      expect(closed, isTrue);
      expect(engine.session.cancelled, isTrue);
    });
  });

  group("the new agent's box", () {
    final asked = <String>[];
    setUp(asked.clear);

    SlashCommand command(String name, [SlashGroup? group]) => SlashCommand(
      name: name,
      description: 'does $name',
      group: group ?? SlashGroup.builtIn,
    );
    Future<List<SlashCommand>> commands(String cwd) async {
      asked.add(cwd);
      return [
        for (final n in ['clear', 'compact', 'context', 'code-review'])
          command(n),
        command('agents', SlashGroup.skills),
        command('deploy-notes', SlashGroup.skills),
      ];
    }

    /// The composer with [text] in its box.
    Future<void> compose(
      WidgetTester tester, {
      String text = 'x',
      Size size = const Size(1000, 900),
      Future<ProjectFiles> Function(String cwd)? files,
    }) async {
      await open(tester, size: size, loadCommands: commands, loadFiles: files);
      await type(tester, 'zz');
      await searched(tester);
      await type(tester, text);
    }

    /// + and Photo or file…, then the reading and shrinking, which is real work.
    Future<void> photo(WidgetTester tester) async {
      await tester.tap(_key('launcher-attach'));
      await tester.pumpAndSettle();
      await tester.tap(_key('attach-file'));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pump(const Duration(milliseconds: 100));
    }

    Finder row(String name) => find.text('/$name');
    bool sendable(WidgetTester tester) =>
        tester.widget<TuiButton>(_key('launcher-send')).onPressed != null;

    testWidgets('/ lists what the folder offers under the box, without the '
        'commands that need a session; a bare / is not sent', (tester) async {
      await compose(tester, text: '/');
      expect(asked, ['/srv/dev']);
      expect(row('code-review'), findsOneWidget);
      expect(row('deploy-notes'), findsOneWidget);
      // Each group says where it is from.
      expect(find.text('COMMANDS · DEV-BOX'), findsOneWidget);
      expect(find.text('SKILLS · DEV'), findsOneWidget);
      for (final name in ['clear', 'compact', 'context', 'agents']) {
        expect(row(name), findsNothing, reason: name);
      }
      // Under the box: the title and the chips stay in view.
      expect(
        tester.getRect(row('code-review')).top,
        greaterThan(tester.getRect(_key('launcher-send')).bottom),
      );
      expect(sendable(tester), isFalse);
      // Enter takes the picked command into the box and sends nothing.
      await key(tester, LogicalKeyboardKey.enter);
      expect(written(tester), '/code-review ');
      expect(closed, isFalse);
      expect(sendable(tester), isTrue);
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchNew).text, '/code-review');
    });

    testWidgets('a / typed in the list with nothing matching opens the '
        'composer with its list open', (tester) async {
      await open(tester, loadCommands: commands);
      await type(tester, '/deploy');
      await searched(tester);
      expect(row('deploy-notes'), findsOneWidget);
    });

    testWidgets("a photo picked from the system's own picker is a card too", (
      tester,
    ) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('launcher'),
      ))!;
      addTearDown(() => dir.deleteSync(recursive: true));
      final shot = File('${dir.path}/system.png');
      await tester.runAsync(() => shot.writeAsBytes(base64Decode(_png)));
      useFakePicker().next = [PickedFile(shot)];
      await compose(tester, text: '');
      await photo(tester);
      expect(find.textContaining('system.png'), findsOneWidget);
    });

    testWidgets('a name nothing matches says so, and is sent as it is', (
      tester,
    ) async {
      await compose(tester, text: '/deploy-now');
      expect(find.text('No matching commands'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchNew).text, '/deploy-now');
    });

    testWidgets(
      'a command that opens a dialog is refused, and the panel stays',
      (tester) async {
        await compose(tester, text: '/model opus');
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.textContaining('/model is not available here'),
          findsOneWidget,
        );
        expect(closed, isFalse);
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
      },
    );

    testWidgets('the list shuts with Escape, its ✕ or a tap outside it, the '
        'panel staying; the folder picked has a list of its own', (
      tester,
    ) async {
      await compose(tester, text: '/', size: const Size(390, 800));
      // A phone's Return is a new line.
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).textInputAction,
        TextInputAction.newline,
      );
      await key(tester, LogicalKeyboardKey.escape);
      expect(row('code-review'), findsNothing);
      expect(_key('launcher-send'), findsOneWidget);
      for (final shut in [
        () => tester.tap(_key('slash-close')),
        () => tester.tap(find.text('New agent')),
      ]) {
        await type(tester, '');
        await type(tester, '/');
        expect(row('code-review'), findsOneWidget);
        await shut();
        await tester.pumpAndSettle();
        expect(row('code-review'), findsNothing);
        expect(_key('launcher-send'), findsOneWidget);
      }
      // On a phone + is a sheet with its own heading.
      await tester.tap(_key('launcher-attach'));
      await tester.pumpAndSettle();
      expect(find.text('Add to message'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      await type(tester, '');
      await tester.tap(_key('launcher-chip-project'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ops').last);
      await tester.pumpAndSettle();
      await type(tester, '/');
      expect(asked, ['/srv/dev', '/srv/ops']);
    });

    testWidgets('+ adds a photo as a card, which can be sent with no text', (
      tester,
    ) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('launcher'),
      ))!;
      addTearDown(() => dir.deleteSync(recursive: true));
      final shot = File('${dir.path}/shot.png');
      final notes = File('${dir.path}/notes.txt');
      await tester.runAsync(() async {
        await shot.writeAsBytes(base64Decode(_png));
        await notes.writeAsString('no picture');
      });
      agentPickFilesOverride = () async => [
        (path: shot.path, name: 'shot.png'),
        (path: notes.path, name: 'notes.txt'),
        (path: '${dir.path}/gone.png', name: 'gone.png'),
      ];
      addTearDown(() => agentPickFilesOverride = null);
      await compose(tester, text: '');
      expect(sendable(tester), isFalse);
      await photo(tester);
      expect(_key('attach-image1'), findsOneWidget);
      expect(written(tester), '[image1] ');
      expect(
        find.text('Files cannot be attached to this host.'),
        findsOneWidget,
      );
      expect(find.textContaining('gone.png could not be read'), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      // The card opens the picture.
      await tester.tap(_key('attach-image1'));
      await tester.pumpAndSettle();
      expect(_key('picture-viewer'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.escape);
      // Taken out again with its ✕.
      await tester.tap(find.byTooltip('Remove image1'));
      await tester.pumpAndSettle();
      expect(_key('attach-image1'), findsNothing);
      expect(sendable(tester), isFalse);
      await photo(tester);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(sendable(tester), isTrue);
      await tester.tap(_key('launcher-send'));
      await tester.pumpAndSettle();
      final made = got! as LaunchNew;
      expect(made.text, '[image1]');
      expect(made.images, hasLength(1));
    });

    /// + and Photo or file…, leaving the picked file unread: reading it is real work,
    /// which does not happen until [read].
    Future<void> pickUnread(WidgetTester tester) async {
      await tester.tap(_key('launcher-attach'));
      await tester.pumpAndSettle();
      await tester.tap(_key('attach-file'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> read(WidgetTester tester) async {
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('Send while a photo is still being read waits for it: one '
        'first message with both; one that fails holds it', (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('launcher'),
      ))!;
      addTearDown(() => dir.deleteSync(recursive: true));
      final shot = File('${dir.path}/shot.png');
      await tester.runAsync(() => shot.writeAsBytes(base64Decode(_png)));
      var picked = ['gone.png', 'gone.png'];
      agentPickFilesOverride = () async => [
        for (final name in picked) (path: '${dir.path}/$name', name: name),
      ];
      addTearDown(() => agentPickFilesOverride = null);
      await compose(tester, text: 'look');

      // A file that cannot be read: nothing is sent, and a card says so.
      await pickUnread(tester);
      expect(sendable(tester), isTrue);
      await tester.tap(_key('launcher-send'));
      await tester.pump();
      expect(find.text('Attaching…'), findsOneWidget);
      expect(closed, isFalse);
      await read(tester);
      expect(closed, isFalse);
      expect(find.text('gone.png'), findsOneWidget);
      // Two of one name have a card each.
      expect(find.text('gone.png (2)'), findsOneWidget);
      expect(find.textContaining('could not be read'), findsWidgets);
      // A card that failed has nothing to open.
      await tester.tap(find.text('gone.png'));
      await tester.pump();
      expect(_key('picture-viewer'), findsNothing);
      // Nor does Send go without it.
      await tester.tap(_key('launcher-send'));
      await tester.pump();
      expect(closed, isFalse);
      expect(
        find.textContaining('remove the attachment that failed'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove gone.png'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remove gone.png (2)'));
      await tester.pumpAndSettle();

      // Back to the list drops a send still waiting.
      picked = ['shot.png'];
      await pickUnread(tester);
      await tester.tap(_key('launcher-send'));
      await tester.pump();
      await key(tester, LogicalKeyboardKey.escape);
      await read(tester);
      expect(closed, isFalse);
      // Written again, to the composer.
      await type(tester, 'zz');
      await searched(tester);
      await type(tester, 'look');

      await pickUnread(tester);
      await tester.tap(_key('launcher-send'));
      await tester.pump();
      expect(closed, isFalse);
      await read(tester);
      await tester.pumpAndSettle();
      final made = got! as LaunchNew;
      expect(made.text, 'look [image1]');
      expect(made.images, hasLength(1));
    });

    testWidgets("+ Mention a file puts an @ in the box and offers the folder's "
        'files', (tester) async {
      final read = <String>[];
      await compose(
        tester,
        text: 'look at',
        files: (cwd) async {
          read.add(cwd);
          return const ProjectFiles(['README.md', 'main.go']);
        },
      );
      await tester.tap(_key('launcher-attach'));
      await tester.pumpAndSettle();
      await tester.tap(_key('attach-mention'));
      await tester.pumpAndSettle();
      expect(written(tester), 'look at @');
      expect(read, ['/srv/dev']);
      expect(find.text('main.go'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.text('main.go'), findsNothing);
      expect(_key('launcher-send'), findsOneWidget);
      await type(tester, 'look at @');
      await type(tester, 'look at @m');
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.enter);
      expect(written(tester), matches(RegExp(r'^look at @\S+ $')));
      expect(closed, isFalse);
      await type(tester, '@R');
      await key(tester, LogicalKeyboardKey.tab);
      expect(written(tester), '@README.md ');
      // The keyboard's own send, as a phone's has.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect((got! as LaunchNew).text, '@README.md');
    });
  });

  group('attached on either step', () {
    late Directory dir;
    late String shot;
    late String notes;
    late _Uploads uploads;
    final ran = <String>[];

    setUp(() {
      dir = Directory.systemTemp.createTempSync('launcher-attach');
      shot = (File(
        '${dir.path}/shot.png',
      )..writeAsBytesSync(base64Decode(_png))).path;
      notes = (File(
        '${dir.path}/notes.txt',
      )..writeAsStringSync('no picture')).path;
      uploads = _Uploads();
      ran.clear();
    });
    tearDown(() {
      dir.deleteSync(recursive: true);
      transfers.clearFinished();
    });

    /// The reading of a file is real work.
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 15; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> launcher(
      WidgetTester tester, {
      bool browse = true,
      bool sessionsOnly = false,
      Size size = const Size(1000, 900),
      Future<({String path, String name})?> Function()? clipboard,
    }) => open(
      tester,
      size: size,
      sessionsOnly: sessionsOnly,
      files: browse ? uploads : null,
      run: (command) async {
        ran.add(command);
        return '';
      },
      clipboardPicture: clipboard ?? () async => (path: shot, name: 'shot.png'),
    );

    Future<void> paste(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
    }

    Future<void> drop(WidgetTester tester, List<String> paths) async {
      await tester.runAsync(
        () => dropOnTerminal(tester, paths, on: _key('launcher-field')),
      );
      await settle(tester);
    }

    TextSelection caret(WidgetTester tester) => tester
        .widget<EditableText>(find.byType(EditableText))
        .controller
        .selection;

    final tile = _key('attach-image1');
    final match = _key('launcher-agent-w-dev-ui');

    testWidgets('a picture pasted on the list takes the words and the caret '
        'to the composer; Enter there sends both', (tester) async {
      await launcher(tester);
      await type(tester, 'ui work');
      await searched(tester);
      expect(match, findsOneWidget);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'ui work',
          selection: TextSelection.collapsed(offset: 2),
        ),
      );
      await tester.pump();
      await paste(tester);
      expect(composer, findsOneWidget);
      expect(tile, findsOneWidget);
      expect(written(tester), 'ui [image1]  work');
      expect(caret(tester).extentOffset, 'ui [image1] '.length);
      await key(tester, LogicalKeyboardKey.enter);
      final made = got! as LaunchNew;
      expect(made.text, 'ui [image1]  work');
      expect(made.images.single.name, 'shot.png');
    });

    testWidgets('Esc keeps the words and the attachment, and no match can be '
        'picked over them; a second Esc asks', (tester) async {
      await launcher(tester);
      await type(tester, 'ui');
      await searched(tester);
      await paste(tester);
      await key(tester, LogicalKeyboardKey.escape);
      expect(composer, findsNothing);
      expect(tile, findsOneWidget, reason: 'the strip shows on the list too');
      expect(written(tester), 'ui [image1] ');
      expect(match, findsNothing);
      expect(_key('launcher-searching'), findsNothing);
      expect(find.text('Nothing found.'), findsNothing);
      expect(_key('launcher-filter-sessions'), findsNothing);
      // Changed words are still the message's: the list stays, and Enter
      // goes on to the composer.
      await type(tester, 'ui work [image1] ');
      await searched(tester);
      expect(match, findsNothing);
      expect(composer, findsNothing);
      await key(tester, LogicalKeyboardKey.enter);
      expect(composer, findsOneWidget);
      expect(closed, isFalse);

      await key(tester, LogicalKeyboardKey.escape);
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.text('Drop the attachments?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(closed, isFalse);
      expect(tile, findsOneWidget);
      // A tap outside asks too.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.text('Drop the attachments?'), findsOneWidget);
      await tester.tap(find.text('Drop'));
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(got, isNull);
    });

    testWidgets('the last attachment taken out makes the text a search again', (
      tester,
    ) async {
      await launcher(tester);
      await type(tester, 'ui');
      await searched(tester);
      await paste(tester);
      await key(tester, LogicalKeyboardKey.escape);
      await tester.tap(find.byTooltip('Remove image1'));
      await tester.pumpAndSettle();
      await searched(tester);
      expect(tile, findsNothing);
      expect(composer, findsNothing);
      expect(written(tester), 'ui ');
      expect(match, findsOneWidget);
      await key(tester, LogicalKeyboardKey.enter);
      expect((got! as LaunchSwitch).tab, 'dev-ui');
    });

    for (final (what, picture) in [('a picture', true), ('a file', false)]) {
      testWidgets('taking out $what searches the host for the words without '
          'its name', (tester) async {
        await launcher(tester);
        await type(tester, 'zebra');
        await searched(tester);
        final hit = _key('launcher-agent-w-zoo');
        expect(hit, findsOneWidget);
        picture ? await paste(tester) : await drop(tester, [notes]);
        await key(tester, LogicalKeyboardKey.escape);
        expect(hit, findsNothing);
        _asked.clear();
        await tester.tap(
          find.byTooltip('Remove ${picture ? 'image1' : 'notes.txt'}'),
        );
        await tester.pumpAndSettle();
        await searched(tester);
        expect(written(tester).trim(), 'zebra');
        expect(_asked.last, endsWith("-- 'zebra'"));
        expect(find.text('Nothing found.'), findsNothing);
        expect(hit, findsOneWidget);
      }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
    }

    Future<void> plus(WidgetTester tester) =>
        tester.tap(_key('launcher-attach'));
    Future<void> picture(WidgetTester tester) => tester.tap(tile);
    const wide = Size(1000, 900), phone = Size(400, 800);
    for (final (cover, size, open)
        in <(String, Size, Future<void> Function(WidgetTester))>[
          ('the + menu', wide, plus),
          (
            'the project chip',
            wide,
            (tester) => tester.tap(_key('launcher-chip-project')),
          ),
          (
            'the mode chip',
            wide,
            (tester) => tester.tap(_key('launcher-chip-permission')),
          ),
          (
            'the model menu',
            wide,
            (tester) => tester.tap(_key('launcher-chip-model')),
          ),
          (
            'the Bypass question',
            wide,
            (tester) async {
              await tester.tap(_key('launcher-chip-permission'));
              await tester.pump(const Duration(milliseconds: 500));
              await tester.tap(find.text(ChatPermission.bypass.label).last);
              await tester.pump();
            },
          ),
          ('a picture preview', wide, picture),
          ('the + menu as a phone’s sheet', phone, plus),
          ('a picture preview as a phone’s page', phone, picture),
        ]) {
      testWidgets('a send that waited starts the agent with $cover open', (
        tester,
      ) async {
        await launcher(tester, size: size);
        await type(tester, 'zz');
        await searched(tester);
        await drop(tester, [shot]);
        uploads.hold = Completer<void>();
        await drop(tester, [notes]);
        await tester.tap(_key('launcher-send'));
        await tester.pump();
        expect(find.text('Attaching…'), findsOneWidget);
        await open(tester);
        await tester.pump(const Duration(milliseconds: 500));
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        var top = <Route<Object?>>[];
        navigator.popUntil((r) {
          top.add(r);
          return true;
        });
        expect(top.single.isFirst, isFalse);
        expect(
          ModalRoute.of(
            tester.element(find.byType(AgentLauncher, skipOffstage: false)),
          )!.isCurrent,
          isFalse,
          reason: '$cover is over the panel',
        );
        uploads.hold!.complete();
        await settle(tester);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(closed, isTrue);
        expect((got! as LaunchNew).text, startsWith('zz [image1] @.jeansh/'));
        expect(find.byType(AgentLauncher, skipOffstage: false), findsNothing);
        expect(navigator.canPop(), isFalse, reason: 'nothing left over it');
      }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
    }

    // Settings, or a question with something half typed in it.
    for (final dialog in [false, true]) {
      for (final menu in [false, true]) {
        final what = dialog ? 'a dialog' : 'a page';
        final under = menu ? ', and takes the + menu under it along' : '';
        testWidgets('a send that waited leaves $what opened over the panel'
            '$under', (tester) async {
          await launcher(tester);
          await type(tester, 'zz');
          await searched(tester);
          await drop(tester, [shot]);
          uploads.hold = Completer<void>();
          await drop(tester, [notes]);
          await tester.tap(_key('launcher-send'));
          await tester.pump();
          if (menu) {
            await plus(tester);
            await tester.pump(const Duration(milliseconds: 500));
          }
          final context = tester.element(find.byType(AgentLauncher));
          const theirs = TextField(key: ValueKey('theirs'), autofocus: true);
          unawaited(
            dialog
                ? showDialog<void>(
                    context: context,
                    builder: (_) => const Dialog(child: theirs),
                  )
                : Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const Scaffold(body: theirs),
                    ),
                  ),
          );
          await tester.pump(const Duration(milliseconds: 500));
          await tester.enterText(_key('theirs'), 'half');
          final focused = FocusManager.instance.primaryFocus;
          uploads.hold!.complete();
          await settle(tester);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(closed, isTrue);
          expect(got, isA<LaunchNew>());
          expect(find.text('half'), findsOneWidget, reason: 'untouched');
          expect(FocusManager.instance.primaryFocus, same(focused));
          expect(find.byType(AgentLauncher, skipOffstage: false), findsNothing);
          expect(
            find.text('Photo or file…', skipOffstage: false),
            findsNothing,
          );
          final navigator = tester.state<NavigatorState>(
            find.byType(Navigator),
          );
          navigator.pop();
          await tester.pumpAndSettle();
          expect(navigator.canPop(), isFalse, reason: 'theirs alone was left');
        }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
      }
    }

    testWidgets('a send that waited starts the agent with an uploaded file\'s '
        'preview open', (tester) async {
      final clipboard = Completer<({String path, String name})?>();
      await launcher(tester, clipboard: () => clipboard.future);
      await type(tester, 'zz');
      await searched(tester);
      await drop(tester, [notes]);
      await paste(tester);
      await tester.tap(_key('launcher-send'));
      await tester.pump();
      await tester.tap(_key('attach-notes.txt'));
      await settle(tester);
      expect(_key('file-preview'), findsOneWidget);
      clipboard.complete((path: shot, name: 'shot.png'));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(got, isA<LaunchNew>());
      expect(_key('file-preview'), findsNothing);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a file dropped while the host is not connected says that, not '
        'that the host takes none', (tester) async {
      await launcher(tester);
      reachable = false;
      await tester.runAsync(
        () => dropOnTerminal(tester, [notes], on: _key('launcher-field')),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('The host is not connected.'), findsOneWidget);
      expect(find.text('Files cannot be attached to this host.'), findsNothing);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets("the panel dims the page with the theme's scrim", (
      tester,
    ) async {
      await launcher(tester);
      expect(
        tester.widget<ModalBarrier>(find.byType(ModalBarrier).last).color,
        TermulCards.scrim(TermulPalette.paper),
      );
    });

    testWidgets('a file that lands under a picture preview does not take the '
        'focus, and the box has it once that closes', (tester) async {
      final clipboard = Completer<({String path, String name})?>();
      var pasted = 0;
      await launcher(
        tester,
        clipboard: () async =>
            pasted++ == 0 ? (path: shot, name: 'shot.png') : clipboard.future,
      );
      await paste(tester);
      await key(tester, LogicalKeyboardKey.escape);
      // A second paste is still being read as the first picture is opened.
      await paste(tester);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      final over = FocusManager.instance.primaryFocus;
      clipboard.complete((path: shot, name: 'shot.png'));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(composer, findsOneWidget, reason: 'it moved on beneath');
      expect(FocusManager.instance.primaryFocus, same(over));
      await key(tester, LogicalKeyboardKey.escape);
      expect(composer, findsOneWidget, reason: 'the preview alone closed');
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasPrimaryFocus,
        isTrue,
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('with the host out of reach, Try again says so and another '
        'project keeps the file to try', (tester) async {
      await launcher(tester);
      await drop(tester, [notes]);
      reachable = false;
      await tester.tap(_key('launcher-chip-project'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ops').last);
      await tester.pumpAndSettle();
      expect(find.text('Try again'), findsOneWidget);
      await tester.tap(_key('launcher-send'));
      await tester.pumpAndSettle();
      expect(closed, isFalse, reason: 'the file is not in ops yet');
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Try again'));
      // Not settled: a toast is gone by then.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.text('notes.txt was not uploaded: the host is not connected.'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      reachable = true;
      await tester.tap(find.text('Try again'));
      await settle(tester);
      await tester.tap(_key('launcher-send'));
      await tester.pumpAndSettle();
      expect(uploads.sent.last.$2, startsWith('/srv/ops/'));
      expect((got! as LaunchNew).projectId, 'ops');
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('Esc while a paste is still being read asks before closing', (
      tester,
    ) async {
      final clipboard = Completer<({String path, String name})?>();
      await launcher(tester, clipboard: () => clipboard.future);
      await type(tester, 'ui');
      await searched(tester);
      await paste(tester);
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.text('Drop the attachments?'), findsOneWidget);
      expect(closed, isFalse);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      // A tap outside asks too.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.text('Drop the attachments?'), findsOneWidget);
      await tester.tap(find.text('Drop'));
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(got, isNull);
      clipboard.complete(null);
      await settle(tester);
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('two files of one name go up under names of their own', (
      tester,
    ) async {
      final other = Directory('${dir.path}/other')..createSync();
      final twin = (File(
        '${other.path}/notes.txt',
      )..writeAsStringSync('no picture either')).path;
      await launcher(tester);
      await drop(tester, [notes, twin]);
      final to = [for (final (_, path, _) in uploads.sent) path];
      expect(to, hasLength(2));
      expect(to.toSet(), hasLength(2));
      expect(to, everyElement(endsWith('-notes.txt')));
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a row cannot be run while a paste is on its way', (
      tester,
    ) async {
      final clipboard = Completer<({String path, String name})?>();
      await launcher(tester, clipboard: () => clipboard.future);
      await type(tester, 'ui');
      await searched(tester);
      await paste(tester);
      await key(tester, LogicalKeyboardKey.enter);
      expect(closed, isFalse);
      clipboard.complete((path: shot, name: 'shot.png'));
      await settle(tester);
      expect(composer, findsOneWidget);
      expect(tile, findsOneWidget);
    });

    testWidgets('a file dropped on the list is on the host before the agent '
        'starts, named by its path', (tester) async {
      uploads.hold = Completer<void>();
      await launcher(tester);
      await drop(tester, [notes]);
      expect(composer, findsOneWidget);
      expect(_key('attach-notes.txt'), findsOneWidget);
      await tester.tap(_key('launcher-send'));
      await tester.pump();
      expect(find.text('Attaching…'), findsOneWidget);
      expect(closed, isFalse);
      uploads.hold!.complete();
      await settle(tester);
      await tester.pumpAndSettle();
      final made = got! as LaunchNew;
      final (from, to, _) = uploads.sent.single;
      expect(from, notes);
      expect(to, startsWith('/srv/dev/.jeansh/uploads/'));
      expect(made.text, '@${to.substring('/srv/dev/'.length)}');
      expect(made.images, isEmpty);
      expect(ran.single, contains('.jeansh/'));
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('closing over a file on its way up stops it, under a bar '
        'that watches the transfers', (tester) async {
      uploads.hold = Completer<void>();
      await launcher(tester);
      // As the window's transfer bar does.
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .overlay!
          .insert(
            OverlayEntry(
              builder: (_) => ListenableBuilder(
                listenable: transfers,
                builder: (_, _) => const SizedBox(),
              ),
            ),
          );
      await drop(tester, [notes]);
      // The bar on the chip goes on while it does: nothing settles.
      for (var i = 0; i < 2; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump(const Duration(milliseconds: 300));
      }
      await tester.tap(find.text('Drop'));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(tester.takeException(), isNull);
      expect(uploads.sent, isEmpty);
      expect(uploads.cancelled, 1);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a picture dropped on the composer is attached there', (
      tester,
    ) async {
      await launcher(tester);
      await type(tester, 'zz');
      await searched(tester);
      await drop(tester, [shot]);
      expect(tile, findsOneWidget);
      expect(written(tester), 'zz [image1] ');
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a failed upload stays with Try again and holds the send, the '
        'words kept', (tester) async {
      uploads.failWith = 'Permission denied';
      await launcher(tester);
      await type(tester, 'zz');
      await searched(tester);
      await drop(tester, [notes]);
      expect(find.text('Try again'), findsOneWidget);
      await tester.tap(_key('launcher-send'));
      await tester.pumpAndSettle();
      expect(closed, isFalse);
      expect(written(tester), 'zz');
      uploads.failWith = null;
      await tester.tap(find.text('Try again'));
      await settle(tester);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      await tester.tap(_key('launcher-send'));
      await tester.pumpAndSettle();
      expect((got! as LaunchNew).text, startsWith('zz @.jeansh/uploads/'));
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('with a failed upload and no words, no row but New agent can '
        'be run', (tester) async {
      uploads.failWith = 'Permission denied';
      await launcher(tester);
      await drop(tester, [notes]);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.escape);
      expect(_key('attach-notes.txt'), findsOneWidget);
      expect(written(tester), '');
      // Nothing written matches every agent: none may be listed.
      expect(match, findsNothing);
      await key(tester, LogicalKeyboardKey.enter);
      expect(closed, isFalse);
      expect(composer, findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('another project takes the files into its own folder, under '
        'the same name', (tester) async {
      await launcher(tester);
      await drop(tester, [notes]);
      expect(uploads.sent.single.$2, startsWith('/srv/dev/'));
      final named = written(tester);
      await tester.tap(_key('launcher-chip-project'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ops').last);
      await settle(tester);
      await tester.pumpAndSettle();
      final (_, first, _) = uploads.sent.first;
      final (_, second, replace) = uploads.sent.last;
      expect(second, first.replaceFirst('/srv/dev/', '/srv/ops/'));
      expect(replace, isTrue);
      expect(written(tester), named, reason: 'named once, as before');
      await tester.tap(_key('launcher-send'));
      await tester.pumpAndSettle();
      expect((got! as LaunchNew).projectId, 'ops');
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a host whose files cannot be reached says why, and a session '
        'list takes nothing', (tester) async {
      await launcher(tester, browse: false);
      await drop(tester, [notes]);
      expect(
        find.text('Files cannot be attached to this host.'),
        findsOneWidget,
      );
      expect(composer, findsNothing);
      await tester.pump(const Duration(seconds: 10));
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(closed, isTrue);

      await launcher(tester, sessionsOnly: true);
      await drop(tester, [shot]);
      expect(
        find.textContaining('A session takes no attachments'),
        findsOneWidget,
      );
      expect(tile, findsNothing);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    for (final (name, size, keyboard) in [
      ('a short window', Size(640, 400), 0.0),
      ('a phone with its keyboard up', Size(390, 750), 330.0),
    ]) {
      testWidgets('on $name the list keeps the box, the tile and New agent', (
        tester,
      ) async {
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await launcher(tester, size: size);
        await paste(tester);
        await key(tester, LogicalKeyboardKey.escape);
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(tile.hitTestable(), findsOneWidget);
        expect(_key('launcher-new').hitTestable(), findsOneWidget);
        expect(
          tester.getRect(_key('launcher-go')).bottom,
          lessThanOrEqualTo(size.height - keyboard),
        );
      });
    }
  });

  group('in the window', () {
    testWidgets("/, @ and + in the new agent's box read the folder on the "
        'host, and a photo goes with the first message', (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('launcher'),
      ))!;
      addTearDown(() => dir.deleteSync(recursive: true));
      final shot = File('${dir.path}/shot.png');
      await tester.runAsync(() => shot.writeAsBytes(base64Decode(_png)));
      agentPickFilesOverride = () async => [(path: shot.path, name: 'a.png')];
      addTearDown(() => agentPickFilesOverride = null);
      final h = _Harness();
      await _pump(tester, h);
      await _newAgent(tester);
      await tester.pumpAndSettle();
      await tester.enterText(_key('launcher-field'), 'zz');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      await tester.enterText(_key('launcher-field'), '/');
      await tester.pumpAndSettle();
      expect(
        h.host.commands.where((c) => c.contains('"initialize"')),
        hasLength(1),
      );
      await tester.enterText(_key('launcher-field'), 'see @');
      await tester.pumpAndSettle();
      expect(
        h.host.commands.where((c) => c.contains('files') && c.contains('/srv')),
        isNotEmpty,
      );
      // A photo alone: no words are needed.
      await tester.enterText(_key('launcher-field'), '');
      await tester.tap(_key('launcher-attach'));
      await tester.pumpAndSettle();
      await tester.tap(_key('attach-file'));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
      }
      await tester.pumpAndSettle();
      await tester.tap(_key('launcher-send'));
      await tester.pumpAndSettle();
      h.attach.banner('attached');
      h.attach.banner('live');
      await tester.pump(const Duration(milliseconds: 50));
      expect(h.writes, hasLength(1));
      expect(h.writes.single, contains('"type":"image"'));
      await _end(tester);
    });

    testWidgets('a file dropped on New Tab goes up over the host\'s files and '
        'is named in the first message', (tester) async {
      final dir = Directory.systemTemp.createTempSync('launcher');
      addTearDown(() {
        dir.deleteSync(recursive: true);
        transfers.clearFinished();
      });
      final notes = File('${dir.path}/notes.txt')..writeAsStringSync('x');
      final uploads = _Uploads();
      final h = _Harness()..browser = uploads;
      await _pump(tester, h);
      await _newAgent(tester);
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => dropOnTerminal(tester, [notes.path], on: _key('launcher-field')),
      );
      for (var i = 0; i < 15; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      await tester.tap(_key('launcher-send'));
      await tester.pumpAndSettle();
      h.attach.banner('attached');
      h.attach.banner('live');
      await tester.pump(const Duration(milliseconds: 50));
      final (from, to, _) = uploads.sent.single;
      expect(from, notes.path);
      expect(to, startsWith('/srv/dev/.jeansh/uploads/'));
      expect(h.writes.single, contains('@.jeansh/uploads/'));
      await _end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('Try again after a reconnect goes up over the new connection, '
        'the launcher still open', (tester) async {
      final dir = Directory.systemTemp.createTempSync('launcher');
      addTearDown(() {
        dir.deleteSync(recursive: true);
        transfers.clearFinished();
      });
      final notes = File('${dir.path}/notes.txt')..writeAsStringSync('x');
      final shell = _Shell();
      final h = _Harness(transport: (_, _) => shell);
      await h.session.connect(secrets: InMemorySecretStore());
      await _pump(tester, h);
      await _newAgent(tester);
      await tester.pumpAndSettle();
      Future<void> settle() async {
        for (var i = 0; i < 15; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      // The chip's own: the view behind has one of its own too.
      final again = find.descendant(
        of: find.byType(AgentLauncher),
        matching: find.text('Try again'),
      );
      // The connection goes as the file does.
      shell.down = true;
      await tester.runAsync(
        () => dropOnTerminal(tester, [notes.path], on: _key('launcher-field')),
      );
      await settle();
      expect(again, findsOneWidget);
      unawaited(h.session.reconnect(secrets: InMemorySecretStore()));
      shell.down = false;
      await settle();
      expect(shell.made.first.closed, isTrue);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      await tester.tap(again);
      await settle();
      expect(again, findsNothing);
      expect(shell.made.last.sent, hasLength(1));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Drop'));
      await tester.pumpAndSettle();
      await _end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets("a file dropped while the agent view's host is not connected "
        'says so', (tester) async {
      final dir = Directory.systemTemp.createTempSync('launcher');
      addTearDown(() => dir.deleteSync(recursive: true));
      final notes = File('${dir.path}/notes.txt')..writeAsStringSync('x');
      final h = _Harness(transport: (_, _) => _Shell());
      await h.session.connect(secrets: InMemorySecretStore());
      await _pump(tester, h);
      await _newAgent(tester);
      await tester.pumpAndSettle();
      unawaited(h.session.disconnect());
      await tester.pump();
      await tester.runAsync(
        () => dropOnTerminal(tester, [notes.path], on: _key('launcher-field')),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('The host is not connected.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
      await _end(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a new agent is started with the first message, sent once its '
        'chat is live', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      await _newAgent(tester);
      await tester.pumpAndSettle();
      await tester.enterText(_key('launcher-field'), 'fix the login');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      // The composer, on this window's host: Enter again sends.
      expect(
        find.descendant(
          of: _key('launcher-chip-machine'),
          matching: find.text('dev box'),
        ),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final start = h.host.commands.lastWhere((c) => c.contains(' start '));
      expect(start, contains("--tab 'dev-agent-1'"));
      expect(h.attached, contains('dev/dev-agent-1'));
      // Not before the chat is live and has replayed.
      expect(h.writes, isEmpty);
      h.attach.banner('attached');
      h.attach.banner('live');
      await tester.pump(const Duration(milliseconds: 50));
      expect(h.writes, hasLength(1));
      expect(h.writes.single, contains('fix the login'));
      // And once.
      h.attach.banner('live');
      await tester.pump(const Duration(milliseconds: 50));
      expect(h.writes, hasLength(1));
      await _end(tester);
    });

    testWidgets('with no text Enter is New agent\'s composer, an agent is two '
        'rows down, and no empty agent is made', (tester) async {
      final h = _Harness();
      await _pump(tester, h);
      final shown = h.ws.selectedTabId;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(_key('launcher-send'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(_key('launcher-field'), findsNothing);
      expect(h.ws.selectedTabId, isNot(shown));
      expect(h.host.commands.where((c) => c.contains('dev-agent-1')), isEmpty);
      await _end(tester);
    });

    testWidgets('Enter on an agent switches to it, in its project', (
      tester,
    ) async {
      final h = _Harness();
      await _pump(tester, h);
      await _newAgent(tester);
      await tester.pumpAndSettle();
      await tester.enterText(_key('launcher-field'), 'old tests');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(h.ws.selectedTabId, 'ops-tests');
      expect(h.ws.selectedProjectId, 'ops');
      await _end(tester);
    });

    testWidgets('Enter on a session of the machine imports it into this '
        'workspace, in the project of its folder, and opens it', (
      tester,
    ) async {
      final h = _Harness();
      h.host.importGroups = [
        {
          'cwd': '/srv/ops',
          'sessions': [
            {
              'id': '',
              'sessionId': 'dddddddd-0000-4000-8000-000000000004',
              'name': 'billing probe',
              'startedAt': 1700000000000,
              'state': 'done',
              'live': false,
              'busy': false,
            },
          ],
        },
      ];
      await _pump(tester, h);
      await _newAgent(tester);
      await tester.pumpAndSettle();
      await tester.enterText(_key('launcher-field'), 'billing');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        h.host.commands.where((c) => c.contains(' import adopt ')),
        hasLength(1),
      );
      expect(h.ws.selectedProjectId, 'ops', reason: 'the project of /srv/ops');
      final tab = h.ws.selected!.allTabs.firstWhere(
        (t) => t.session == 'dddddddd-0000-4000-8000-000000000004',
      );
      expect(h.ws.selectedTabId, tab.id);
      expect(h.attached.any((a) => a.contains(tab.id)), isTrue);
      await _end(tester);
    });

    testWidgets('a session already in a workspace is not offered to import', (
      tester,
    ) async {
      final h = _Harness();
      h.host.importGroups = [
        {
          'cwd': '/srv/dev',
          'sessions': [
            {
              'id': '',
              'sessionId': 'sa',
              'name': 'ui work again',
              'startedAt': 1700000000000,
              'state': 'done',
              'live': false,
              'busy': false,
            },
          ],
        },
      ];
      await _pump(tester, h);
      await _newAgent(tester);
      await tester.pumpAndSettle();
      expect(find.text('Import & resume'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await _end(tester);
    });

    testWidgets('Enter on an agy session shows Antigravity badge, passes '
        '--backend agy, and persists backend agy on the tab', (tester) async {
      final h = _Harness();
      const agyId = 'eeeeeeee-0000-4000-8000-000000000005';
      h.host.importGroups = [
        {
          'cwd': '/srv/ops',
          'sessions': [
            {
              'id': '',
              'sessionId': agyId,
              'name': 'agy launcher session',
              'backend': 'agy',
              'startedAt': 1700000000000,
              'updatedAt': 1700000000000,
              'state': 'done',
              'live': false,
              'busy': false,
            },
          ],
        },
      ];
      await _pump(tester, h);
      await _newAgent(tester);
      await tester.pumpAndSettle();
      expect(find.text('Antigravity'), findsOneWidget);
      await tester.enterText(_key('launcher-field'), 'agy launcher');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      final adopt = h.host.commands.singleWhere(
        (c) => c.contains(' import adopt '),
      );
      expect(adopt, contains("--backend 'agy'"));
      final tab = h.ws.selected!.allTabs.firstWhere((t) => t.session == agyId);
      expect(tab.backend, 'agy');
      await _end(tester);
    });
  });
}

class _Attach {
  final out = StreamController<Uint8List>();
  final List<String> written;
  _Attach(this.written);
  CommandChannel get channel => (
    output: out.stream,
    write: (b) => written.add(utf8.decode(b)),
    close: () {},
  );
  void banner(String kind) => out.add(
    utf8.encode(
      '${jsonEncode({
        'seq': 0,
        'ev': {'relay': kind},
      })}\n',
    ),
  );
}

class _Harness {
  final host = FakeAgentHost();
  late final AgentWorkspaces ws;
  late final LiveSession session;
  final attached = <String>[];
  final writes = <String>[];
  final attaches = <_Attach>[];
  _Attach get attach => attaches.last;

  _Harness({TransportMaker? transport}) {
    host.files['dev'] = {
      'v': 2,
      'id': 'dev',
      'name': 'Dev',
      'projects': [
        {
          'id': 'dev',
          'name': 'dev',
          'path': '/srv/dev',
          'tabs': [
            {'id': 'dev-ui', 'name': 'ui work', 'session': 'sa'},
          ],
        },
        {
          'id': 'ops',
          'name': 'ops',
          'path': '/srv/ops',
          'tabs': [
            {'id': 'ops-tests', 'name': 'old tests', 'session': 'sb'},
          ],
        },
      ],
      'updated': 'u0',
      'by': 'x',
    };
    host.states['dev/dev-ui'] = 'running';
    host.states['dev/ops-tests'] = 'sleeping';
    ws = AgentWorkspaces(AgentCli(host.run));
    session = SessionManager().create(
      const HostProfile(
        id: 'box',
        label: 'dev box',
        host: 'box.example',
        username: 'me',
        agentMode: true,
      ),
      transport: transport,
    );
  }

  /// The host's files; none, unless a test gives them.
  FileBrowser? browser;

  Widget app() => MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: AgentWorkspaceView(
      browser: browser,
      session: session,
      onClose: () {},
      workspaces: ws,
      pollEvery: const Duration(days: 1),
      gitRun: host.run,
      searchOpen: (command) async => _Attach(<String>[]).channelDone(),
      chatFor: (wsId, tab, sid) {
        attached.add('$wsId/${tab.id}');
        final mine = _Attach(writes);
        attaches.add(mine);
        return AgentChat(
          open: (_) async => mine.channel,
          ws: wsId,
          tab: tab.id,
          device: 'test',
          sessionId: sid,
          backend: tab.backend,
          history: ws.cli.transcript,
        );
      },
    ),
  );
}

extension on _Attach {
  CommandChannel channelDone() {
    final c = StreamController<Uint8List>();
    scheduleMicrotask(() {
      c.add(utf8.encode('${jsonEncode({'done': true})}\n'));
      c.close();
    });
    return (output: c.stream, write: (_) {}, close: () {});
  }
}

/// The new-agent chord, Ctrl+T.
Future<void> _newAgent(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

Future<void> _pump(WidgetTester tester, _Harness h) async {
  tester.view
    ..physicalSize = const Size(1280, 900)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(h.app());
  await tester.pumpAndSettle();
}

Future<void> _end(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pumpWidget(const SizedBox());
}

/// A connection with files of its own: a new browser each time one is opened.
class _Shell implements SessionTransport, TerminalSession, FileBrowseCapable {
  final made = <_Uploads>[];
  bool down = false;

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async => this;

  @override
  final status = ValueNotifier(SessionStatus.connected);

  // Its cancel is awaited by a reconnect: the future has to be the test's own.
  @override
  Stream<String> get output =>
      StreamController<String>(onCancel: () async {}).stream;

  @override
  FileBrowser openFileBrowser() {
    final files = _Uploads()..down = () => down;
    made.add(files);
    return files;
  }

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// A host's files: what goes up is recorded.
class _Uploads implements FileBrowser {
  final sent = <(String, String, bool)>[];
  String? failWith;

  /// While set, an upload waits for it, or for its cancel.
  Completer<void>? hold;
  int cancelled = 0;

  /// A connection that is down, or one closed with it, takes nothing.
  bool Function() down = () => false;
  bool closed = false;

  @override
  Future<void> close() async => closed = true;

  @override
  Future<void> makeDirectory(String path) async {}

  @override
  Future<void> upload(
    String localPath,
    String path, {
    bool replace = false,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  }) async {
    if (hold case final held?) {
      await Future.any([held.future, ?cancel]);
      if (!held.isCompleted) {
        cancelled++;
        throw FileBrowserException.cancelled;
      }
    }
    if (closed || down()) {
      throw const FileBrowserException('Connection closed.');
    }
    if (failWith case final why?) throw FileBrowserException(why);
    sent.add((localPath, path, replace));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
