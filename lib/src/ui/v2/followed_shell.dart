import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../files/file_browser.dart';
import '../../models/host_profile.dart';
import '../../screen_poll.dart';
import '../../session/local_transport.dart' show localHostId;
import '../../session/session_manager.dart';
import 'sidebar_row.dart';

/// The terminal Files and Git follow on a host with no workspace, as v1 did:
/// the host's shell showing, else its newest. Null when none is open. A
/// files-only connection is none: it has no folder of its own.
LiveSession? followedShell(SessionManager sessions, HostProfile host) {
  final up = sessions
      .sessionsFor(host.id)
      .where((s) => s.isConnected && !s.filesOnly);
  return up.where((s) => s.id == sessions.activeId).firstOrNull ??
      up.lastOrNull;
}

/// The folder [shell] is in: that of the program it runs, or of the prompt.
/// Null where the host cannot say.
Future<String?> shellFolder(LiveSession shell) async {
  try {
    const patience = Duration(seconds: 3);
    // In tmux the folder alone: foregroundCommand() would also run a command
    // for the program's arguments. Outside it, foreground() asks a shell on
    // this machine nothing.
    final cwd = shell.tmux != null
        ? (await shell.foreground().timeout(patience))?.cwd
        : (await shell.foregroundCommand().timeout(patience))?.cwd;
    return cwd == null || cwd.isEmpty ? null : cwd;
  } catch (_) {
    return null;
  }
}

/// [folder] with the home it is under as ~: this computer's, or the one
/// the login's name says on a host.
String folderFromHome(String folder, HostProfile host) {
  final user = host.username;
  final homes = host.id == localHostId
      ? [Platform.environment['HOME'] ?? '']
      : user == 'root'
      ? ['/root']
      : ['/home/$user', '/Users/$user'];
  for (final home in homes) {
    if (home.length > 1 && RemotePath.isWithin(folder, home)) {
      return '~${folder.substring(home.length)}';
    }
  }
  return folder;
}

/// Builds on the folder [shell] is in; where it cannot say, the last known
/// one, or the host's root.
/// Nothing tells of a `cd`, so the folder is read when this is first shown,
/// when another shell is followed or another [tab] shown, when [builder]'s
/// `reread` is called, and every [every] where the read is free; rarely (see
/// [ScreenPoll.rarely]) while not [onScreen] or not drawn.
class ShellFolder extends StatefulWidget {
  const ShellFolder({
    super.key,
    required this.shell,
    required this.onFolder,
    required this.builder,
    this.tab,
    this.onScreen,
    this.lastKnown,
  });

  /// Where the shell was last known to be, kept while it gives no answer;
  /// null, or none yet: the host's root.
  final String? Function()? lastKnown;

  /// The tab showing.
  final int? tab;

  /// Whether what is built on the folder is of a tab on screen; null: it is.
  final bool Function()? onScreen;

  static const every = Duration(seconds: 5);

  final LiveSession shell;

  /// Each folder read, before it is built on: outside a build, so a listener
  /// may be told.
  final void Function(String folder) onFolder;
  final Widget Function(BuildContext context, VoidCallback reread) builder;

  @override
  State<ShellFolder> createState() => _ShellFolderState();
}

class _ShellFolderState extends State<ShellFolder> {
  /// The folder last built on; null until the first read.
  String? _folder;

  /// The last read asked for: an earlier one answering late is dropped.
  int _asked = 0;

  /// Lives as long as this does.
  ScreenPoll? _poll;

  /// Whether this is drawn, and not kept behind something else.
  bool _drawn = true;

  /// What [ShellFolder.onScreen] said at the last build.
  late bool _wasOnScreen;

  bool get _onScreen => widget.onScreen?.call() ?? true;

  @override
  void initState() {
    super.initState();
    _wasOnScreen = _onScreen;
    unawaited(_reread());
    _poll = ScreenPoll(ShellFolder.every, () {
      if (widget.shell.folderReadsFree) unawaited(_reread());
    }, onScreen: () => _drawn && _onScreen);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final drawn = Visibility.of(context);
    // The first build's read is [initState]'s.
    if (drawn && !_drawn && _onScreen) unawaited(_reread());
    _drawn = drawn;
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(ShellFolder old) {
    super.didUpdateWidget(old);
    final onScreen = _onScreen;
    if (!identical(old.shell, widget.shell) ||
        old.tab != widget.tab ||
        (onScreen && !_wasOnScreen)) {
      unawaited(_reread());
    }
    _wasOnScreen = onScreen;
  }

  Future<void> _reread() async {
    final asked = ++_asked;
    final shell = widget.shell;
    final cwd = await shellFolder(shell);
    if (!mounted || asked != _asked) return;
    final root = shell.host.fileRoot.trim();
    final folder =
        cwd ?? widget.lastKnown?.call() ?? (root.isEmpty ? '~' : root);
    widget.onFolder(folder);
    // The same answer again draws nothing.
    if (folder != _folder) setState(() => _folder = folder);
  }

  @override
  Widget build(BuildContext context) => _folder != null
      ? widget.builder(context, () => unawaited(_reread()))
      : const Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: EdgeInsets.all(12),
            child: SidebarSpinner(size: 14),
          ),
        );
}
