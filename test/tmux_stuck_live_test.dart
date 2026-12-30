// A tmux server that cannot end because a control client the app left behind
// is still connected (#1085, #1156), rebuilt with a real tmux on a server of
// each test's own: TMUX_TMPDIR is a folder of the test, never the default
// socket.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/session/tmux.dart';
import 'package:sshbox/src/session/tmux_stuck.dart';
import 'package:sshbox/src/data/secret_store.dart';

import 'support/test_tmux.dart';

/// Whether this machine can say which client is connected to which server.
final _skip = Platform.isWindows
    ? 'needs tmux'
    : Process.runSync('sh', [
            '-c',
            'command -v tmux && command -v ${Platform.isMacOS ? 'lsof' : 'ss'}',
          ]).exitCode !=
          0
    ? 'tmux, and lsof or ss, are not installed here'
    : null;

class _Server {
  // tmux's own `default` socket, which the look under test names: in here,
  // and nowhere else.
  _Server(this.dir) : _tmux = TestTmux(dir, socket: null);

  final TestTmux _tmux;
  Map<String, String> get env => _tmux.env;

  static Future<_Server> make() async {
    final temp = await Directory.systemTemp.createTemp('stuck');
    final server = _Server(Directory(temp.resolveSymbolicLinksSync()));
    addTearDown(server.end);
    return server;
  }

  final Directory dir;
  final _pids = <int>[];
  var _clients = 0;

  Future<ProcessResult> tmux(List<String> args) => _tmux.run(args);

  /// A tmux that stays, its command line as the app's own.
  Future<Process> client(List<String> args) => _tmux.start(args);

  Future<String> run(String command) async {
    final r = await Process.run(
      'sh',
      ['-c', command],
      environment: env,
      includeParentEnvironment: false,
    );
    return '${r.stdout}';
  }

  /// A session with a shell in it, so that there is a server, and its pid.
  Future<int> start([List<String> options = const []]) async {
    final made = await tmux(['new-session', '-d', '-s', 'first', ...options]);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    final pid = await tmux(['display', '-p', '#{pid}']);
    final server = int.parse('${pid.stdout}'.trim());
    _pids.add(server);
    return server;
  }

  /// What stays of an agent's relay: a child of the server that ignores the
  /// hang-up, and so lives on when its pane has gone.
  Future<int> relay() async {
    final made = await tmux([
      'new-session',
      '-d',
      '-s',
      'jeansh-relay-ws-t${++_relays}',
      '-P',
      '-F',
      '#{pane_pid}',
      "trap '' HUP; exec sleep 60",
    ]);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    final pid = int.parse('${made.stdout}'.trim());
    _pids.add(pid);
    // It ignores the hang-up only once it has said so.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return pid;
  }

  var _relays = 0;

  /// [name] on PATH as a `sh` script that does [body], in front of the real
  /// one.
  Future<void> fake(String name, String body) async {
    final bin = await Directory('${dir.path}/bin').create();
    File('${bin.path}/$name').writeAsStringSync('#!/bin/sh\n$body\n');
    await Process.run('chmod', ['+x', '${bin.path}/$name']);
    if (!env['PATH']!.startsWith('${bin.path}:')) {
      env['PATH'] = '${bin.path}:${env['PATH']}';
    }
  }

  /// A control client of [name] whose app has gone: its parent has exited,
  /// its input has ended and nobody reads its output, which the pane has
  /// filled. [held] keeps both open instead, so that it sits there quietly.
  /// [command] is one of the app's, run as this machine's shell runs it, in
  /// place of the command line made of [name] and [flags].
  Future<int> leftover(
    String name, {
    String flags = '-u -C',
    bool held = false,
    String? command,
  }) async {
    final n = ++_clients;
    final client = command == null
        ? 'tmux $flags new-session -A -s $name'
        : r'/bin/sh -c "$2"';
    final script = StringBuffer('cd "\$1" && mkfifo in$n out$n && ');
    if (held) {
      script.write(
        'exec 3<>in$n 4<>out$n && '
        '{ $client <&3 >&4 2>/dev/null 3>&- 4>&- & echo \$!; }',
      );
    } else {
      script.write(
        '{ $client <in$n >out$n 2>/dev/null & '
        'echo \$!; exec 3>in$n 4<out$n; sleep 0.5; '
        'echo "send-keys -t $name \'seq 100000\' Enter" >&3; sleep 0.5; }',
      );
    }
    // Its output goes to a file: a pipe would be held by the client.
    final r = await Process.run(
      'sh',
      ['-c', 'exec >pid$n; $script', 'sh', dir.path, ?command],
      environment: env,
      includeParentEnvironment: false,
      workingDirectory: dir.path,
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final pid = int.parse(File('${dir.path}/pid$n').readAsStringSync().trim());
    _pids.add(pid);
    if (held) await Future<void>.delayed(const Duration(milliseconds: 500));
    return pid;
  }

  Future<bool> alive(int pid) async {
    final r = await Process.run('ps', ['-o', 'stat=', '-p', '$pid']);
    final stat = '${r.stdout}'.trim();
    return stat.isNotEmpty && !stat.startsWith('Z');
  }

  /// Waits for each of [pids] to have gone.
  Future<void> gone(List<int> pids) async {
    final until = DateTime.now().add(const Duration(seconds: 5));
    for (final pid in pids) {
      while (await alive(pid)) {
        expect(DateTime.now().isBefore(until), isTrue, reason: '$pid lives');
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  }

  Future<int> parent(int pid) async => int.parse(
    '${(await Process.run('ps', ['-o', 'ppid=', '-p', '$pid'])).stdout}'.trim(),
  );

  Future<bool> refuses() async => '${(await tmux(['list-sessions'])).stderr}'
      .contains('server exited unexpectedly');

  /// Tells the server to end, which it cannot, and waits until it says so to
  /// every new client.
  Future<void> stick() async {
    await _tmux.killServer();
    final until = DateTime.now().add(const Duration(seconds: 10));
    while (!await refuses()) {
      expect(DateTime.now().isBefore(until), isTrue, reason: 'not stuck');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  Future<void> end() async {
    for (final pid in _pids) {
      Process.killPid(pid, ProcessSignal.sigkill);
    }
    await _tmux.killServer();
    await dir.delete(recursive: true);
  }
}

/// True where a process whose parent has gone is given to process 1, which is
/// what the look asks for. A test runner can stand in its place on Linux.
Future<bool> _orphansGoToOne(_Server server, int pid) async {
  if (await server.parent(pid) == 1) return true;
  markTestSkipped('orphans here are not given to process 1');
  return false;
}

void main() {
  test('a tab gets a working terminal where leftover clients hold a server '
      'that is ending', () async {
    final server = await _Server.make();
    final pid = await server.start();
    final relay = await server.relay();
    final tab = await server.leftover('sshbox-t1085a');
    final dock = await server.leftover('ade_ws_project_1');
    // A terminal of no project: no project in its name.
    final loose = await server.leftover('ade_ws__1');
    if (!await _orphansGoToOne(server, tab)) return;
    await server.stick();

    final before = await server.tmux(['new-session', '-d', '-s', 'before']);
    expect('${before.stderr}', contains('server exited unexpectedly'));

    final session = LiveSession(
      host: localHost().copyWith(useTmux: true, recordPanes: false),
      transport: (_, _) =>
          LocalTransport(windows: false, environment: server.env),
    );
    addTearDown(session.dispose);
    await session.connect(secrets: InMemorySecretStore());

    expect(session.error, isNull);
    expect(session.takeTmuxProblem(), isNull);
    expect(session.tmux, isNotNull);
    expect(await server.alive(tab), isFalse);
    expect(await server.alive(dock), isFalse);
    expect(await server.alive(loose), isFalse);
    expect(await server.alive(pid), isFalse, reason: 'it ended by itself');
    expect(await server.alive(relay), isTrue);
    await session.detach();
  }, skip: _skip);

  test('the dock makes its terminal where a leftover client holds a server '
      'that is ending', () async {
    final server = await _Server.make();
    await server.start();
    final relay = await server.relay();
    // As the agent's terminal of an earlier version of the app was started.
    final client = await server.leftover('ade_ws_project_1 -c /tmp');
    if (!await _orphansGoToOne(server, client)) return;
    await server.stick();

    final terminals = AgentTerminals(
      server.run,
      'ws',
      'project',
      server.dir.path,
    );
    addTearDown(terminals.dispose);
    final made = await terminals.add();

    expect(terminals.error, isNull);
    expect(made?.n, 1);
    expect(await server.alive(client), isFalse);
    expect(await server.alive(relay), isTrue);
  }, skip: _skip);

  /// The dock asks for a terminal, is told the server is stuck, and [client]
  /// is where it was.
  Future<void> leftAlone(_Server server, int client) async {
    final terminals = AgentTerminals(
      server.run,
      'ws',
      'project',
      server.dir.path,
    );
    addTearDown(terminals.dispose);
    expect(await terminals.add(), isNull);
    expect(terminals.error, tmuxStuck);
    expect(await server.alive(client), isTrue);
    // And stays said, though the next look at the list finds nothing.
    await terminals.refresh();
    expect(terminals.error, tmuxStuck);
  }

  test('a client whose app still runs is left alone', () async {
    final server = await _Server.make();
    await server.start();
    // This test process is its parent, and reads nothing it writes.
    final client = await server.client([
      '-u',
      '-C',
      'new-session',
      '-A',
      '-s',
      'sshbox-t1085b',
    ]);
    addTearDown(() => client.kill(ProcessSignal.sigkill));
    client.stdin.writeln('send-keys -t sshbox-t1085b "seq 100000" Enter');
    await Future<void>.delayed(const Duration(seconds: 1));
    await server.stick();

    await leftAlone(server, client.pid);
  }, skip: _skip);

  for (final (what, name, flags) in [
    ('a session of the user\'s own', 'mine', '-u -C'),
    ('a name that only starts like the app\'s', 'sshbox-my-work', '-u -C'),
    ('a command the app does not write', 'sshbox-t1085c', '-C'),
  ]) {
    test('a client with $what is left alone', () async {
      final server = await _Server.make();
      await server.start();
      final client = await server.leftover(name, flags: flags);
      if (!await _orphansGoToOne(server, client)) return;
      await server.stick();

      await leftAlone(server, client);
    }, skip: _skip);
  }

  // An ending server closes every pty, so what is listed is made to say
  // otherwise: by `lsof` on a Mac, `ls` of `/proc` on Linux.
  final listing = Platform.isMacOS
      ? (tool: 'lsof', real: '/usr/sbin/lsof', asked: '*"-F n"')
      : (tool: 'ls', real: '/bin/ls', asked: '"-l /proc/"*');

  for (final (what, says) in [
    ('that still holds a pty', 'echo n/dev/ptmx; echo n/dev/null; exit 0'),
    ('whose ptys cannot be listed', 'exit 1'),
  ]) {
    test('a server $what is left alone', () async {
      final server = await _Server.make();
      await server.start();
      await server.relay();
      final client = await server.leftover('sshbox-t1156a');
      if (!await _orphansGoToOne(server, client)) return;
      await server.stick();
      // Linux's listing names a pty by the path it leads to.
      final said = Platform.isMacOS
          ? says
          : says.replaceAll('n/dev/', 'l 1 -> /dev/pts/');
      await server.fake(
        listing.tool,
        'case "\$*" in ${listing.asked}) $said;; esac\n'
        'exec ${listing.real} "\$@"',
      );

      await leftAlone(server, client);
    }, skip: _skip);
  }

  test("another user's client is left alone", () async {
    final server = await _Server.make();
    await server.start();
    await server.relay();
    final client = await server.leftover('sshbox-t1156b');
    if (!await _orphansGoToOne(server, client)) return;
    await server.stick();
    await server.fake(
      'ps',
      'case "\$*" in "-o uid= -o ppid= -p $client") echo "99999 1"; exit 0;; esac\n'
          'exec /bin/ps "\$@"',
    );

    await leftAlone(server, client);
  }, skip: _skip);

  test('a server that answers is left alone, leftover clients and all', () async {
    final server = await _Server.make();
    await server.start();
    // Nothing runs in it: its one pane is what stayed of a command that ended.
    await server.tmux(['set', '-g', 'remain-on-exit', 'on']);
    await server.tmux(['new-session', '-d', '-s', 'sshbox-t1085e', 'true']);
    await server.tmux(['kill-session', '-t', '=first']);
    final client = await server.leftover('sshbox-t1085e', held: true);
    if (!await _orphansGoToOne(server, client)) return;

    expect(await clearStuckTmux(server.run), isTrue);
    expect(await server.alive(client), isTrue);
  }, skip: _skip);

  test('a client of another socket is left alone', () async {
    final server = await _Server.make();
    final other = await _Server.make();
    await server.start();
    await other.start();
    final mine = await server.leftover('sshbox-t1085f');
    final theirs = await other.leftover('sshbox-t1085g');
    if (!await _orphansGoToOne(server, mine)) return;
    await server.stick();
    await other.stick();

    expect(await clearStuckTmux(server.run), isTrue);
    expect(await server.alive(mine), isFalse);
    expect(await server.alive(theirs), isTrue);
    expect(await other.refuses(), isTrue);
  }, skip: _skip);

  test('on Linux it is ss that says who is connected', () async {
    final server = await _Server.make();
    final pid = await server.start();
    final relay = await server.relay();
    final mine = await server.leftover('sshbox-t1085h');
    final theirs = await server.leftover('mine');
    // Stands for the client that started the server.
    final starter = await server.leftover('sshbox-t1156j');
    if (!await _orphansGoToOne(server, mine)) return;
    await server.stick();

    // As `ss -xapn` prints it: the server's end of a connection names the
    // socket and its peer, the client's end only the two numbers. The client
    // that started the server is joined to it by a pair with no name at all.
    final uid = '${(await Process.run('id', ['-u'])).stdout}'.trim();
    final at = '${server.dir.path}/tmux-$uid/default';
    String held(int process, int fd) =>
        'users:(("tmux: x",pid=$process,fd=$fd))';
    final sockets = '${server.dir.path}/sockets';
    File(sockets).writeAsStringSync(
      [
        'u_str LISTEN 0      0      $at 100    * 0    ${held(pid, 6)}',
        'u_str ESTAB  0      0      $at 101    * 201  ${held(pid, 7)}',
        'u_str ESTAB  0      0      * 201      * 101  ${held(mine, 5)}',
        'u_str ESTAB  0      0      $at 102    * 202  ${held(pid, 8)}',
        'u_str ESTAB  0      0      * 202      * 102  ${held(theirs, 5)}',
        'u_str ESTAB  0      0      * 103      * 203  ${held(pid, 9)}',
        'u_str ESTAB  0      0      * 203      * 103  ${held(starter, 3)}',
        '',
      ].join('\n'),
    );
    await server.fake('uname', 'echo Linux');
    await server.fake('ss', 'cat "$sockets"');
    await server.fake(
      'ls',
      'case "\$*" in "-l /proc/"*) echo "l 0 -> /dev/null"; '
          'echo "l 3 -> socket:[1]"; exit 0;; esac\n'
          'exec /bin/ls "\$@"',
    );

    // Theirs still holds it, so it stays stuck; ours is ended.
    expect(await clearStuckTmux(server.run), isFalse);
    expect(await server.alive(mine), isFalse);
    expect(await server.alive(starter), isFalse);
    expect(await server.alive(theirs), isTrue);
    expect(await server.alive(relay), isTrue);
  }, skip: _skip);

  test('what an earlier run left is ended as the app starts, and the server '
      'and its sessions stay', () async {
    final server = await _Server.make();
    final pid = await server.start();
    final tab = await server.leftover('sshbox-t1156c', held: true);
    final dock = await server.leftover('ade_ws_project_2', held: true);
    final theirs = await server.leftover('mine', held: true);
    if (!await _orphansGoToOne(server, tab)) return;
    final running = await server.client([
      '-u',
      '-C',
      'new-session',
      '-A',
      '-s',
      'sshbox-t1156d',
    ]);
    addTearDown(() => running.kill(ProcessSignal.sigkill));
    await Future<void>.delayed(const Duration(milliseconds: 500));

    await endLeftoverTmuxClients(environment: server.env);
    await server.gone([tab, dock]);

    expect(await server.alive(theirs), isTrue);
    expect(await server.alive(running.pid), isTrue);
    expect(await server.alive(pid), isTrue);
    for (final name in ['sshbox-t1156c', 'ade_ws_project_2']) {
      expect((await server.tmux(['has-session', '-t', '=$name'])).exitCode, 0);
    }
  }, skip: _skip);

  // On a Mac a server shows the command line of the client that started it,
  // and its parent is process 1 too.
  test('the server a leftover client started is not taken for one', () async {
    final server = await _Server.make();
    final client = await server.leftover('sshbox-t1156e', held: true);
    if (!await _orphansGoToOne(server, client)) return;
    final pid = int.parse(
      '${(await server.tmux(['display', '-p', '#{pid}'])).stdout}'.trim(),
    );

    // Two sockets of the server's own, joined to each other, would make it
    // its own client.
    if (Platform.isMacOS) {
      await server.fake(
        'lsof',
        'case "\$*" in *"-F pdn") /usr/sbin/lsof "\$@"; '
            'printf "p$pid\\nd0x1\\nn->0x2\\nd0x2\\nn->0x1\\n"; exit 0;; esac\n'
            'exec /usr/sbin/lsof "\$@"',
      );
    }

    await endLeftoverTmuxClients(environment: server.env);
    await server.gone([client]);
    // Long enough for a signal to the server to have ended it.
    await Future<void>.delayed(const Duration(milliseconds: 500));

    expect(await server.alive(pid), isTrue);
    final has = await server.tmux(['has-session', '-t', '=sshbox-t1156e']);
    expect(has.exitCode, 0);
  }, skip: _skip);

  test("the app's own commands are taken for its own, run as this machine "
      'runs them', () async {
    final server = await _Server.make();
    await server.start();
    final folder = server.dir.path;
    final clients = [
      for (final command in [
        TmuxSession.command('sshbox-t1156f'),
        TmuxSession.agentCommand('ade_ws_project_3', folder),
        LiveSession.commandFrom(folder, TmuxSession.command('sshbox-t1156g')),
      ])
        await server.leftover('', held: true, command: command),
    ];
    if (!await _orphansGoToOne(server, clients.first)) return;

    await endLeftoverTmuxClients(environment: server.env);
    await server.gone(clients);
  }, skip: _skip);

  test(
    "the app's control clients end as it goes, their sessions staying",
    () async {
      final server = await _Server.make();
      await server.start();
      final folder = server.dir.path;
      final shell =
          await LocalTransport(windows: false, environment: server.env).connect(
            host: localHost(),
            secrets: InMemorySecretStore(),
            columns: 80,
            rows: 24,
            shell: false,
          );
      addTearDown(shell.dispose);
      final host = shell as ChannelCapable;
      var told = 0;
      final channels = [
        for (final command in [
          TmuxSession.command('sshbox-t1156h'),
          TmuxSession.agentCommand('ade_ws_project_4', folder),
          LiveSession.commandFrom(folder, TmuxSession.command('sshbox-t1156i')),
        ])
          (await host.open(command)).output
              .listen((_) {}, onDone: () => told++),
      ];
      // Not a control client: it is not for this to end.
      final said = StringBuffer();
      final other = await host.open(r'echo $$; exec sleep 60');
      other.output.listen((data) => said.write(String.fromCharCodes(data)));

      final until = DateTime.now().add(const Duration(seconds: 10));
      List<int> clients;
      while (true) {
        final listed = await server.tmux([
          'list-clients',
          '-F',
          '#{client_pid}',
        ]);
        clients = '${listed.stdout}'
            .trim()
            .split('\n')
            .map(int.tryParse)
            .nonNulls
            .toList();
        if (clients.length == 3 && '$said'.contains('\n')) break;
        expect(DateTime.now().isBefore(until), isTrue, reason: '$clients');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      final sleeper = int.parse('$said'.trim());
      // One has more for it than the app is taking.
      channels.first.pause();
      await server.tmux([
        'send-keys',
        '-t',
        'sshbox-t1156h',
        'seq 100000',
        'Enter',
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 500));

      LocalTransport.endControlClients();
      await server.gone(clients);

      expect(told, 0, reason: 'a tab told of it saves itself as closed');
      expect(await server.alive(sleeper), isTrue);
      for (final name in ['sshbox-t1156h', 'sshbox-t1156i']) {
        expect(
          (await server.tmux(['has-session', '-t', '=$name'])).exitCode,
          0,
        );
      }
    },
    skip: _skip,
  );
}
