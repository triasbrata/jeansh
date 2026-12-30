// The boxes of the host and the database dialogs have a field's corners
// (#1251): the engine tiles, the Key box, which is also as high as the
// dropdowns beside it, and the notes and chips among the fields. The radii are
// the tokens', on a desktop and on a phone, dark and light.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/data/ssh_keygen.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/ui/db_editor_page.dart';
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/key_tools.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'support/dialog_frame.dart';

const _box = HostProfile(
  id: 'box',
  label: 'box',
  host: '10.0.0.5',
  username: 'me',
);

/// A page in [palette]'s theme, the app's own, on a window of [size].
Future<BuildContext> _page(
  WidgetTester tester,
  TermulPalette palette, {
  Size size = const Size(1200, 900),
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  late BuildContext page;
  await tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(palette),
      home: Scaffold(
        body: Builder(
          builder: (context) {
            page = context;
            return const SizedBox.expand();
          },
        ),
      ),
    ),
  );
  return page;
}

Future<void> _tap(WidgetTester tester, Finder found) async {
  await tester.ensureVisible(found);
  await tester.pumpAndSettle();
  await tester.tap(found);
  await tester.pumpAndSettle();
}

/// The first box drawn with corners or an edge inside [within], itself
/// included.
BoxDecoration _box0(WidgetTester tester, Finder within) => tester
    .widgetList<DecoratedBox>(
      find.descendant(
        of: within,
        matching: find.byType(DecoratedBox),
        matchRoot: true,
      ),
    )
    .map((box) => box.decoration)
    .whereType<BoxDecoration>()
    .first;

/// The closed box of the dropdown that shows [value].
Finder _dropdown(String value) => find.ancestor(
  of: find.text(value),
  matching: find.byType(AnimatedContainer),
);

Finder _block(String text) =>
    find.ancestor(of: find.text(text), matching: find.byType(TuiBlock));

/// The [_box0] of the field labelled [label], as its own theme draws it.
BorderRadius _fieldCorners(WidgetTester tester, String label) {
  final field = tester.widget<TextField>(
    find.descendant(
      of: find.widgetWithText(TuiField, label),
      matching: find.byType(TextField),
    ),
  );
  final edge = WidgetStateProperty.resolveAs<InputBorder>(
    field.decoration!.border!,
    <WidgetState>{},
  );
  return (edge as OutlineInputBorder).borderRadius;
}

void main() {
  for (final MapEntry(key: theme, value: palette) in dialogPalettes.entries) {
    testWidgets('add host, $theme: the Key box is a dropdown\'s', (
      tester,
    ) async {
      final page = await _page(tester, palette);
      showHostEditor(
        page,
        HostEditPage(
          repository: HostRepository(InMemorySecretStore()),
          secrets: InMemorySecretStore(),
        ),
      );
      await tester.pumpAndSettle();

      final key = _dropdown('Password');
      final environment = _dropdown('Dev');
      expect(_box0(tester, key).borderRadius, TermulInputs.radius);
      expect(_fieldCorners(tester, 'Name'), TermulInputs.radius);
      expect(tester.getSize(key).height, tester.getSize(environment).height);
      expect(tester.getSize(key).height, TermulInputs.height);
    });

    testWidgets('add host, $theme: the blocks of Sign-in are rounded', (
      tester,
    ) async {
      final page = await _page(tester, palette);
      showHostEditor(
        page,
        HostEditPage(
          repository: HostRepository(InMemorySecretStore()),
          secrets: InMemorySecretStore(),
          existing: _box.copyWith(authMethod: SshAuthMethod.tailscale),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, find.bySemanticsLabel('Sign-in tab'));
      expect(
        _box0(tester, _block('TAILSCALE SSH')).borderRadius,
        TermulInputs.radius,
      );
    });

    testWidgets('add database, $theme: tiles and notes are rounded', (
      tester,
    ) async {
      final page = await _page(tester, palette);
      editDatabase(
        page,
        hosts: const [_box],
        secrets: InMemorySecretStore(),
        style: DbEditorStyle.dialog,
      );
      await tester.pumpAndSettle();

      for (final kind in DbKind.values) {
        expect(
          _box0(
            tester,
            find.byKey(ValueKey('engine-${kind.name}')),
          ).borderRadius,
          TermulInputs.radius,
          reason: kind.label,
        );
      }

      // Production, which warns where agents may ask.
      await _tap(tester, _dropdown('None'));
      await _tap(tester, find.text('Production').last);
      await _tap(tester, find.bySemanticsLabel('Ask'));
      expect(
        _box0(
          tester,
          find.byKey(const ValueKey('ai-production-warning')),
        ).borderRadius,
        TermulInputs.radius,
      );

      await _tap(tester, find.text('+ Add column'));
      await tester.enterText(
        find.descendant(
          of: find.widgetWithText(TuiField, 'Column name'),
          matching: find.byType(TextField),
        ),
        'email',
      );
      await _tap(tester, find.widgetWithText(TuiButton, 'Add'));
      expect(
        _box0(tester, find.byKey(const ValueKey('mask-email'))).borderRadius,
        TermulInputs.radius,
      );
    });

    testWidgets('the public key, $theme: a card with a field\'s corners', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(palette),
          home: const Scaffold(
            body: PublicKeyPanel(
              info: PublicKeyInfo(
                line: 'ssh-ed25519 AAAA me@box',
                fingerprint: 'SHA256:abc',
                type: 'ssh-ed25519',
              ),
              fileName: 'id_ed25519.pub',
            ),
          ),
        ),
      );
      final card = _box0(tester, _block('Public key'));
      expect(card.borderRadius, TermulInputs.radius);
      expect(card.border, Border.all(color: palette.border));
    });

    testWidgets('a phone, $theme: the Key box of the sheet', (tester) async {
      final page = await _page(tester, palette, size: const Size(400, 900));
      showHostEditor(
        page,
        HostEditPage(
          repository: HostRepository(InMemorySecretStore()),
          secrets: InMemorySecretStore(),
        ),
      );
      await tester.pumpAndSettle();

      final key = _dropdown('Password');
      await tester.ensureVisible(key);
      expect(_box0(tester, key).borderRadius, TermulInputs.phoneRadius);
      expect(_fieldCorners(tester, 'Name'), TermulInputs.phoneRadius);
      expect(tester.getSize(key).height, TermulInputs.phoneHeight);
    });

    testWidgets('a phone, $theme: the same boxes take its field corners', (
      tester,
    ) async {
      final page = await _page(tester, palette, size: const Size(400, 900));
      editDatabase(
        page,
        hosts: const [_box],
        secrets: InMemorySecretStore(),
        style: DbEditorStyle.phone,
      );
      await tester.pumpAndSettle();

      expect(
        _box0(
          tester,
          find.byKey(const ValueKey('engine-postgres')),
        ).borderRadius,
        TermulInputs.phoneRadius,
      );
      expect(_fieldCorners(tester, 'Name'), TermulInputs.phoneRadius);
      await tester.ensureVisible(_dropdown('None'));
      expect(
        _box0(tester, _dropdown('None')).borderRadius,
        TermulInputs.phoneRadius,
      );
    });
  }
}
