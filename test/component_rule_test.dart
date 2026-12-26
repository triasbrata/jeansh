// The "Components only" rule of CLAUDE.md, held by a ratchet (#1026): each
// file of lib/src/ui outside termul/ holds exactly as much raw styling as
// component_rule_baseline.json records for it, and a file not listed there
// none at all. More is new debt; fewer must lower the record, or the slack
// would let it creep back.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _baselinePath = 'test/component_rule_baseline.json';

/// What a component or the theme decides, written out at a call site.
final _rawStyling = RegExp(
  r'\bColor\(\s*0x'
  r'|\bBorderRadius\s*\.\s*circular\b'
  r'|\bBoxDecoration\('
  r'|\bTextStyle\('
  r'|\b(?:Elevated|Text|Outlined|Filled)Button(?:\s*\.\s*\w+)?\('
  r'|\bDropdownButton',
);

final _commentLine = RegExp(r'^\s*//.*$', multiLine: true);

int countRawStyling(String source) =>
    _rawStyling.allMatches(source.replaceAll(_commentLine, '')).length;

/// The count of each file that has any.
Map<String, int> _scan() {
  final counts = <String, int>{};
  for (final file in Directory('lib/src/ui').listSync(recursive: true)) {
    final path = file.path.replaceAll(r'\', '/');
    if (file is! File || !path.endsWith('.dart')) continue;
    if (path.startsWith('lib/src/ui/termul/')) continue;
    final count = countRawStyling(file.readAsStringSync());
    if (count > 0) counts[path] = count;
  }
  return counts;
}

void main() {
  test('counts every kind of raw styling, comment lines apart', () {
    expect(
      countRawStyling('''
// TextStyle( in a comment
  /// BoxDecoration( in a doc comment
const a = TextStyle(color: Color(0xFF000000));
final b = BoxDecoration(borderRadius: BorderRadius.circular(4));
TextButton.icon(); FilledButton(); DropdownButtonFormField<int>();
'''),
      7,
    );
    expect(countRawStyling('TuiButton( DefaultTextStyle( TuiTextButton('), 0);
  });

  test('each file of lib/src/ui has the raw styling its baseline says', () {
    final baseline = (jsonDecode(File(_baselinePath).readAsStringSync()) as Map)
        .cast<String, int>();
    final now = _scan();

    final off = [
      for (final file in {...baseline.keys, ...now.keys}.toList()..sort())
        if ((now[file] ?? 0) > (baseline[file] ?? 0))
          '$file: ${now[file]}, baseline ${baseline[file] ?? 0}'
        else if ((now[file] ?? 0) < (baseline[file] ?? 0))
          'lower $file to ${now[file] ?? 0} in the baseline',
    ];
    expect(
      off,
      isEmpty,
      reason:
          'Raw styling differs from $_baselinePath. Above it: use a Tui* '
          'component or a shared widget, take looks from the theme, and add a '
          'missing look as a variant inside the component (CLAUDE.md, '
          '"Components only"). Below it: change the number there.',
    );
  });
}
