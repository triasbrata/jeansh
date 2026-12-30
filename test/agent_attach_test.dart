import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_attach.dart';

/// A real PNG of [w] × [h] pixels, drawn and encoded by the engine.
Future<Uint8List> _png(int w, int h, {bool noisy = false}) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF3366AA),
  );
  if (noisy) {
    // Detail that does not compress, so a big picture is big in bytes too.
    final paint = ui.Paint();
    var seed = 7;
    for (var i = 0; i < 40000; i++) {
      seed = (seed * 1103515245 + 12345) & 0x7fffffff;
      paint.color = ui.Color(0xFF000000 | seed);
      canvas.drawRect(
        ui.Rect.fromLTWH(
          (seed % w).toDouble(),
          ((seed >> 8) % h).toDouble(),
          3,
          3,
        ),
        paint,
      );
    }
  }
  final image = await recorder.endRecording().toImage(w, h);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  test('a picture is known by its first bytes, never by its name', () {
    Uint8List b(List<int> v) =>
        Uint8List.fromList([...v, 0, 0, 0, 0, 0, 0, 0, 0]);
    expect(
      imageMediaType(b([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])),
      'image/png',
    );
    expect(imageMediaType(b([0xFF, 0xD8, 0xFF, 0xE0])), 'image/jpeg');
    expect(
      imageMediaType(b([0x47, 0x49, 0x46, 0x38, 0x39, 0x61])),
      'image/gif',
    );
    expect(
      imageMediaType(
        b([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50]),
      ),
      'image/webp',
    );
    expect(imageMediaType(Uint8List.fromList('%PDF-1.7'.codeUnits)), isNull);
    expect(imageMediaType(Uint8List(0)), isNull);
  });

  test('a small picture goes as it is; a text file is refused', () async {
    final png = await _png(40, 30);
    final out = await prepareImage(png, 'shot.png');
    expect(out.mediaType, 'image/png');
    expect(out.name, 'shot.png');
    expect(identical(out.bytes, png), isTrue, reason: 'not re-encoded');
    await expectLater(
      prepareImage(Uint8List.fromList('hello'.codeUnits), 'a.png'),
      throwsA(isA<AttachException>()),
    );
  });

  test('a wide picture is scaled down to the edge Claude reads', () async {
    final out = await prepareImage(await _png(3200, 1000), 'wide.png');
    expect(out.mediaType, 'image/png');
    final d = await ui.ImageDescriptor.encoded(
      await ui.ImmutableBuffer.fromUint8List(out.bytes),
    );
    expect(d.width, sendImageEdge);
    expect(d.height, closeTo(1000 * sendImageEdge / 3200, 1));
  });

  test('a picture past the cap is refused before it is read', () async {
    await expectLater(
      prepareImage(Uint8List(attachImageLimit + 1), 'huge.png'),
      throwsA(
        isA<AttachException>().having(
          (e) => e.message,
          'message',
          contains('bigger'),
        ),
      ),
    );
  });

  test('a message with pictures is image blocks ahead of the text', () {
    final img = AttachedImage(
      name: 'a.png',
      mediaType: 'image/png',
      bytes: Uint8List.fromList([1, 2, 3]),
    );
    final m = userMessage('what is this?', [img, img]);
    final content = (m['message'] as Map)['content'] as List;
    expect(content.length, 3);
    expect((content[0] as Map)['type'], 'image');
    expect(((content[0] as Map)['source'] as Map)['data'], 'AQID');
    expect(((content[0] as Map)['source'] as Map)['media_type'], 'image/png');
    expect(content[2], {'type': 'text', 'text': 'what is this?'});
    // Pictures alone are a message too.
    final only =
        (userMessage('  ', [img])['message'] as Map)['content'] as List;
    expect(only.length, 1);
    // No picture: the plain string every stand-in takes.
    expect((userMessage('hi', [])['message'] as Map)['content'], 'hi');
  });

  test('an upload is named by letters, digits and dots, in the project', () {
    expect(uploadFileName('my report (final).pdf'), 'my_report__final_.pdf');
    expect(uploadFileName('../../etc/passwd'), 'passwd');
    expect(uploadFileName(r'C:\x\y.txt'), 'y.txt');
    expect(uploadFileName('..'), 'upload');
    expect(uploadFolder('/srv/svc'), '/srv/svc/.jeansh/uploads');
    expect(uploadFolder('/srv/svc/'), '/srv/svc/.jeansh/uploads');
    expect(humanSize(830), '830 B');
    expect(humanSize(1536), '1.5 KB');
    expect(humanSize(3 * 1024 * 1024), '3.0 MB');
  });

  test('two uploads at one moment are named apart', () {
    final now = DateTime(2030);
    final first = uploadStamp(now);
    final second = uploadStamp(now);
    final earlier = uploadStamp(now.subtract(const Duration(seconds: 1)));
    expect({first, second, earlier}, hasLength(3));
    expect(first, now.millisecondsSinceEpoch.toRadixString(36));
    expect(first, matches(r'^[0-9a-z]+$'));
  });

  group('@ in the text', () {
    test('it opens at an @ that starts the text or follows a space', () {
      expect(mentionAt('@ma', 3)?.query, 'ma');
      expect(mentionAt('look at @src/ma', 15)?.query, 'src/ma');
      expect(mentionAt('look at @src/ma', 15)?.start, 8);
      expect(mentionAt('mail me@host', 12), isNull, reason: 'an address');
      expect(mentionAt('@src and more', 13), isNull, reason: 'a space after');
      expect(mentionAt('', 0), isNull);
      expect(mentionAt('abc', 3), isNull);
    });

    test('a file is followed by a space, a folder is left open', () {
      const v = TextEditingValue(
        text: 'see @ma now',
        selection: TextSelection.collapsed(offset: 7),
      );
      final m = mentionAt(v.text, 7)!;
      final file = applyMention(v, m, 'src/main.dart');
      expect(file.text, 'see @src/main.dart  now');
      expect(file.selection.baseOffset, 'see @src/main.dart '.length);
      final dir = applyMention(v, m, 'src/');
      expect(dir.text, 'see @src/ now');
      expect(dir.selection.baseOffset, 'see @src/'.length);
      expect(
        applyMention(v, m, 'my dir/a b.txt').text,
        contains('@"my dir/a b.txt"'),
      );
    });

    test('the list is read, ranked and cut', () {
      final all = ProjectFiles.parse(
        'README.md\nlib/\nlib/main.dart\nlib/src/\nlib/src/domain.dart\n'
        'docs/\ndocs/main-notes.md\n...TRUNCATED\n',
      );
      expect(all.truncated, isTrue);
      expect(all.paths.length, 7);
      // Names that start with the query come first.
      expect(all.matching('ma').first, 'lib/main.dart');
      expect(all.matching('ma'), contains('docs/main-notes.md'));
      expect(all.matching('DOM').first, 'lib/src/domain.dart');
      // A path part matches.
      expect(all.matching('src/dom'), ['lib/src/domain.dart']);
      expect(all.matching('zzz'), isEmpty);
      // Nothing typed: the top of the tree.
      expect(all.matching(''), ['README.md', 'lib/', 'docs/']);
      expect(all.matching('', limit: 2).length, 2);
    });
  });
}
