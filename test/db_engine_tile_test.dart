import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/ui/db_editor_page.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/tui.dart';

class _NoSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String? value) async {}
  @override
  Future<void> purgeHost(String hostId) async {}
}

void main() {
  // The real font: the test one is as wide as it is tall, and cuts everything.
  setUpAll(() async {
    final inter = FontLoader('Inter');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      final bytes = File('assets/fonts/inter/Inter-$weight.ttf');
      inter.addFont(
        Future.value(ByteData.sublistView(bytes.readAsBytesSync())),
      );
    }
    await inter.load();
  });

  testWidgets(
    "v2's add dialog shows what each engine connects through, whole",
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        MaterialApp(
          theme: jeanshTheme(appTheme.value.scheme.palette(Brightness.dark)),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => editDatabase(
                context,
                hosts: const [],
                secrets: _NoSecrets(),
                style: DbEditorStyle.dialog,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final lines = find.text('direct or via SSH host');
      expect(lines, findsWidgets);
      for (final line in lines.evaluate()) {
        final paragraph = line.renderObject! as RenderParagraph;
        expect(paragraph.didExceedMaxLines, isFalse);
      }
    },
  );
}
