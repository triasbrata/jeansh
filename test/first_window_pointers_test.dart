import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../integration_test/first_window_pointers.dart';

/// #1029: what the e2e test that opens a second window leans on. A live test
/// binding, as integration_test's is, and headless.
void main() {
  LiveTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a real pointer in a window the test draws nothing in is not '
      'heard', (tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    final dispatcher = ui.PlatformDispatcher.instance;
    final deliver = dispatcher.onPointerDataPacket!;
    addTearDown(() => dispatcher.onPointerDataPacket = deliver);
    final view = tester.binding.renderViews.single;
    final id = view.flutterView.viewId;
    // The second window as the binding sees it: a view the engine has, with
    // no render view. There is one view here, so it loses its own.
    tester.binding.removeRenderView(view);
    addTearDown(() => tester.binding.addRenderView(view));
    void hover() => dispatcher.onPointerDataPacket!(
      ui.PointerDataPacket(
        data: [
          ui.PointerData(
            viewId: id,
            change: ui.PointerChange.hover,
            kind: ui.PointerDeviceKind.mouse,
            physicalX: 10,
            physicalY: 10,
          ),
        ],
      ),
    );

    // Heard, it is what the CI runs failed with.
    hover();
    expect(tester.takeException(), isA<StateError>());

    hearOnlyFirstWindow(dispatcher, id + 1);
    hover();
    expect(tester.takeException(), isNull);

    // The first window's own is still heard.
    dispatcher.onPointerDataPacket = deliver;
    hearOnlyFirstWindow(dispatcher, id);
    hover();
    expect(tester.takeException(), isA<StateError>());
  });
}
