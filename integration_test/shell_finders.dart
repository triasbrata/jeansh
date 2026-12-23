import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

/// [test] on every widget but a sidebar row's: v2's sidebar lists This
/// machine's shells (#718), each with a "Close …" of its own, so a tab's ✕
/// is the one outside it.
Finder byWidgetOutsideSidebar(bool Function(Widget widget) test) =>
    find.byElementPredicate(
      (e) =>
          test(e.widget) &&
          e.findAncestorWidgetOfExactType<SidebarRow>() == null,
    );
