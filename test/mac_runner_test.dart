import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The Mac runner's Swift, comments left out.
String _runner() =>
    Directory('macos/Runner')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.swift'))
        .expand((file) => file.readAsLinesSync())
        .where((line) => !line.trimLeft().startsWith('//'))
        .join('\n');

void main() {
  // #1293: the engine looks for its ICU data beside the class of the project
  // it is given. Beside a class of the app's there is none, and every paragraph
  // loses its line breaks and text boxes: chat and the editor could not select
  // or copy. No test run off a Mac can see that, so the cause is what is held.
  test('the Mac runner subclasses no FlutterDartProject', () {
    expect(_runner(), isNot(matches(RegExp(r':\s*FlutterDartProject\b'))));
  });

  test('both places that start an engine turn wide colour off first', () {
    expect('_ = WideColour.off'.allMatches(_runner()), hasLength(2));
  });
}
