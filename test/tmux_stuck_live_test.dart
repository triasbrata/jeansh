// A tmux server that cannot end because a control client the app left behind
// is still connected (#1085), rebuilt with a real tmux on a server of each
// test's own: TMUX_TMPDIR is a folder of the test, never the default socket.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/tmux_stuck.dart';
import 'package:sshbox/src/data/secret_store.dart';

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
  _Server(this.dir) {
    env = {
      'HOME': dir.path,
      'PATH': '/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin',
      'SHELL': '/bin/sh',
      // The socket is in here, and nowhere else.
      'TMUX_TMPDIR': dir.path,
    };
  }

  static Future<_Server> make() async {
    final temp = await Directory.systemTemp.createTemp('stuck');
    final server = _Server(Directory(temp.resolveSymbolicLinksSync()));
    addTearDown(server.end);
    return server;
  }

  final Directory dir;
  late final Map<String, String> env;
  final _pids = <int>[];
  var _clients = 0;

  Future<ProcessResult> tmux(List<String> args) => Process.run(
    'tmux',
    args,
    environment: env,
    includeParentEnvironment: false,
  );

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

  /// A control client of [name] whose app has gone: its parent has exited,
  /// its input has ended and nobody reads its output, which the pane has
  /// filled. [held] keeps both open instead, so that it sits there quietly.
  Future<int> leftover(
    String name, {
    String flags = '-u -C',
    bool held = false,
  }) async {
    final n = ++_clients;
    final script = StringBuffer('cd "\$1" && mkfifo in$n out$n && ');
    if (held) {
      script.write(
        'exec 3<>in$n 4<>out$n && '
        '{ tmux $flags new-session -A -s $name <&3 >&4 2>/dev/null 3>&- 4>&- & '
        'echo \$!; }',
      );
    } else {
      script.write(
        '{ tmux $flags new-session -A -s $name <in$n >out$n 2>/dev/null & '
        'echo \$!; exec 3>in$n 4<out$n; sleep 0.5; '
        'echo "send-keys -t $name \'seq 100000\' Enter" >&3; sleep 0.5; }',
      );
    }
    // Its output goes to a file: a pipe would be held by the client.
    final r = await Process.run(
      'sh',
      ['-c', 'exec >pid$n; $script', 'sh', dir.path],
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

  Future<int> parent(int pid) async => int.parse(
    '${(await Process.run('ps', ['-o', 'ppid=', '-p', '$pid'])).stdout}'.trim(),
  );

  Future<bool> refuses() async => '${(await tmux(['list-sessions'])).stderr}'
      .contains('server exited unexpectedly');

  /// Tells the server to end, which it cannot, and waits until it says so to
  /// every new client.
  Future<void> stick() async {
    await tmux(['kill-server']);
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
    await tmux(['kill-server']);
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
    await session.detach();
  }, skip: _skip);

  test('the dock makes its terminal where a leftover client holds a server '
      'that is ending', () async {
    final server = await _Server.make();
    await server.start();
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
    final client = await Process.start(
      'tmux',
      ['-u', '-C', 'new-session', '-A', '-s', 'sshbox-t1085b'],
      environment: server.env,
      includeParentEnvironment: false,
    );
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

  test('a server with a pane still running is left alone', () async {
    final server = await _Server.make();
    // A pane that does not end when its window goes.
    await server.start(["trap '' HUP TERM; sleep 30"]);
    final pane = await server.tmux(['display', '-p', '#{pane_pid}']);
    addTearDown(
      () => Process.killPid(
        int.parse('${pane.stdout}'.trim()),
        ProcessSignal.sigkill,
      ),
    );
    final client = await server.leftover('sshbox-t1085d');
    if (!await _orphansGoToOne(server, client)) return;
    await server.stick();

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
    final mine = await server.leftover('sshbox-t1085h');
    final theirs = await server.leftover('mine');
    if (!await _orphansGoToOne(server, mine)) return;
    await server.stick();

    // As `ss -xapn` prints it: the server's end of a connection names the
    // socket and its peer, the client's end only the two numbers.
    final uid = '${(await Process.run('id', ['-u'])).stdout}'.trim();
    final at = '${server.dir.path}/tmux-$uid/default';
    String held(int process, int fd) =>
        'users:(("tmux: x",pid=$process,fd=$fd))';
    final bin = await Directory('${server.dir.path}/bin').create();
    File('${bin.path}/sockets').writeAsStringSync(
      [
        'u_str LISTEN 0      0      $at 100    * 0    ${held(pid, 6)}',
        'u_str ESTAB  0      0      $at 101    * 201  ${held(pid, 7)}',
        'u_str ESTAB  0      0      * 201      * 101  ${held(mine, 5)}',
        'u_str ESTAB  0      0      $at 102    * 202  ${held(pid, 8)}',
        'u_str ESTAB  0      0      * 202      * 102  ${held(theirs, 5)}',
        '',
      ].join('\n'),
    );
    for (final (name, body) in [
      ('uname', 'echo Linux'),
      ('ss', 'cat "${bin.path}/sockets"'),
    ]) {
      File('${bin.path}/$name').writeAsStringSync('#!/bin/sh\n$body\n');
      await Process.run('chmod', ['+x', '${bin.path}/$name']);
    }
    server.env['PATH'] = '${bin.path}:${server.env['PATH']}';

    // Theirs still holds it, so it stays stuck; ours is ended.
    expect(await clearStuckTmux(server.run), isFalse);
    expect(await server.alive(mine), isFalse);
    expect(await server.alive(theirs), isTrue);
  }, skip: _skip);
}
