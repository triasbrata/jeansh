import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/file_editor_page.dart'
    show PictureView, pictureSize;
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

  final tooComplex = throwsA(
    isA<PictureRefused>().having(
      (e) => e.message,
      'message',
      'This SVG is too complex to draw.',
    ),
  );
  // None of these costs much where it is not refused: a mutation check of the
  // guard is then safe to run.
  const rect = '<rect width="1" height="1"/>';

  test('one that asks for too much is refused before it is compiled', () async {
    final bombs = {
      // 200,000 dashes, in one line, in a scaled one, and by a style.
      'dashes': '<path stroke="red" stroke-dasharray="1" d="M0 0L400000 0"/>',
      'scaled dashes':
          '<g transform="scale(1000)">'
          '<path stroke="red" style="stroke-dasharray: 1" d="M0 0L400 0"/></g>',
      'inherited dashes':
          '<g stroke="red" stroke-dasharray="0.5,0.5">'
          '<path d="M0 0C200000 0 200000 0 400000 0"/></g>',
      // 510,000 elements from a thousand, used twice over.
      'use':
          '<defs><g id="a">${rect * 1000}</g>'
          '<g id="b">${'<use href="#a"/>' * 30}</g></defs>'
          '${'<use href="#b"/>' * 17}',
      'use with inherit href':
          '<defs><g id="a">${rect * 1000}</g>'
          '<g id="b">${'<use xlink:href="#a" href="inherit"/>' * 30}</g></defs>'
          '${'<use xlink:href="#b" href="inherit"/>' * 17}',
      'cdata in tspan used 200x':
          '<defs><text><tspan id="t"><![CDATA[${'A' * 50000}]]></tspan>'
          '</text></defs>${'<use href="#t"/>' * 200}',
      'style-smuggled id, d, and href':
          '<defs><path style="id: p; d: M0 0 ${'L1 1 ' * 10000}"/></defs>'
          '${'<use style="href: #p"/>' * 200}',
      'a use of itself': '<g id="a"><use href="#a"/></g>',
      'layers': '<g opacity="0.5">$rect$rect</g>' * 201,
    };
    for (final MapEntry(key: name, value: inside) in bombs.entries) {
      await expectLater(pictureSize(_svg(inside)), tooComplex, reason: name);
    }
  });

  test('out-of-range viewBox dimensions are refused', () async {
    for (final size in [
      'viewBox="0 0 1e40 1e40"',
      'viewBox="0 0 1e-46 1e-46"',
    ]) {
      await expectLater(
        pictureSize(_svg(rect, size: size)),
        tooComplex,
        reason: size,
      );
    }
  });

  test('extreme, sub-pixel, and nested patterns are refused', () async {
    final patterns = {
      'huge width sub-pixel height': _svg(
        '<defs><pattern id="p" width="50000000" height=".51" '
        'patternUnits="userSpaceOnUse">$rect</pattern></defs>'
        '<rect width="30" height="20" fill="url(#p)"/>',
      ),
      'sub-0.5 height (.2)': _svg(
        '<defs><pattern id="p" width="10" height=".2" '
        'patternUnits="userSpaceOnUse">$rect</pattern></defs>'
        '<rect width="30" height="20" fill="url(#p)"/>',
      ),
      'sub-0.5 height (0.2 on 1x1)': _svg(
        '<defs><pattern id="p" width="10" height="0.2" '
        'patternUnits="userSpaceOnUse">$rect</pattern></defs>'
        '<rect width="1" height="1" fill="url(#p)"/>',
        size: 'width="1" height="1"',
      ),
      'nested pattern': _svg(
        '<defs><pattern id="p1" width="10" height="10" '
        'patternUnits="userSpaceOnUse"><pattern id="p2" width="5" height="5" '
        'patternUnits="userSpaceOnUse">$rect</pattern>'
        '<rect width="10" height="10" fill="url(#p2)"/></pattern></defs>'
        '<rect width="30" height="20" fill="url(#p1)"/>',
      ),
    };
    for (final MapEntry(key: name, value: image) in patterns.entries) {
      await expectLater(pictureSize(image), tooComplex, reason: name);
    }
  });

  test('a dash that would never end, or that cannot be bounded, is drawn '
      'solid', () async {
    for (final dash in ['1 -1', '-0.5', '0.00001', '10%', '2em']) {
      final image = _svg(
        '<path stroke="red" fill="none" stroke-dasharray="$dash" '
        'd="M0 0C10 0 20 10 30 20"/>',
      );
      expect(await pictureSize(image), const Size(30, 20), reason: dash);
    }
    // A sensible one is kept: the drawing is longer for its dashes.
    Future<int> drawn(String dash) async => (await _svg(
      '<path stroke="red" $dash d="M0 0L30 20"/>',
    ).compiled).drawing.length;
    expect(await drawn('stroke-dasharray="2 2"'), greaterThan(await drawn('')));
  });

  test('one that takes too long is stopped, and one not wanted any more is '
      'not compiled', () async {
    final slow = rect * 20000;
    final real = SvgImage.deadline;
    addTearDown(() => SvgImage.deadline = real);
    SvgImage.deadline = const Duration(milliseconds: 1);
    await expectLater(pictureSize(_svg(slow)), tooComplex);
    SvgImage.deadline = real;

    // Two are compiled at a time: the third waits, and can be let go.
    final three = [_svg(slow), _svg(slow), _svg(slow)];
    final sizes = [for (final image in three) pictureSize(image)];
    three.last.cancel();
    await expectLater(sizes.last, tooComplex);
    await Future.wait(sizes.take(2));
    // Asked for again, it is compiled after all.
    expect(await pictureSize(three.last), const Size(30, 20));
  });

  test('a pattern tile counts once for each use of it', () async {
    final tiles = _svg(
      '<defs><pattern id="p" width="1000" height="1000" '
      'patternUnits="userSpaceOnUse">$rect</pattern></defs>'
      '${'<rect width="30" height="20" fill="url(#p)"/>' * 51}',
    );

    await expectLater(pictureSize(tiles), throwsA(isA<PictureRefused>()));
  });

  test('its own size is not held to the pixel cap, and one that says none, '
      'or under a pixel, gets the usual one', () async {
    const inside = '<rect width="1" height="1" fill="red"/>';
    final huge = _svg(inside, size: 'viewBox="0 0 8000 8000"');
    expect(await pictureSize(huge), const Size(8000, 8000));
    expect(await _painted(huge), (2048, 2048));

    for (final size in [
      '',
      'width="100%" height="100%"',
      'width="0.2" height="0.2"',
      'viewBox="0 0 0.2 0.2"',
    ]) {
      final said = await pictureSize(_svg(inside, size: size));
      expect(said, const Size(300, 150), reason: size);
    }
  });

  test('a size in any unit is taken', () async {
    final image = _svg(
      '<rect width="1" height="1"/>',
      size: 'width="10mm" height="1in"',
    );

    expect((await pictureSize(image)).isEmpty, isFalse);
  });

  test('a Git LFS pointer is named for what it is', () async {
    final pointer = SvgImage(
      utf8.encode(
        'version https://git-lfs.github.com/spec/v1\n'
        'oid sha256:4d7a\nsize 12\n',
      ),
    );

    await expectLater(
      pictureSize(pointer),
      throwsA(
        isA<PictureRefused>().having(
          (e) => e.message,
          'message',
          contains('Git LFS pointer'),
        ),
      ),
    );
  });

  testWidgets('the viewer draws an SVG of any size of its own', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PictureView(
            image: _svg(
              '<rect width="1" height="1" fill="red"/>',
              size: 'viewBox="0 0 8000 8000"',
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(find.textContaining('too large'), findsNothing);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('the viewer stops a compile it no longer shows', (tester) async {
    final image = _svg('<rect width="1" height="1"/>' * 20000);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PictureView(image: image)),
      ),
    );
    var stopped = false;
    unawaited(
      image.compiled.then((_) {}, onError: (Object _) => stopped = true),
    );
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(stopped, isTrue);
  });

  test('a file that is no SVG fails rather than drawing blank', () async {
    await expectLater(
      pictureSize(SvgImage(utf8.encode('not an svg at all'))),
      throwsA(anything),
    );
  });
}
