@TestOn('!windows')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';
import 'package:sshbox/src/agent/terminal_names.dart';
import 'package:sshbox/src/session/terminal_session.dart';

import 'support/test_tmux.dart';

/// Terminals named for what runs in them, against a real tmux (#1226): the
/// push needs tmux 3.2.
void main() {
  late Directory dir;
  late TestTmux server;
  final started = <Process>[];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('jn');
    server = TestTmux(dir);
  });

  Future<String> sh(String command) async {
    final r = await Process.run(
      '/bin/sh',
      ['-c', command],
      environment: server.env,
      includeParentEnvironment: false,
      workingDirectory: dir.path,
    );
    return '${r.stdout}'.trim();
  }

  Future<CommandChannel> open(String command) async {
    final process = await Process.start(
      '/bin/sh',
      ['-c', 'exec $command'],
      environment: server.env,
      includeParentEnvironment: false,
    );
    started.add(process);
    return (
      output: process.stdout.map(Uint8List.fromList),
      write: (Uint8List data) => process.stdin.add(data),
      close: () => unawaited(process.stdin.close()),
    );
  }

  tearDown(() async {
    for (final process in started) {
      process.kill();
    }
    started.clear();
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

  test(
    'the program in front is pushed as it starts and ends, and the session '
    'keeps its size',
    () async {
      final said = '${(await server.run(['-V'])).stdout}';
      final version = double.parse(RegExp(r'\d+\.\d+').stringMatch(said)!);
      if (version < 3.2) return markTestSkipped('needs tmux 3.2, not $said');
      const first = 'ade_w_p_1';
      const second = 'ade_w_p_2';
      expect(await sh(terminalCreateCommand(first, dir.path)), 'ok');
      expect(await sh(terminalCreateCommand(second, dir.path)), 'ok');
      final tmux = "'${server.env['SSHBOX_TMUX']}'";
      Future<String> size() => sh(
        "$tmux display-message -p -t =$first: '#{window_width}x#{window_height}'",
      );
      final before = await size();
      final shell = await sh(
        "$tmux display-message -p -t =$first: '#{pane_current_command}'",
      );

      final names = TerminalNames();
      final list = Object();
      addTearDown(() => names.leave(list));
      Future<void> until(String? one, String? two) async {
        for (var i = 0; i < 100; i++) {
          if (names.nameOf(first) == one && names.nameOf(second) == two) return;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect([names.nameOf(first), names.nameOf(second)], [one, two]);
      }

      names.listed(list, await sh(terminalListCommand()), open);
      await until(shell, '$shell 2');
      expect(await size(), before);

      await sh('$tmux send-keys -t =$second: "sleep 30" Enter');
      await until(shell, 'sleep');
      await sh('$tmux send-keys -t =$second: C-c');
      await until(shell, '$shell 2');

      // The one watched ends: another is, and the names go on.
      await sh(terminalKillCommand(first));
      names.listed(list, await sh(terminalListCommand()), open);
      await sh('$tmux send-keys -t =$second: "sleep 30" Enter');
      await until(null, 'sleep');
      expect(await sh("$tmux list-clients -F '#{session_name}'"), second);
    },
    skip: realTmux == null ? 'no tmux here' : null,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
