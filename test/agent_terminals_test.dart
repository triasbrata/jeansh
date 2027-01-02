import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';

import 'support/test_tmux.dart';

void main() {
  group('the list', () {
    test('keeps this project\'s sessions by number, with their titles, and '
        'nothing that only looks like them', () {
      const out = '''
ade_blur_svc_2 build server
ade_blur_svc_1 
ade_blur_svc_10 
ade_blur_svc_x 
ade_blur_svc_01 
ade_blur_svc-api_1 
ade_blur_svc_1_2 
ade_blur_svc 
ade_blur_media_1 
ade_other_svc_1 
ade-blur-svc-3 
work
''';
      final tabs = parseTerminalList(out, 'blur', 'svc');
      expect([for (final t in tabs) t.n], [1, 2, 10]);
      expect(
        [for (final t in tabs) t.label],
        ['Terminal 1', 'build server', 'Terminal 10'],
      );
      expect(tabs.first.session, 'ade_blur_svc_1');
      expect(parseTerminalList(out, 'blur', 'media').single.n, 1);
      expect(parseTerminalList('', 'blur', 'svc'), isEmpty);
    });

    test('lists a session where it was moved to, else where its name says, '
        'those of no project apart', () {
      const out = '''
ade_blur_svc_1/ 
ade_blur__1/ build
ade_blur__2/svc 
ade_blur_svc_2/_ 
ade_blur_media_1/svc 
ade_other__1/ 
''';
      List<String> under(String project) => [
        for (final t in parseTerminalList(out, 'blur', project)) t.session,
      ];
      // By number; the order of two of one number is not said.
      expect(
        under('svc'),
        unorderedEquals(['ade_blur_svc_1', 'ade_blur_media_1', 'ade_blur__2']),
      );
      expect(under('svc').last, 'ade_blur__2');
      expect(under(''), ['ade_blur__1', 'ade_blur_svc_2']);
      expect(under('media'), isEmpty);
      expect(movedTerminals(out, 'blur'), {
        'ade_blur__2': 'svc',
        'ade_blur_svc_2': '',
        'ade_blur_media_1': 'svc',
      });
      // A moved one keeps the number its name has, told apart from the
      // project's own of that number.
      final svc = parseTerminalList(out, 'blur', 'svc');
      expect([for (final t in svc) t.number], [1, 1, 2]);
      expect({for (final t in svc) t.n}, hasLength(3));
    });

    test('every terminal is listed in one place: a panel has its project\'s '
        'own, the sidebar every other, and the panel\'s own only where the '
        'project has no agent', () async {
      const out = '''
ade_w_p_1/ 
ade_w_p_2/p 
ade_w__1/p 
ade_w__2/ 
ade_w_q_1/p 
ade_w_p_3/q 
ade_w_p_4/_ 
ade_w_gone_1/ 
''';
      Future<List<String>> listed(String project, {bool panel = false}) async {
        final terminals = AgentTerminals(
          (_) async => out,
          'w',
          project,
          '~',
          panel: panel,
        )..known = () => {'p', 'q'};
        addTearDown(terminals.dispose);
        await terminals.refresh();
        return [for (final t in terminals.tabs) t.session];
      }

      Future<List<String>> side(String project, {bool agents = true}) async {
        final terminals = AgentTerminals((_) async => out, 'w', project, '~');
        addTearDown(terminals.dispose);
        await terminals.refresh();
        return [
          for (final t in sidebarTerminals(terminals.tabs, hasPanel: agents))
            t.session,
        ];
      }

      // Named for it and not moved: the panel's alone.
      expect(await listed('p', panel: true), ['ade_w_p_1']);
      // Chosen for it, its own name's too, moved in or made of no project.
      expect(
        await side('p'),
        unorderedEquals(['ade_w_p_2', 'ade_w__1', 'ade_w_q_1']),
      );
      // No agent, no panel: none is out of reach.
      expect(
        await side('p', agents: false),
        unorderedEquals(['ade_w_p_1', 'ade_w_p_2', 'ade_w__1', 'ade_w_q_1']),
      );
      // Moved out of one project, it is the other's row and no panel's.
      expect(await listed('q', panel: true), isEmpty);
      expect(await side('q'), ['ade_w_p_3']);
      // Of none, moved to none, and of a project that is gone.
      expect(
        await listed(''),
        unorderedEquals(['ade_w__2', 'ade_w_p_4', 'ade_w_gone_1']),
      );
    });

    test('a title tmux 3.4 escaped reads as it was typed', () {
      const out = r'ade_a_b_1 \$HOME \${X} $1 a\b';
      expect(
        parseTerminalList(out, 'a', 'b').single.title,
        r'$HOME ${X} $1 a\b',
      );
    });

    test('a workspace or project id with dashes cannot be mistaken for '
        'another: the underscore is the separator', () {
      expect(agentTerminalSession('a-b', 'c', 1), 'ade_a-b_c_1');
      expect(agentTerminalSession('a', 'b-c', 1), 'ade_a_b-c_1');
      const out = 'ade_a-b_c_1 \nade_a_b-c_1 one\nade_a_b-c_2 \n';
      expect(parseTerminalList(out, 'a-b', 'c').map((t) => t.session), [
        'ade_a-b_c_1',
      ]);
      expect(parseTerminalList(out, 'a', 'b-c').map((t) => t.session), [
        'ade_a_b-c_1',
        'ade_a_b-c_2',
      ]);
      expect(parseTerminalList(out, 'a', 'b'), isEmpty);
    });

    test('a shell at its prompt is not busy, anything else is', () {
      expect(terminalIsBusy('zsh\n'), isFalse);
      expect(terminalIsBusy('bash\nfish\n'), isFalse);
      expect(terminalIsBusy('zsh\nvim\n'), isTrue);
      expect(terminalIsBusy('node\n'), isTrue);
      expect(terminalIsBusy(''), isFalse);
    });
  });

  test('a terminal tmux will not make shows the host\'s own words', () async {
    final dir = Directory.systemTemp.createTempSync('agent-tmux-err');
    addTearDown(() => dir.deleteSync(recursive: true));
    // tmux says why on stderr, which an exec channel does not carry.
    final tmux = File('${dir.path}/tmux')
      ..writeAsStringSync(
        '#!/bin/sh\necho "lost server: broken pipe" >&2\nexit 1\n',
      );
    Process.runSync('chmod', ['755', tmux.path]);
    Future<String> run(String command) async =>
        (await Process.run(
              '/bin/sh',
              ['-c', command],
              environment: {
                'HOME': dir.path,
                'PATH': '/usr/bin:/bin',
                'SSHBOX_TMUX': tmux.path,
              },
              includeParentEnvironment: false,
            )).stdout
            as String;
    final terminals = AgentTerminals(run, 'w', 'p', dir.path);
    addTearDown(terminals.dispose);
    expect(await terminals.add(), isNull);
    expect(terminals.error, 'lost server: broken pipe');
  }, testOn: '!windows');

  group('TerminalTypeGuard', () {
    final tab = const TerminalTab(1, 'ade_w_p_1', '');

    test('types normally when no keys are typed and detaches after', () async {
      var detached = 0;
      final guard = TerminalTypeGuard()..attach(() => detached++);
      final ran = <String>[];
      final terminals = AgentTerminals(
        (cmd) async {
          ran.add(cmd);
          return 'ok\n';
        },
        'w',
        'p',
        '~',
      );
      addTearDown(terminals.dispose);

      expect(await terminals.type(tab, 'echo hi', guard: guard), isTrue);
      expect(ran, hasLength(1));
      expect(guard.done, isTrue);
      expect(guard.typed, isFalse);
      expect(detached, 1);
      // Cleanup already ran: subsequent input is a no-op.
      expect(guard.markTyped(), isFalse);
    });

    test('does not run when keys were typed before type() started', () async {
      var detached = 0;
      final guard = TerminalTypeGuard()..attach(() => detached++);
      expect(guard.markTyped(), isTrue);
      expect(guard.markTyped(), isFalse);

      var calls = 0;
      final terminals = AgentTerminals(
        (_) async {
          calls++;
          return 'ok\n';
        },
        'w',
        'p',
        '~',
      );
      addTearDown(terminals.dispose);

      expect(await terminals.type(tab, 'echo hi', guard: guard), isFalse);
      expect(calls, 0);
      expect(guard.done, isTrue);
      expect(detached, 1);
    });

    test('aborts immediately when keys arrive while waiting, detaches, and '
        'ignores a late reply or error', () async {
      var detached = 0;
      final guard = TerminalTypeGuard()..attach(() => detached++);
      final host = Completer<String>();
      final terminals = AgentTerminals((_) => host.future, 'w', 'p', '~');
      addTearDown(terminals.dispose);

      final result = terminals.type(tab, 'echo hi', guard: guard);
      await Future<void>.delayed(Duration.zero);
      expect(guard.done, isFalse);
      expect(guard.markTyped(), isTrue);

      expect(await result, isFalse);
      expect(guard.done, isTrue);
      expect(detached, 1);

      // A late error from the host must not go unhandled.
      host.completeError(StateError('disconnected'));
      await Future<void>.delayed(Duration.zero);
    });
  });

  test('the move command names the project, the session\'s own too', () {
    expect(terminalMoveCommand('ade_w_p_1', 'p'), endsWith("'ade_w_p_1' 'p'"));
    expect(terminalMoveCommand('ade_w__1', 'p'), endsWith("'ade_w__1' 'p'"));
    expect(terminalMoveCommand('ade_w_p_1', ''), endsWith("'ade_w_p_1' '_'"));
    expect(terminalMoveCommand('ade_w__1', ''), endsWith("'ade_w__1' ''"));
  });

  group('against a real tmux on a private server', () {
    final tmux = realTmux != null;
    late Directory dir;
    late TestTmux server;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('agent-tmux');
      Directory('${dir.path}/home/proj').createSync(recursive: true);
      Directory('${dir.path}/sock').createSync();
      server = TestTmux(
        Directory('${dir.path}/sock'),
        env: {'HOME': '${dir.path}/home'},
      );
    });
    tearDown(() async {
      await server.killServer();
      dir.deleteSync(recursive: true);
    });

    Future<String> run(String command) async {
      final r = await server.shell(command);
      return '${r.stdout}${r.stderr}';
    }

    test(
      'make, list, rename, busy and kill, from folders with odd names',
      () async {
        final weird = Directory("${dir.path}/home/it's a \$(touch pwned) dir")
          ..createSync();
        final terminals = AgentTerminals(run, 'blur', 'svc', weird.path);
        await terminals.refresh();
        expect(terminals.tabs, isEmpty);
        await terminals.ensureOne();
        expect(terminals.tabs.single.n, 1);
        expect(terminals.selected, 1);
        final second = await terminals.add();
        expect(second!.n, 2);
        expect(terminals.tabs.map((t) => t.n), [1, 2]);
        expect(terminals.selected, 2);
        // A session of the user's own, and another project's, are not tabs.
        await run('tmux new-session -d -s work');
        await run('tmux new-session -d -s ade_blur_media_1');
        await terminals.refresh();
        expect(terminals.tabs.map((t) => t.n), [1, 2]);
        expect(File('${dir.path}/pwned').existsSync(), isFalse);
        expect(File('${weird.path}/pwned').existsSync(), isFalse);

        // Its folder: the session started there.
        // tmux reads a pane's folder from its shell's /proc entry, which says
        // the starting folder only once the shell has moved there: on a busy
        // runner that is not at once after `new-session` returns, and the
        // first read gave the folder tmux itself was started in (run
        // 49494163741). So it is asked until it answers, never assumed.
        var pwd = '';
        for (var i = 0; i < 50; i++) {
          pwd = await run(
            'tmux list-panes -s -t =ade_blur_svc_1: -F "#{pane_current_path}"',
          );
          if (pwd.contains("it's a")) break;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(pwd.trim(), contains("it's a"));

        await terminals.rename(terminals.tabs.first, "build 'it' \$HOME");
        expect(terminals.tabs.first.label, "build 'it' \$HOME");
        await terminals.rename(terminals.tabs.first, '');
        expect(terminals.tabs.first.label, 'Terminal 1');

        // A shell at its prompt is idle; a running program is not.
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(await terminals.busy(terminals.tabs.first), isFalse);
        await run('tmux send-keys -t =ade_blur_svc_2: "sleep 30" Enter');
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(await terminals.busy(terminals.tabs.last), isTrue);

        await terminals.close(terminals.tabs.last);
        expect(terminals.tabs.map((t) => t.n), [1]);
        expect(terminals.selected, 1);
        // Numbers go on after the highest, not into the gap.
        expect((await terminals.add())!.n, 2);
        // The other sessions were not touched.
        final left = await run('tmux list-sessions -F "#{session_name}"');
        expect(left, contains('work'));
        expect(left, contains('ade_blur_media_1'));
        terminals.dispose();
      },
      skip: tmux ? false : 'no tmux here',
    );

    test(
      'open as tab takes a terminal off its panel, the same shell in it, and '
      'every device reads it',
      () async {
        AgentTerminals of({bool panel = false}) {
          final terminals = AgentTerminals(
            run,
            'blur',
            'svc',
            '${dir.path}/home/proj',
            panel: panel,
          );
          addTearDown(terminals.dispose);
          return terminals;
        }

        Future<String> pid() async => (await run(
          'tmux list-panes -s -t =ade_blur_svc_1: -F "#{pane_pid}"',
        )).trim();

        final panel = of(panel: true);
        await panel.add();
        final shell = await pid();
        expect(shell, matches(r'^\d+$'));

        expect(await panel.move(panel.tabs.single, 'svc'), isTrue);
        expect(panel.tabs, isEmpty);
        final elsewhere = of();
        await elsewhere.refresh();
        expect(sidebarTerminals(elsewhere.tabs, hasPanel: true), hasLength(1));
        expect(await pid(), shell);
        // Its number is still taken.
        expect((await panel.add())!.session, 'ade_blur_svc_2');
      },
      skip: tmux ? false : 'no tmux here',
    );

    test(
      'a terminal of no project is listed again after a restart, never among a '
      "project's, and moving it keeps its shell running",
      () async {
        final home = '${dir.path}/home';
        AgentTerminals of(String project) =>
            AgentTerminals(run, 'blur', project, '$home/proj');
        Future<List<String>> listed(AgentTerminals terminals) async {
          await terminals.refresh();
          return [for (final t in terminals.tabs) t.session];
        }

        Future<String> pid(String session) async =>
            (await run('tmux list-panes -s -t =$session: -F "#{pane_pid}"'))
                .trim();

        final loose = of('');
        final svc = of('svc');
        expect((await loose.add())!.session, 'ade_blur__1');
        expect((await svc.add())!.session, 'ade_blur_svc_1');
        final shell = await pid('ade_blur__1');
        expect(shell, matches(r'^\d+$'));

        // A window started again, or another device, reads the same from tmux.
        expect(await listed(of('')), ['ade_blur__1']);
        expect(await listed(of('svc')), ['ade_blur_svc_1']);

        // Into the project: listed there alone, the same shell in it.
        expect(await loose.move(loose.tabs.single, 'svc'), isTrue);
        expect(await listed(of('')), isEmpty);
        expect(await listed(of('svc')), ['ade_blur__1', 'ade_blur_svc_1']);
        expect(await pid('ade_blur__1'), shell);
        // Its name's number is still taken.
        final again = of('');
        expect(await listed(again), isEmpty);
        expect((await again.add())!.session, 'ade_blur__2');

        // And out again, from the project's list.
        final from = of('svc');
        await from.refresh();
        expect(await from.move(from.tabs.first, ''), isTrue);
        expect(await listed(of('')), ['ade_blur__1', 'ade_blur__2']);
        expect(await listed(of('svc')), ['ade_blur_svc_1']);
        expect(await pid('ade_blur__1'), shell);

        // A project's own can be moved to none, keeping its name.
        final own = of('svc');
        await own.refresh();
        expect(await own.move(own.tabs.single, ''), isTrue);
        expect(await listed(of('svc')), isEmpty);
        expect(await listed(of('')), contains('ade_blur_svc_1'));
      },
      skip: tmux ? false : 'no tmux here',
    );
  });
}
