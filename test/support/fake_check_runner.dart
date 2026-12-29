import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:sshbox/src/agent/machine_checks.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// This machine as a test says it is. An answer is what a command prints; a
/// check with none never ends.
class FakeCheckRunner implements CheckRunner {
  FakeCheckRunner({
    this.claude = '2.1.352 (Claude Code)',
    this.auth = signedIn,
    this.tmux = 'tmux 3.5a',
    this.manager = '',
  });

  static const signedIn =
      '{\n  "loggedIn": true,\n  "email": "someone@example.com",\n'
      '  "orgName": "Example Org"\n}';
  static const signedOut = '{\n  "loggedIn": false\n}';
  static const noClaude =
      'Claude Code is not installed on this host (looked on PATH)';
  static const noTmux = 'tmux is not installed on this host (looked on PATH)';

  String? claude, auth, tmux, manager;

  /// Completes when the installer is to end.
  Completer<void> installer = Completer();

  /// Which checks were run, in order.
  final ran = <String>[];

  /// The commands of the installer, and of each check that was cancelled.
  final installed = <String>[];
  final cancelled = <String>[];

  /// The sign-in's command, and what its terminal prints.
  String? signInRun;
  final terminal = StreamController<Uint8List>();
  bool terminalClosed = false;
  bool disposed = false;

  int count(String kind) => ran.where((r) => r == kind).length;

  void say(String text) => terminal.add(Uint8List.fromList(utf8.encode(text)));

  @override
  Stream<String> run(String command) {
    final kind = command == ClaudeChat.versionCommand()
        ? 'claude'
        : command == authStatusCommand
        ? 'auth'
        : command == tmuxVersionCommand
        ? 'tmux'
        : command.startsWith('{ ')
        ? 'install'
        : 'manager';
    ran.add(kind);
    final controller = StreamController<String>();
    controller.onCancel = () {
      if (!controller.isClosed) cancelled.add(kind);
    };
    if (kind == 'install') {
      installed.add(command);
      installer.future.then((_) => controller.close());
    } else {
      final answer = switch (kind) {
        'claude' => claude,
        'auth' => auth,
        'tmux' => tmux,
        _ => manager,
      };
      if (answer != null) {
        answer.split('\n').forEach(controller.add);
        controller.close();
      }
    }
    return controller.stream;
  }

  @override
  Future<CommandChannel> openTerminal(String command) async {
    signInRun = command;
    return (
      output: terminal.stream,
      write: (Uint8List data) {},
      close: () => terminalClosed = true,
    );
  }

  @override
  void dispose() => disposed = true;
}
