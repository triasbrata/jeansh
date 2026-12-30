import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// What can be read in [field]: what it draws, a hidden marker's zero width
/// spaces apart.
String seenText(WidgetTester tester, Finder field) => tester
    .state<EditableTextState>(field)
    .renderEditable
    .text!
    .toPlainText()
    .replaceAll('\u200B', '');
