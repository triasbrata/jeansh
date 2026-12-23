import 'dart:async';

import 'package:flutter/material.dart';

import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import 'home_mode.dart';
import 'home_store.dart';
import 'shell_scope.dart';

/// The one way to a host's first workspace. Today's New workspace dialog; the
/// setup flow of design D9b goes here once it is built.
Future<void> createWorkspaceFor(BuildContext context, HomeStore store) =>
    store.newWorkspace(context, onlyIfNone: true);

/// What a mode that reads [HomeStore.host] shows where that host has no
/// workspace: a screen of its own on a phone, rows of the sidebar elsewhere.
class NoWorkspace extends StatelessWidget {
  const NoWorkspace({super.key, required this.store, this.inList = false});

  final HomeStore store;

  /// A piece of a list that shows more below, so never a phone's whole screen.
  final bool inList;

  @override
  Widget build(BuildContext context) {
    final touch = ShellScope.phone(context);
    // Until the host has been asked, there may be one.
    final title = store.known ? 'No workspace yet' : null;
    final detail = 'Create a workspace on ${store.host!.displayName}.';
    const action = 'Create a workspace';
    void create() => unawaited(createWorkspaceFor(context, store));
    if (!touch || inList) {
      return SidebarEmpty(
        touch: touch,
        title: title,
        detail: detail,
        action: action,
        onPressed: create,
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
              TuiButton(label: action, logName: action, onPressed: create),
              touch: true,
            ),
          ],
        ),
      ),
    );
  }
}
