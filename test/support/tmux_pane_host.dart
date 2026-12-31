import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// A host whose tmux lays out one pane, %1, running [program] in [folder],
/// which a test may change. Hosts given one [server] are connections to one
/// tmux server: each lists the sessions of them all.
class TmuxPaneHost
    implements SessionTransport, TerminalSession, ChannelCapable {
  TmuxPaneHost([List<TmuxPaneHost>? server]) : server = server ?? [] {
    this.server.add(this);
  }

  final List<TmuxPaneHost> server;
  final _output = StreamController<Uint8List>();
  var _number = 0;

  var program = 'zsh';
  var folder = '/srv';

  /// A connection gone quiet: it takes commands and answers none.
  var hung = false;

  /// How long the host takes to answer: slow, and healthy.
  Duration delay = Duration.zero;

  /// How many clients tmux says are attached to this connection's session.
  var attached = 1;

  /// The tmux session this connection is on, once it has opened one.
  String? session;

  /// The commands sent to tmux, and the channels opened.
  final commands = <String>[];

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async {
    status.value = SessionStatus.connected;
    return this;
  }

  void _say(String line) =>
      _output.add(Uint8List.fromList(utf8.encode('$line\n')));

  @override
  Future<CommandChannel> open(String command) async {
    session ??= RegExp(r'sshbox-[a-z0-9]+').firstMatch(command)?.group(0);
    _say('%session-changed \$1 sshbox-test');
    return (
      output: _output.stream,
      write: (data) {
        for (final command in utf8.decode(data).trim().split('\n')) {
          commands.add(command);
          if (hung) continue;
          void answer() {
            final number = ++_number;
            _say('%begin 1789000000 $number 1');
            if (command.startsWith('display -p "#{window_id}')) {
              _say('@1\tb25d,80x24,0,0,1\t%1');
            }
            if (command.startsWith('list-panes -a')) {
              final mark = RegExp(r'-F "(.*?)#\{session_name\}')
                  .firstMatch(command)!
                  .group(1)!;
              for (final host in server) {
                _say(
                  '$mark${host.session}\t%1\t/bin/zsh\t'
                  '${host.program}\t${host.folder}',
                );
              }
            } else if (command == "display-message -p '#{session_attached}'") {
              _say('$attached');
            } else if (command.contains('#{default-shell}')) {
              _say('/bin/zsh\t$program\t$folder');
            }
            _say('%end 1789000000 $number 1');
          }

          delay == Duration.zero ? answer() : Timer(delay, answer);
        }
      },
      close: () {},
    );
  }

  @override
  final ValueNotifier<SessionStatus> status = ValueNotifier(
    SessionStatus.connecting,
  );
  @override
  Stream<String> get output => const Stream.empty();
  @override
  String? get failure => null;
  @override
  void send(String data) {}
  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {}
  @override
  Future<void> dispose() async {}
}
