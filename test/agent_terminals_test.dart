import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';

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

  group('against a real tmux on a private server', () {
    final tmux = Process.runSync('which', ['tmux']).exitCode == 0;
    late Directory dir;
    late Map<String, String> env;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('agent-tmux');
      Directory('${dir.path}/home/proj').createSync(recursive: true);
      Directory('${dir.path}/sock').createSync();
      // Its own server: TMUX_TMPDIR names the folder the socket is in.
      env = {
        'TMUX_TMPDIR': '${dir.path}/sock',
        'HOME': '${dir.path}/home',
        'PATH': Platform.environment['PATH']!,
        'SHELL': '/bin/sh',
      };
    });
    tearDown(() {
      if (tmux) {
        Process.runSync('tmux', ['kill-server'], environment: env);
      }
      dir.deleteSync(recursive: true);
    });

    Future<String> run(String command) async {
      final r = await Process.run('sh', ['-c', command], environment: env);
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
  });
}
