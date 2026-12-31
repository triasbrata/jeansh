// The "Components only" rule of CLAUDE.md, held by a ratchet (#1026): each
// file of lib/src/ui outside termul/ holds exactly as much raw styling as
// component_rule_baseline.json records for it, and a file not listed there
// none at all. More is new debt; fewer must lower the record, or the slack
// would let it creep back.
//
// The same for dialogs (#1161): termul's TuiDialog and TuiDialogFrame are the
// card, and the theme's scrim dims behind it.
//
// And for text fields and Material controls made by hand (#1350), which have
// no raw styling to count: the fields against the two lists here, the controls
// against component_rule_controls.json.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _baselinePath = 'test/component_rule_baseline.json';
const _controlsPath = 'test/component_rule_controls.json';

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
  // The palettes, which the launcher (#1150) takes the place of.
  'lib/src/ui/agent/agent_palette.dart': 2,
  'lib/src/ui/v2/palette.dart': 1,
};

/// A text field built at the call site.
final _textField = RegExp(
  r'\b(?:TextField|TextFormField|CupertinoTextField|EditableText)\(',
);

/// Allowed for good: text surfaces of their own, which no component is.
const _fieldsAllowed = {
  // The message box: it takes pictures and pastes, and Enter is its own.
  'lib/src/ui/chat_page.dart': 1,
  // The Markdown editor itself.
  'lib/src/ui/markdown_rich_editor.dart': 1,
  // The value editor: the key's whole value, filling its panel.
  'lib/src/ui/redis/redis_key_panel.dart': 1,
  // The two query editors: code, coloured as it is typed.
  'lib/src/ui/sql/sql_editor.dart': 2,
  // The address in the web tab's bar, read-only on a site of its own.
  'lib/src/ui/web_page.dart': 1,
};

/// Still to do: a debt, not a permission. This list may only get shorter:
/// lower or drop a number when its field moves to a component.
const _fieldsToDo = {
  'lib/src/ui/agent/agent_import.dart': 2,
  'lib/src/ui/agent/agent_palette.dart': 1,
  'lib/src/ui/agent/db_access_cards.dart': 1,
  'lib/src/ui/agent/db_add_connection.dart': 1,
  'lib/src/ui/chat_ask_card.dart': 1,
  'lib/src/ui/db_browser_page.dart': 1,
  'lib/src/ui/file_search_page.dart': 1,
  'lib/src/ui/git_diff_page.dart': 1,
  'lib/src/ui/sql/sql_editor.dart': 2,
  'lib/src/ui/sql/sql_export_dialog.dart': 1,
  'lib/src/ui/sql/sql_workspace.dart': 2,
  'lib/src/ui/sql/structure_dialogs.dart': 1,
  'lib/src/ui/v2/files_rows.dart': 1,
  'lib/src/ui/v2/palette.dart': 1,
};

/// Files built from the shared components alone (#1343): no box, ink, text
/// style or hand-made rule of their own, and no size, padding or radius
/// written as a number.
const _componentsOnly = ['lib/src/ui/v2/machine_picker.dart'];

final _ownLook = RegExp(
  r'(?<![\w.])(?:Container|DecoratedBox|Material|InkWell|InkResponse|Divider'
  r'|VerticalDivider|TextStyle)\('
  r'|\bfontSize\s*:'
  r'|\bBorderRadius\s*\.'
  r'|\bRadius\s*\.'
  r'|\bEdgeInsets\s*\.\s*\w+\(\s*(?:\w+\s*:\s*)?\d',
);

/// A Material control a shared component stands for. Its theme helper,
/// `IconButton.styleFrom`, is no control.
final _materialControl = RegExp(
  r'\b(?:IconButton|ListTile|RadioListTile|CheckboxListTile|SwitchListTile'
  r'|PopupMenuButton|CircularProgressIndicator|LinearProgressIndicator)\b'
  r'(?!\s*\.\s*styleFrom\b)',
);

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

Map<String, int> _numbers(String path) =>
    (jsonDecode(File(path).readAsStringSync()) as Map).cast<String, int>();

/// What differs between the files as they are and the numbers allowed them.
List<String> _off(Map<String, int> now, Map<String, int> allowed) => [
  for (final file in {...allowed.keys, ...now.keys}.toList()..sort())
    if ((now[file] ?? 0) > (allowed[file] ?? 0))
      '$file: ${now[file]}, allowed ${allowed[file] ?? 0}'
    else if ((now[file] ?? 0) < (allowed[file] ?? 0))
      'lower $file to ${now[file] ?? 0}',
];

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
    expect(
      _off(_scan(_rawStyling, 'lib/src/ui'), _numbers(_baselinePath)),
      isEmpty,
      reason:
          'Raw styling differs from $_baselinePath. Above it: use a Tui* '
          'component or a shared widget, take looks from the theme, and add a '
          'missing look as a variant inside the component (CLAUDE.md, '
          '"Components only"). Below it: change the number there.',
    );
  });

  test('counts text fields built by hand, comment lines apart', () {
    expect(
      _count(_textField, '''
// TextField( in a comment
TextField(); TextFormField(); CupertinoTextField(); EditableText();
TuiSearchBox(); TuiField(); _MyTextField(); SelectableText(); TextFieldTapRegion();
'''),
      4,
    );
  });

  test('each file of lib/src/ui has no more text fields than allowed', () {
    final allowed = {..._fieldsAllowed};
    for (final MapEntry(:key, :value) in _fieldsToDo.entries) {
      allowed[key] = (allowed[key] ?? 0) + value;
    }
    expect(
      _off(_scan(_textField, 'lib/src/ui'), allowed),
      isEmpty,
      reason:
          'A search field is TuiSearchBox, a form field TuiField (CLAUDE.md, '
          '"Components only"). Above the number: use one of them, or add the '
          'look it lacks inside it. Below it: change the number in this test.',
    );
  });

  test('counts Material controls, the theme helper apart', () {
    expect(
      _count(_materialControl, '''
// IconButton( in a comment
IconButton(); IconButton.filled(); ListTile(); RadioListTile<int>();
CheckboxListTile(); SwitchListTile.adaptive(); PopupMenuButton<String>();
CircularProgressIndicator(); LinearProgressIndicator();
IconButton.styleFrom(); TuiIconButton(); IconButtonTheme(); ListTileTheme();
'''),
      9,
    );
  });

  test('each file of lib/src/ui has the Material controls its record says', () {
    expect(
      _off(_scan(_materialControl, 'lib/src/ui'), _numbers(_controlsPath)),
      isEmpty,
      reason:
          'An icon button is TuiIconButton, a row SidebarRow, a menu '
          'TuiMenuButton, a switch or a tick TuiSwitch or TuiCheckRow, a wait '
          'TuiSpinner or TuiProgressBar (CLAUDE.md, "Components only"). Above '
          'the number in $_controlsPath: use one of them. Below it: change the '
          'number there.',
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

  test('counts the looks a components-only file would make of its own', () {
    expect(
      _count(_ownLook, '''
// Container( in a comment
Container(); DecoratedBox(); Material(); InkWell(); InkResponse(); Divider();
VerticalDivider(); TextStyle(); copyWith(fontSize: 13); BorderRadius.circular(8);
Radius.circular(8); EdgeInsets.all(12); EdgeInsets.fromLTRB(8, 12, 8, 8);
EdgeInsets.symmetric(horizontal: 10);
TuiDivider(); TuiMenuRow(); EdgeInsets.all(TuiMenuRow.inset); TermulInputs.radius;
'''),
      14,
    );
  });

  test('the components-only files make no look of their own', () {
    for (final file in _componentsOnly) {
      expect(
        _count(_ownLook, File(file).readAsStringSync()),
        0,
        reason:
            '$file is built from the shared components: a missing look goes '
            'into lib/src/ui/termul/ (CLAUDE.md, "Components only").',
      );
    }
  });
}
