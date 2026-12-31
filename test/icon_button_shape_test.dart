// #1264: a plain IconButton lights up in the design's rounded square, of one
// size whatever the button asks for, and the theme's other boxes have the
// design's corners too.
// #1351: its icon is the size and grey of the shared TuiIconButton's beside it.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/terminal_schemes.dart';
import 'package:sshbox/src/ui/tui.dart';

const _corners = RoundedRectangleBorder(borderRadius: TermulButtons.radius);

/// The ground [button] is painted on, hover, press and focus alike.
Finder _ground(Finder button) =>
    find.descendant(of: button, matching: find.byType(Material));

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  Brightness brightness = Brightness.dark,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(termulPaletteOf(null, brightness)),
      home: Scaffold(body: Center(child: child)),
    ),
  );
  await tester.pumpAndSettle();
}

final _buttons = <String, Widget>{
  'plain': IconButton(onPressed: () {}, icon: const Icon(Icons.add)),
  'compact': IconButton(
    visualDensity: VisualDensity.compact,
    onPressed: () {},
    icon: const Icon(Icons.add),
  ),
  'compact, small icon, no padding': IconButton(
    visualDensity: VisualDensity.compact,
    padding: EdgeInsets.zero,
    iconSize: 16,
    onPressed: () {},
    icon: const Icon(Icons.add),
  ),
  'filled': IconButton.filled(onPressed: () {}, icon: const Icon(Icons.add)),
  'disabled': const IconButton(onPressed: null, icon: Icon(Icons.add)),
};

/// What the icon in [button] is drawn as: its glyph's size and ink.
({Size size, Color colour}) _icon(WidgetTester tester, Finder button) {
  final icon = find.descendant(of: button, matching: find.byType(Icon));
  final glyph = tester.widget<RichText>(
    find.descendant(of: icon, matching: find.byType(RichText)),
  );
  return (size: tester.getSize(icon), colour: glyph.text.style!.color!);
}

Widget _shared({bool? selected}) => TuiIconButton(
  icon: '+',
  data: Icons.add,
  tooltip: 'shared',
  selected: selected,
  onPressed: () {},
);

IconButton _plain({bool? selected}) => IconButton(
  isSelected: selected,
  onPressed: () {},
  icon: const Icon(Icons.add),
);

/// Every place that hands an IconButton a look of its own over the theme's.
final _places = <String, Widget Function()>{
  'the page': _plain,
  "a page's bar": () => TuiAppBar(actions: [_plain()]),
  "a Material bar's action": () => AppBar(actions: [_plain()]),
  "a Material bar's leading": () => AppBar(leading: _plain()),
  "a field's button": () => SizedBox(
    width: 300,
    child: TuiField(
      label: 'Password',
      controller: TextEditingController(),
      suffix: _plain(),
    ),
  ),
};

void main() {
  for (final platform in [TargetPlatform.macOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      testWidgets('an IconButton draws its icon as TuiIconButton does on '
          '${platform.name}, ${brightness.name}', (tester) async {
        await _pump(tester, _shared(), brightness: brightness);
        final shared = _icon(tester, find.byType(TuiIconButton));
        expect(shared.size, const Size.square(TermulButtons.icon));

        for (final MapEntry(key: place, value: build) in _places.entries) {
          await _pump(tester, build(), brightness: brightness);
          expect(_icon(tester, find.byType(IconButton)), shared, reason: place);
        }

        // On and off, each as the shared one.
        for (final on in [false, true]) {
          await _pump(tester, _shared(selected: on), brightness: brightness);
          final said = _icon(tester, find.byType(TuiIconButton));
          await _pump(tester, _plain(selected: on), brightness: brightness);
          expect(_icon(tester, find.byType(IconButton)), said, reason: '$on');
        }
        await _pump(tester, _plain(selected: true), brightness: brightness);
        expect(
          _icon(tester, find.byType(IconButton)).colour,
          isNot(shared.colour),
          reason: 'on still shows',
        );
      }, variant: TargetPlatformVariant.only(platform));
    }
  }

  testWidgets('a tonal button\'s icon reads on its fill in every theme', (
    tester,
  ) async {
    for (final scheme in terminalSchemes) {
      for (final brightness in Brightness.values) {
        for (final on in [false, true]) {
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey('${scheme.name} $brightness $on'),
              theme: jeanshTheme(scheme.palette(brightness)),
              home: Scaffold(
                body: IconButton.filledTonal(
                  isSelected: on,
                  onPressed: () {},
                  icon: const Icon(Icons.add),
                ),
              ),
            ),
          );
          final button = find.byType(IconButton);
          final fill = tester.widget<Material>(_ground(button)).color!;
          expect(
            tuiContrast(_icon(tester, button).colour, fill),
            greaterThanOrEqualTo(4.5),
            reason: '${scheme.name} $brightness, on: $on',
          );
        }
      }
    }
  });

  for (final platform in [TargetPlatform.linux, TargetPlatform.android]) {
    final side = platform == TargetPlatform.linux
        ? TermulButtons.square
        : TermulButtons.phoneSquare;

    testWidgets(
      'every icon button has one rounded ground on ${platform.name}',
      (tester) async {
        for (final MapEntry(key: name, value: button) in _buttons.entries) {
          await _pump(tester, button);
          final ground = _ground(find.byType(IconButton));
          expect(tester.getSize(ground), Size(side, side), reason: name);
          expect(
            tester.getCenter(find.byIcon(Icons.add)),
            tester.getCenter(ground),
            reason: '$name: the icon is in the middle',
          );
          final material = tester.widget<Material>(ground);
          expect(
            (material.shape! as RoundedRectangleBorder).borderRadius,
            TermulButtons.radius,
            reason: name,
          );
          // The hover, pressed and focus washes are cut to the same corners.
          final ink = tester.widget<InkWell>(
            find.descendant(of: ground, matching: find.byType(InkWell)),
          );
          expect(
            (ink.customBorder! as RoundedRectangleBorder).borderRadius,
            TermulButtons.radius,
            reason: name,
          );
        }
        if (platform == TargetPlatform.android) {
          await _pump(tester, _buttons['plain']!);
          expect(
            tester.getSize(find.byType(IconButton)).shortestSide,
            greaterThanOrEqualTo(kMinInteractiveDimension),
            reason: 'a finger keeps its tap target',
          );
        }
      },
      variant: TargetPlatformVariant.only(platform),
    );

    for (final brightness in Brightness.values) {
      testWidgets("a field's button keeps the ground on ${platform.name}, "
          '${brightness.name}', (tester) async {
        await _pump(
          tester,
          SizedBox(
            width: 300,
            child: TuiField(
              label: 'Password',
              controller: TextEditingController(),
              suffix: IconButton(
                onPressed: () {},
                icon: const Icon(Icons.visibility),
              ),
            ),
          ),
          brightness: brightness,
        );
        final ground = _ground(find.byType(IconButton));
        expect(tester.getSize(ground), Size(side, side));
        final field = tester.getRect(find.byType(TextField));
        expect(field.contains(tester.getRect(ground).topLeft), isTrue);
        expect(field.contains(tester.getRect(ground).bottomRight), isTrue);
        expect(tester.getCenter(ground).dy, field.center.dy);
      }, variant: TargetPlatformVariant.only(platform));
    }
  }

  test("the theme's other boxes have the design's corners", () {
    final theme = jeanshTheme(TermulPalette.paper);
    BorderRadiusGeometry of(ShapeBorder? shape) =>
        (shape! as RoundedRectangleBorder).borderRadius;
    for (final style in [
      theme.filledButtonTheme.style,
      theme.textButtonTheme.style,
      theme.outlinedButtonTheme.style,
      theme.iconButtonTheme.style,
    ]) {
      expect(of(style!.shape!.resolve({})), _corners.borderRadius);
    }
    expect(of(theme.floatingActionButtonTheme.shape), TermulButtons.radius);
    expect(of(theme.chipTheme.shape), TermulInputs.badgeRadius);
    expect(of(theme.menuTheme.style!.shape!.resolve({})), TermulInputs.radius);
    expect(of(theme.popupMenuTheme.shape), TermulInputs.radius);
    expect(of(theme.cardTheme.shape), TermulCards.dialogRadius);
    expect(of(theme.dialogTheme.shape), TermulCards.dialogRadius);
    expect(of(theme.bottomSheetTheme.shape), TermulCards.sheetRadius);
    expect(of(theme.listTileTheme.shape), TermulInputs.radius);
    expect(of(theme.expansionTileTheme.shape), TermulInputs.radius);
    expect(of(theme.expansionTileTheme.collapsedShape), TermulInputs.radius);
    expect(of(theme.checkboxTheme.shape), TermulInputs.checkRadius);
    expect(
      of(theme.drawerTheme.shape),
      const BorderRadius.horizontal(right: Radius.circular(14)),
    );
    expect(
      of(theme.drawerTheme.endShape),
      const BorderRadius.horizontal(left: Radius.circular(14)),
    );
  });

  test('only termul and the theme give an IconButton a shape', () {
    // What builds or styles an icon button; what is inside its brackets must
    // name no shape. `shape: BoxShape.circle` is a decoration's, not the
    // button's.
    final opens = RegExp(
      r'(IconButton(\.(filled|filledTonal|outlined|styleFrom))?|'
      r'IconButtonThemeData)\(',
    );
    final shape = RegExp(r'\bshape:(?!\s*BoxShape)');
    final offenders = <String>[];
    var seen = 0;
    for (final file in Directory('lib').listSync(recursive: true)) {
      final path = file.path.replaceAll(r'\', '/');
      if (file is! File || !path.endsWith('.dart')) continue;
      if (path.startsWith('lib/src/ui/termul/')) continue;
      if (path == 'lib/src/ui/tui.dart') continue;
      final source = file.readAsStringSync();
      for (final match in opens.allMatches(source)) {
        seen++;
        var depth = 1;
        var end = match.end;
        while (end < source.length && depth > 0) {
          if (source[end] == '(') depth++;
          if (source[end] == ')') depth--;
          end++;
        }
        if (shape.hasMatch(source.substring(match.end, end))) {
          final line = source.substring(0, match.start).split('\n').length;
          offenders.add('$path:$line');
        }
      }
    }
    expect(seen, greaterThan(100), reason: 'the scan reads the buttons');
    expect(
      offenders,
      isEmpty,
      reason: "an IconButton's shape is the theme's (lib/src/ui/tui.dart)",
    );
  });
}
