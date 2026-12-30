import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';
import 'package:sshbox/src/agent/terminal_names.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';

import 'support/terminal_programs.dart';

/// One control client, as far as [TerminalNames] uses it.
class _Client {
  _Client(this.command);

  final String command;
  final output = StreamController<Uint8List>(sync: true);
  final written = <String>[];
  bool closed = false;

  CommandChannel get channel => (
    output: output.stream,
    write: (Uint8List data) => written.add(utf8.decode(data)),
    close: () => closed = true,
  );

  void line(String line) =>
      output.add(Uint8List.fromList(utf8.encode('$line\n')));

  /// tmux has put it on session [to], which the host's script picks.
  void attach([String to = _a]) => line('%session-changed \$0 $to');

  /// The host found no terminal it may attach to.
  void turnedAway() {
    line(terminalWatchBusy);
    line('%exit');
    end();
  }

  void end() => unawaited(output.close());

  void says(Map<String, String> programs) => line(
    '%subscription-changed jeansh-names \$0 - - - : '
    '${[for (final e in programs.entries) '${e.key}=${e.value}'].join(' ')} ',
  );
}

class _Host {
  final names = TerminalNames();
  final clients = <_Client>[];
  final titles = <String, String>{};
  bool connected = true;

  /// Set, the next channel is not opened until it completes.
  Completer<void>? held;
  final list = Object();

  _Client get client => clients.last;

  Future<CommandChannel> open(String command) async {
    if (!connected) throw StateError('Not connected.');
    final opened = _Client(command);
    clients.add(opened);
    final wait = held;
    held = null;
    await wait?.future;
    return opened.channel;
  }

  /// The list is read, as `terminalListCommand` answers it.
  Future<void> read() async {
    names.listed(
      list,
      [for (final e in titles.entries) '${e.key}/ ${e.value}'].join('\n'),
      open,
    );
    await Future<void>.value();
  }

  String? name(int n) => names.nameOf('ade_w_p_$n');
}

const _a = 'ade_w_p_1';
const _b = 'ade_w_p_2';

/// Over the wait a change takes.
const _settled = Duration(seconds: 2);

/// A host with two terminals, both at a zsh prompt.
Future<_Host> _two() async {
  final host = _Host()..titles.addAll({_a: '', _b: ''});
  await host.read();
  host.client
    ..attach()
    ..says({_a: 'zsh', _b: 'zsh'});
  addTearDown(() => host.names.leave(host.list));
  return host;
}

void main() {
  testWidgets('a terminal is called after its program, and after the shell '
      'once it ends', (tester) async {
    final host = await _two();
    expect(host.client.command, contains('-E -f ignore-size,no-output'));
    expect(host.client.written, [terminalWatchSubscribe]);
    expect([host.name(1), host.name(2)], ['zsh', 'zsh 2']);

    host.client.says({_a: 'zsh', _b: 'vim'});
    await tester.pump(_settled);
    expect([host.name(1), host.name(2)], ['zsh', 'vim']);

    host.client.says({_a: 'zsh', _b: 'zsh'});
    await tester.pump(_settled);
    expect(host.name(2), 'zsh 2');
  });

  testWidgets('a program gone by the next look never shows, and the others '
      'saying so again does not put a change off', (tester) async {
    final host = await _two();
    var told = 0;
    host.names.addListener(() => told++);
    host.client.says({_a: 'zsh', _b: 'git'});
    await tester.pump(const Duration(seconds: 1));
    expect(host.name(2), 'zsh 2');
    host.client.says({_a: 'zsh', _b: 'zsh'});
    await tester.pump(_settled);
    expect(host.name(2), 'zsh 2');
    expect(told, 0);

    // tmux sends the whole line again for any change in it.
    host.client.says({_a: 'zsh', _b: 'htop'});
    await tester.pump(const Duration(seconds: 1));
    host.client.says({_a: 'top', _b: 'htop'});
    await tester.pump(const Duration(seconds: 1));
    expect(host.name(2), 'htop');
    await tester.pump(_settled);
    expect(host.name(1), 'top');
  });

  testWidgets('a terminal keeps its number while it keeps the name', (
    tester,
  ) async {
    final host = await _two();
    host.titles.remove(_a);
    await host.read();
    expect([host.name(1), host.name(2)], [null, 'zsh 2']);

    // A new one takes the number that is free.
    host.titles['ade_w_p_3'] = '';
    await host.read();
    host.client.says({_b: 'zsh', 'ade_w_p_3': 'zsh'});
    expect([host.name(2), host.name(3)], ['zsh 2', 'zsh']);
    // Numbers are a workspace's own.
    host.titles['ade_x_p_1'] = '';
    await host.read();
    host.client.says({_b: 'zsh', 'ade_w_p_3': 'zsh', 'ade_x_p_1': 'zsh'});
    expect(host.names.nameOf('ade_x_p_1'), 'zsh');
  });

  testWidgets('a name the person gave stays, and a blank one gives it back to '
      'the program', (tester) async {
    final host = await _two();
    host.titles[_a] = 'logs';
    await host.read();
    host.client.says({_a: 'tail', _b: 'zsh'});
    await tester.pump(_settled);
    expect([host.name(1), host.name(2)], ['logs', 'zsh 2']);
    expect(host.names.knows(_a), isTrue);

    host.titles[_a] = '';
    await host.read();
    expect(host.name(1), 'tail');
    final tab = parseTerminalList('$_a/ ', 'w', 'p', names: host.names).single;
    expect(tab.label, 'tail');
    expect(tab.renameLabel, 'Name (blank: the program it runs)');
  });

  testWidgets('a tab on a terminal is called as the terminal is, and follows '
      'it', (tester) async {
    final host = HostProfile(
      id: 'tabbed',
      label: 'box',
      host: 'box',
      username: 'me',
    );
    final tab = LiveSession(host: host, tmuxName: _a);
    final other = LiveSession(host: host, tmuxName: 'sshbox-abc');
    addTearDown(() {
      tab.dispose();
      other.dispose();
    });
    expect(tab.title, 'box');
    var told = 0;
    var othersTold = 0;
    tab.addListener(() => told++);
    other.addListener(() => othersTold++);

    final says = await hearPrograms(host.id, {_a: 'zsh'});
    expect(tab.title, 'zsh');
    expect(tab.terminalName, 'zsh');
    says({_a: 'vim'});
    await tester.pump(_settled);
    expect(tab.title, 'vim');
    // Listed, named for its program, then for the next.
    expect(told, 3);
    expect([other.title, othersTold], ['box', 0]);
  });

  testWidgets('a hostile name is cut to a program\'s name', (tester) async {
    final host = await _two();
    host.client.line(
      '%subscription-changed jeansh-names \$0 - - - : '
      '$_a=/usr/bin/\x1b[31mv\u202eim --token=hunter2 =x $_b=-zsh junk ',
    );
    await tester.pump(_settled);
    expect([host.name(1), host.name(2)], ['[31mvim', 'zsh 2']);
    expect(terminalProgramName('node server.js --password x'), 'node');
    expect(terminalProgramName('2.1.278'), 'claude');
    expect(terminalProgramName('x' * 80), '${'x' * 23}…');
    expect(terminalProgramName('\x07\n'), isNull);
    expect(terminalWatchSubscribe, contains('#{s/[^!-~]/_/:'));
  });

  testWidgets('a tmux that will not say leaves Terminal 1, and is not asked '
      'again for a while', (tester) async {
    final host = _Host()..titles[_a] = '';
    addTearDown(() => host.names.leave(host.list));
    await host.read();
    host.client
      ..line('usage: attach-session [-dErx] [-t target-session]')
      ..output.close();
    await tester.pump();
    expect(host.name(1), 'Terminal 1');
    final tab = parseTerminalList('$_a/ ', 'w', 'p', names: host.names).single;
    expect(tab.label, 'Terminal 1');
    expect(tab.renameLabel, 'Name (blank: Terminal 1)');

    await host.read();
    await host.read();
    expect(host.clients, hasLength(1));
    await tester.pump(const Duration(minutes: 1));
    expect(host.clients, hasLength(2));
  });

  testWidgets('a dropped connection leaves Terminal N, and the next list '
      'hears again with the same numbers', (tester) async {
    final host = await _two();
    host.connected = false;
    unawaited(host.client.output.close());
    await tester.pump();
    expect([host.name(1), host.name(2)], ['Terminal 1', 'Terminal 2']);

    host.connected = true;
    await host.read();
    host.client
      ..attach()
      ..says({_a: 'zsh', _b: 'zsh'});
    expect([host.name(1), host.name(2)], ['zsh', 'zsh 2']);
  });

  testWidgets('a client whose session ends is replaced, one moved to a '
      'session of the person\'s own too, and none outlives the lists', (
    tester,
  ) async {
    final host = await _two();
    final first = host.client;
    first.end();
    await tester.pump();
    expect(host.client, isNot(first));
    // Still named while the new one comes.
    expect(host.name(2), 'zsh 2');

    final second = host.client
      ..attach(_b)
      ..says({_a: 'zsh', _b: 'zsh'});
    second.attach('mine');
    await tester.pump();
    expect(second.closed, isTrue);
    expect(host.client, isNot(second));

    final third = host.client..attach();
    host.names.leave(host.list);
    await tester.pump();
    expect(third.closed, isTrue);
    expect(host.name(1), isNull);
  });

  testWidgets('clients that end before they report are replaced, at once and '
      'then after a growing wait, and the names stay', (tester) async {
    final host = await _two();
    Future<void> endOne() async {
      host.client
        ..attach()
        ..end();
      await tester.pump();
      expect([host.name(1), host.name(2)], ['zsh', 'zsh 2']);
    }

    // The watched terminal is closed, and the one the next client got too.
    await endOne();
    expect(host.clients, hasLength(2));
    await endOne();
    expect(host.clients, hasLength(2));
    await tester.pump(const Duration(seconds: 1));
    expect(host.clients, hasLength(3));

    // Each waits twice as long as the one before, a minute at the most.
    var clients = 3;
    for (final seconds in [2, 4, 8, 16, 32, 60, 60]) {
      await endOne();
      await tester.pump(Duration(seconds: seconds - 1));
      expect(host.clients, hasLength(clients), reason: '${seconds}s');
      await tester.pump(const Duration(seconds: 1));
      expect(host.clients, hasLength(++clients), reason: '${seconds}s');
    }

    // One that reports starts the waits afresh.
    host.client
      ..attach()
      ..says({_a: 'zsh', _b: 'zsh'});
    await endOne();
    expect(host.clients, hasLength(clients + 1));
  });

  testWidgets('a link lost before the first report does not hold the next '
      'try back', (tester) async {
    final host = await _two();
    host.connected = false;
    host.client.end();
    await tester.pump();
    expect(host.name(1), 'Terminal 1');
    host.connected = true;
    await host.read();
    expect(host.clients, hasLength(2));
  });

  testWidgets('a client turned away leaves the names known and the next list '
      'asks again', (tester) async {
    final host = await _two();
    host.client.end();
    await tester.pump();
    host.client.turnedAway();
    await tester.pump();
    expect([host.name(1), host.name(2)], ['zsh', 'zsh 2']);
    expect(host.clients, hasLength(2));

    await host.read();
    expect(host.clients, hasLength(3));
    host.client.turnedAway();
    await tester.pump();
    // A terminal closed since is not named for what it ran, nor a new one of
    // its session's name.
    host.titles.remove(_b);
    await host.read();
    host.titles[_b] = '';
    await host.read();
    expect([host.name(1), host.name(2)], ['zsh', 'Terminal 2']);
  });

  testWidgets('a header goes by the pushed name while it is heard, else by the '
      'program it reads itself', (tester) async {
    final host = await _two();
    String? heading(String? read) => host.names.headingOf(_b, read);
    host.client.says({_a: 'vim', _b: 'vim'});
    await tester.pump(_settled);
    expect(heading('zsh'), 'vim 2');

    // Turned away: the names stay, and may be old by now.
    host.client.end();
    await tester.pump();
    host.client.turnedAway();
    await tester.pump();
    expect(host.name(2), 'vim 2');
    expect(heading('zsh'), 'zsh');
    expect(heading('-zsh'), 'zsh');
    expect(heading('/usr/bin/vim'), 'vim 2');
    expect(heading(null), 'vim 2');

    host.titles[_b] = 'logs';
    await host.read();
    expect(heading('zsh'), 'logs');
    host.titles[_b] = '';

    // Heard again: the pushed name goes first.
    await host.read();
    host.client
      ..attach()
      ..says({_a: 'vim', _b: 'vim'});
    await tester.pump(_settled);
    expect(heading('zsh'), 'vim 2');

    // Nothing left to go by: what is read, the same program or not.
    host.connected = false;
    unawaited(host.client.output.close());
    await tester.pump();
    expect(host.name(2), 'Terminal 2');
    expect(heading('zsh'), 'zsh');
    expect(heading('vim'), 'vim');
    expect(heading(null), isNull);
  });

  testWidgets('an open that never answers is given up on, and its channel '
      'closed if it comes', (tester) async {
    final host = _Host()..titles[_a] = '';
    addTearDown(() => host.names.leave(host.list));
    final held = host.held = Completer<void>();
    await host.read();
    final late = host.client;
    await tester.pump(TerminalNames.openWithin - const Duration(seconds: 1));
    await host.read();
    expect(host.clients, hasLength(1));
    await tester.pump(const Duration(seconds: 1));
    await host.read();
    expect(host.clients, hasLength(2));
    host.client
      ..attach()
      ..says({_a: 'zsh'});

    held.complete();
    await tester.pump();
    expect([late.closed, host.client.closed], [true, false]);
    expect(host.name(1), 'zsh');
  });

  testWidgets('the lists leaving gives up an open still on its way', (
    tester,
  ) async {
    final host = _Host()..titles[_a] = '';
    addTearDown(() => host.names.leave(host.list));
    final held = host.held = Completer<void>();
    await host.read();
    final late = host.client;
    host.names.leave(host.list);
    await host.read();
    expect(host.clients, hasLength(2));
    final now = host.client..attach();
    held.complete();
    await tester.pump();
    expect([late.closed, now.closed], [true, false]);
    now.says({_a: 'zsh'});
    expect(host.name(1), 'zsh');
  });

  testWidgets('a name the person gave is taken: no program is numbered into '
      'it', (tester) async {
    final host = await _two();
    host.titles[_a] = 'zsh';
    await host.read();
    expect([host.name(1), host.name(2)], ['zsh', 'zsh 2']);

    host.titles[_b] = '';
    host.titles[_a] = 'zsh 2';
    await host.read();
    expect([host.name(1), host.name(2)], ['zsh 2', 'zsh']);

    // One that held the name gives it up.
    host.titles[_a] = 'zsh';
    host.titles['ade_w_p_3'] = '';
    // Another workspace's names are its own.
    host.titles['ade_x_p_1'] = '';
    await host.read();
    host.client.says({_b: 'zsh', 'ade_w_p_3': 'zsh', 'ade_x_p_1': 'zsh'});
    expect(
      [
        host.name(1),
        host.name(2),
        host.name(3),
        host.names.nameOf('ade_x_p_1'),
      ],
      ['zsh', 'zsh 2', 'zsh 3', 'zsh'],
    );
  });
}
