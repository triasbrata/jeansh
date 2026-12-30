// The "Components only" rule of CLAUDE.md, held by a ratchet (#1026): each
// file of lib/src/ui outside termul/ holds exactly as much raw styling as
// component_rule_baseline.json records for it, and a file not listed there
// none at all. More is new debt; fewer must lower the record, or the slack
// would let it creep back.
//
// The same for dialogs (#1161): termul's TuiDialog and TuiDialogFrame are the
// card, and the theme's scrim dims behind it.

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

/// A dialog of a file's own: Material's, which the theme draws square, or a
/// barrier of a colour other than the theme's scrim. A clear one is for what
/// floats without dimming.
final _oneOffDialog = RegExp(
  r'(?<![\w.])(?:Alert|Simple)?Dialog\('
  r'|\bbarrierColor\s*:(?!\s*(?:Colors\.transparent|TermulCards\.scrim\())',
);

/// Those still their own, none of them a form dialog of #1161. Never add to
/// this: lower or drop a number when its file moves to the frame.
const _oneOffDialogs = {
  // The import of sessions, and three viewers of files and pictures.
  'lib/src/ui/agent/agent_import.dart': 1,
  'lib/src/ui/agent/attachment_preview.dart': 2,
  'lib/src/ui/file_editor_page.dart': 1,
  'lib/src/ui/mermaid_view.dart': 1,
  // The launcher is being rebuilt (#1150); its palettes go with it.
  'lib/src/ui/agent/agent_launcher.dart': 2,
  'lib/src/ui/agent/agent_palette.dart': 2,
  'lib/src/ui/v2/palette.dart': 1,
};

int countRawStyling(String source) => _count(_rawStyling, source);

int _count(RegExp what, String source) =>
    what.allMatches(source.replaceAll(_commentLine, '')).length;

/// The count of each file under [root] that has any of [what].
Map<String, int> _scan(RegExp what, String root) {
  final counts = <String, int>{};
  for (final file in Directory(root).listSync(recursive: true)) {
    final path = file.path.replaceAll(r'\', '/');
    if (file is! File || !path.endsWith('.dart')) continue;
    if (path.startsWith('lib/src/ui/termul/')) continue;
    final count = _count(what, file.readAsStringSync());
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
    final now = _scan(_rawStyling, 'lib/src/ui');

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

  test('counts dialogs of their own and hand-made barriers', () {
    expect(
      _count(_oneOffDialog, '''
// Dialog( in a comment
Dialog(); AlertDialog(); SimpleDialog();
barrierColor: p.text.withValues(alpha: .35),
barrierColor: Colors.black26,
barrierColor:
    TermulCards.scrim(p),
barrierColor: Colors.transparent,
TuiDialog(); showDialog<int>(); Dialog.fullscreen(); _MyDialog();
'''),
      5,
    );
  });

  test('no file outside termul/ draws a dialog of its own', () {
    expect(
      _scan(_oneOffDialog, 'lib/src'),
      _oneOffDialogs,
      reason:
          'Use TuiDialog or TuiDialogFrame, and pass no barrierColor: the '
          'theme dims with TermulCards.scrim.',
    );
  });
}
