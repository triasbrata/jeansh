import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/files/transfers.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/termul/tui_progress.dart';
import 'package:sshbox/src/ui/transfers_page.dart';
import 'package:sshbox/src/ui/v2/home_list.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/phone_chrome.dart';
import 'package:sshbox/src/ui/v2/profile_bar.dart';
import 'package:sshbox/src/ui/v2/shell.dart';

/// The window's one transfer bar (#1131): at the foot of the sidebar, or of
/// the page where there is none.
void main() {
  final dock = find.byKey(const ValueKey('transfer-dock'));

  Finder inDock(Finder matching) =>
      find.descendant(of: dock, matching: matching);

  tearDown(() => transfers.clearFinished());

  Future<SessionManager> show(
    WidgetTester tester, {
    Size size = const Size(1200, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'sshbox.telemetry.notice': true,
      V2Shell.dockedKey: true,
    });
    profileStore.reset();
    await profileStore.load();
    addTearDown(profileStore.reset);
    final secrets = InMemorySecretStore();
    final repository = HostRepository(secrets);
    final sessions = SessionManager();
    addTearDown(sessions.closeAll);
    final tabs = TabsShellController();
    final home = HomeStore(
      connect: (_, _) async => null,
      connectUi: (_, _, _) async => null,
    );
    addTearDown(home.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: V2Shell(
          repository: repository,
          secrets: secrets,
          sessions: sessions,
          tabs: tabs,
          onOpenHost: (_) async {},
          onDeleteProfile: (_) async {},
          home: home,
          onOpenFile: (_, _, {line, highlight}) {},
          onOpenDiff: (_, _) {},
          onOpenAgent: (_, _) {},
          child: TabsShell(
            controller: tabs,
            repository: repository,
            secrets: secrets,
            sessions: sessions,
            onOpenHost: (_) async {},
          ),
        ),
      ),
    );
    await _settle(tester);
    return sessions;
  }

  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  }

  testWidgets('one upload stands above the profiles with its name, percent '
      'and ✕, and a screen reader hears them as one', (tester) async {
    final handle = tester.ensureSemantics();
    await show(tester);
    expect(dock, findsNothing);

    final job = _Job('notes.txt');
    await tester.pump();
    await job.report(tester, 45, 100);
    expect(inDock(find.text('notes.txt')), findsOneWidget);
    expect(inDock(find.text('45%')), findsOneWidget);
    expect(inDock(find.text('↑')), findsOneWidget);
    expect(inDock(find.byType(TuiProgressBar)), findsOneWidget);
    expect(
      find.bySemanticsLabel('Uploading notes.txt, 45 percent'),
      findsOneWidget,
    );
    final bar = tester.getRect(dock);
    expect(bar.right, lessThanOrEqualTo(V2Shell.width));
    expect(
      bar.bottom,
      lessThanOrEqualTo(tester.getRect(find.byType(ProfileDots)).top),
    );
    expect(
      tester.getRect(find.byType(HomeList)).bottom,
      lessThanOrEqualTo(bar.top),
      reason: 'the list shrinks, it is not covered',
    );

    await job.finish(tester);
    await tester.pump(const Duration(seconds: 4));
    await end(tester);
    handle.dispose();
  });

  testWidgets('several are counted with their total and no ✕; a press opens '
      'the Transfers page', (tester) async {
    await show(tester);
    final jobs = [
      _Job('a'),
      _Job('b'),
      _Job('c', direction: TransferDirection.download),
    ];
    await tester.pump();
    await jobs[0].report(tester, 10, 100);
    await jobs[1].report(tester, 20, 100);
    await jobs[2].report(tester, 60, 200);
    expect(inDock(find.text('3 transfers')), findsOneWidget);
    expect(inDock(find.text('22%')), findsOneWidget);
    expect(inDock(find.text('⇅')), findsOneWidget);
    expect(inDock(find.byType(TuiProgressBar)), findsOneWidget);
    expect(inDock(find.byTooltip('Cancel upload')), findsNothing);
    expect(inDock(find.byTooltip('Cancel download')), findsNothing);

    expect(find.byType(TransfersPage), findsNothing);
    await tester.tap(inDock(find.text('3 transfers')));
    await _settle(tester);
    expect(find.byType(TransfersPage), findsOneWidget);
    expect(dock, findsOneWidget, reason: 'the rows on the page hide nothing');

    for (final job in jobs) {
      await job.finish(tester);
    }
    await tester.pump(const Duration(seconds: 4));
    await end(tester);
  });

  testWidgets('a size not known has a bar with no percent, and what the '
      'transfer is doing', (tester) async {
    await show(tester);
    final job = _Job('site.zip', direction: TransferDirection.download);
    await tester.pump();
    job.transfer.setPhase('Compressing on the host');
    await tester.pump();
    expect(inDock(find.text('site.zip')), findsOneWidget);
    expect(inDock(find.text('Compressing on the host')), findsOneWidget);
    expect(inDock(find.textContaining('%')), findsNothing);
    expect(
      tester.widget<TuiProgressBar>(inDock(find.byType(TuiProgressBar))).value,
      isNull,
    );
    await job.finish(tester);
    await tester.pump(const Duration(seconds: 4));
    await end(tester);
  });

  testWidgets('done says so for three seconds, announced once, sidebar '
      'hidden and shown or not', (tester) async {
    await show(tester);
    tester.takeAnnouncements();
    final job = _Job('notes.txt');
    await tester.pump();
    await job.finish(tester);
    expect(inDock(find.text('Uploaded notes.txt')), findsOneWidget);
    expect(inDock(find.byType(TuiProgressBar)), findsNothing);
    await tester.tap(find.byTooltip('Hide sidebar'));
    await _settle(tester);
    expect(inDock(find.text('Uploaded notes.txt')), findsOneWidget);
    expect(
      [for (final said in tester.takeAnnouncements()) said.message],
      ['Uploaded notes.txt'],
    );
    await tester.pump(const Duration(seconds: 3));
    await _settle(tester);
    expect(dock, findsNothing);
    await end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a failure stays until dismissed or opened', (tester) async {
    await show(tester);
    tester.takeAnnouncements();
    final job = _Job('notes.txt');
    await tester.pump();
    await job.fail(tester);
    expect(
      [for (final said in tester.takeAnnouncements()) said.message],
      ['Upload failed: notes.txt'],
    );
    await tester.pump(const Duration(seconds: 30));
    expect(inDock(find.text('Upload failed: notes.txt')), findsOneWidget);
    await tester.tap(inDock(find.byTooltip('Dismiss')));
    await _settle(tester);
    expect(dock, findsNothing);

    final second = _Job('b.txt', direction: TransferDirection.download);
    await tester.pump();
    await second.fail(tester);
    await tester.tap(inDock(find.text('Download failed: b.txt')));
    await _settle(tester);
    expect(find.byType(TransfersPage), findsOneWidget);
    expect(dock, findsNothing, reason: 'opened, it is seen');
    await end(tester);
  });

  testWidgets('a failure takes the bar from what runs; the same file tried '
      'again answers it', (tester) async {
    await show(tester);
    final big = _Job('big.bin');
    final small = _Job('notes.txt');
    await tester.pump();
    await small.fail(tester);
    expect(inDock(find.text('Upload failed: notes.txt')), findsOneWidget);
    final again = _Job('notes.txt');
    await tester.pump();
    expect(inDock(find.text('2 transfers')), findsOneWidget);
    await again.finish(tester);
    await big.finish(tester);
    expect(inDock(find.text('Uploaded big.bin')), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await _settle(tester);
    expect(dock, findsNothing);
    await end(tester);
  });

  testWidgets('its ✕ cancels the one running, and the bar goes', (
    tester,
  ) async {
    await show(tester);
    final job = _Job('notes.txt');
    await tester.pump();
    await tester.tap(inDock(find.byTooltip('Cancel upload')));
    await _settle(tester);
    expect(job.transfer.state, TransferState.cancelled);
    expect(dock, findsNothing);
    await end(tester);
  });

  testWidgets('with the sidebar hidden it runs along the foot of the page', (
    tester,
  ) async {
    await show(tester);
    final job = _Job('notes.txt');
    await tester.pump();
    await tester.tap(find.byTooltip('Hide sidebar'));
    await _settle(tester);
    expect(dock, findsOneWidget);
    final bar = tester.getRect(dock);
    expect(bar.width, greaterThan(1000));
    expect(bar.bottom, greaterThan(860));
    expect(
      tester.getRect(find.byType(TabsShell)).bottom,
      lessThanOrEqualTo(bar.top),
      reason: 'under the page, never over its message box or keys',
    );
    await job.finish(tester);
    await tester.pump(const Duration(seconds: 4));
    await _settle(tester);
    expect(dock, findsNothing);
    expect(tester.getRect(find.byType(TabsShell)).bottom, greaterThan(890));
    await end(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('on a phone it stands above the mode bar, and gives way to the '
      'keyboard', (tester) async {
    await show(tester, size: const Size(400, 800));
    final job = _Job('notes.txt');
    await tester.pump();
    final bar = tester.getRect(dock);
    expect(bar.width, greaterThan(350));
    expect(
      bar.bottom,
      lessThanOrEqualTo(tester.getRect(find.byType(PhoneModeBar)).top),
    );
    expect(
      tester.getRect(find.byType(TabsShell)).bottom,
      lessThanOrEqualTo(bar.top),
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await _settle(tester);
    expect(dock, findsNothing);
    tester.view.resetViewInsets();
    await _settle(tester);
    expect(dock, findsOneWidget);

    // From a mode screen, a press comes to the page.
    await tester.tap(find.bySemanticsLabel('Files mode'));
    await _settle(tester);
    await tester.tap(inDock(find.text('notes.txt')));
    await _settle(tester);
    expect(find.byType(TransfersPage).hitTestable(), findsOneWidget);
    // Back uncovers the mode screen with the page still the tab showing: a
    // press comes to it again.
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.byType(TransfersPage).hitTestable(), findsNothing);
    await tester.tap(inDock(find.text('notes.txt')));
    await _settle(tester);
    expect(find.byType(TransfersPage).hitTestable(), findsOneWidget);
    await job.finish(tester);
    await tester.pump(const Duration(seconds: 4));
    await end(tester);
  });

  testWidgets('progress redraws the bar alone, not the shell or the sidebar', (
    tester,
  ) async {
    await show(tester);
    final job = _Job('notes.txt');
    await tester.pump();
    await job.report(tester, 10, 100);
    await _settle(tester);
    final built = <String>{};
    debugOnRebuildDirtyWidget = (element, _) =>
        built.add('${element.widget.runtimeType}');
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await job.report(tester, 60, 100);
    debugOnRebuildDirtyWidget = null;
    expect(inDock(find.text('60%')), findsOneWidget);
    expect(built, isNotEmpty);
    expect(
      built.intersection({
        'V2Shell',
        'TabsShell',
        'ShellScope',
        'HomeList',
        'HomeMode',
        'ProfileDots',
        'LayoutBuilder',
      }),
      isEmpty,
    );
    await job.finish(tester);
    await tester.pump(const Duration(seconds: 4));
    await end(tester);
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// A transfer the test moves along.
class _Job {
  _Job(String name, {TransferDirection direction = TransferDirection.upload}) {
    unawaited(
      transfers
          .run(
            name: name,
            host: 'box',
            direction: direction,
            work: (started) {
              transfer = started;
              unawaited(
                started.cancelled.then((_) {
                  if (!_end.isCompleted) {
                    _end.completeError(FileBrowserException.cancelled);
                  }
                }),
              );
              return _end.future;
            },
          )
          .then((_) {}, onError: (Object _) {}),
    );
  }

  late final Transfer transfer;
  final _end = Completer<void>();

  Future<void> report(WidgetTester tester, int done, int total) async {
    // The list tells progress no more than a few times a second, by the real
    // clock.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    transfer.report(done, total);
    await tester.pump();
  }

  Future<void> finish(WidgetTester tester) async {
    _end.complete();
    await tester.pump();
    await tester.pump();
  }

  Future<void> fail(WidgetTester tester) async {
    _end.completeError(const FileBrowserException('no room'));
    await tester.pump();
    await tester.pump();
  }
}
