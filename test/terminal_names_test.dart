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

  /// The session it was asked to attach to.
  String get session => RegExp(r"sh '(.*)'$").firstMatch(command)![1]!;

  void attach([String? to]) => line('%session-changed \$0 ${to ?? session}');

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
  final list = Object();

  _Client get client => clients.last;

  Future<CommandChannel> open(String command) async {
    if (!connected) throw StateError('Not connected.');
    clients.add(_Client(command));
    return client.channel;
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
    expect(host.client.session, _a);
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
    unawaited(first.output.close());
    await tester.pump();
    expect(host.client, isNot(first));
    expect(host.client.session, _b);
    // Still named while the new one comes.
    expect(host.name(2), 'zsh 2');

    final second = host.client
      ..attach()
      ..says({_a: 'zsh', _b: 'zsh'});
    second.attach('mine');
    await tester.pump();
    expect(second.closed, isTrue);
    expect(host.client, isNot(second));
    expect(host.client.session, startsWith('ade_'));

    final third = host.client..attach();
    host.names.leave(host.list);
    await tester.pump();
    expect(third.closed, isTrue);
    expect(host.name(1), isNull);
  });
}
