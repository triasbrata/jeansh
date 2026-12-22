import 'package:flutter/widgets.dart';

/// Tells the tab strip it sits beside the v2 sidebar: the window's buttons
/// are over the sidebar then, not over the strip, and the first tab is the
/// hosts dashboard, named Hosts.
class ShellScope extends InheritedWidget {
  const ShellScope({super.key, required this.beside, required super.child});

  /// False in a narrow window, which has no sidebar.
  final bool beside;

  static bool besideSidebar(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()?.beside ?? false;

  @override
  bool updateShouldNotify(ShellScope old) => old.beside != beside;
}
