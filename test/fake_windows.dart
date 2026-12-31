import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/windows/windows.dart';

/// A runner that opens windows, numbering them from 1, and keeps what it was
/// asked.
class FakeWindows implements WindowBackend {
  final opened = <WindowFrame?>[];
  final closed = <int>[];
  final say = StreamController<WindowEvent>.broadcast();
  int _next = 1;

  @override
  Future<bool> get supported async => true;

  @override
  Future<int> get firstView async => 0;

  @override
  Stream<WindowEvent> get events => say.stream;

  @override
  Future<int?> open({WindowFrame? frame}) async {
    opened.add(frame);
    return _next++;
  }

  @override
  Future<void> close(int id) async => closed.add(id);

  final activated = <int>[];

  @override
  Future<void> activate(int id) async => activated.add(id);

  @override
  Future<void> place(int id, WindowFrame frame) async {}

  final hidden = <int>[];

  @override
  Future<void> hide(int id) async => hidden.add(id);
}

/// A second view for a test: the engine of a widget test observes one view,
/// so nothing is drawn in this one, as in Flutter's own multi-view tests.
class ExtraView extends TestFlutterView {
  ExtraView(FlutterView view, {required this.viewId})
    : super(
        view: view,
        platformDispatcher: view.platformDispatcher as TestPlatformDispatcher,
        display: view.display as TestDisplay,
      );

  @override
  final int viewId;

  @override
  void render(Scene scene, {Size? size}) {}

  @override
  void updateSemantics(SemanticsUpdate update) {}
}
