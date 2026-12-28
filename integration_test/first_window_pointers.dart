import 'dart:async';
import 'dart:ui' as ui;

/// From here on the framework hears the real pointer in the window of view
/// [first] alone.
///
/// For a test that opens a second window in the runner: that window maps under
/// the real pointer, which reports into it, and the test binding has no render
/// view for it until the app has built one, nor again once the test ends and
/// its own empty tree replaces the app's, the window still open. A live test
/// binding that hears a pointer in a view it has no render view for throws
/// "Bad state: No element" (#1029). Events that arrive while the test's last
/// frame is warming up are held and handed on after it, so they are dropped
/// here, as they arrive, and nothing is put back: the window outlives the
/// test.
///
/// `shouldPropagateDevicePointerEvents` cannot do this: the framework makes a
/// test put it back before it ends.
void hearOnlyFirstWindow(ui.PlatformDispatcher dispatcher, int first) {
  // The root zone's, as the binding's own callback: not the calling test's,
  // which is over while pointers still arrive.
  Zone.root.run(() {
    final deliver = dispatcher.onPointerDataPacket!;
    dispatcher.onPointerDataPacket = (packet) => deliver(
      ui.PointerDataPacket(
        data: [
          for (final data in packet.data)
            if (data.viewId == first) data,
        ],
      ),
    );
  });
}
