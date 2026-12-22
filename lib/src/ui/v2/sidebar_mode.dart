import 'package:flutter/material.dart';

import '../termul/termul_theme.dart';

/// What the sidebar's bar switches between.
enum SidebarMode {
  home('Home', Icons.home_outlined),
  files('Files', Icons.folder_outlined),
  database('Database', Icons.storage_outlined),
  git('Git', Icons.account_tree_outlined);

  const SidebarMode(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// What fills the sidebar under one mode. The shell makes it the first time
/// the mode shows and keeps it, so it can hold its own state while another
/// mode is up.
abstract class SidebarModeBody {
  Widget build(BuildContext context);

  /// The mode's own search, asked for from a key or the palette. False where
  /// it has none.
  bool search() => false;

  void dispose() {}
}

/// A mode that is not built yet.
class PlaceholderModeBody extends SidebarModeBody {
  PlaceholderModeBody(this.mode);

  final SidebarMode mode;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
    child: Text(
      '${mode.label} is not in the sidebar yet.',
      style: Theme.of(context).textTheme.bodySmall!
          .copyWith(color: TermulThemeData.of(context).palette.dim),
    ),
  );
}
