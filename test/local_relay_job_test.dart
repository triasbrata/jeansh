import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/telemetry/app_log.dart';

import 'coalition.dart';
import 'support/test_tmux.dart';

/// A Mac's jeansh-agent relay started outside the app (#1048): with a helper,
/// a launchctl and a tmux of the test's own everywhere, and on a Mac with the
/// real launchd, the real helper and the fake claude, in a HOME and a tmux
/// socket of the test's own.

/// Not a secret: it stands in for a token in the app's environment.
const _token = "tok-1048 it's <a&b> \"é\" \$HOME `x`";

Future<String> _script(String path, String body) async {
  await File(path).writeAsString('#!/bin/sh\n$body\n');
  await Process.run('chmod', ['+x', path]);
  return path;
}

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

/// What [command] prints, over a channel as the app runs a helper's command.
Future<String> _ask(TerminalSession session, String command) async {
  final channel = await (session as ChannelCapable).open(command);
  try {
    return await utf8.decoder
        .bind(channel.output)
        .join()
        .timeout(const Duration(seconds: 40));
  } finally {
    channel.close();
  }
}

/// Waits for what is done after an answer: the job taken off launchd.
Future<void> _until(Future<bool> Function() done, String what) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!await done()) {
    if (DateTime.now().isAfter(deadline)) fail(what);
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// Waits until every job loaded as [dir]'s `launchd` log says is off launchd
/// again. The app does not wait for a job's `bootout`, which the test's
/// launchctl logs in [dir], so it can still be writing there after the answer.
/// [LaunchdJob.remove] deletes the job's folder once that launchctl has ended.
Future<void> _jobsEnded(Directory dir) async {
  final log = File('${dir.path}/launchd');
  if (!log.existsSync()) return;
  for (final line in await log.readAsLines()) {
    if (line.split(' ') case ['bootstrap', _, final plist]) {
      await _until(
        () async => !File(plist).parent.existsSync(),
        'the job is still ending: $line',
      );
    }
  }
}

String _startVia([String? via]) => AgentCommands.start(
  ws: 'w',
  tab: 't',
  cwd: '~',
  name: "it's a name",
  via: via,
);

final _start = _startVia();

/// The tmux server a Mac test starts a relay beside.
enum _Server { none, outsideTheApp, inTheApp, leftByAnEarlierRun }

void main() {
  test('every command that can start a relay is known as one', () {
    for (final command in [
      _start,
      AgentCommands.importAdopt(session: 's', ws: 'w', tab: 't'),
    ]) {
      expect(LaunchdRelay.startsRelay(command), isTrue, reason: command);
    }
    for (final command in [
      AgentCommands.list(),
      AgentCommands.attach('w', 't'),
    ]) {
      expect(LaunchdRelay.startsRelay(command), isFalse, reason: command);
      expect(LaunchdRelay.mayReplaceRelay(command), isTrue, reason: command);
    }
    for (final command in [
      AgentCommands.stop('w', 't'),
      AgentCommands.wsList(),
      AgentCommands.importList(),
      AgentCommands.importStatus('s'),
    ]) {
      expect(LaunchdRelay.startsRelay(command), isFalse, reason: command);
      expect(LaunchdRelay.mayReplaceRelay(command), isFalse, reason: command);
    }
  });

  test("the app's Local shell starts relays this Mac's own way, and no other "
      'way where the machine is stood in for', () {
    expect(
      LocalTransport().relays,
      Platform.isMacOS ? same(LaunchdRelay.shared) : isNull,
    );
    expect(LocalTransport(environment: const {}).relays, isNull);
  });

  group('starting a relay', () {
    late Directory dir;

    setUp(() async => dir = await Directory.systemTemp.createTemp('jr'));
    tearDown(() async {
      await _jobsEnded(dir);
      await dir.delete(recursive: true);
    });

    /// A helper that notes what it was run with, a tmux whose server has the
    /// pid in `server`, where that is there, and a launchctl that runs the
    /// job's script as launchd does: with none of the app's environment.
    /// [onBootout] is what else that launchctl does to take a job off.
    Future<TerminalSession> machine({
      String? launchctl,
      String onBootout = ':',
      Duration wait = const Duration(seconds: 5),
      bool Function(int server)? endsWithApp,
    }) async {
      final d = dir.path;
      await Directory('$d/bin').create();
      await _script('$d/bin/tmux', 'cat $d/server 2>/dev/null');
      await Directory('$d/.local/share/jeansh').create(recursive: true);
      await _script(
        '$d/.local/share/jeansh/jeansh-agent',
        'printf "%s|" "\$@" >> $d/ran; echo >> $d/ran\n'
            'env > $d/env\necho \'{"session_id":"s"}\'',
      );
      // The job's script is the third of its arguments, a line of the plist.
      const run = r'''if [ "$1" = bootstrap ]; then
cp "$3" JOB
s=$(sed -n '/<array>/,/<\/array>/p' "$3" | sed -n '4s/<[^>]*string>//gp' |
  sed 's/&lt;/</g; s/&gt;/>/g; s/&amp;/\&/g')
env -i XPC_SERVICE_NAME=the.job /bin/sh -c "$s" sh "$(dirname "$3")" \
  </dev/null >/dev/null 2>&1 &
fi''';
      final transport = LocalTransport(
        windows: false,
        environment: {
          'HOME': d,
          'PATH': '$d/bin:/usr/bin:/bin',
          'TMUX_TMPDIR': d,
          'APP_TOKEN': _token,
          'not a name': 'x',
          'UID': '1',
        },
        relays: LaunchdRelay(
          launchctl: await _script(
            '$d/launchctl',
            'echo "\$*" >> $d/launchd\n'
                'if [ "\$1" = bootout ]; then $onBootout; fi\n'
                '${launchctl ?? run.replaceAll('JOB', '$d/job.plist')}',
          ),
          jobWait: wait,
          endsWithApp: endsWithApp ?? (_) => fail('no server to ask about'),
        ),
      );
      return _session(transport);
    }

    Future<List<String>> lines(String name) async {
      final file = File('${dir.path}/$name');
      return file.existsSync() ? file.readAsLines() : const [];
    }

    Future<Map<String, String>> env() async => {
      for (final line in await lines('env'))
        if (line.indexOf('=') case final at when at > 0)
          line.substring(0, at): line.substring(at + 1),
    };

    test('is a launchd job, taken off launchd again, that gets the command and '
        "the app's environment through a pipe and not the plist", () async {
      final session = await machine();

      expect(await _ask(session, _start), '{"session_id":"s"}\n');

      expect(await lines('ran'), [
        "start|--ws|w|--tab|t|--cwd|~|--name|it's a name|",
      ]);
      final had = await env();
      expect(had['APP_TOKEN'], _token);
      expect(had['PATH'], '${dir.path}/bin:/usr/bin:/bin');
      expect(had, isNot(contains('JEANSH_AGENT_VIA')));
      expect(had, isNot(contains('XPC_SERVICE_NAME')));
      expect(had, isNot(contains(LaunchdRelay.keepRelayEnv)));

      final plist = await File('${dir.path}/job.plist').readAsString();
      expect(plist, isNot(contains('tok-1048')));
      expect(plist, isNot(contains("it's a name")));
      expect(plist, isNot(contains('KeepAlive')));

      await _until(
        () async => (await lines('launchd')).length == 2,
        'the job was not booted out',
      );
      final [bootstrap, bootout] = await lines('launchd');
      final [_, domain, path] = bootstrap.split(' ');
      final label = path.split('/').last.replaceAll('.plist', '');
      expect(label, startsWith('dev.triasbrata.sshbox.relay-start.'));
      expect(bootout, 'bootout $domain/$label');
      await _until(
        () async => !File(path).parent.existsSync(),
        'the pipes and the plist are still there',
      );
    });

    test('is waited for until its bootout has ended, which may still write in '
        'the folder after the answer', () async {
      final session = await machine(
        onBootout: 'sleep 1; echo ended > ${dir.path}/late',
      );

      await _ask(session, _start);
      await _jobsEnded(dir);

      expect(await lines('late'), ['ended']);
    });

    test('falls back to running the command itself where launchd refuses, and '
        'logs that', () async {
      final session = await machine(
        launchctl: 'echo "Bootstrap failed: 5" >&2; exit 5',
      );

      expect(await _ask(session, _start), '{"session_id":"s"}\n');

      expect(await lines('ran'), hasLength(1));
      expect((await env())['APP_TOKEN'], _token);
      expect(appLog.current, contains('no launchd job for the relay'));
    });

    test('falls back where the job never takes the command', () async {
      final session = await machine(
        launchctl: 'true',
        wait: const Duration(milliseconds: 300),
      );

      expect(await _ask(session, _start), '{"session_id":"s"}\n');

      expect(await lines('ran'), hasLength(1));
      expect((await lines('launchd')).last, startsWith('bootout gui/'));
    });

    test('keeps the relay out of a tmux server that ends with the app, a '
        'start that asked for tmux included', () async {
      final asked = <int>[];
      final session = await machine(
        endsWithApp: (server) {
          asked.add(server);
          return true;
        },
      );
      await File('${dir.path}/server').writeAsString('4242\n');

      await _ask(session, _startVia('tmux'));

      expect(asked, [4242]);
      expect((await lines('ran')).single, endsWith('--via|direct|'));
      expect((await env())['JEANSH_AGENT_VIA'], 'direct');
    });

    test('leaves the choice to the helper beside a tmux server that does not '
        'end with the app', () async {
      final session = await machine(endsWithApp: (_) => false);
      await File('${dir.path}/server').writeAsString('4242\n');

      await _ask(session, _startVia('tmux'));

      expect((await lines('ran')).single, endsWith('--via|tmux|'));
      expect(await env(), isNot(contains('JEANSH_AGENT_VIA')));
    });

    test('is not thought of for other commands, and a list is told to leave '
        'an old relay', () async {
      final session = await machine();

      await _ask(session, AgentCommands.stop('w', 't'));
      expect(await env(), isNot(contains(LaunchdRelay.keepRelayEnv)));
      await _ask(session, AgentCommands.list());

      expect((await env())[LaunchdRelay.keepRelayEnv], '1');
      expect(await lines('launchd'), isEmpty);
    });
  }, skip: Platform.isWindows ? 'needs a Unix sh' : false);

  bool hasGo() {
    try {
      return Process.runSync('go', ['version']).exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  for (final (server, where) in [
    (_Server.none, 'with no tmux server: on its own, out of the app'),
    (_Server.outsideTheApp, 'beside a tmux server out of the app: inside it'),
    (
      _Server.inTheApp,
      "beside a tmux server in the app's coalition: not in it",
    ),
    (
      _Server.leftByAnEarlierRun,
      'beside a tmux server an earlier run of the app left: not in it',
    ),
  ]) {
    test(
      'on a Mac, the relay the app starts is in a coalition that is not the '
      "app's, and leaves no job behind, $where",
      () async {
        // Under /tmp: a socket's path holds 104 bytes at most.
        final dir = await Directory('/tmp').createTemp('jr');
        addTearDown(() => dir.delete(recursive: true));
        final d = (await dir.resolveSymbolicLinks());
        for (final (out, package) in [
          ('$d/.local/share/jeansh/jeansh-agent', '.'),
          ('$d/fake/claude', './internal/fakeclaude'),
        ]) {
          final built = await Process.run('go', [
            'build',
            '-o',
            out,
            package,
          ], workingDirectory: 'agent');
          expect(built.exitCode, 0, reason: '${built.stderr}');
        }
        await Directory('$d/state').create();
        await Directory('$d/bin').create();
        // With none to run, the helper still finds this one and no other.
        if (realTmux == null) await _script('$d/bin/tmux', 'exec false');
        final beside = TestTmux(
          dir,
          socket: 'jeansh-1048',
          path: '$d/bin:$d/fake:/usr/bin:/bin',
        );
        final tmux = beside.env['SSHBOX_TMUX'] ?? '$d/bin/tmux';
        final env = {
          ...beside.env,
          'HOME': d,
          // No login shell: nothing of this machine's is read, and the fake
          // claude is the only one found.
          'SHELL': '/nonexistent',
          'SSHBOX_TMUX': tmux,
          'FAKE_CLAUDE_STATE': '$d/state',
          'APP_TOKEN': _token,
          // As LaunchServices names the running app to what it forks.
          'XPC_SERVICE_NAME': '${LaunchdRelay.appJobPrefix}2.2',
        };
        Future<String> run(String program, List<String> args) async =>
            (await Process.run(
              program,
              args,
              environment: env,
              includeParentEnvironment: false,
            )).stdout.toString().trim();
        addTearDown(beside.killServer);
        addTearDown(
          () => run('$d/.local/share/jeansh/jeansh-agent', [
            'stop',
            '--ws',
            'w',
            '--tab',
            't',
          ]),
        );
        if (server == _Server.outsideTheApp) {
          await LaunchdTmuxServer().ensure(env);
        }
        // What the app of an earlier launch forked: a coalition of its own by
        // now, and the name of that launch's job.
        if (server == _Server.leftByAnEarlierRun) {
          final job = await LaunchdJob.load(
            launchctl: '/bin/launchctl',
            uid: await run('/usr/bin/id', ['-u']),
            kind: 'test-earlier-run',
            environment: env,
            jobEnvironment: env,
            arguments: (_) => [
              '/bin/sh',
              '-c',
              'XPC_SERVICE_NAME=${LaunchdRelay.appJobPrefix}1.1 exec '
                  "'$tmux' new-session -d -s keep 'sleep 120'",
            ],
          );
          await _until(
            () async => (await run(tmux, ['list-sessions'])).isNotEmpty,
            'the earlier run has no tmux server',
          );
          await job.remove();
        } else if (server != _Server.none) {
          // Forked by this process: in its coalition. A debug run's has no job
          // name to tell it by, so the coalition alone must.
          await Process.run(
            tmux,
            ['new-session', '-d', '-s', 'keep', 'sleep 120'],
            environment: {...env, 'XPC_SERVICE_NAME': '0'},
            includeParentEnvironment: false,
          );
        }
        int? serverPid;
        if (server != _Server.none) {
          serverPid = int.parse(
            await run(tmux, ['display-message', '-p', '#{pid}']),
          );
          expect(
            coalitions(serverPid).$1 == coalitions(pid).$1,
            server == _Server.inTheApp,
            reason: 'the server the test means to have',
          );
        }
        final session = await _session(
          LocalTransport(
            windows: false,
            environment: env,
            relays: LaunchdRelay(
              launchctl: await _script(
                '$d/launchctl',
                'if [ "\$1" = bootstrap ]; then cp "\$3" $d/job.plist; fi\n'
                    'exec /bin/launchctl "\$@"',
              ),
            ),
          ),
        );

        int refused() =>
            'no launchd job for the relay'.allMatches(appLog.current).length;
        final before = refused();
        final keptOut =
            server == _Server.inTheApp || server == _Server.leftByAnEarlierRun;
        final answer = await _ask(
          session,
          // Asked for by name where it must not be had.
          _startVia(keptOut ? 'tmux' : null),
        );
        expect(jsonDecode(answer), contains('session_id'), reason: answer);
        expect(refused(), before);

        final meta = jsonDecode(
          await File('$d/.local/state/jeansh/agents/w/t/meta.json')
              .readAsString(),
        ) as Map<String, dynamic>;
        final (relay, claude) = (meta['pid'] as int, meta['claude_pid'] as int);
        final (mine, theirs) = (coalitions(pid), coalitions(relay));
        expect(theirs.$1, isNot(mine.$1), reason: 'resource coalition');
        expect(theirs.$2, isNot(mine.$2), reason: 'jetsam coalition');
        expect(
          coalitions(claude),
          theirs,
          reason: 'claude goes with its relay',
        );
        // It does not answer to whoever asked for it, to macOS privacy.
        expect(responsible(relay), isNot(responsible(pid)));

        final sessions = server == _Server.none
            ? ''
            : await run(tmux, ['list-sessions', '-F', '#{session_name}']);
        if (server == _Server.outsideTheApp) {
          expect(sessions, contains('jeansh-relay-w-t'));
          expect(theirs, coalitions(serverPid!));
        } else {
          expect(sessions, isNot(contains('jeansh-relay')));
          expect(
            await run('/bin/ps', ['-Eww', '-o', 'command=', '-p', '$relay']),
            contains('APP_TOKEN=tok-1048'),
          );
        }
        expect(
          await File('$d/job.plist').readAsString(),
          isNot(contains('tok-1048')),
        );
        await _until(
          () async => !(await run('/bin/launchctl', [
            'list',
          ])).contains('sshbox.relay-start.'),
          'a job is left in launchd',
        );
      },
      timeout: const Timeout(Duration(minutes: 3)),
      skip: !Platform.isMacOS
          ? 'coalitions are a Mac thing'
          : !hasGo()
          ? 'no go here'
          : server != _Server.none && realTmux == null
          ? 'no tmux here'
          : false,
    );
  }
}
