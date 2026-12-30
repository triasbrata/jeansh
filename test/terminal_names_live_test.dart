@TestOn('!windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';
import 'package:sshbox/src/agent/terminal_names.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/session/tmux.dart';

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

  Future<CommandChannel> open(
    String command, [
    Map<String, String> more = const {},
  ]) async {
    final process = await Process.start(
      '/bin/sh',
      ['-c', 'exec $command'],
      environment: {...server.env, ...more},
      includeParentEnvironment: false,
    );
    started.add(process);
    return (
      output: process.stdout.map(Uint8List.fromList),
      write: (Uint8List data) => process.stdin.add(data),
      close: () => unawaited(process.stdin.close()),
    );
  }

  /// A terminal open somewhere, as a tab or an agent's has it: its control
  /// client, which can ask the window for another size.
  Future<CommandChannel> view(String session, String size) async {
    final channel = await open(TmuxSession.agentCommand(session, dir.path));
    channel.output.listen((_) {});
    await Future<void>.delayed(const Duration(milliseconds: 500));
    channel.write(utf8.encode('refresh-client -C $size\n'));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    return channel;
  }

  Future<String> size(String session) async => (await server.out([
    'display-message',
    '-p',
    '-t',
    '=$session:',
    '#{window_width}x#{window_height}',
  ]));

  /// [view]'s client asks for [wanted], and the window of [session] has it.
  Future<void> resizes(
    CommandChannel view,
    String session,
    String wanted,
  ) async {
    view.write(utf8.encode('refresh-client -C $wanted\n'));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(await size(session), wanted);
  }

  /// The sessions that have a client, one for each.
  Future<List<String>> clients() async =>
      (await server.out(['list-clients', '-F', '#{session_name}']))
          .split('\n')
          .where((s) => s.isNotEmpty)
          .toList()
        ..sort();

  Future<void> eventually(Future<bool> Function() done, String what) async {
    for (var i = 0; i < 100; i++) {
      if (await done()) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    fail(what);
  }

  Future<bool> tooOld() async {
    final said = '${(await server.run(['-V'])).stdout}';
    final version = double.parse(RegExp(r'\d+\.\d+').stringMatch(said)!);
    if (version >= 3.2) return false;
    markTestSkipped('needs tmux 3.2, not $said');
    return true;
  }

  const one = 'ade_w_p_1';
  const two = 'ade_w_p_2';

  /// Names [sessions], each with a terminal made for it.
  Future<(TerminalNames, Future<void> Function())> listen(
    List<String> sessions,
  ) async {
    for (final session in sessions) {
      expect(await sh(terminalCreateCommand(session, dir.path)), 'ok');
    }
    final names = TerminalNames();
    final list = Object();
    addTearDown(() => names.leave(list));
    Future<void> read() async =>
        names.listed(list, await sh(terminalListCommand()), open);
    return (names, read);
  }

  test(
    'a terminal open twice gets no listening client, so it can still be sized; '
    'one open once does',
    () async {
      if (await tooOld()) return;
      final (names, read) = await listen([one, two]);
      await view(one, '120x40');
      final second = await view(one, '80x24');
      final other = await view(two, '100x30');
      await view(two, '90x20');

      await read();
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(await clients(), [one, one, two, two]);
      expect(names.knownNameOf(one), isNull);
      await resizes(second, one, '90x30');

      // One of them goes: the next list finds room beside the other.
      other.close();
      await eventually(() async => (await clients()).length == 3, 'left');
      await read();
      await eventually(
        () async => names.knownNameOf(one) != null,
        'the names to be heard',
      );
      expect(await clients(), [one, one, two, two]);
      await resizes(second, one, '91x31');
    },
    skip: realTmux == null ? 'no tmux here' : null,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'the listening client goes to a terminal nothing has open',
    () async {
      if (await tooOld()) return;
      final (names, read) = await listen([one, two]);
      await view(one, '120x40');
      await read();
      await eventually(() async => names.knownNameOf(one) != null, 'heard');
      expect(await clients(), [one, two]);
    },
    skip: realTmux == null ? 'no tmux here' : null,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'beside the listening client a second view joins, resizes, leaves and '
    'joins again as it would without it',
    () async {
      if (await tooOld()) return;
      final (names, read) = await listen([one]);
      final first = await view(one, '120x40');
      await read();
      await eventually(() async => names.knownNameOf(one) != null, 'heard');
      expect(await clients(), [one, one]);
      await resizes(first, one, '130x45');

      var second = await view(one, '80x24');
      expect(await size(one), '80x24');
      await resizes(second, one, '90x30');
      second.close();
      await eventually(() async => (await clients()).length == 2, 'left');
      await resizes(first, one, '132x47');

      second = await view(one, '82x26');
      expect(await size(one), '82x26');
      await resizes(second, one, '92x32');
    },
    skip: realTmux == null ? 'no tmux here' : null,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'two devices, each with a view and a listening client: both hear, and '
    'the terminal is still sized',
    () async {
      if (await tooOld()) return;
      final (mac, readMac) = await listen([one]);
      final (phone, readPhone) = await listen([]);
      final macView = await view(one, '120x40');
      await readMac();
      await eventually(() async => mac.knownNameOf(one) != null, 'the Mac');
      // The Mac's view and listener do not turn the phone's listener away.
      await readPhone();
      await eventually(() async => phone.knownNameOf(one) != null, 'the phone');
      expect(await clients(), [one, one, one]);
      await resizes(macView, one, '130x45');

      var phoneView = await view(one, '80x24');
      expect(await size(one), '80x24');
      await resizes(phoneView, one, '90x30');
      phoneView.close();
      await eventually(() async => (await clients()).length == 3, 'left');
      await resizes(macView, one, '132x47');

      phoneView = await view(one, '82x26');
      expect(await size(one), '82x26');
      await resizes(phoneView, one, '92x32');
      expect(mac.knownNameOf(one), phone.knownNameOf(one));
    },
    skip: realTmux == null ? 'no tmux here' : null,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'a listening client that leaves as a view joins, between the count and '
    'the attach: as many clients, and still turned away',
    () async {
      if (await tooOld()) return;
      expect(await sh(terminalCreateCommand(one, dir.path)), 'ok');
      await view(one, '120x40');
      final first = await open(terminalWatchCommand());
      first.output.listen((_) {});
      await eventually(() async => (await clients()).length == 2, 'listening');

      // The command counts, then waits here before it attaches.
      final slow = Directory('${dir.path}/slow')..createSync();
      File('${slow.path}/sort').writeAsStringSync(
        '#!/bin/sh\ntouch "${slow.path}/counted"\nsleep 3\n'
        'exec /usr/bin/sort "\$@"\n',
      );
      await Process.run('chmod', ['700', '${slow.path}/sort']);
      final late = await open(terminalWatchCommand(), {
        'PATH': '${slow.path}:${server.env['PATH']}',
      });
      final said = <int>[];
      late.output.listen(said.addAll);
      await eventually(
        () async => File('${slow.path}/counted').existsSync(),
        'counted',
      );
      first.close();
      await eventually(() async => (await clients()).length == 1, 'left');
      final second = await view(one, '80x24');

      await eventually(
        () async => utf8.decode(said).contains(terminalWatchBusy),
        'turned away',
      );
      expect(await clients(), [one, one]);
      await resizes(second, one, '90x30');
    },
    skip: realTmux == null ? 'no tmux here' : null,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  // Off, tmux moves the client of a session that ends on to another.
  for (final detach in ['on', 'off']) {
    test(
      'the watched terminal closed while another is open twice, '
      'detach-on-destroy $detach: no client stays on that one',
      () async {
        if (await tooOld()) return;
        final (names, read) = await listen([one, two]);
        await server.run(['set-option', '-g', 'detach-on-destroy', detach]);
        final first = await view(two, '120x40');
        final second = await view(two, '80x24');
        await read();
        await eventually(() async => names.knownNameOf(two) != null, 'heard');
        final said = names.knownNameOf(two);
        expect(await clients(), [one, two, two]);

        await sh(terminalKillCommand(one));
        await eventually(
          () async => (await clients()).length == 2,
          'the client to leave',
        );
        await read();
        await Future<void>.delayed(const Duration(seconds: 2));
        expect(await clients(), [two, two]);
        // The names known stay.
        expect(names.knownNameOf(two), said);
        await resizes(second, two, '90x30');
        first.close();
      },
      skip: realTmux == null ? 'no tmux here' : null,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }

  test('a tmux before 3.2 is not asked to listen', () async {
    final old = File('${dir.path}/old-tmux')
      ..writeAsStringSync('#!/bin/sh\necho "tmux 2.6"\n');
    await Process.run('chmod', ['700', old.path]);
    final r = await Process.run(
      '/bin/sh',
      ['-c', terminalWatchCommand()],
      environment: {...server.env, 'SSHBOX_TMUX': old.path},
      includeParentEnvironment: false,
    );
    expect('${r.stdout}'.trim(), 'tmux is older than 3.2');
  }, skip: Platform.isWindows ? 'needs sh' : null);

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
