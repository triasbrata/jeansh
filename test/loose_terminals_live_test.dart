@TestOn('!windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';

import 'support/test_tmux.dart';

/// The terminals of no project against a real tmux (#1110): those of a project
/// that is gone are among them, and one is renamed for every device.
void main() {
  late Directory dir;
  late Map<String, String> env;
  late TestTmux server;
  late String wrapper;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('jl');
    server = TestTmux(dir, path: '/usr/bin:/bin');
    env = server.env;
    wrapper = env['SSHBOX_TMUX'] ?? '';
  });

  Future<String> sh(String command) async {
    final r = await Process.run(
      '/bin/sh',
      ['-c', command],
      environment: env,
      includeParentEnvironment: false,
      workingDirectory: dir.path,
    );
    return '${r.stdout}'.trim();
  }

  tearDown(() async {
    await server.killServer();
    // A shell told to end still writes its history into the folder.
    for (var i = 0; ; i++) {
      try {
        return dir.deleteSync(recursive: true);
      } on FileSystemException {
        if (i == 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  Future<List<String>> sessions() async =>
      (await sh("'$wrapper' list-sessions -F '#{session_name}'")).split('\n')
        ..sort();

  group('against a real tmux', skip: realTmux == null ? 'no tmux here' : null, () {
    test('a command typed into a terminal runs as written, and the shell '
        'stays', () async {
      const name = 'ade_shop__1';
      expect(await sh(terminalCreateCommand(name, dir.path)), 'ok');
      // Quotes, `;`, and at the end a `;` that tmux's own parser would take.
      for (final (command, file, said) in const [
        (r'''echo "a; b" '$x' > one;''', 'one', 'a; b \$x\n'),
        (r'''echo > two two \;''', 'two', 'two ;\n'),
      ]) {
        expect(await sh(terminalTypeCommand(name, command)), 'ok');
        final out = File('${dir.path}/$file');
        for (var i = 0; i < 100; i++) {
          if (out.existsSync() && out.lengthSync() > 0) break;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(out.readAsStringSync(), said, reason: command);
      }
      expect(await sessions(), [name]);
    });

    Future<void> written(String file) async {
      final out = File('${dir.path}/$file');
      for (var i = 0; i < 100; i++) {
        if (out.existsSync() && out.lengthSync() > 0) return;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }

    test('a command longer than a line of the tty is typed once a slow start '
        'file is over', () async {
      File('${dir.path}/.profile').writeAsStringSync('sleep 2\n');
      expect(await sh(terminalCreateCommand('ade_shop__1', dir.path)), 'ok');
      // Past macOS's 1024, under what a shell with no line editor takes.
      final word = 'a' * (Platform.isMacOS ? 1500 : 3000);
      expect(
        await sh(terminalTypeCommand('ade_shop__1', 'echo $word > long')),
        'ok',
      );
      await written('long');
      expect(File('${dir.path}/long').readAsStringSync(), '$word\n');
    });

    test('a start file that reads a key is not given one, and the command is '
        'typed once it has its own', () async {
      env['SHELL'] = '/bin/bash';
      File('${dir.path}/.bash_profile').writeAsStringSync(
        'read -s -n 1 -p "press a key " k; printf %s "\$k" > key\n',
      );
      expect(await sh(terminalCreateCommand('ade_shop__1', dir.path)), 'ok');
      const command = 'echo ran > ran';
      expect(
        await sh(
          terminalTypeCommand(
            'ade_shop__1',
            command,
            within: const Duration(seconds: 2),
          ),
        ),
        'busy',
      );
      expect(File('${dir.path}/key').existsSync(), isFalse);

      // Answered by hand while it waits.
      final typed = sh(terminalTypeCommand('ade_shop__1', command));
      await Future<void>.delayed(const Duration(seconds: 1));
      await sh("'$wrapper' send-keys -t =ade_shop__1: y");
      expect(await typed, 'ok');
      await written('ran');
      expect(File('${dir.path}/ran').readAsStringSync(), 'ran\n');
      expect(File('${dir.path}/key').readAsStringSync(), 'y');
    });

    // A shell with no line editor leaves the tty as a `read` does: only which
    // process is in front tells a start file's script from the prompt, even
    // one of the default shell's own name.
    for (final (shell, start) in const [
      ('/bin/zsh', '.zshrc'),
      ('/bin/dash', '.profile'),
    ]) {
      test(
        'a script that $start of $shell runs is not given the command as its '
        'answer',
        skip: File(shell).existsSync() && File('/bin/dash').existsSync()
            ? null
            : 'no $shell or dash here',
        () async {
          env['SHELL'] = shell;
          File('${dir.path}/ask.sh')
              .writeAsStringSync('printf "name? "; read k; echo "\$k" > key\n');
          File('${dir.path}/$start')
              .writeAsStringSync('/bin/dash "\$HOME/ask.sh"\n');
          expect(
            await sh(terminalCreateCommand('ade_shop__1', dir.path)),
            'ok',
          );
          const command = 'echo ran > ran';
          expect(
            await sh(
              terminalTypeCommand(
                'ade_shop__1',
                command,
                within: const Duration(seconds: 2),
              ),
            ),
            'busy',
          );
          expect(File('${dir.path}/key').existsSync(), isFalse);

          await sh("'$wrapper' send-keys -t =ade_shop__1: y Enter");
          expect(await sh(terminalTypeCommand('ade_shop__1', command)), 'ok');
          await written('ran');
          expect(File('${dir.path}/ran').readAsStringSync(), 'ran\n');
          expect(File('${dir.path}/key').readAsStringSync(), 'y\n');
        },
      );
    }

    test('keys typed during a slow start (marked by @jeansh-typed) stop '
        'auto-typing so commands are never joined', () async {
      File('${dir.path}/.profile').writeAsStringSync('sleep 2\n');
      expect(await sh(terminalCreateCommand('ade_shop__1', dir.path)), 'ok');

      const command = 'echo app > app';
      final typed = sh(terminalTypeCommand('ade_shop__1', command));
      // User types during slow start: app marks @jeansh-typed before keys.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await sh("'$wrapper' set-option -t =ade_shop__1: @jeansh-typed 1");
      await sh(
        "'$wrapper' send-keys -t =ade_shop__1: 'echo user > user' Enter",
      );

      expect(await typed, 'busy');
      await written('user');
      expect(File('${dir.path}/user').readAsStringSync(), 'user\n');
      expect(File('${dir.path}/app').existsSync(), isFalse);
    });

    test(
      'if @jeansh-typed is set after the shell is ready, the command is still '
      'not pasted and no buffer is left behind',
      () async {
        expect(await sh(terminalCreateCommand('ade_shop__1', dir.path)), 'ok');
        await sh("'$wrapper' set-option -t =ade_shop__1: @jeansh-typed 1");
        expect(
          await sh(terminalTypeCommand('ade_shop__1', 'echo bad > bad')),
          'busy',
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(File('${dir.path}/bad').existsSync(), isFalse);
        final buffers = await sh("'$wrapper' list-buffers 2>/dev/null || true");
        expect(buffers, isNot(contains('jeansh-ade_shop__1')));
      },
    );

    test(
      'a terminal scrolled back takes no command until it is back',
      () async {
        expect(await sh(terminalCreateCommand('ade_shop__1', dir.path)), 'ok');
        expect(
          await sh(terminalTypeCommand('ade_shop__1', 'echo up > up')),
          'ok',
        );
        await written('up');
        await sh("'$wrapper' copy-mode -t =ade_shop__1:");
        const command = 'echo ran > ran';
        expect(
          await sh(
            terminalTypeCommand(
              'ade_shop__1',
              command,
              within: const Duration(seconds: 2),
            ),
          ),
          'busy',
        );
        await sh("'$wrapper' send-keys -X -t =ade_shop__1: cancel");
        expect(await sh(terminalTypeCommand('ade_shop__1', command)), 'ok');
        await written('ran');
        expect(File('${dir.path}/ran').readAsStringSync(), 'ran\n');
      },
    );

    test('a removed project\'s terminals are of no project, and can be ended; '
        'an archived one\'s stay its own', () async {
      for (final name in [
        'ade_shop__1',
        'ade_shop_api_1',
        'ade_shop_api_2',
        'ade_shop_gone_1',
        'ade_shop_old_1',
      ]) {
        expect(await sh(terminalCreateCommand(name, dir.path)), 'ok');
      }
      // Moved to a project that is gone since.
      expect(await sh(terminalMoveCommand('ade_shop_api_2', 'left')), 'ok');

      // `old` is archived: still one of the workspace's.
      final loose = AgentTerminals(sh, 'shop', '', '~')
        ..known = () => {'api', 'old'};
      addTearDown(loose.dispose);
      await loose.refresh();
      expect([
        for (final t in loose.tabs) t.session,
      ], unorderedEquals(['ade_shop__1', 'ade_shop_api_2', 'ade_shop_gone_1']));
      // Three of them are numbered 1 or 2 by their names, told apart all the
      // same.
      expect({for (final t in loose.tabs) t.n}, hasLength(3));

      await loose.close(
        loose.tabs.singleWhere((t) => t.session == 'ade_shop_gone_1'),
      );
      expect(await sessions(), [
        'ade_shop__1',
        'ade_shop_api_1',
        'ade_shop_api_2',
        'ade_shop_old_1',
      ]);
      expect(loose.tabs, hasLength(2));
    });

    test('a terminal of no project is renamed for every device', () async {
      expect(await sh(terminalCreateCommand('ade_shop__1', dir.path)), 'ok');
      final here = AgentTerminals(sh, 'shop', '', '~');
      final there = AgentTerminals(sh, 'shop', '', '~');
      addTearDown(here.dispose);
      addTearDown(there.dispose);
      await here.refresh();

      const title = r"it's $HOME #S";
      expect(await here.rename(here.tabs.single, title), isTrue);
      await there.refresh();
      expect(there.tabs.single.label, title);
      expect(here.tabs.single.label, title);

      expect(await here.rename(here.tabs.single, ''), isTrue);
      await there.refresh();
      expect(there.tabs.single.label, 'Terminal 1');

      // Ended meanwhile: the host says no.
      final gone = here.tabs.single;
      await there.close(there.tabs.single);
      expect(await here.rename(gone, 'late'), isFalse);
    });
  });
}
