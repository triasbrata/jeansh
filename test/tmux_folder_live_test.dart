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

import 'support/test_tmux.dart';

/// Every folder the app starts a tmux shell in, against a real tmux: a `#` in
/// its name is a `#`, not a format of tmux's (#1046).
void main() {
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
  late TestTmux server;
  late String wrapper;

  setUp(() {
    // Resolved, as tmux reports a pane's folder: a Mac's temp folder is a link.
    dir = Directory(
      Directory.systemTemp.createTempSync('jf').resolveSymbolicLinksSync(),
    );
    Directory('${dir.path}/home').createSync();
    server = TestTmux(
      dir,
      path: '/usr/bin:/bin',
      env: {'HOME': '${dir.path}/home'},
    );
    env = server.env;
    wrapper = env['SSHBOX_TMUX'] ?? '';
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
    await server.killServer();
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
        "'$wrapper' -u list-panes -s -t '=$session:' "
        "-F '#{pane_current_path}'",
      )).split('\n');
      if (found.length == panes && found.every((f) => f == folder)) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return found;
  }

  /// The files a folder's name made, were tmux to run the `#(…)` in it.
  List<FileSystemEntity> ran() => dir
      .listSync(recursive: true)
      .where((e) => e.path.endsWith('/pwned'))
      .toList();

  /// The dock's control-mode client on [session], started in [folder].
  Future<TmuxSession> dock(String session, String folder) async {
    final process = await Process.start(
      '/bin/sh',
      ['-c', 'exec ${TmuxSession.agentCommand(session, folder)}'],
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
      name: session,
      channel: channel,
      newTerminal: ClipboardTerminal.new,
      transform: (data) => data,
      onChanged: () {},
      onEnded: () {},
      size: (80, 24),
      record: false,
    );
    addTearDown(tmux.dispose);
    expect(await tmux.attached, isTrue, reason: '$folder: ${tmux.problem}');
    return tmux;
  }

  group('against a real tmux', skip: realTmux == null ? 'no tmux here' : null, () {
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
      expect(ran(), isEmpty);
    });

    test("the dock's session starts in its folder, and so does a pane split "
        'off it', () async {
      for (final (i, name) in folders.indexed) {
        final folder = '${dir.path}/$name';
        Directory(folder).createSync();
        final tmux = await dock('dock$i', folder);
        expect(await paneFolders('dock$i', folder), [folder], reason: name);

        // Somewhere the session did not start, so that only the split's own
        // folder can put the new pane there.
        final deeper = '$folder/deeper #{pid}';
        Directory(deeper).createSync();
        await sh("'$wrapper' send-keys -t '=dock$i:' 'cd d*' Enter");
        expect(await paneFolders('dock$i', deeper), [deeper], reason: name);

        expect(await tmux.waitForPane(), isTrue, reason: name);
        await tmux.split(sideBySide: true);
        expect(await paneFolders('dock$i', deeper, panes: 2), [
          deeper,
          deeper,
        ], reason: name);
      }
      expect(ran(), isEmpty);
    });

    // One round of polls asks for every tab of a host in this (#1315).
    test(
      'one command says what every pane of the server runs and where',
      () async {
        final folder = '${dir.path}/with space';
        Directory(folder).createSync();
        final one = await dock('one', folder);
        final two = await dock('two', dir.path);
        expect(await paneFolders('one', folder), [folder]);
        expect(await paneFolders('two', dir.path), [dir.path]);
        expect(await one.waitForPane(), isTrue);
        expect(await two.waitForPane(), isTrue);

        final all = await one.everyForeground();
        expect(all, hasLength(2));
        expect(all[('one', one.focused!.id)], await one.foreground());
        expect(all[('two', two.focused!.id)], await two.foreground());
        expect(all[('one', one.focused!.id)]?.cwd, folder);
        expect(all[('one', one.focused!.id)]?.shellInForeground, isTrue);
      },
    );

    // A newline in a folder's name starts what reads as another line (#1315).
    test(
      'a folder holding a newline is its own pane\'s, and no other\'s',
      () async {
        final one = await dock('one', dir.path);
        expect(await one.waitForPane(), isTrue);
        final mine = one.focused!.id;
        // What would be a line of its own for pane [mine] of session one.
        final folder = '${dir.path}/x\none\t%$mine\tsh\tevil\tspoof';
        Directory(folder).createSync();
        final two = await dock('two', folder);
        expect(await two.waitForPane(), isTrue);
        expect(await paneFolders('two', folder), isNotEmpty);

        final all = await one.everyForeground();
        expect(all, hasLength(2));
        expect(all[('one', mine)]?.cwd, dir.path);
        expect(all[('two', two.focused!.id)]?.cwd, folder);
      },
    );

    // The dock's client stays attached, which is when tmux ran the command in
    // a `-c` folder's name.
    test('a folder named like a command of tmux\'s runs nothing', () async {
      final folder = '${dir.path}/#(touch pwned)';
      Directory(folder).createSync();
      await dock('cmd', folder);
      // Waits for the shell to be there, which gives the command time too.
      final found = await paneFolders('cmd', folder);
      expect(ran(), isEmpty, reason: 'tmux ran the folder name');
      expect(found, [folder]);
    });
  });
}
