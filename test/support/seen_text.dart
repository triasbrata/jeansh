import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// What can be read in [field]: what it draws, apart from a hidden marker's
/// zero width spaces and characters of next to no size.
String seenText(WidgetTester tester, Finder field) {
  final out = StringBuffer();
  tester.state<EditableTextState>(field).renderEditable.text!.visitChildren((
    span,
  ) {
    if (span is TextSpan && (span.style?.fontSize ?? 1) >= 1) {
      out.write(span.text ?? '');
    }
    return true;
  });
  return out.toString().replaceAll('\u200B', '');
}
