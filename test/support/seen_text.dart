import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/termul/tui_text.dart';

/// What can be read in [field]: its text, a hidden marker's apart.
String seenText(WidgetTester tester, Finder field) {
  final out = StringBuffer();
  tester.state<EditableTextState>(field).renderEditable.text!.visitChildren((
    span,
  ) {
    if (span is TextSpan && span.style?.fontSize != tuiUnseenText.fontSize) {
      out.write(span.text ?? '');
    }
    return true;
  });
  return out.toString();
}
