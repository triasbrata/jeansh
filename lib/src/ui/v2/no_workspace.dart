import 'dart:async';

import 'package:flutter/material.dart';

import '../../session/local_transport.dart' show localHostId;
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import 'home_mode.dart';
import 'home_store.dart';
import 'shell_scope.dart';

/// The one way to a host's first workspace: the setup card, which installs
/// jeansh-agent where it is not, names the workspace and makes its first
/// project. Nothing is asked when the host has a workspace.
Future<void> createWorkspaceFor(BuildContext context, HomeStore store) {
  final host = store.host;
  if (host == null) return Future.value();
  return store.createWorkspaceFor(context, host, onlyIfNone: true);
}

/// What a mode that reads [HomeStore.host] shows where there is no workspace
/// to read, for want of one or of a host: a screen of its own on a phone, rows
/// of the sidebar elsewhere.
class NoWorkspace extends StatelessWidget {
  const NoWorkspace({
    super.key,
    required this.store,
    this.onAddHost,
    this.inList = false,
  });

  final HomeStore store;

  /// Set where there is no host yet: the button adds one.
  final VoidCallback? onAddHost;

  /// A piece of a list that shows more below, so never a phone's whole screen.
  final bool inList;

  @override
  Widget build(BuildContext context) {
    final touch = ShellScope.phone(context);
    final add = onAddHost;
    // Until the host has been asked, there may be one. This computer is not
    // asked before the button is: see [HomeStore.connectsUnasked].
    final title = add != null || store.known || store.onMachine
        ? 'No workspace yet'
        : null;
    final detail = add != null
        ? 'Add a host, then create a workspace on it.'
        : 'Create a workspace on '
              '${store.host!.id == localHostId ? 'this machine' : store.host!.displayName}.';
    final action = add != null ? 'Add host' : 'Create a workspace';
    final press = add ?? () => unawaited(createWorkspaceFor(context, store));
    if (!touch || inList) {
      return SidebarEmpty(
        touch: touch,
        title: title,
        detail: detail,
        action: action,
        onPressed: press,
      );
    }
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (title != null) ...[
              Text(
                title,
                textAlign: TextAlign.center,
                style: text.titleMedium!.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 10),
            ],
            Text(
              detail,
              textAlign: TextAlign.center,
              style: text.bodyMedium!.copyWith(color: p.dim),
            ),
            const SizedBox(height: 24),
            forFinger(
              TuiButton(label: action, logName: action, onPressed: press),
              touch: true,
            ),
          ],
        ),
      ),
    );
  }
}
