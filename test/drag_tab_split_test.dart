import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/session/tmux.dart' show PaneDirection;
import 'package:sshbox/src/ui/pane_chrome.dart';
import 'package:sshbox/src/ui/tab_groups.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_drop_highlight.dart';
import 'package:sshbox/src/ui/termul/tui_split.dart';
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/shell_scope.dart';
import 'package:xterm2/xterm.dart';

import 'fake_file_browser.dart';

class _NoSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String? value) async {}

  @override
  Future<void> purgeHost(String hostId) async {}
}

class _Shell implements SessionTransport, TerminalSession, FileBrowseCapable {
  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async => this;

  @override
  final status = ValueNotifier(SessionStatus.connected);

  @override
  Stream<String> get output => const Stream.empty();

  @override
  String? get failure => null;

  @override
  void send(String data) {}

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {}

  @override
  Future<void> dispose() async {}

  @override
  FileBrowser openFileBrowser() => FakeFileBrowser();
}

final _linux = TargetPlatformVariant.only(TargetPlatform.linux);

HostProfile _host(String id, String label) =>
    HostProfile(id: id, label: label, host: '10.0.2.2', username: 'me');

String _tid(LiveSession s) => '${TabKind.terminal.name}:${s.id}:';

/// Drops [from] onto [to] as a mouse drag and holds before releasing so the
/// caller can inspect the drag overlay.
Future<TestGesture> _dragAndHold(
  WidgetTester tester,
  Offset from,
  Offset to,
) async {
  final gesture = await tester.startGesture(
    from,
    kind: PointerDeviceKind.mouse,
  );
  await gesture.moveTo(from + const Offset(0, 12));
  await tester.pump();
  await gesture.moveTo(to);
  await tester.pump();
  return gesture;
}

Offset _pointInHalf(Rect rect, PaneDirection dir) => switch (dir) {
  PaneDirection.right => Offset(rect.left + rect.width * 0.78, rect.center.dy),
  PaneDirection.left => Offset(rect.left + rect.width * 0.22, rect.center.dy),
  PaneDirection.up => Offset(rect.center.dx, rect.top + rect.height * 0.22),
  PaneDirection.down => Offset(rect.center.dx, rect.top + rect.height * 0.78),
};

void _expectHalfRect(Rect zone, Rect pane, PaneDirection dir) {
  const tol = 1.5;
  switch (dir) {
    case PaneDirection.right:
      expect(zone.left, closeTo(pane.center.dx, tol));
      expect(zone.right, closeTo(pane.right, tol));
      expect(zone.top, closeTo(pane.top, tol));
      expect(zone.bottom, closeTo(pane.bottom, tol));
    case PaneDirection.left:
      expect(zone.left, closeTo(pane.left, tol));
      expect(zone.right, closeTo(pane.center.dx, tol));
      expect(zone.top, closeTo(pane.top, tol));
      expect(zone.bottom, closeTo(pane.bottom, tol));
    case PaneDirection.up:
      expect(zone.left, closeTo(pane.left, tol));
      expect(zone.right, closeTo(pane.right, tol));
      expect(zone.top, closeTo(pane.top, tol));
      expect(zone.bottom, closeTo(pane.center.dy, tol));
    case PaneDirection.down:
      expect(zone.left, closeTo(pane.left, tol));
      expect(zone.right, closeTo(pane.right, tol));
      expect(zone.top, closeTo(pane.center.dy, tol));
      expect(zone.bottom, closeTo(pane.bottom, tol));
  }
}

void main() {
  group('paneHalfAt', () {
    const size = Size(400, 200);

    test('returns null for empty size', () {
      expect(paneHalfAt(Offset.zero, Size.zero), isNull);
    });

    test('picks right, left, up, and down halves', () {
      expect(paneHalfAt(const Offset(350, 100), size), PaneDirection.right);
      expect(paneHalfAt(const Offset(50, 100), size), PaneDirection.left);
      expect(paneHalfAt(const Offset(200, 20), size), PaneDirection.up);
      expect(paneHalfAt(const Offset(200, 180), size), PaneDirection.down);
    });

    test('defaults exact center to right', () {
      expect(paneHalfAt(const Offset(200, 100), size), PaneDirection.right);
    });
  });

  group('TabGroups.splitAt', () {
    test('splits a lone target in all four directions', () {
      for (final (dir, ids, stacked) in [
        (PaneDirection.right, ['a', 'b'], false),
        (PaneDirection.left, ['b', 'a'], false),
        (PaneDirection.up, ['b', 'a'], true),
        (PaneDirection.down, ['a', 'b'], true),
      ]) {
        final groups = TabGroups()..splitAt('b', 'a', dir);
        final group = groups.of('a')!;
        expect(group.ids, ids, reason: '$dir order');
        expect(group.stacked, stacked, reason: '$dir axis');
        groups.dispose();
      }
    });

    test('ignores self-drop', () {
      final groups = TabGroups()..splitAt('a', 'a', PaneDirection.right);
      expect(groups.of('a'), isNull);
      groups.dispose();
    });

    test('re-orients a 2-pane group when one pane is split onto the other', () {
      final groups = TabGroups()
        ..splitAt('b', 'a', PaneDirection.right)
        ..splitAt('b', 'a', PaneDirection.up);
      final group = groups.of('a')!;
      expect(group.ids, ['b', 'a']);
      expect(group.stacked, isTrue);
      groups.dispose();
    });

    test('inserts a third tab relative to target and matches direction', () {
      final groups = TabGroups()
        ..splitAt('b', 'a', PaneDirection.right)
        ..splitAt('c', 'a', PaneDirection.down);
      final group = groups.of('a')!;
      expect(group.ids, ['a', 'c', 'b']);
      expect(group.stacked, isTrue);
      groups.dispose();
    });
  });

  testWidgets('TuiSplitDropZone draws label, half bounds, and dashed edge', (
    tester,
  ) async {
    for (final (side, label, dir) in [
      (TuiSplitDropSide.right, 'Split right', PaneDirection.right),
      (TuiSplitDropSide.left, 'Split left', PaneDirection.left),
      (TuiSplitDropSide.top, 'Split top', PaneDirection.up),
      (TuiSplitDropSide.bottom, 'Split bottom', PaneDirection.down),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: TermulTheme.of(TermulPalette.mocha),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                key: const ValueKey('host'),
                width: 400,
                height: 240,
                child: Stack(
                  fit: StackFit.expand,
                  children: [TuiSplitDropZone(side: side)],
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text(label), findsOneWidget);
      final zone = find.byKey(const ValueKey('split drop zone'));
      expect(zone, findsOneWidget);
      _expectHalfRect(
        tester.getRect(zone),
        tester.getRect(find.byKey(const ValueKey('host'))),
        dir,
      );
      expect(
        find.descendant(of: zone, matching: find.byType(CustomPaint)),
        findsOneWidget,
      );
    }
  });

  testWidgets('TuiTabDragChip shows icon and label', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: TermulTheme.of(TermulPalette.mocha),
        home: const Scaffold(
          body: TuiTabDragChip(label: 'api', icon: Icons.terminal),
        ),
      ),
    );
    expect(find.text('api'), findsOneWidget);
    expect(find.byIcon(Icons.terminal), findsOneWidget);
  });

  group('dragging a tab from the tab strip onto a pane', () {
    Future<(SessionManager, TabGroups, List<LiveSession>)> pumpShell(
      WidgetTester tester, {
      int count = 2,
    }) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final manager = SessionManager();
      addTearDown(manager.closeAll);
      final groups = TabGroups();
      addTearDown(groups.dispose);
      final repo = HostRepository(_NoSecrets());
      final sessions = <LiveSession>[];
      final names = ['alpha', 'beta', 'gamma'];
      for (var i = 0; i < count; i++) {
        final host = _host('host-$i', names[i]);
        await repo.upsert(host);
        final session = manager.open(host, transport: (_, _) => _Shell());
        await session.connect(secrets: _NoSecrets());
        sessions.add(session);
      }
      manager.select(sessions.first.id);
      await tester.pumpWidget(
        MaterialApp(
          theme: TermulTheme.of(TermulPalette.mocha),
          home: TabsShell(
            repository: repo,
            secrets: _NoSecrets(),
            sessions: manager,
            groups: groups,
            onOpenHost: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (manager, groups, sessions);
    }

    for (final (dir, label, expectedStacked, draggedFirst) in [
      (PaneDirection.right, 'Split right', false, false),
      (PaneDirection.left, 'Split left', false, true),
      (PaneDirection.up, 'Split top', true, true),
      (PaneDirection.down, 'Split bottom', true, false),
    ]) {
      testWidgets(
        'dragging beta onto $dir half shows "$label" and splits',
        variant: _linux,
        (tester) async {
          final (_, groups, sessions) = await pumpShell(tester);
          final alphaId = _tid(sessions[0]);
          final betaId = _tid(sessions[1]);

          final betaChip = find.descendant(
            of: find.byType(TabStrip),
            matching: find.text('beta'),
          );
          final paneRect = tester.getRect(
            find.byType(TabSplitDropTarget).first,
          );
          final dropPoint = _pointInHalf(paneRect, dir);

          final gesture = await _dragAndHold(
            tester,
            tester.getCenter(betaChip),
            dropPoint,
          );

          // Drop zone is shaded on the exact half with its label.
          expect(find.text(label), findsOneWidget);
          final zone = find.byKey(const ValueKey('split drop zone'));
          expect(zone, findsOneWidget);
          _expectHalfRect(tester.getRect(zone), paneRect, dir);
          expect(
            find.descendant(of: zone, matching: find.byType(CustomPaint)),
            findsOneWidget,
          );

          // Dragged tab's chip is shown under the pointer.
          final chip = find.byKey(const ValueKey('tab drag chip'));
          expect(chip, findsOneWidget);
          expect(
            find.descendant(of: chip, matching: find.text('beta')),
            findsOneWidget,
          );
          expect(
            (tester.getTopLeft(chip) - dropPoint).distance,
            lessThanOrEqualTo(2),
          );

          // Drop splits the pane in the expected direction and order.
          await gesture.up();
          await tester.pumpAndSettle();

          expect(find.byKey(const ValueKey('split drop zone')), findsNothing);
          expect(find.byKey(const ValueKey('tab drag chip')), findsNothing);

          final group = groups.of(alphaId);
          expect(group, isNotNull);
          expect(group!.stacked, expectedStacked);
          expect(
            group.ids,
            draggedFirst ? [betaId, alphaId] : [alphaId, betaId],
          );

          final split = tester.widget<TuiSplitView>(find.byType(TuiSplitView));
          expect(
            split.axis,
            expectedStacked ? TuiSplitAxis.vertical : TuiSplitAxis.horizontal,
          );
          expect(find.byType(TerminalView), findsNWidgets(2));
        },
      );
    }

    testWidgets(
      'dragging active tab onto its own pane shows no drop zone',
      variant: _linux,
      (tester) async {
        final (_, groups, sessions) = await pumpShell(tester);
        final alphaChip = find.descendant(
          of: find.byType(TabStrip),
          matching: find.text('alpha'),
        );
        final paneRect = tester.getRect(find.byType(TerminalView).first);
        final gesture = await _dragAndHold(
          tester,
          tester.getCenter(alphaChip),
          _pointInHalf(paneRect, PaneDirection.right),
        );

        expect(find.byKey(const ValueKey('split drop zone')), findsNothing);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(groups.of(_tid(sessions[0])), isNull);
        expect(find.byType(TerminalView), findsOneWidget);
      },
    );

    testWidgets(
      'dragging horizontally within the strip reorders without splitting',
      variant: _linux,
      (tester) async {
        final (_, groups, sessions) = await pumpShell(tester);
        final alphaChip = find.descendant(
          of: find.byType(TabStrip),
          matching: find.text('alpha'),
        );
        final betaChip = find.descendant(
          of: find.byType(TabStrip),
          matching: find.text('beta'),
        );
        final from = tester.getCenter(betaChip);
        final to = Offset(tester.getTopLeft(alphaChip).dx + 4, from.dy);

        final gesture = await tester.startGesture(
          from,
          kind: PointerDeviceKind.mouse,
        );
        await gesture.moveTo(Offset((from.dx + to.dx) / 2, from.dy));
        await tester.pump();
        await gesture.moveTo(to);
        await tester.pump();

        expect(find.byKey(const ValueKey('split drop zone')), findsNothing);
        expect(find.byKey(const ValueKey('tab drag chip')), findsNothing);

        await gesture.up();
        await tester.pumpAndSettle();

        expect(groups.of(_tid(sessions[0])), isNull);
        expect(groups.of(_tid(sessions[1])), isNull);
        expect(
          tester.getTopLeft(betaChip).dx,
          lessThan(tester.getTopLeft(alphaChip).dx),
        );
      },
    );

    testWidgets(
      'dragging a third tab onto one pane of a split targets only that pane',
      variant: _linux,
      (tester) async {
        final (_, groups, sessions) = await pumpShell(tester, count: 3);
        final alphaId = _tid(sessions[0]);
        final betaId = _tid(sessions[1]);
        final gammaId = _tid(sessions[2]);
        groups.splitAt(betaId, alphaId, PaneDirection.right);
        await tester.pumpAndSettle();

        final alphaPaneRect = tester.getRect(
          find.byType(TabSplitDropTarget).first,
        );
        final gammaChip = find.descendant(
          of: find.byType(TabStrip),
          matching: find.text('gamma'),
        );
        final dropPoint = _pointInHalf(alphaPaneRect, PaneDirection.down);

        final gesture = await _dragAndHold(
          tester,
          tester.getCenter(gammaChip),
          dropPoint,
        );

        expect(find.text('Split bottom'), findsOneWidget);
        _expectHalfRect(
          tester.getRect(find.byKey(const ValueKey('split drop zone'))),
          alphaPaneRect,
          PaneDirection.down,
        );

        await gesture.up();
        await tester.pumpAndSettle();

        final group = groups.of(alphaId)!;
        expect(group.ids, [alphaId, gammaId, betaId]);
        expect(group.stacked, isTrue);
      },
    );
  });

  group('dragging a terminal tab from the sidebar onto a pane', () {
    Future<(SessionManager, TabsShellController, TabGroups, List<LiveSession>)>
    pumpWithSidebar(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final manager = SessionManager();
      addTearDown(manager.closeAll);
      final controller = TabsShellController();
      final groups = TabGroups();
      addTearDown(groups.dispose);
      final store = HomeStore(connect: (_, _) async => null);
      addTearDown(store.dispose);
      final repo = HostRepository(_NoSecrets());
      final sessions = <LiveSession>[];
      for (final (i, name) in ['alpha', 'beta'].indexed) {
        final host = _host('side-$i', name);
        await repo.upsert(host);
        final session = manager.open(host, transport: (_, _) => _Shell());
        await session.connect(secrets: _NoSecrets());
        sessions.add(session);
      }
      manager.select(sessions.first.id);

      await tester.pumpWidget(
        MaterialApp(
          theme: TermulTheme.of(TermulPalette.mocha),
          home: ShellScope(
            beside: true,
            listsTabs: true,
            child: Row(
              children: [
                SizedBox(
                  width: 240,
                  child: Material(
                    child: ListenableBuilder(
                      listenable: manager,
                      builder: (context, _) => HomeMode(
                        sessions: manager,
                        tabs: controller,
                        store: store,
                        noHosts: true,
                        listsTabs: true,
                        onAddHost: () {},
                        onOpenAgent: (_, _) {},
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: TabsShell(
                    controller: controller,
                    repository: repo,
                    secrets: _NoSecrets(),
                    sessions: manager,
                    groups: groups,
                    onOpenHost: (_) async {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (manager, controller, groups, sessions);
    }

    for (final (dir, label, expectedStacked, draggedFirst) in [
      (PaneDirection.right, 'Split right', false, false),
      (PaneDirection.left, 'Split left', false, true),
      (PaneDirection.up, 'Split top', true, true),
      (PaneDirection.down, 'Split bottom', true, false),
    ]) {
      testWidgets(
        'dragging beta from HomeMode sidebar onto $dir half splits',
        variant: _linux,
        (tester) async {
          final (_, _, groups, sessions) = await pumpWithSidebar(tester);
          final alphaId = _tid(sessions[0]);
          final betaId = _tid(sessions[1]);

          // With noHosts: true, open terminal tabs sit in HomeMode's Open list
          // and are wrapped in TabSplitDraggable if present; ensure we check
          // both sidebar shell rows and pane drop target.
          final betaRow = find.descendant(
            of: find.byType(HomeMode),
            matching: find.text('beta'),
          );
          expect(betaRow, findsOneWidget);

          final paneRect = tester.getRect(
            find.byType(TabSplitDropTarget).first,
          );
          final dropPoint = _pointInHalf(paneRect, dir);

          final gesture = await _dragAndHold(
            tester,
            tester.getCenter(betaRow),
            dropPoint,
          );

          expect(find.text(label), findsOneWidget);
          _expectHalfRect(
            tester.getRect(find.byKey(const ValueKey('split drop zone'))),
            paneRect,
            dir,
          );
          expect(find.byKey(const ValueKey('tab drag chip')), findsOneWidget);

          await gesture.up();
          await tester.pumpAndSettle();

          final group = groups.of(alphaId);
          expect(group, isNotNull);
          expect(group!.stacked, expectedStacked);
          expect(
            group.ids,
            draggedFirst ? [betaId, alphaId] : [alphaId, betaId],
          );
          expect(find.byType(TerminalView), findsNWidgets(2));
        },
      );
    }
  });
}
