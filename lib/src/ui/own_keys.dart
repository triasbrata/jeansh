import 'package:flutter/widgets.dart';

/// What holds the keyboard inside this keeps its own keys, as a list moved
/// through with the arrows does: no composer reads them to type or to stop a
/// turn, and no terminal beside a field takes the typing from it.
class OwnKeys extends StatelessWidget {
  const OwnKeys({super.key, required this.child});

  final Widget child;

  /// Whether [context], that of what holds the keyboard, is inside one.
  static bool holds(BuildContext? context) =>
      context != null &&
      context.mounted &&
      context.findAncestorWidgetOfExactType<OwnKeys>() != null;

  @override
  Widget build(BuildContext context) => child;
}
