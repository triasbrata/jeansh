import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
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
import 'package:sshbox/src/ui/termul/tui_tooltip.dart';
import 'package:sshbox/src/ui/termul/tui_progress.dart';
import 'package:sshbox/src/ui/transfers_page.dart';
import 'package:sshbox/src/ui/v2/home_list.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/phone_chrome.dart';
import 'package:sshbox/src/ui/v2/profile_bar.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/transfer_dock.dart';

/// The window's one transfer bar (#1131): at the foot of the sidebar, or of
/// the page where there is none.
void main() {
  final dock = find.byKey(const ValueKey('transfer-dock'));

  Finder inDock(Finder matching) =>
      find.descendant(of: dock, matching: matching);

  tearDown(() => transfers.clearFinished());

  /// The bars drawn: the page's is kept, unseen, under the sidebar's.
  int drawn() => dock.evaluate().where(Visibility.of).length;

  Future<SessionManager> show(
    WidgetTester tester, {
    Size size = const Size(1200, 900),
    V2ShellController? controller,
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
          controller: controller,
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
    expect(inDock(find.text('↕')), findsOneWidget);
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
    await _settle(tester);
    await tester.tap(inDock(find.byTooltip('Cancel upload')));
    await _settle(tester);
    expect(job.transfer.state, TransferState.cancelled);
    expect(dock, findsNothing);
    await end(tester);
  });

  testWidgets('a second click on Dismiss does not cancel the upload whose ✕ '
      'took its place', (tester) async {
    await show(tester);
    final big = _Job('big.bin');
    final small = _Job('notes.txt');
    await tester.pump();
    await small.fail(tester);
    await _settle(tester);
    await tester.tap(inDock(find.byTooltip('Dismiss')));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(inDock(find.byTooltip('Cancel upload')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(big.transfer.cancelling, isFalse);
    expect(big.transfer.state, TransferState.running);
    // Nor did it fall through to the bar, which opens the Transfers page.
    expect(find.byType(TransfersPage), findsNothing);

    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(inDock(find.byTooltip('Cancel upload')));
    await _settle(tester);
    expect(big.transfer.state, TransferState.cancelled);
    await end(tester);
  });

  testWidgets('one that ends stays in the total until nothing runs, so the '
      'percent does not drop', (tester) async {
    await show(tester);
    final first = _Job('a');
    final second = _Job('b');
    await tester.pump();
    await first.report(tester, 90, 100);
    await second.report(tester, 10, 100);
    expect(inDock(find.text('50%')), findsOneWidget);
    await first.finish(tester);
    expect(inDock(find.text('2 transfers')), findsOneWidget);
    expect(inDock(find.text('55%')), findsOneWidget);
    await second.finish(tester);
    expect(inDock(find.text('Uploaded b')), findsOneWidget);

    // The next batch starts from its own.
    final next = _Job('c');
    await tester.pump();
    await next.report(tester, 10, 100);
    expect(inDock(find.text('c')), findsOneWidget);
    expect(inDock(find.text('10%')), findsOneWidget);
    await next.finish(tester);
    await tester.pump(const Duration(seconds: 4));
    await end(tester);
  });

  testWidgets('one cancelled or failed leaves the total', (tester) async {
    await show(tester);
    final kept = _Job('a');
    final dropped = _Job('b');
    final broken = _Job('c');
    await tester.pump();
    await kept.report(tester, 50, 100);
    await dropped.report(tester, 0, 100);
    await broken.report(tester, 0, 100);
    transfers.cancel(dropped.transfer);
    await broken.fail(tester);
    await tester.tap(inDock(find.byTooltip('Dismiss')));
    await _settle(tester);
    expect(inDock(find.text('a')), findsOneWidget);
    expect(inDock(find.text('50%')), findsOneWidget);
    await kept.finish(tester);
    await tester.pump(const Duration(seconds: 4));
    await end(tester);
  });

  for (final (name, size) in const [
    ('the sidebar', Size(1200, 900)),
    ('a phone', Size(400, 800)),
  ]) {
    testWidgets(
      'on $name the bar is one height in every state',
      (tester) async {
        await show(tester, size: size);
        final heights = <String, double>{};
        void take(String state) => heights[state] = tester.getSize(dock).height;

        final one = _Job('notes.txt');
        await tester.pump();
        await one.report(tester, 45, 100);
        take('one');
        one.transfer.setPhase('Compressing on the host');
        await tester.pump();
        take('phase');
        // The phase is on the name's line.
        expect(
          tester.getCenter(inDock(find.text('Compressing on the host'))).dy,
          tester.getCenter(inDock(find.text('notes.txt'))).dy,
        );
        final two = _Job('b');
        await tester.pump();
        take('several');
        await two.fail(tester);
        take('failed');
        await tester.tap(inDock(find.byTooltip('Dismiss')));
        await _settle(tester);
        await one.finish(tester);
        take('done');
        expect(heights.values.toSet(), hasLength(1), reason: '$heights');
        await tester.pump(const Duration(seconds: 4));
        await end(tester);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.linux,
      }),
    );
  }

  testWidgets(
    'its ✕ is a finger wide on a phone',
    (tester) async {
      await show(tester, size: const Size(400, 800));
      final job = _Job('notes.txt');
      await tester.pump();
      await _settle(tester);
      final side = defaultTargetPlatform == TargetPlatform.android ? 44 : 24;
      expect(
        tester.getSize(inDock(find.byType(TuiIconButton))),
        Size.square(side.toDouble()),
      );
      await job.finish(tester);
      await tester.pump(const Duration(seconds: 4));
      await end(tester);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
  );

  test('a change is looked through once for each transfer, not once for each '
      'pair', () {
    final source = _Counted();
    final news = TransferNews(source, announce: (_) {});
    addTearDown(news.dispose);
    for (var i = 0; i < 200; i++) {
      _Job('$i', source: source);
    }
    source.reads = 0;
    source.clearFinished();
    expect(source.reads, lessThan(200 * 10));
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

  testWidgets('a sidebar leaving keeps the one bar until it is gone', (
    tester,
  ) async {
    final controller = V2ShellController();
    await show(tester, controller: controller);
    final job = _Job('notes.txt');
    await tester.pump();
    controller.toggleSidebar();
    await _settle(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(600, 400));
    addTearDown(mouse.removePointer);
    Future<void> point(double x) async {
      await mouse.moveTo(Offset(x, 400));
      await tester.pump();
    }

    void atTheFoot(String reason) {
      expect(drawn(), 1, reason: reason);
      expect(
        tester.getSize(dock).width,
        greaterThan(1000),
        reason: '$reason: along the page',
      );
    }

    atTheFoot('hidden');
    await point(2);
    await _settle(tester);
    expect(drawn(), 1, reason: 'over the page');

    await point(600);
    await tester.pump(const Duration(milliseconds: 50));
    expect(dock, findsNWidgets(2), reason: 'still on its way');
    expect(drawn(), 1, reason: 'leaving');
    await _settle(tester);
    atTheFoot('gone');

    // Sent back before it has moved, it goes during a build.
    await point(2);
    await point(600);
    await _settle(tester);
    atTheFoot('sent back at once');

    // Docked while it floats, it goes without leaving.
    await point(2);
    await _settle(tester);
    controller.toggleSidebar();
    await _settle(tester);
    expect(drawn(), 1, reason: 'docked');
    await point(600);
    controller.toggleSidebar();
    await _settle(tester);
    atTheFoot('hidden again');

    // With animations off it is gone, and the page's bar there, at once.
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await _settle(tester);
    await point(2);
    expect(drawn(), 1, reason: 'there at once');
    await point(600);
    await tester.pump();
    atTheFoot('gone at once');

    await job.finish(tester);
    await tester.pump(const Duration(seconds: 4));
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
  _Job(
    String name, {
    TransferDirection direction = TransferDirection.upload,
    Transfers? source,
  }) {
    unawaited(
      (source ?? transfers)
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

/// Transfers that count how many of their rows were looked at.
class _Counted extends Transfers {
  int reads = 0;

  @override
  List<Transfer> get items => _Rows(super.items, () => reads++);
}

class _Rows extends ListBase<Transfer> {
  _Rows(this._of, this._read);

  final List<Transfer> _of;
  final void Function() _read;

  @override
  int get length => _of.length;

  @override
  set length(int value) => throw UnsupportedError('read only');

  @override
  Transfer operator [](int index) {
    _read();
    return _of[index];
  }

  @override
  void operator []=(int index, Transfer value) =>
      throw UnsupportedError('read only');
}
