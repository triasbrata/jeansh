// The form dialogs that used to draw a Material Dialog of their own (#1161):
// each is the shared card on the theme's scrim, dark and light, and keeps its
// title and buttons while its body scrolls. The connect dialogs are in
// connect_sheet_test.dart, Database access in ade_databases_test.dart and the
// Agent mode setup in v2_workspace_setup_test.dart.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/ai/db_identity.dart';
import 'package:sshbox/src/db/safety/safety_settings.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/ui/agent/db_add_connection.dart';
import 'package:sshbox/src/ui/db_editor_page.dart';
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/key_tools.dart';
import 'package:sshbox/src/ui/mongo/mongo_doc_editor.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/palette.dart';

import 'support/dialog_frame.dart';

const _box = HostProfile(
  id: 'box',
  label: 'box',
  host: '10.0.0.5',
  username: 'me',
);

/// A page in [palette]'s theme, the app's own, in a window of [size].
Future<BuildContext> _page(
  WidgetTester tester,
  TermulPalette palette, {
  Size size = const Size(1200, 900),
  Widget? home,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  BuildContext? page;
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(palette),
      home:
          home ??
          Scaffold(
            body: Builder(
              builder: (context) {
                page = context;
                return const SizedBox.expand();
              },
            ),
          ),
    ),
  );
  return page ?? tester.element(find.byType(MaterialApp));
}

Finder _label(String label) => find.bySemanticsLabel(label);

/// Each dialog: how it opens, what stays while it scrolls, and a window too
/// short for it.
final _dialogs =
    <
      ({
        String name,
        void Function(BuildContext page) open,
        List<Finder> Function() stays,
        double short,
      })
    >[
      (
        name: 'add host',
        open: (page) => showHostEditor(
          page,
          HostEditPage(
            repository: HostRepository(InMemorySecretStore()),
            secrets: InMemorySecretStore(),
          ),
        ),
        stays: () => [_label('Cancel'), _label('Save host')],
        short: 360,
      ),
      (
        name: 'add database',
        open: (page) => editDatabase(
          page,
          hosts: const [_box],
          secrets: InMemorySecretStore(),
          style: DbEditorStyle.dialog,
        ),
        stays: () => [
          find.text('Add database'),
          _label('Cancel'),
          _label('Save'),
        ],
        short: 480,
      ),
      (
        name: 'add connection',
        open: (page) => showDialog<void>(
          context: page,
          builder: (_) => const DbAddConnection(
            grant: DbGrant(
              fp: 'f',
              name: 'orders',
              engine: 'PostgreSQL',
              env: DbEnvironment.development,
              host: 'db',
              port: 5432,
              database: 'shop',
              user: 'me',
            ),
            kind: 'PostgreSQL',
            host: 'box',
            phone: false,
            through: [_box],
            initialThrough: 'box',
          ),
        ),
        stays: () => [find.text('Add connection'), _label('Save & allow')],
        short: 320,
      ),
      (
        name: 'mongo document',
        open: (page) => showMongoDocEditor(
          page,
          doc: {for (var i = 0; i < 8; i++) 'field$i': i},
          isNew: false,
        ),
        stays: () => [
          find.text('EDIT DOCUMENT'),
          _label('Cancel'),
          _label('Apply'),
        ],
        short: 420,
      ),
      (
        name: 'generate key',
        open: showKeyGenerator,
        stays: () => [
          find.text('Generate SSH key'),
          _label('Cancel'),
          _label('Generate'),
        ],
        short: 420,
      ),
      (
        name: 'key of another host',
        open: (page) => showKeyHostPicker(page, [
          for (var i = 0; i < 20; i++)
            (hostId: '$i', name: 'host$i', detail: 'me@10.0.0.$i'),
        ]),
        stays: () => [
          find.text('Use the key of another host'),
          _label('Cancel'),
        ],
        short: 420,
      ),
    ];

void main() {
  for (final MapEntry(key: theme, value: palette) in dialogPalettes.entries) {
    for (final dialog in _dialogs) {
      testWidgets('${dialog.name}, $theme: the card on the scrim', (
        tester,
      ) async {
        final page = await _page(tester, palette);
        dialog.open(page);
        await tester.pumpAndSettle();
        expectDialogCard(tester, palette);
      });
    }

    testWidgets('go to line, $theme: the card on the scrim', (tester) async {
      final page = await _page(tester, palette);
      showTuiGoToLineDialog(page);
      await tester.pumpAndSettle();
      expect(
        tester.widget<ModalBarrier>(find.byType(ModalBarrier).last).color,
        TermulCards.scrim(palette),
      );
    });

    testWidgets('the command palette, $theme: the shared corners, search box, '
        'key cap and headings on the scrim (#1365)', (tester) async {
      final page = await _page(tester, palette);
      var went = 0;
      showPalette(
        page,
        groups: (_) => [
          (
            title: 'Commands',
            entries: [
              (
                label: 'Settings',
                detail: '',
                icon: Icons.settings,
                run: () => went++,
              ),
            ],
          ),
        ],
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<ModalBarrier>(find.byType(ModalBarrier).last).color,
        TermulCards.scrim(palette),
      );
      final shape =
          tester.widget<Dialog>(find.byKey(paletteKey)).shape!
              as RoundedRectangleBorder;
      expect(shape.borderRadius, TermulCards.dialogRadius);

      // The large search box, which has the keyboard.
      final box = tester.widget<TuiSearchBox>(find.byType(TuiSearchBox));
      expect(box.large, isTrue);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.style!.fontSize, 15);
      expect(field.decoration!.hintStyle!.fontSize, 15);
      expect(field.autocorrect, isFalse);
      expect(box.focusNode.hasFocus, isTrue);

      expect(
        find.descendant(of: _label('Close'), matching: find.byType(TuiKeyHint)),
        findsOneWidget,
      );
      final heading = tester.widget<TuiSectionLabel>(
        find.byType(TuiSectionLabel),
      );
      expect((heading.title, heading.caps), ('Commands', true));

      // Enter in the box goes where the lit line says.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(went, 1);
      expect(find.byKey(paletteKey), findsNothing);
    });

    testWidgets('a search box that is not large, $theme: 13 px words and a '
        '12 px hint, and no keyboard of its own (#1365)', (tester) async {
      final controller = TextEditingController();
      final focus = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focus.dispose);
      await _page(
        tester,
        palette,
        home: Scaffold(
          body: TuiSearchBox(
            controller: controller,
            focusNode: focus,
            hint: 'Search files',
          ),
        ),
      );
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.style!.fontSize, 13);
      expect(field.decoration!.hintStyle!.fontSize, 12);
      expect(field.autocorrect, isTrue);
      expect(focus.hasFocus, isFalse);
      expect(
        tester.getSize(find.byType(TuiSearchBox)).height,
        TermulInputs.height,
      );
    });

    testWidgets('a custom key, $theme: the card on the scrim, and a short '
        'window scrolls all but its title and buttons', (tester) async {
      await _page(tester, palette, home: const KeyBarSettingsPage());
      await tester.ensureVisible(_label('Add key'));
      await tester.pumpAndSettle();
      await tester.tap(_label('Add key'));
      await tester.pumpAndSettle();
      await tester.tap(_label('Custom key…'));
      await tester.pumpAndSettle();
      expectDialogCard(tester, palette);

      tester.view.physicalSize = const Size(1200, 420);
      await tester.pumpAndSettle();
      await expectBodyScrolls(tester, [
        find.text('New custom key'),
        _label('Cancel'),
        _label('Clear'),
      ]);
    });
  }

  for (final dialog in _dialogs) {
    testWidgets('${dialog.name} scrolls its body in a short window', (
      tester,
    ) async {
      final page = await _page(
        tester,
        TermulPalette.mocha,
        size: Size(1200, dialog.short),
      );
      dialog.open(page);
      await tester.pumpAndSettle();
      await expectBodyScrolls(tester, dialog.stays());
    });
  }
}
