import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/git/git_repo.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/git_mode.dart';

Widget _harness({required Widget child, Size size = const Size(900, 700)}) =>
    MediaQuery(
      data: MediaQueryData(size: size),
      child: MaterialApp(
        theme: TermulTheme.dark(),
        home: Scaffold(body: child),
      ),
    );

Stream<String> _noopRun(String _) => const Stream.empty();

void main() {
  group('buildRepoPickerEntries (ordering, folding, 200 worktrees)', () {
    test('orders main repos: current first, then recently used, then A-Z; '
        'folds 200 worktrees under their repo; prioritizes dirty and active-agent worktrees', () {
      const mainA = GitRepo(
        root: '/dev/alpha',
        run: _noopRun,
        worktreeBranch: 'main',
      );
      const mainB = GitRepo(
        root: '/dev/beta',
        run: _noopRun,
        worktreeBranch: 'dev',
      );
      const mainC = GitRepo(
        root: '/dev/gamma',
        run: _noopRun,
        worktreeBranch: 'main',
      );
      const mainD = GitRepo(
        root: '/dev/delta',
        run: _noopRun,
        worktreeBranch: 'main',
      );

      final worktrees = <GitRepo>[
        for (var i = 1; i <= 200; i++)
          GitRepo(
            root:
                '/dev/gamma/.claude/worktrees/wt-${i.toString().padLeft(3, '0')}',
            run: _noopRun,
            mainRoot: mainC.root,
            worktreeBranch: 'task/$i',
          ),
      ];
      final betaWt = GitRepo(
        root: '/dev/beta/.claude/worktrees/side',
        run: _noopRun,
        mainRoot: mainB.root,
        worktreeBranch: 'side-branch',
      );

      final entries = buildRepoPickerEntries(
        repos: [mainA, mainB, mainC, mainD, betaWt, ...worktrees],
        current: worktrees[9], // wt-010 inside gamma
        currentBranch: 'task/10',
        recentUsed: {
          mainD.root: 5, // most recently used
          mainB.root: 2, // second most recently used
        },
        dirtyRoots: {'/dev/gamma/.claude/worktrees/wt-150'},
        agentRoots: {'/dev/gamma/.claude/worktrees/wt-088'},
        editedFiles: {'/dev/gamma/.claude/worktrees/wt-199/lib/main.dart'},
      );

      // Header + 4 main repos (one row per main repo).
      expect(entries.first, isA<TuiPickerHeader<String>>());
      final items = entries.whereType<TuiPickerItem<String>>().toList();
      expect(items.map((e) => e.label), ['gamma', 'delta', 'beta', 'alpha']);

      // Current repo's worktrees fold starts OPEN; non-current repo's starts CLOSED.
      final gammaFold = items[0].subGroup!;
      expect(gammaFold.label, 'Worktrees (200)');
      expect(gammaFold.initialOpen, isTrue);

      final betaFold = items[2].subGroup!;
      expect(betaFold.label, 'Worktrees (1)');
      expect(betaFold.initialOpen, isFalse);

      // Inside the group: worktree shows its own folder name and branch,
      // never "(worktree of <repo>)".
      expect(gammaFold.children, hasLength(200));
      for (final child in gammaFold.children) {
        expect(child.label, isNot(contains('worktree of')));
        expect(child.detail, startsWith('task/'));
      }

      // Hot worktrees (dirty / active agent / edited) sort first, then A-Z.
      expect(gammaFold.children.take(5).map((c) => c.label), [
        'wt-088',
        'wt-150',
        'wt-199',
        'wt-001',
        'wt-002',
      ]);
    });
  });

  group('buildBranchPickerEntries (1500 branches, groups, dedupe)', () {
    test('groups into Current & Recent, Local, and folded Remote; '
        'dedupes remote branches tracked by local branches', () {
      final branches = <GitBranch>[
        (
          ref: 'refs/heads/main',
          name: 'main',
          current: true,
          committedAt: 1700000100,
          upstream: 'refs/remotes/origin/main',
        ),
        for (var i = 1; i <= 1499; i++)
          (
            ref: 'refs/heads/feat-${i.toString().padLeft(4, '0')}',
            name: 'feat-${i.toString().padLeft(4, '0')}',
            current: false,
            committedAt: 1700000000 + i,
            upstream: i <= 50
                ? 'refs/remotes/origin/feat-${i.toString().padLeft(4, '0')}'
                : null,
          ),
        // Tracked remotes (should be deduped):
        (
          ref: 'refs/remotes/origin/main',
          name: 'origin/main',
          current: false,
          committedAt: 1700000100,
          upstream: null,
        ),
        for (var i = 1; i <= 50; i++)
          (
            ref: 'refs/remotes/origin/feat-${i.toString().padLeft(4, '0')}',
            name: 'origin/feat-${i.toString().padLeft(4, '0')}',
            current: false,
            committedAt: 1700000000 + i,
            upstream: null,
          ),
        // Untracked remotes (should appear under folded Remote):
        for (var i = 1; i <= 25; i++)
          (
            ref: 'refs/remotes/origin/release-$i',
            name: 'origin/release-$i',
            current: false,
            committedAt: 1700000000 + i,
            upstream: null,
          ),
      ];

      final entries = buildBranchPickerEntries(
        branches: branches,
        pick: (_) {},
        chosen: (b) => b.current,
        logName: 'Switch branch',
      );

      final headers = entries
          .whereType<TuiPickerHeader<VoidCallback>>()
          .toList();
      expect(headers.map((h) => h.label), ['Current & Recent', 'Local']);

      // Current & Recent has main + top 5 most recent (feat-1499..feat-1495).
      final localHeaderIdx = entries.indexOf(headers[1]);
      final currentAndRecent = entries
          .sublist(1, localHeaderIdx)
          .whereType<TuiPickerItem<VoidCallback>>()
          .toList();
      expect(currentAndRecent.map((e) => e.label), [
        'main',
        'feat-1499',
        'feat-1498',
        'feat-1497',
        'feat-1496',
        'feat-1495',
      ]);

      // Local has the remaining 1494 local branches alphabetically.
      final remoteFold = entries
          .whereType<TuiPickerFold<VoidCallback>>()
          .single;
      final remoteIdx = entries.indexOf(remoteFold);
      final localItems = entries
          .sublist(localHeaderIdx + 1, remoteIdx)
          .whereType<TuiPickerItem<VoidCallback>>()
          .toList();
      expect(localItems, hasLength(1494));
      expect(localItems.first.label, 'feat-0001');
      expect(localItems.last.label, 'feat-1494');

      // Remote fold starts closed, opens on search, and has only the 25 untracked remotes.
      expect(remoteFold.label, 'Remote (25)');
      expect(remoteFold.initialOpen, isFalse);
      expect(remoteFold.openOnSearch, isTrue);
      expect(remoteFold.children, hasLength(25));
      expect(remoteFold.children.any((c) => c.label == 'origin/main'), isFalse);
      expect(
        remoteFold.children.any((c) => c.label == 'origin/feat-0001'),
        isFalse,
      );

      // All branch items use middleEllipsis and full-name tooltip.
      expect(currentAndRecent.first.middleEllipsis, isTrue);
      expect(currentAndRecent.first.tooltip, 'main');
    });
  });

  group('middleEllipsis', () {
    test('leaves short strings unchanged and cuts long names in the middle', () {
      const style = TextStyle(fontSize: 13);
      final short = middleEllipsis(
        'main',
        maxWidth: 200,
        style: style,
        textDirection: TextDirection.ltr,
      );
      expect(short, 'main');

      const longBranch =
          'feature/very-long-organization-ticket-1385-searchable-git-picker-menu-implementation';
      final cut = middleEllipsis(
        longBranch,
        maxWidth: 160,
        style: style,
        textDirection: TextDirection.ltr,
      );
      expect(cut, contains('…'));
      expect(cut.length, lessThan(longBranch.length));
      expect(cut.startsWith('feat'), isTrue);
      expect(cut.endsWith('tion'), isTrue);
    });
  });

  group('TuiPickerMenu widget tests (lazy 2000 entries, search, folds, keys, phone)', () {
    testWidgets(
      'opens with 2000 entries lazily (row-by-row) with fast open time',
      (tester) async {
        final entries = <TuiPickerEntry<int>>[
          const TuiPickerHeader('Local'),
          for (var i = 0; i < 2000; i++)
            TuiPickerItem<int>(
              value: i,
              label: 'branch-${i.toString().padLeft(4, '0')}',
              checked: i == 0,
              middleEllipsis: true,
              tooltip: 'branch-${i.toString().padLeft(4, '0')}',
            ),
        ];

        int? picked;
        await tester.pumpWidget(
          _harness(
            child: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  picked = await showTuiPickerMenu<int>(
                    context,
                    anchor: context,
                    searchHint: 'Search branches',
                    entries: entries,
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        );

        // Warm up framework before measuring eager vs lazy first-frame open time.
        await tester.pump();

        final sw = Stopwatch()..start();
        await tester.tap(find.text('Open'));
        await tester.pump();
        await tester.pump();
        sw.stop();
        await tester.pumpAndSettle();

        // Report open time for benchmark evidence.
        // ignore: avoid_print
        print(
          'TuiPickerMenu open time (2000 entries, lazy ListView.builder): ${sw.elapsedMilliseconds} ms',
        );

        // Search box is present and autofocused.
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.autofocus, isTrue);
        expect(field.focusNode?.hasFocus, isTrue);

        // Only visible rows are constructed by ListView.builder — NOT all 2000!
        final builtRows = find.byType(TuiMiddleEllipsisText).evaluate().length;
        expect(builtRows, greaterThan(0));
        expect(builtRows, lessThan(40));

        // Search filters down immediately and Enter picks the match.
        await tester.enterText(find.byType(TextField), 'branch-1999');
        await tester.pump();
        expect(
          find.descendant(
            of: find.byType(ListView),
            matching: find.text('branch-1999'),
          ),
          findsOneWidget,
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(picked, 1999);
      },
    );

    testWidgets(
      'benchmark comparison: eager showTuiMenu vs lazy showTuiPickerMenu with 2000 entries',
      (tester) async {
        final eagerEntries = <TuiMenuEntry<int>>[
          const TuiMenuHeader('Branches'),
          for (var i = 0; i < 2000; i++)
            TuiMenuItem<int>(
              value: i,
              label: 'branch-${i.toString().padLeft(4, '0')}',
            ),
        ];
        final lazyEntries = <TuiPickerEntry<int>>[
          const TuiPickerHeader('Local'),
          for (var i = 0; i < 2000; i++)
            TuiPickerItem<int>(
              value: i,
              label: 'branch-${i.toString().padLeft(4, '0')}',
              middleEllipsis: true,
              tooltip: 'branch-${i.toString().padLeft(4, '0')}',
            ),
        ];

        await tester.pumpWidget(
          _harness(
            child: Row(
              children: [
                Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () => showTuiMenu<int>(
                      context,
                      anchor: context,
                      entries: eagerEntries,
                    ),
                    child: const Text('Eager'),
                  ),
                ),
                Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () => showTuiPickerMenu<int>(
                      context,
                      anchor: context,
                      entries: lazyEntries,
                    ),
                    child: const Text('Lazy'),
                  ),
                ),
              ],
            ),
          ),
        );

        final swEager = Stopwatch()..start();
        await tester.tap(find.text('Eager'));
        await tester.pump();
        await tester.pump();
        swEager.stop();
        final eagerBuilt = find.byType(TuiMenuRow).evaluate().length;
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        final swLazy = Stopwatch()..start();
        await tester.tap(find.text('Lazy'));
        await tester.pump();
        await tester.pump();
        swLazy.stop();
        final lazyBuilt = find.byType(TuiMiddleEllipsisText).evaluate().length;
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        // ignore: avoid_print
        print(
          'Benchmark (2000 entries): eager showTuiMenu=${swEager.elapsedMilliseconds}ms '
          '($eagerBuilt rows built) vs lazy showTuiPickerMenu=${swLazy.elapsedMilliseconds}ms '
          '($lazyBuilt rows built)',
        );
        expect(lazyBuilt, lessThan(40));
        expect(eagerBuilt, 2000);
      },
    );

    testWidgets(
      'folded groups auto-open while searching and toggle with keyboard arrows/Enter/Esc',
      (tester) async {
        final entries = <TuiPickerEntry<String>>[
          TuiPickerItem<String>(
            value: 'repo-current',
            label: 'repo-current',
            checked: true,
            subGroup: const TuiPickerFold<String>(
              id: 'wt:current',
              label: 'Worktrees (2)',
              initialOpen: true,
              children: [
                TuiPickerItem(value: 'wt-a', label: 'wt-a', detail: 'feat-a'),
                TuiPickerItem(value: 'wt-b', label: 'wt-b', detail: 'feat-b'),
              ],
            ),
          ),
          const TuiPickerItem<String>(
            value: 'repo-other',
            label: 'repo-other',
            subGroup: TuiPickerFold<String>(
              id: 'wt:other',
              label: 'Worktrees (1)',
              initialOpen: false,
              children: [
                TuiPickerItem(
                  value: 'wt-secret',
                  label: 'wt-secret',
                  detail: 'hotfix',
                ),
              ],
            ),
          ),
        ];

        String? picked;
        await tester.pumpWidget(
          _harness(
            child: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  picked = await showTuiPickerMenu<String>(
                    context,
                    anchor: context,
                    entries: entries,
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        // Current repo's worktrees are open; other repo's are closed.
        expect(find.text('wt-a'), findsOneWidget);
        expect(find.text('wt-secret'), findsNothing);

        // Typing in search opens the closed fold automatically.
        await tester.enterText(find.byType(TextField), 'hotfix');
        await tester.pump();
        expect(find.text('wt-secret'), findsOneWidget);

        // Clearing search closes the non-current fold again.
        await tester.enterText(find.byType(TextField), '');
        await tester.pump();
        expect(find.text('wt-secret'), findsNothing);

        // Arrow down from repo-current -> Worktrees (2) fold -> Enter collapses it.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(find.text('wt-a'), findsNothing);

        // Arrow right re-opens the fold.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(find.text('wt-a'), findsOneWidget);

        // Arrow down onto wt-a, Enter selects it.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(picked, 'wt-a');

        // Re-open and press Escape -> returns null.
        picked = 'sentinel';
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(picked, isNull);
      },
    );

    testWidgets(
      'long branch name is middle-ellipsized on one line with full name in tooltip',
      (tester) async {
        const longName =
            'feature/extremely-long-branch-name-for-issue-1385-middle-truncation-verification';
        await tester.pumpWidget(
          _harness(
            child: SizedBox(
              width: 240,
              child: TuiPickerMenu<String>(
                entries: const [
                  TuiPickerItem<String>(
                    value: longName,
                    label: longName,
                    middleEllipsis: true,
                    tooltip: longName,
                  ),
                ],
                onSelect: (_) {},
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final tooltip = tester.widget<TuiTooltip>(find.byType(TuiTooltip));
        expect(tooltip.message, longName);

        // Rendered Text inside TuiMiddleEllipsisText is truncated with '…'.
        final textWidget = tester.widget<Text>(
          find.descendant(
            of: find.byType(TuiMiddleEllipsisText),
            matching: find.byType(Text),
          ),
        );
        expect(textWidget.data, contains('…'));
        expect(textWidget.data!.length, lessThan(longName.length));
        expect(textWidget.maxLines, 1);
      },
    );

    testWidgets(
      'works on phone in a BottomSheet with touch-sized rows and search',
      (tester) async {
        String? picked;
        await tester.pumpWidget(
          _harness(
            size: const Size(390, 844),
            child: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  picked = await showTuiPickerMenu<String>(
                    context,
                    phone: true,
                    searchHint: 'Search branches',
                    entries: const [
                      TuiPickerHeader('Current & Recent'),
                      TuiPickerItem(
                        value: 'main',
                        label: 'main',
                        checked: true,
                      ),
                      TuiPickerFold(
                        id: 'remote',
                        label: 'Remote (1)',
                        initialOpen: false,
                        children: [
                          TuiPickerItem(value: 'origin/v2', label: 'origin/v2'),
                        ],
                      ),
                    ],
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.byType(BottomSheet), findsOneWidget);
        expect(find.text('origin/v2'), findsNothing);

        // Touch row height >= 44px on phone.
        final rowBox = tester.getSize(
          find
              .ancestor(of: find.text('main'), matching: find.byType(InkWell))
              .first,
        );
        expect(rowBox.height, greaterThanOrEqualTo(44));

        // Search opens Remote automatically and tap selects.
        await tester.enterText(find.byType(TextField), 'v2');
        await tester.pump();
        await tester.tap(find.text('origin/v2'));
        await tester.pumpAndSettle();
        expect(picked, 'origin/v2');
      },
    );
  });

  group('GitRepos.discover host command optimization & prunable worktrees', () {
    test('does not re-run git worktree list on worktrees already named by the first call, '
        'records branches, and skips prunable worktrees', () async {
      final sandbox = await Directory.systemTemp.createTemp('git-opt-1385');
      addTearDown(() => sandbox.delete(recursive: true));
      final real = await sandbox.resolveSymbolicLinks();

      final env = {
        'HOME': real,
        'XDG_CONFIG_HOME': real,
        'GIT_CONFIG_NOSYSTEM': '1',
      };
      Future<void> git(String dir, List<String> args) async {
        final r = await Process.run(
          'git',
          args,
          workingDirectory: dir,
          environment: env,
        );
        expect(r.exitCode, 0, reason: '${args.join(' ')}: ${r.stderr}');
      }

      final root = '$real/workspace';
      final mainRepo = '$root/app';
      await Directory(mainRepo).create(recursive: true);
      await git(mainRepo, ['init', '--quiet', '-b', 'main']);
      await git(mainRepo, ['config', 'user.name', 'Test']);
      await git(mainRepo, ['config', 'user.email', 'test@example.com']);
      await File('$mainRepo/README.md').writeAsString('hi\n');
      await git(mainRepo, ['add', '.']);
      await git(mainRepo, ['commit', '--quiet', '-m', 'init']);

      // Create 20 sibling worktrees directly under $root (depth 1, so `find`
      // sees every single one of them!) plus 1 prunable worktree whose folder
      // we delete.
      for (var i = 1; i <= 20; i++) {
        await git(mainRepo, [
          'worktree',
          'add',
          '--quiet',
          '-b',
          'wt-$i',
          '$root/wt-${i.toString().padLeft(2, '0')}',
        ]);
      }
      final gonePath = '$root/wt-gone';
      await git(mainRepo, [
        'worktree',
        'add',
        '--quiet',
        '-b',
        'gone',
        gonePath,
      ]);
      await Directory(gonePath).delete(recursive: true);

      // Wrap `git` in a shim that logs every `worktree list` invocation.
      final bin = '$real/bin';
      await Directory(bin).create();
      final logFile = '$real/git.log';
      final realGit = (await Process.run('which', [
        'git',
      ])).stdout.toString().trim();
      final shim = File('$bin/git')
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'printf "%s\\n" "\$*" >> "$logFile"\n'
          'exec "$realGit" "\$@"\n',
        );
      await Process.run('chmod', ['+x', shim.path]);

      Stream<String> run(String command) async* {
        final process = await Process.start(
          'sh',
          ['-c', command],
          environment: {
            ...env,
            'PATH': '$bin:/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin',
          },
        );
        yield* process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter());
      }

      final repos = GitRepos(run: run, start: root);
      await repos.discover();

      // Main repo + 20 live worktrees; the deleted prunable worktree is skipped.
      expect(repos.repos, hasLength(21));
      expect(repos.repos.any((r) => r.root == gonePath), isFalse);
      final wt1 = repos.repos.firstWhere((r) => r.name == 'wt-01');
      expect(wt1.mainRoot, mainRepo);
      expect(wt1.worktreeBranch, 'wt-1');

      // Count how many `worktree list` commands were sent to the host:
      // Before optimization: 21 (1 for main + 20 for each sibling worktree).
      // After optimization: 1!
      final invocations = await File(logFile).readAsLines();
      final worktreeListCalls = invocations
          .where((l) => l.contains('worktree list'))
          .length;
      // ignore: avoid_print
      print(
        'Host git worktree list calls for 1 repo + 20 sibling worktrees: $worktreeListCalls (before: 21)',
      );
      expect(worktreeListCalls, 1);
    });
  });
}
