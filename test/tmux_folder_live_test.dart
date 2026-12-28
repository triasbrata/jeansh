@TestOn('!windows')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';
import 'package:sshbox/src/session/terminal_session.dart' show CommandChannel;
import 'package:sshbox/src/session/tmux.dart';
import 'package:sshbox/src/session/clipboard_terminal.dart';

/// Every folder the app starts a tmux shell in, against a real tmux: a `#` in
/// its name is a `#`, not a format of tmux's (#1046).
void main() {
  final real = Process.runSync('sh', [
    '-c',
    'command -v tmux',
  ]).stdout.toString().trim();

  const folders = [
    'c#-app',
    '#{pid}',
    '#S #[bold] ##',
    '#(touch pwned)',
    'with space',
    'it\'s "quoted"',
  ];

  late Directory dir;
  late Map<String, String> env;

  setUp(() {
    // Resolved, as tmux reports a pane's folder: a Mac's temp folder is a link.
    dir = Directory(
      Directory.systemTemp.createTempSync('jf').resolveSymbolicLinksSync(),
    );
    Directory('${dir.path}/home').createSync();
    // A private server: `-L` and a TMUX_TMPDIR of its own, and never the
    // parent's environment, whose `$TMUX` would name the runner's server.
    File('${dir.path}/tmux').writeAsStringSync(
      "#!/bin/sh\nexec '$real' -f /dev/null -L jeansh-1046 \"\$@\"\n",
    );
    Process.runSync('chmod', ['+x', '${dir.path}/tmux']);
    env = {
      'HOME': '${dir.path}/home',
      'PATH': '${dir.path}:/usr/bin:/bin',
      'SHELL': '/bin/sh',
      'SSHBOX_TMUX': '${dir.path}/tmux',
      'TMUX_TMPDIR': dir.path,
    };
  });

  Future<String> sh(String command) async {
    final r = await Process.run(
      '/bin/sh',
      ['-c', command],
      environment: env,
      includeParentEnvironment: false,
      workingDirectory: '${dir.path}/home',
    );
    return '${r.stdout}${r.stderr}'.trim();
  }

  tearDown(() async {
    if (real.isNotEmpty) await sh("'${dir.path}/tmux' kill-server");
    dir.deleteSync(recursive: true);
  });

  /// Where each pane of [session] is, once there are [panes] of them and every
  /// shell has arrived in [folder]; what was there last when they never do.
  Future<List<String>> paneFolders(
    String session,
    String folder, {
    int panes = 1,
  }) async {
    var found = <String>[];
    for (var i = 0; i < 100; i++) {
      found = (await sh(
        "'${dir.path}/tmux' -u list-panes -s -t '=$session:' "
        "-F '#{pane_current_path}'",
      )).split('\n');
      if (found.length == panes && found.every((f) => f == folder)) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return found;
  }

  group('against a real tmux', skip: real.isEmpty ? 'no tmux here' : null, () {
    test('an agent terminal is made, and attached to, in its folder', () async {
      for (final (i, name) in folders.indexed) {
        final folder = '${dir.path}/$name';
        Directory(folder).createSync();

        expect(
          await sh(terminalCreateCommand('made$i', folder)),
          'ok',
          reason: name,
        );
        expect(await paneFolders('made$i', folder), [folder], reason: name);

        // The pty's attach, which makes the session when there is none. With
        // no terminal here tmux refuses to attach, so it is run detached.
        final attach = terminalAttachCommand(
          'att$i',
          folder,
        ).replaceFirst('new-session -A ', 'new-session -d ');
        await sh(attach);
        expect(await paneFolders('att$i', folder), [folder], reason: name);
      }
    });

    test("the dock's session starts in its folder, and so does a pane split "
        'off it', () async {
      for (final (i, name) in folders.indexed) {
        final folder = '${dir.path}/$name';
        Directory(folder).createSync();
        final process = await Process.start(
          '/bin/sh',
          ['-c', 'exec ${TmuxSession.agentCommand('dock$i', folder)}'],
          environment: env,
          includeParentEnvironment: false,
          workingDirectory: '${dir.path}/home',
        );
        unawaited(process.stdin.done.catchError((Object _) {}));
        final CommandChannel channel = (
          output: process.stdout.map(Uint8List.fromList),
          write: process.stdin.add,
          close: process.kill,
        );
        final tmux = TmuxSession(
          name: 'dock$i',
          channel: channel,
          newTerminal: ClipboardTerminal.new,
          transform: (data) => data,
          onChanged: () {},
          onEnded: () {},
          size: (80, 24),
          record: false,
        );
        addTearDown(tmux.dispose);
        expect(await tmux.attached, isTrue, reason: '$name: ${tmux.problem}');
        expect(await paneFolders('dock$i', folder), [folder], reason: name);

        // Somewhere the session did not start, so that only the split's own
        // folder can put the new pane there.
        final deeper = '$folder/deeper #{pid}';
        Directory(deeper).createSync();
        await sh("'${dir.path}/tmux' send-keys -t '=dock$i:' 'cd d*' Enter");
        expect(await paneFolders('dock$i', deeper), [deeper], reason: name);

        expect(await tmux.waitForPane(), isTrue, reason: name);
        await tmux.split(sideBySide: true);
        expect(await paneFolders('dock$i', deeper, panes: 2), [
          deeper,
          deeper,
        ], reason: name);
      }
    });
  });
}
