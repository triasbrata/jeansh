import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/file_editor_page.dart' show pictureSize;
import 'package:sshbox/src/ui/svg_picture.dart';

SvgImage _svg(String inside, {String size = 'width="30" height="20"'}) =>
    SvgImage(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'xmlns:xlink="http://www.w3.org/1999/xlink" $size>$inside</svg>',
      ),
    );

/// The picture painted, as the viewer would: its width and height.
Future<(int, int)> _painted(SvgImage image) async {
  final done = Completer<(int, int)>();
  image
      .resolve(ImageConfiguration.empty)
      .addListener(
        ImageStreamListener(
          (info, _) => done.complete((info.image.width, info.image.height)),
          onError: (error, stack) => done.completeError(error, stack),
        ),
      );
  return done.future;
}

/// Fails the test if anything asks for the network.
class _NoNetwork extends HttpOverrides {
  int clients = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    clients++;
    return super.createHttpClient(context);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'an SVG has the size it gives itself, and paints in proportion',
    () async {
      final image = _svg('<rect width="30" height="20" fill="red"/>');

      expect(await pictureSize(image), const Size(30, 20));
      expect(await _painted(image), (2048, 1365));
    },
  );

  test(
    'a hostile one is drawn with no script run and nothing fetched',
    () async {
      final network = _NoNetwork();
      final real = HttpOverrides.current;
      HttpOverrides.global = network;
      addTearDown(() => HttpOverrides.global = real);
      // A server that would see any request made for it.
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      var asked = 0;
      server.listen((socket) {
        asked++;
        socket.destroy();
      });
      addTearDown(server.close);
      final there = 'http://127.0.0.1:${server.port}';

      final image = _svg(
        '<script>fetch("$there/script")</script>'
        '<style>@import url("$there/style.css");</style>'
        '<image href="$there/a.png" width="10" height="10"/>'
        '<image xlink:href="file:///etc/passwd" width="10" height="10"/>'
        '<use href="$there/b.svg#x"/>'
        '<rect width="30" height="20" fill="url($there/c)" '
        'onload="fetch(\'$there/onload\')"/>',
      );
      expect(await _painted(image), (2048, 1365));
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(network.clients, 0);
      expect(asked, 0);
    },
  );

  test('what it holds is held to the pixel cap before anything is '
      'drawn', () async {
    // A PNG of 68 bytes that says it is 30000 × 30000.
    const huge =
        'iVBORw0KGgoAAAANSUhEUgAAdTAAAHUwCAYAAABmJ/i6AAAAC0lEQVR4nGNgQAUAABAA'
        'ATm9j2UAAAAASUVORK5CYII=';
    final inside = _svg(
      '<image href="data:image/png;base64,$huge" width="10" height="10"/>',
    );
    final tiles = _svg(
      '<defs><pattern id="p" width="30000" height="30000" '
      'patternUnits="userSpaceOnUse"><rect width="1" height="1"/></pattern>'
      '</defs><rect width="30" height="20" fill="url(#p)"/>',
    );

    for (final image in [inside, tiles]) {
      await expectLater(pictureSize(image), throwsA(isA<PictureRefused>()));
    }
  });

  test('a file that is no SVG fails rather than drawing blank', () async {
    await expectLater(
      pictureSize(SvgImage(utf8.encode('not an svg at all'))),
      throwsA(anything),
    );
  });
}
