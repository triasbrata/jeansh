import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Google Play's limits on the three texts, in the order the files hold them:
/// app name, short description, full description. tool/store_listing.py, which
/// sends them, reads the files the same way.
const _limits = [30, 80, 4000];

void main() {
  for (final path in ['store/STORE_LISTING.md', 'store/STORE_LISTING.id.md']) {
    test('$path fits Play and says Wren', () {
      final texts = File(path)
          .readAsStringSync()
          .split(RegExp(r'^## .*$', multiLine: true))
          .skip(1)
          .map((t) => t.trim())
          .toList();
      expect(texts, hasLength(_limits.length));
      for (final (i, text) in texts.indexed) {
        // Characters, not UTF-16 units.
        expect(text.runes.length, inInclusiveRange(1, _limits[i]),
            reason: 'section ${i + 1}');
        expect(text, isNot(contains('Jeansh')), reason: 'section ${i + 1}');
      }
      expect(texts.first, startsWith('Wren'));
    });
  }

  for (final path in ['store/RELEASE_NOTES.md', 'store/RELEASE_NOTES.id.md']) {
    test('$path: "What\'s new" fits Play and says Wren', () {
      final whatsNew = File(path)
          .readAsLinesSync()
          .where((line) => line.startsWith('> '))
          .map((line) => line.substring(2))
          .join('\n');
      expect(whatsNew.runes.length, inInclusiveRange(1, 500));
      expect(whatsNew, startsWith('Wren'));
      expect(whatsNew, isNot(contains('Jeansh')));
    });
  }
}
