import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/session/tmux.dart';
import 'package:sshbox/src/telemetry/app_log.dart';
import 'package:xterm2/xterm.dart';

/// A Mac's tmux server as a launchd job of its own (#1042): with a tmux and a
/// launchctl of the test's own everywhere, and on a Mac with the real ones,
/// on a socket and a HOME of the test's own.

Future<String> _script(String path, String body) async {
  await File(path).writeAsString('#!/bin/sh\n$body\n');
  await Process.run('chmod', ['+x', path]);
  return path;
}

/// A shell session of this machine with no shell, as a tmux tab holds one.
Future<TerminalSession> _session(LocalTransport transport) async {
  final session = await transport.connect(
    host: localHost(),
    secrets: InMemorySecretStore(),
    columns: 80,
    rows: 24,
    shell: false,
  );
  addTearDown(session.dispose);
  return session;
}

void main() {
  group('starting the server', () {
    late Directory dir;

    /// The tmux has a server once `up` is there, and notes what else it is
    /// asked in `calls`. The launchctl notes what it is asked and, with
    /// [launchctl] left out, keeps the plist and brings that server up.
    Future<(LocalTransport, LaunchdTmuxServer)> machine({
      String? launchctl,
      Duration wait = const Duration(seconds: 5),
    }) async {
      final d = dir.path;
      final tmux = await _script(
        '$d/tmux',
        'if [ "\$1" = list-sessions ]; then [ -f $d/up ] && echo "a: 1"; '
            'exit; fi\necho "\$*" >> $d/calls',
      );
      final server = LaunchdTmuxServer(
        launchctl: await _script(
          '$d/launchctl',
          'echo "\$*" >> $d/launchd\n'
              '${launchctl ?? 'if [ "\$1" = bootstrap ]; then '
                      'cp "\$3" $d/job.plist; : > $d/up; fi'}',
        ),
        serverWait: wait,
      );
      final transport = LocalTransport(
        windows: false,
        environment: {
          'HOME': d,
          'PATH': '/usr/bin:/bin',
          'SHELL': '/bin/sh',
          'ODD': 'a<b>&amp; "c"',
        },
        tmux: tmux,
        tmuxServer: server,
      );
      return (transport, server);
    }

    Future<List<String>> create(TerminalSession session) =>
        (session as CommandCapable)
            .run(terminalCreateCommand('ade_w_p_1', '~'))
            .toList();

    Future<List<String>> lines(String name) async {
      final file = File('${dir.path}/$name');
      return file.existsSync() ? file.readAsLines() : const [];
    }

    setUp(() async => dir = await Directory.systemTemp.createTemp('jt'));
    tearDown(() => dir.delete(recursive: true));

    test('is left out where one is running already', () async {
      final (transport, _) = await machine();
      await File('${dir.path}/up').create();

      expect(await create(await _session(transport)), ['ok']);

      expect(await lines('launchd'), isEmpty);
      expect((await lines('calls')).single, contains('new-session -d'));
    });

    test('is a launchd job where none runs, taken off launchd again, with the '
        "app's own environment", () async {
      final (transport, _) = await machine();

      expect(await create(await _session(transport)), ['ok']);

      final [bootstrap, bootout] = await lines('launchd');
      final [_, domain, path] = bootstrap.split(' ');
      final label = path.split('/').last.replaceAll('.plist', '');
      expect(domain, matches(r'^gui/\d+$'));
      expect(bootout, 'bootout $domain/$label');
      expect(File(path).parent.existsSync(), isFalse, reason: 'plist gone');

      final plist = await File('${dir.path}/job.plist').readAsString();
      expect(plist, contains('<string>${TmuxSession.serverSession}</string>'));
      expect(plist, contains('<string>a&lt;b&gt;&amp;amp; "c"</string>'));
      expect(plist, contains('<key>PATH</key><string>/usr/bin:/bin</string>'));
      expect(plist, contains('<key>ProcessType</key><string>Interactive'));
      expect(plist, isNot(contains('KeepAlive')));
      // The command itself ran after, as it always has.
      expect((await lines('calls')).single, contains('new-session -d'));
    });

    test('once for tabs that connect together', () async {
      final (transport, _) = await machine(
        launchctl:
            'if [ "\$1" = bootstrap ]; then sleep 0.3; '
            ': > ${dir.path}/up; fi',
      );
      final session = await _session(transport);

      await Future.wait([create(session), create(session)]);

      expect(
        (await lines('launchd')).where((l) => l.startsWith('bootstrap')),
        hasLength(1),
      );
    });

    test('falls back to the command starting it where launchd refuses, and '
        'logs that', () async {
      final (transport, _) = await machine(
        launchctl: 'echo "Bootstrap failed: 5" >&2; exit 5',
      );

      expect(await create(await _session(transport)), ['ok']);

      expect((await lines('calls')).single, contains('new-session -d'));
      expect(appLog.current, contains('launchctl bootstrap exited 5'));
    });

    test('takes the job off launchd again where no server comes up', () async {
      final (transport, _) = await machine(
        launchctl: 'true',
        wait: const Duration(milliseconds: 300),
      );

      expect(await create(await _session(transport)), ['ok']);

      expect((await lines('launchd')).last, startsWith('bootout gui/'));
      expect(appLog.current, contains('no server came up'));
    });

    test('is not thought of for a command that makes no session', () async {
      final (transport, _) = await machine();
      final session = await _session(transport);

      await (session as CommandCapable).run(TmuxSession.list).toList();

      expect(await lines('launchd'), isEmpty);
    });
  }, skip: Platform.isWindows ? 'needs a Unix sh' : false);

  test('every command that can start a server is known as one', () {
    for (final command in [
      TmuxSession.command('sshbox-a'),
      TmuxSession.agentCommand('ade_a', '~'),
      terminalCreateCommand('ade_a', '~'),
      terminalAttachCommand('ade_a', '~'),
    ]) {
      expect(TmuxSession.startsServer(command), isTrue, reason: command);
    }
    for (final command in [
      TmuxSession.list,
      TmuxSession.exists('new-session'),
      TmuxSession.attachExisting('sshbox-a'),
      terminalListCommand(),
    ]) {
      expect(TmuxSession.startsServer(command), isFalse, reason: command);
    }
  });

  test("the server's own first session is never listed", () {
    final listed = TmuxSession.parseList([
      '0 1 5 5 ${TmuxSession.serverSession}',
      '0 1 5 5 sshbox-a',
    ]);
    expect([for (final s in listed) s.name], ['sshbox-a']);
  });

  test("the app's Local shell has this Mac's own starter, and none elsewhere "
      'or where the machine is stood in for', () {
    expect(
      LocalTransport().tmuxServer,
      Platform.isMacOS ? same(LaunchdTmuxServer.shared) : isNull,
    );
    expect(LocalTransport(environment: const {}).tmuxServer, isNull);
  });

  String? realTmux() {
    for (final path in [
      '/opt/homebrew/bin/tmux',
      '/usr/local/bin/tmux',
      '/opt/local/bin/tmux',
    ]) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  test(
    'on a Mac, the server a tab starts is in a coalition of its own, not its '
    "starter's, has the app's environment, and leaves no job behind",
    () async {
      // Under /tmp: a socket's path holds 104 bytes at most.
      final dir = await Directory('/tmp').createTemp('jt');
      addTearDown(() => dir.delete(recursive: true));
      // `-L` as well as a TMUX_TMPDIR of its own, so that nothing here can
      // reach a server of the person running it.
      final tmux = await _script(
        '${dir.path}/tmux',
        'exec ${realTmux()} -L jeansh-1042 "\$@"',
      );
      final env = {
        'HOME': dir.path,
        'PATH': '/usr/bin:/bin',
        'SHELL': '/bin/sh',
        'TMUX_TMPDIR': dir.path,
        'ODD': 'a<b>&amp; "c" é',
      };
      Future<String> ask(List<String> args) async => (await Process.run(
        tmux,
        args,
        environment: env,
        includeParentEnvironment: false,
      )).stdout.toString().trim();
      addTearDown(() => ask(['kill-server']));

      final transport = LocalTransport(
        windows: false,
        environment: env,
        tmux: tmux,
        tmuxServer: LaunchdTmuxServer(),
      );
      final session = await _session(transport);
      const name = 'sshbox-coalition';
      final attached = TmuxSession(
        name: name,
        channel: await (session as ChannelCapable).open(
          TmuxSession.command(name),
        ),
        newTerminal: Terminal.new,
        transform: (data) => data,
        onChanged: () {},
        onEnded: () {},
        size: (80, 24),
      );
      addTearDown(attached.dispose);
      expect(await attached.attached, isTrue, reason: attached.problem);

      final server = int.parse(await ask(['display-message', '-p', '#{pid}']));
      final (mine, theirs) = (_coalitions(pid), _coalitions(server));
      expect(theirs.$1, isNot(mine.$1), reason: 'resource coalition');
      expect(theirs.$2, isNot(mine.$2), reason: 'jetsam coalition');
      // It answers for itself, to macOS privacy too: not for whoever asked
      // for it, so their grants do not reach what runs in it.
      expect(_responsible(server), server);

      final global = await ask(['-u', 'show-environment', '-g']);
      expect(global, contains('ODD=${env['ODD']}'));
      expect(global, contains('PATH=/usr/bin:/bin'));
      expect(
        (await Process.run('/bin/launchctl', ['list'])).stdout,
        isNot(contains('sshbox.tmux-server.')),
      );

      // The session the server started with goes once the tab's is there.
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      var sessions = '';
      while (sessions != name && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        sessions = await ask(['list-sessions', '-F', '#{session_name}']);
      }
      expect(sessions, name);
    },
    skip: !Platform.isMacOS
        ? 'coalitions are a Mac thing'
        : realTmux() == null
        ? 'no tmux here'
        : false,
  );
}

/// The resource and jetsam coalitions of process [pid], as macOS has them.
(int, int) _coalitions(int pid) {
  final procPidInfo = DynamicLibrary.process()
      .lookupFunction<
        Int32 Function(Int32, Int32, Uint64, Pointer<Uint64>, Int32),
        int Function(int, int, int, Pointer<Uint64>, int)
      >('proc_pidinfo');
  // PROC_PIDCOALITIONINFO: the two ids, then three words kept back.
  const flavor = 20, words = 5;
  final info = calloc<Uint64>(words);
  try {
    expect(procPidInfo(pid, flavor, 0, info, words * 8), words * 8);
    return (info[0], info[1]);
  } finally {
    calloc.free(info);
  }
}

/// The process macOS holds answerable for [pid].
int _responsible(int pid) => DynamicLibrary.process()
    .lookupFunction<Int32 Function(Int32), int Function(int)>(
      'responsibility_get_pid_responsible_for_pid',
    )(pid);
