// Added for Jeansh: not part of termul.

import 'package:flutter/widgets.dart';

/// Whether something lies over [child] as a layer rather than a route, so that
/// [ModalRoute.isCurrent] and [Visibility.of] still call it in front. Whatever
/// hears keys or drops from outside the focus asks [of] too.
class TuiCovered extends InheritedWidget {
  const TuiCovered({super.key, required this.covered, required super.child});

  final bool covered;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TuiCovered>()?.covered ??
      false;

  @override
  bool updateShouldNotify(TuiCovered old) => covered != old.covered;
}
