import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/secret_store.dart';
import '../../git/git_diff.dart';
import '../../git/git_repo.dart';
import '../../session/session_manager.dart';
import '../connect_sheet.dart';
import '../toast.dart';
import 'followed_shell.dart';
import 'git_body.dart' show pickGitFolder;
import 'git_mode.dart';
import 'shell_scope.dart';

/// The shared Git list on one terminal's own machine, in the folder its shell
/// is in: the git tab beside that shell, or the drawer over it.
class TerminalGit extends StatefulWidget {
  const TerminalGit({
    super.key,
    required this.session,
    required this.secrets,
    required this.onOpenDiff,
    required this.onOpenWeb,
    required this.onShowTerminal,
    this.onClose,
  });

  final LiveSession session;
  final SecretStore secrets;
  final void Function(GitDiff diff) onOpenDiff;

  /// Where a sign-in the connection asks for opens.
  final void Function(Uri url) onOpenWeb;

  /// Puts the terminal on screen, once Open in terminal has moved its shell.
  final VoidCallback onShowTerminal;

  /// Shuts the drawer this is in; null in a tab.
  final VoidCallback? onClose;

  @override
  State<TerminalGit> createState() => _TerminalGitState();
}

class _TerminalGitState extends State<TerminalGit> {
  /// Kept with the session, so that the drawer, gone once it shuts, comes
  /// back on the repository and the folder that were picked.
  late GitModeController? _git = widget.session.gitList as GitModeController?;

  final _view = GitViewState();

  late bool _connected;

  /// Counts the reconnects, after which the folder is read again.
  var _connects = 0;

  @override
  void initState() {
    super.initState();
    _connected = widget.session.isConnected;
    widget.session.addListener(_onSession);
  }

  @override
  void dispose() {
    widget.session.removeListener(_onSession);
    // A search under way ends once nothing shows the list.
    _git?.release();
    _view.dispose();
    super.dispose();
  }

  void _onSession() {
    final connected = widget.session.isConnected;
    if (connected && !_connected) _connects++;
    _connected = connected;
    setState(() {});
  }

  /// Holds the session, not this page, which the list outlives.
  static GitRunner _runOn(LiveSession session) => (command) {
    final run = session.commands;
    if (run == null || !session.isConnected) {
      throw const GitException('Not connected.');
    }
    return run(command);
  };

  void _follow(String folder) {
    final git = _git;
    if (git == null) {
      widget.session.gitList = _git = GitModeController(
        run: _runOn(widget.session),
        folder: folder,
      );
    } else if (widget.session.isConnected) {
      // A shell that dropped cannot say where it is: the list stays.
      git.moveTo(folder);
    }
  }

  Future<void> _openTerminal(String folder) async {
    final why = await widget.session.changeDirectory(folder);
    if (!mounted) return;
    if (why == null) return widget.onShowTerminal();
    showToast(context, why, type: TuiToastType.warning);
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final phone = ShellScope.phone(context);
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: ShellFolder(
            shell: session,
            tab: _connects,
            onFolder: _follow,
            lastKnown: () => _git?.followed,
            builder: (context, reread) => GitMode(
              projects: [
                (
                  controller: _git!,
                  title: null,
                  picked: true,
                  onOpenTerminal: (folder) => unawaited(_openTerminal(folder)),
                ),
              ],
              view: _view,
              hostName: session.host.displayName,
              connected: session.isConnected,
              connecting: session.connecting,
              phone: phone,
              canInit: false,
              keepsList: true,
              onRetry: () => connectInSheet(
                context,
                session,
                secrets: widget.secrets,
                inTab: widget.onOpenWeb,
              ),
              onRefresh: reread,
              onOpenDiff: widget.onOpenDiff,
              onClose: widget.onClose,
              onPickFolder: (git) => unawaited(
                pickGitFolder(
                  context,
                  git,
                  session.canBrowseFiles ? session.fileBrowser : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
