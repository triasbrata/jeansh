import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/tui.dart';

void main() {
  String clipboardText = '';

  void mockClipboard(WidgetTester tester, {String initial = ''}) {
    clipboardText = initial;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        switch (call.method) {
          case 'Clipboard.setData':
            clipboardText =
                (call.arguments as Map<Object?, Object?>)['text'] as String? ??
                '';
            return null;
          case 'Clipboard.getData':
            return clipboardText.isEmpty
                ? null
                : <String, Object?>{'text': clipboardText};
          case 'Clipboard.hasStrings':
            return <String, Object?>{'value': clipboardText.isNotEmpty};
          default:
            return null;
        }
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
  }

  Future<TextEditingController> pumpField(
    WidgetTester tester, {
    String text = '',
    bool readOnly = false,
    bool obscureText = false,
    bool useTuiField = false,
    bool useSearchBox = false,
    Size size = const Size(800, 600),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = TextEditingController(text: text);
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        builder: (context, child) => TuiToastHost(child: child!),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: useTuiField
                ? TuiField(
                    label: 'Field',
                    controller: controller,
                    focusNode: focus,
                    obscure: obscureText,
                    readOnly: readOnly,
                  )
                : useSearchBox
                ? TuiSearchBox(
                    controller: controller,
                    focusNode: focus,
                    hint: 'Search',
                  )
                : TuiInput(
                    controller: controller,
                    focusNode: focus,
                    readOnly: readOnly,
                    obscureText: obscureText,
                  ),
          ),
        ),
      ),
    );
    return controller;
  }

  Future<void> rightClick(WidgetTester tester, Offset at) async {
    await tester.tapAt(
      at,
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
  }

  TuiMenuRow row(WidgetTester tester, String label) =>
      tester.widget<TuiMenuRow>(
        find.ancestor(of: find.text(label), matching: find.byType(TuiMenuRow)),
      );

  bool touchEnabled(WidgetTester tester, String label) {
    final semantics = tester.widget<Semantics>(
      find
          .ancestor(
            of: find.text(label),
            matching: find.byWidgetPredicate(
              (w) => w is Semantics && w.properties.button == true,
            ),
          )
          .first,
    );
    return semantics.properties.enabled ?? false;
  }

  group('desktop menu on TuiInput', () {
    for (final (platform, prefix) in [
      (TargetPlatform.macOS, '⌘'),
      (TargetPlatform.linux, 'Ctrl+'),
    ]) {
      testWidgets(
        'selected text shows Cut, Copy, Paste, Select all with $prefix shortcuts',
        (tester) async {
          mockClipboard(tester, initial: 'clip');
          final c = await pumpField(tester, text: 'hello world');
          await tester.tap(find.byType(EditableText));
          await tester.pump();
          c.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
          await tester.pump();

          final pointer =
              tester.getTopLeft(find.byType(EditableText)) +
              const Offset(24, 8);
          await rightClick(tester, pointer);

          expect(find.byType(TuiTextMenu), findsOneWidget);
          expect(find.byType(DesktopTextSelectionToolbar), findsNothing);
          for (final (label, key) in [
            ('Cut', '${prefix}X'),
            ('Copy', '${prefix}C'),
            ('Paste', '${prefix}V'),
            ('Select all', '${prefix}A'),
          ]) {
            expect(row(tester, label).enabled, isTrue, reason: label);
            expect(row(tester, label).shortcut, key, reason: label);
          }

          // Copy works and closes the menu.
          await tester.tap(find.text('Copy'));
          await tester.pumpAndSettle();
          expect(clipboardText, 'hello');
          expect(find.byType(TuiTextMenu), findsNothing);

          // Select all selects everything.
          await rightClick(tester, pointer);
          await tester.tap(find.text('Select all'));
          await tester.pumpAndSettle();
          expect(
            c.selection,
            const TextSelection(baseOffset: 0, extentOffset: 11),
          );

          // Cut removes selection and copies to clipboard.
          c.selection = const TextSelection(baseOffset: 0, extentOffset: 6);
          await tester.pump();
          await rightClick(tester, pointer);
          await tester.tap(find.text('Cut'));
          await tester.pumpAndSettle();
          expect(c.text, 'world');
          expect(clipboardText, 'hello ');

          // Paste inserts clipboard text at the caret (macOS right-click past
          // the text moves the caret to the end without selecting the word).
          clipboardText = 'hi ';
          await rightClick(
            tester,
            platform == TargetPlatform.macOS
                ? tester.getCenter(find.byType(EditableText))
                : pointer,
          );
          await tester.tap(find.text('Paste'));
          await tester.pumpAndSettle();
          expect(
            c.text,
            platform == TargetPlatform.macOS ? 'worldhi ' : 'hi world',
          );
        },
        variant: TargetPlatformVariant.only(platform),
      );

      testWidgets(
        'right-click on empty field opens menu at pointer with Cut, Copy, '
        'Select all greyed out and Paste enabled',
        (tester) async {
          mockClipboard(tester);
          await pumpField(tester);

          final pointer = tester.getCenter(find.byType(EditableText));
          await rightClick(tester, pointer);

          expect(find.byType(TuiTextMenu), findsOneWidget);
          final panel = tester.getTopLeft(
            find
                .descendant(
                  of: find.byType(TuiTextMenu),
                  matching: find.byType(Material),
                )
                .first,
          );
          expect(panel.dx, moreOrLessEquals(pointer.dx, epsilon: 2));
          expect(panel.dy, moreOrLessEquals(pointer.dy, epsilon: 2));

          expect(row(tester, 'Cut').enabled, isFalse);
          expect(row(tester, 'Copy').enabled, isFalse);
          expect(row(tester, 'Paste').enabled, isTrue);
          expect(row(tester, 'Select all').enabled, isFalse);

          // Tapping a greyed-out entry does nothing and keeps the menu open.
          await tester.tap(find.text('Cut'));
          await tester.pumpAndSettle();
          expect(find.byType(TuiTextMenu), findsOneWidget);
        },
        variant: TargetPlatformVariant.only(platform),
      );
    }

    testWidgets('nothing selected in non-empty field greys out Cut and Copy', (
      tester,
    ) async {
      mockClipboard(tester);
      final c = await pumpField(tester, text: 'hello');
      await tester.tap(find.byType(EditableText));
      await tester.pump();
      c.selection = const TextSelection.collapsed(offset: 2);
      await tester.pump();

      await rightClick(tester, tester.getCenter(find.byType(EditableText)));

      expect(row(tester, 'Cut').enabled, isFalse);
      expect(row(tester, 'Copy').enabled, isFalse);
      expect(row(tester, 'Paste').enabled, isTrue);
      expect(row(tester, 'Select all').enabled, isTrue);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets(
      'read-only field greys out Cut and Paste while keeping Copy and Select all',
      (tester) async {
        mockClipboard(tester, initial: 'clip');
        final c = await pumpField(tester, text: 'hello world', readOnly: true);
        await tester.tap(find.byType(EditableText));
        await tester.pump();
        c.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
        await tester.pump();

        await rightClick(
          tester,
          tester.getTopLeft(find.byType(EditableText)) + const Offset(20, 8),
        );

        expect(row(tester, 'Cut').enabled, isFalse);
        expect(row(tester, 'Copy').enabled, isTrue);
        expect(row(tester, 'Paste').enabled, isFalse);
        expect(row(tester, 'Select all').enabled, isTrue);

        // Tapping disabled Paste leaves text unchanged and menu open.
        await tester.tap(find.text('Paste'));
        await tester.pumpAndSettle();
        expect(c.text, 'hello world');
        expect(find.byType(TuiTextMenu), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      'password/obscured field hides Cut and Copy while keeping Paste and Select all',
      (tester) async {
        mockClipboard(tester, initial: 'secret');
        final c = await pumpField(tester, text: 'hunter2', obscureText: true);
        await tester.tap(find.byType(EditableText));
        await tester.pump();
        c.selection = const TextSelection(baseOffset: 0, extentOffset: 7);
        await tester.pump();

        await rightClick(tester, tester.getCenter(find.byType(EditableText)));

        expect(find.text('Cut'), findsNothing);
        expect(find.text('Copy'), findsNothing);
        expect(row(tester, 'Paste').enabled, isTrue);
        expect(row(tester, 'Select all').enabled, isTrue);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('TuiField (obscure) and TuiSearchBox share TuiTextMenu', (
      tester,
    ) async {
      mockClipboard(tester, initial: 'pw');
      await pumpField(
        tester,
        text: 'hunter2',
        obscureText: true,
        useTuiField: true,
      );
      await rightClick(tester, tester.getCenter(find.byType(EditableText)));
      expect(find.byType(TuiTextMenu), findsOneWidget);
      expect(find.text('Cut'), findsNothing);
      expect(find.text('Copy'), findsNothing);
      expect(row(tester, 'Paste').enabled, isTrue);

      await pumpField(tester, text: 'query', useSearchBox: true);
      await rightClick(tester, tester.getCenter(find.byType(EditableText)));
      expect(find.byType(TuiTextMenu), findsOneWidget);
      expect(find.text('Ctrl+C'), findsOneWidget);
      expect(find.text('Ctrl+A'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  });

  group('phone menu on TuiInput', () {
    testWidgets('long press opens touch row without shortcuts, greying out disabled items '
        'and preserving system Share entry', (tester) async {
      mockClipboard(tester);
      final c = await pumpField(
        tester,
        text: 'hello world',
        size: const Size(390, 844),
      );
      await tester.longPressAt(
        tester.getTopLeft(find.byType(EditableText)) + const Offset(20, 8),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TuiTextMenu), findsOneWidget);
      expect(find.byType(TextSelectionToolbar), findsNothing);
      expect(find.textContaining('Ctrl+'), findsNothing);
      expect(find.textContaining('⌘'), findsNothing);

      expect(touchEnabled(tester, 'Cut'), isTrue);
      expect(touchEnabled(tester, 'Copy'), isTrue);
      expect(touchEnabled(tester, 'Paste'), isTrue);
      expect(touchEnabled(tester, 'Select all'), isTrue);
      expect(touchEnabled(tester, 'Share'), isTrue);

      // Collapse selection and long-press empty field: Cut/Copy/Select all
      // remain visible, greyed out.
      c.clear();
      await tester.pumpAndSettle();
      await tester.longPressAt(tester.getCenter(find.byType(EditableText)));
      await tester.pumpAndSettle();

      expect(touchEnabled(tester, 'Cut'), isFalse);
      expect(touchEnabled(tester, 'Copy'), isFalse);
      expect(touchEnabled(tester, 'Paste'), isTrue);
      expect(touchEnabled(tester, 'Select all'), isFalse);
      final cutOpacity = tester.widget<Opacity>(
        find.ancestor(of: find.text('Cut'), matching: find.byType(Opacity)),
      );
      expect(cutOpacity.opacity, TermulInputs.disabled);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets(
      'iOS preserves system Look up and Share entries when text is selected',
      (tester) async {
        mockClipboard(tester);
        final c = await pumpField(
          tester,
          text: 'hello world',
          size: const Size(390, 844),
        );
        await tester.tap(find.byType(EditableText));
        await tester.pump();
        c.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
        await tester.pump();
        final state = tester.state<EditableTextState>(
          find.byType(EditableText),
        );
        state.showToolbar();
        await tester.pumpAndSettle();

        expect(find.byType(TuiTextMenu), findsOneWidget);
        expect(find.text('Cut'), findsOneWidget);
        expect(find.text('Copy'), findsOneWidget);
        expect(find.text('Paste'), findsOneWidget);
        expect(find.text('Select all'), findsOneWidget);
        expect(find.text('Look up'), findsOneWidget);
        expect(find.text('Share'), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  });
}
