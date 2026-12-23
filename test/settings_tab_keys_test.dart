import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';

void main() {
  testWidgets('the Settings tab takes Ctrl+F and Escape again after another '
      'tab showed', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'sshbox.telemetry.notice': true});
    final secrets = InMemorySecretStore();
    final sessions = SessionManager();
    addTearDown(sessions.closeAll);
    await tester.pumpWidget(
      MaterialApp(
        home: TabsShell(
          repository: HostRepository(secrets),
          secrets: secrets,
          sessions: sessions,
          onOpenHost: (_) async {},
        ),
      ),
    );
    final search = find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.hintText == 'Search settings',
    );
    bool focused() => tester.widget<TextField>(search).focusNode!.hasFocus;
    Future<void> pressFind() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    sessions.showPage(AppPage.settings, select: true);
    await tester.pumpAndSettle();
    await pressFind();
    expect(focused(), isTrue);

    // Away to Hosts and back.
    sessions.select(null);
    await tester.pumpAndSettle();
    sessions.showPage(AppPage.settings, select: true);
    await tester.pumpAndSettle();
    await pressFind();
    expect(focused(), isTrue);

    await tester.enterText(search, 'font');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
  });
}
