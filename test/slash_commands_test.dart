import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/ui/slash_command_menu.dart';
import 'package:sshbox/src/ui/tui.dart';

/// Rows as Claude Code 2.1.286 answered `initialize`, descriptions cut.
const _rows = [
  {
    'name': 'compact',
    'description': 'Free up context by summarizing the conversation so far',
    'argumentHint': '<optional custom summarization instructions>',
    'builtin': true,
  },
  {
    'name': 'config',
    'description': 'Set a setting by key',
    'argumentHint': 'key=value',
    'aliases': ['settings'],
    'builtin': true,
  },
  {
    'name': 'context',
    'description': 'Show current context usage',
    'argumentHint': '',
    'builtin': true,
  },
  {
    'name': 'model',
    'description': 'Set the AI model for Claude Code',
    'argumentHint': '<model>',
    'builtin': true,
  },
  {
    'name': 'code-review',
    'description': 'Review the current diff, or a PR number/branch/path target',
    'argumentHint': '[low|medium|high|xhigh|max] [--fix]',
    'aliases': ['review'],
    'builtin': true,
  },
  {
    'name': 'humanizer',
    'description':
        'Rewrite AI-sounding text so it reads like the writer.\n'
        'Use when editing',
    'argumentHint': '',
  },
  {
    'name': 'ponytail:ponytail',
    'description': '(ponytail) Forces the laziest solution that works',
    'argumentHint': '[lite|full|ultra]',
    'aliases': ['ponytail'],
  },
  {'name': 'deploy', 'description': 'Ship it', 'argumentHint': '<env>'},
];

String _output({List<Object?> rows = _rows, String yours = ''}) =>
    '${jsonEncode({
      'type': 'control_response',
      'response': {
        'subtype': 'success',
        'request_id': 'sshbox-commands',
        'response': {'commands': rows},
      },
    })}\n${SlashCommand.yoursMark}$yours';

void main() {
  group('the listing', () {
    test('groups each command by where it comes from', () {
      final all = SlashCommand.parse(
        _output(yours: '/home/me/.claude/commands/deploy.md\n'),
      )!;
      SlashGroup group(String name) =>
          all.firstWhere((c) => c.name == name).group;
      expect(group('compact'), SlashGroup.builtIn);
      expect(group('humanizer'), SlashGroup.skills);
      expect(group('ponytail:ponytail'), SlashGroup.plugins);
      expect(group('deploy'), SlashGroup.yours);
      // A description's line breaks go: a row is one line.
      expect(
        all.firstWhere((c) => c.name == 'humanizer').description,
        'Rewrite AI-sounding text so it reads like the writer. Use when editing',
      );
      expect(all.firstWhere((c) => c.name == 'code-review').aliases, [
        'review',
      ]);
    });

    test('a name holding a space or a control character is left out, and '
        'control characters leave what is shown', () {
      final all = SlashCommand.parse(
        _output(
          rows: [
            {'name': 'two words', 'description': 'x'},
            {'name': 'evil\nrm -rf ~', 'description': 'x'},
            {'name': 'bell\x07', 'description': 'x'},
            {'name': 'fine', 'description': 'a\x1b[31mred\x1b[0m line'},
          ],
        ),
      )!;
      expect([for (final c in all) c.name], ['fine']);
      expect(all.single.description, isNot(contains('\x1b')));
    });

    test('hooks and other lines beside the answer do not cost it, and no '
        'answer is null', () {
      final output =
          'warning: something\n{"type":"system","subtype":"hook_response"}\n'
          '${_output()}';
      expect(SlashCommand.parse(output), hasLength(_rows.length));
      expect(
        SlashCommand.parse('Claude Code is not installed on this host'),
        isNull,
      );
    });

    test('the command runs through a real shell in a directory holding '
        'anything, and hands the stand-in claude its request', () async {
      final root = await Directory.systemTemp.createTemp('slash-commands');
      addTearDown(() => root.delete(recursive: true));
      final bin = await Directory('${root.path}/bin').create();
      // A stand-in that answers with what it was sent and where it ran.
      File('${bin.path}/claude').writeAsStringSync(
        '#!/bin/sh\n'
        'read -r line\n'
        'printf "{\\"type\\":\\"system\\"}\\n"\n'
        'printf \'%s\\n\' \'${jsonEncode({
          'type': 'control_response',
          'response': {
            'response': {
              'commands': [
                {'name': 'here', 'description': 'PWD'},
              ],
            },
          },
        })}\' | sed "s|PWD|\$(pwd)|; s|here|\$(echo "\$line" | grep -c initialize)ok|"\n',
      );
      await Process.run('chmod', ['+x', '${bin.path}/claude']);
      final home = await Directory('${root.path}/home').create();
      await Directory('${home.path}/.claude/commands').create(recursive: true);
      File('${home.path}/.claude/commands/mine.md').writeAsStringSync('x');

      for (final name in ['my dir', "it's here", r'$(touch RAN)', 'a;b']) {
        final dir = await Directory('${root.path}/$name').create();
        final result = await Process.run(
          'sh',
          ['-c', ClaudeChat.slashCommandsCommand(cwd: dir.path)],
          environment: {'PATH': '${bin.path}:/usr/bin:/bin', 'HOME': home.path},
          workingDirectory: root.path,
        );
        final all = SlashCommand.parse(result.stdout as String);
        expect(all, isNotNull, reason: '${result.stdout}${result.stderr}');
        expect(all!.single.name, '1ok', reason: 'sent initialize, "$name"');
        expect(all.single.description, dir.path, reason: name);
        expect(result.stdout, contains('/commands/mine.md'), reason: name);
      }
      expect(File('${root.path}/RAN').existsSync(), isFalse);
    });
  });

  group('what chat offers', () {
    final all = SlashCommand.parse(_output())!;

    test('a built-in that opens a dialog is not offered; prompts are', () {
      final offered = [for (final c in SlashCommand.matching(all, '')) c.name];
      expect(offered, containsAll(['compact', 'context', 'code-review']));
      expect(offered, containsAll(['humanizer', 'ponytail:ponytail']));
      expect(offered, isNot(contains('model')));
      expect(offered, isNot(contains('config')));
    });

    test('narrowing puts names that start with it before names holding it, '
        'and matches aliases', () {
      expect(
        [for (final c in SlashCommand.matching(all, 'co')) c.name],
        ['compact', 'context', 'code-review'],
      );
      expect(
        [for (final c in SlashCommand.matching(all, 'rev')) c.name],
        ['code-review'],
      );
      expect(
        [for (final c in SlashCommand.matching(all, 'tail')) c.name],
        ['ponytail:ponytail'],
      );
    });

    test('sending a dialog command, or one the host does not list, is '
        'refused; a path or a prompt is not', () {
      expect(SlashCommand.refusal('/model', all), contains('terminal'));
      expect(SlashCommand.refusal('/settings', all), isNotNull);
      expect(SlashCommand.refusal('  /config theme=dark', all), isNotNull);
      // Terminal-only, never listed to a pipe: /permissions, /rewind.
      expect(SlashCommand.refusal('/permissions', all), isNotNull);
      expect(SlashCommand.refusal('/compact keep the plan', all), isNull);
      expect(SlashCommand.refusal('/review', all), isNull);
      expect(SlashCommand.refusal('/humanizer', all), isNull);
      expect(SlashCommand.refusal('/tmp/x is full', all), isNull);
      expect(SlashCommand.refusal('what does /model do?', all), isNull);
      // Before the list is read, only built-ins known to run go.
      expect(SlashCommand.refusal('/compact', null), isNull);
      expect(SlashCommand.refusal('/humanizer', null), isNotNull);
    });

    test('a command file named after a dialog built-in is neither offered '
        'nor sent', () {
      final shadowed = SlashCommand.parse(
        _output(
          rows: [
            {'name': 'model', 'description': 'mine'},
            {'name': 'config', 'description': 'mine'},
            {'name': 'deploy', 'description': 'Ship it'},
          ],
          yours: '.claude/commands/model.md\n.claude/commands/config.md\n',
        ),
      )!;
      expect(
        [for (final c in SlashCommand.matching(shadowed, '')) c.name],
        ['deploy'],
      );
      expect(SlashCommand.refusal('/model', shadowed), isNotNull);
      expect(SlashCommand.refusal('/config x=y', shadowed), isNotNull);
      expect(SlashCommand.refusal('/deploy prod', shadowed), isNull);
    });

    test('agy commands from available_commands_update are not blocked by '
        'Claude dialog list, and /login is allowed for sign-in flow', () {
      final agyCmds = SlashCommand.fromAvailableCommands([
        {'name': 'model', 'description': 'Switch Antigravity model'},
        {'name': 'status', 'description': 'Show session status'},
        {'name': 'help', 'description': 'Show help'},
        {'name': 'init', 'description': ''},
        {'name': 'deploy-workflow', 'description': 'Custom workflow'},
        {'name': 'my-skill', 'description': 'Custom skill', 'skill': true},
        {'name': 'login', 'description': 'Sign in'},
      ], backend: AgentBackend.agy)!;
      final offered = [
        for (final c in SlashCommand.matching(agyCmds, '')) c.name,
      ];
      expect(
        offered,
        containsAll([
          'model',
          'status',
          'help',
          'init',
          'deploy-workflow',
          'my-skill',
          'login',
        ]),
      );
      expect(
        agyCmds.firstWhere((c) => c.name == 'init').description,
        isEmpty,
        reason: 'does not apply Claude description to agy command',
      );
      expect(
        SlashCommand.opensDialog('model', backend: AgentBackend.agy),
        isFalse,
      );
      expect(SlashCommand.opensDialog('model'), isTrue);
      expect(
        SlashCommand.refusal('/status', agyCmds, backend: AgentBackend.agy),
        isNull,
      );
      expect(
        SlashCommand.refusal(
          '/deploy-workflow',
          agyCmds,
          backend: AgentBackend.agy,
        ),
        isNull,
      );
      expect(
        SlashCommand.refusal('/login', agyCmds, backend: AgentBackend.agy),
        isNull,
      );
      expect(
        SlashCommand.refusal('/login', const [], backend: AgentBackend.agy),
        isNull,
      );
      expect(
        SlashCommand.refusal('/unknown', agyCmds, backend: AgentBackend.agy),
        isNotNull,
      );
      expect(
        SlashCommand.refusal('/login', all, backend: AgentBackend.claude),
        isNotNull,
      );
      // Claude commands with overlapping names stay filtered.
      final claudeCmds = SlashCommand.fromAvailableCommands([
        {'name': 'status', 'description': 'Claude status'},
        {'name': 'model', 'description': 'Claude model'},
        {'name': 'compact', 'description': 'Compact'},
      ])!;
      expect(
        [for (final c in SlashCommand.matching(claudeCmds, '')) c.name],
        ['compact'],
      );
    });
  });

  group('the transcript', () {
    test('a command line and what it printed read as such', () {
      final line =
          '<command-name>/color</command-name>\n'
          '            <command-message>color</command-message>\n'
          '            <command-args>cyan</command-args>';
      expect(CommandTags.command(line), (name: 'color', args: 'cyan'));
      expect(CommandTags.command('hello'), isNull);
      expect(
        CommandTags.output(
          '<local-command-stdout>\x1b[1mSet\x1b[22m</local-command-stdout>',
        ),
        'Set',
      );
      expect(CommandTags.output('<command-name>/x</command-name>'), isNull);
    });

    test('a stdout and a stderr in one record both show', () {
      expect(
        CommandTags.output(
          '<local-command-stdout>done</local-command-stdout>\n'
          '<local-command-stderr>warning: x</local-command-stderr>',
        ),
        'done\nwarning: x',
      );
    });

    test('a message that only mentions the tags is not a record', () {
      const said =
          'why does the transcript hold <command-name>/model</command-name> '
          'and <local-command-stdout>Kept model</local-command-stdout>?';
      expect(CommandTags.command(said), isNull);
      expect(CommandTags.output(said), isNull);
      expect(
        CommandTags.output(
          '<local-command-stdout>a</local-command-stdout> and then more',
        ),
        isNull,
      );
    });

    test('every terminal escape and stray control byte leaves the output, '
        'tabs and newlines kept', () {
      expect(
        CommandTags.output(
          '<local-command-stdout>\x1b]8;;https://x\x1b\\link\x1b]8;;\x1b\\'
          '\x1b(Bplain\x9b31mred\x07\x00\ta\nb</local-command-stdout>',
        ),
        'linkplainred\ta\nb',
      );
    });
  });

  group('the list', () {
    final all = SlashCommand.parse(_output())!;

    Future<TextEditingController> pump(
      WidgetTester tester, {
      AsyncSnapshot<List<SlashCommand>>? commands,
      bool card = false,
    }) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SlashCommandMenu(
                controller: controller,
                card: card,
                commands:
                    commands ??
                    AsyncSnapshot.withData(ConnectionState.done, all),
                child: TextField(controller: controller, autofocus: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      return controller;
    }

    testWidgets('opens at a / under headings, and narrows as it is typed', (
      tester,
    ) async {
      final controller = await pump(tester);
      expect(find.text('/compact'), findsNothing);

      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      expect(find.text('BUILT-IN'), findsOneWidget);
      expect(find.text('SKILLS'), findsOneWidget);
      expect(find.text('/compact'), findsOneWidget);
      expect(find.text('Show current context usage'), findsOneWidget);
      expect(find.text('/model'), findsNothing);

      await tester.enterText(find.byType(TextField), '/hum');
      await tester.pump();
      expect(find.text('/humanizer'), findsOneWidget);
      expect(find.text('/compact'), findsNothing);
      expect(find.text('BUILT-IN'), findsNothing);

      // A space ends the name, and the list with it.
      await tester.enterText(find.byType(TextField), '/humanizer this');
      await tester.pump();
      expect(find.text('/humanizer'), findsNothing);
      expect(controller.text, '/humanizer this');
    });

    testWidgets('the arrows move, Enter and Tab pick, Escape closes', (
      tester,
    ) async {
      final controller = await pump(tester);
      await tester.enterText(find.byType(TextField), '/co');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(controller.text, '/context ');
      expect(find.text('/compact'), findsNothing);

      await tester.enterText(find.byType(TextField), '/co');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(controller.text, '/code-review ');

      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.text('/compact'), findsNothing);
      expect(controller.text, '/');
      // Typing on keeps it shut; emptying the box of its / opens it again.
      await tester.enterText(find.byType(TextField), '/c');
      await tester.pump();
      expect(find.text('/compact'), findsNothing);
      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      await tester.enterText(find.byType(TextField), '/c');
      await tester.pump();
      expect(find.text('/compact'), findsOneWidget);
    });

    testWidgets('a list over a box that cannot send is shut, and answers no '
        'key, until the box is open again', (tester) async {
      final enabled = ValueNotifier(true);
      final open = ValueNotifier(false);
      addTearDown(enabled.dispose);
      addTearDown(open.dispose);
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ValueListenableBuilder<bool>(
                valueListenable: enabled,
                builder: (context, on, _) => SlashCommandMenu(
                  controller: controller,
                  enabled: on,
                  openState: open,
                  commands: AsyncSnapshot.withData(ConnectionState.done, all),
                  child: TextField(controller: controller, autofocus: true),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), '/co');
      await tester.pump();
      expect(find.text('/compact'), findsOneWidget);
      expect(open.value, isTrue);

      // The box is shut — Claude restarting, the session being replaced.
      enabled.value = false;
      await tester.pump();
      await tester.pump();
      expect(find.text('/compact'), findsNothing);
      expect(open.value, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(controller.text, '/co');

      enabled.value = true;
      await tester.pump();
      await tester.pump();
      expect(find.text('/compact'), findsOneWidget);
      expect(open.value, isTrue);
    });

    String lit(WidgetTester tester) => tester
        .widgetList<TuiMenuRow>(find.byType(TuiMenuRow))
        .singleWhere((row) => row.lit)
        .label;

    testWidgets('a pointer at rest leaves the arrows their row, also as the '
        'list scrolls under it', (tester) async {
      await pump(tester);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      final first = lit(tester);
      final rows = find.byType(TuiMenuRow);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(rows.at(1)));
      addTearDown(mouse.removePointer);
      await tester.pump();
      expect(lit(tester), first);
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
      }
      expect(lit(tester), isNot(first));
      // A moved pointer takes the highlight, and the arrows go on from there.
      final second = tester.widget<TuiMenuRow>(rows.at(1)).label;
      await mouse.moveBy(const Offset(3, 0));
      await tester.pumpAndSettle();
      expect(lit(tester), second);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      final top = lit(tester);
      expect(top, isNot(second));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(lit(tester), isNot(top));
    });

    for (final card in [false, true]) {
      testWidgets('up from the first row shows the whole last one, narrow and '
          'with big text${card ? ', on the card' : ''}', (tester) async {
        tester.view
          ..physicalSize = const Size(400, 500)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await pump(tester, card: card);
        await tester.enterText(find.byType(TextField), '/');
        await tester.pump();
        for (final key in [
          LogicalKeyboardKey.arrowUp,
          LogicalKeyboardKey.arrowDown,
          LogicalKeyboardKey.arrowUp,
        ]) {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
          final list = tester.getRect(find.byType(ListView));
          final row = tester.getRect(
            find.byWidgetPredicate((w) => w is TuiMenuRow && w.lit),
          );
          expect(row.top, greaterThanOrEqualTo(list.top - .5), reason: '$key');
          expect(
            row.bottom,
            lessThanOrEqualTo(list.bottom + .5),
            reason: '$key',
          );
        }
      });
    }

    testWidgets('a tap picks', (tester) async {
      final controller = await pump(tester);
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      // The list scrolls inside its capped height.
      await tester.ensureVisible(find.text('/humanizer'));
      await tester.pump();
      await tester.tap(find.text('/humanizer'));
      await tester.pump();
      expect(controller.text, '/humanizer ');
      expect(find.text('/compact'), findsNothing);
    });

    testWidgets('says when the commands are being read or could not be', (
      tester,
    ) async {
      await pump(tester, commands: const AsyncSnapshot.waiting());
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      expect(find.text('Reading the commands on the host…'), findsOneWidget);

      await pump(
        tester,
        commands: const AsyncSnapshot.withError(
          ConnectionState.done,
          'claude: not found',
        ),
      );
      await tester.enterText(find.byType(TextField), '/');
      await tester.pump();
      expect(
        find.text('Could not read the commands: claude: not found'),
        findsOneWidget,
      );
    });
  });
}
