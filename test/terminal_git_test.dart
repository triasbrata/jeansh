import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/git/git_diff.dart';
import 'package:sshbox/src/git/git_repo.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/file_browser_page.dart';
import 'package:sshbox/src/ui/termul/components.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/v2/git_mode.dart';
import 'package:sshbox/src/ui/v2/terminal_git.dart';
import 'package:sshbox/src/ui/terminal_link.dart';

import 'fake_file_browser.dart';

class _NoSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String? value) async {}

  @override
  Future<void> purgeHost(String hostId) async {}
}

const _main = '/home/me/dev';
const _agent = '/home/me/dev/.claude/worktrees/agent-x';

/// A folder name whose ^U, typed into readline or zle, wipes `cd '/x` off the
/// line so the Enter runs `touch pwned`.
const _hostile = '/home/me/x\u0015touch pwned #';

/// A host with one repository and one worktree of it, the way Claude Code
/// leaves them: each checkout answers with its own branch and its own
/// changes, told apart by the `-C` every command carries.
class _Shell
    implements
        SessionTransport,
        TerminalSession,
        FileBrowseCapable,
        CommandCapable {
  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async {
    (status as ValueNotifier<SessionStatus>).value = SessionStatus.connected;
    return this;
  }

  @override
  final status = ValueNotifier(SessionStatus.connected);

  @override
  Stream<String> get output => const Stream.empty();

  @override
  String? get failure => null;

  /// What reached the shell itself, as typed.
  final sent = <String>[];

  @override
  void send(String data) => sent.add(data);

  /// Whether the main checkout has a change, which no switch may carry off.
  bool dirty = true;

  /// Whether each checkout has something staged, to commit.
  bool staged = false;

  /// While set, a commit waits on it.
  Completer<void>? holdCommit;

  /// While set, a pull waits on it.
  Completer<void>? holdPull;

  /// While set, a push waits on it.
  Completer<void>? holdPush;

  /// When true, `git sync` reports an upstream branch ahead and behind.
  bool upstream = false;

  /// When true, `git pull` fails with a conflict in `lib/main.dart`.
  bool pullConflicts = false;

  /// When true, `git push` fails with a non-fast-forward rejection.
  bool pushRejected = false;

  /// While set, `git status` waits on it.
  Completer<void>? holdStatus;

  /// While true, the shell does not say where it is.
  bool mute = false;

  /// The folder looked from is not there.
  bool gone = false;

  /// The main checkout's branch, which a switch changes.
  String branch = 'main';

  /// What the shell is running, as the foreground probe reports it.
  String probe = 'sshbox\t42\t1\tbash\t/home/me';

  @override
  void resize(int columns, int rows, int pixelWidth, int pixelHeight) {}

  @override
  Future<void> dispose() async {}

  @override
  FileBrowser openFileBrowser() => FakeFileBrowser();

  /// Every command the panel ran, in order.
  final ran = <String>[];

  /// While set, the worktree's commands wait on it: a host slow to answer
  /// for the repository just picked.
  Completer<void>? holdAgent;

  /// The search for repositories is ended short of its end.
  bool cut = false;

  /// The search fails outright.
  bool broken = false;

  /// While set, the search says nothing and does not end.
  StreamController<String>? stuck;

  /// The search finds no repository, and says the guarded folders were left.
  bool nothing = false;

  @override
  Stream<String> run(String command, {bool pty = false}) {
    ran.add(command);
    final hold = command.contains("'commit'")
        ? holdCommit
        : command.contains("'pull'")
        ? holdPull
        : command.contains("'push'")
        ? holdPush
        : command.contains("'status'") && holdStatus != null
        ? holdStatus
        : command.contains("-C '$_agent'")
        ? holdAgent
        : null;
    Stream<String> said(List<String> lines, {int code = 0}) async* {
      if (hold != null) await hold.future;
      yield* Stream.fromIterable([...lines, '', '__jeansh_git_status:$code']);
    }

    if (command.contains('--show-toplevel')) {
      if (broken) return Stream.error(StateError('the disk is gone'));
      if (stuck case final stuck?) return stuck.stream;
      if (nothing) return Stream.fromIterable(['JSKIP']);
      if (gone) return Stream.fromIterable(['JGONE']);
      // What the search prints: the repository it found, then git's own
      // listing of that repository's worktrees.
      return Stream.fromIterable([
        _main,
        'worktree $_main',
        'HEAD 1111111',
        'branch refs/heads/main',
        '',
        'worktree $_agent',
        'HEAD 2222222',
        'branch refs/heads/agent',
        '',
        // A worktree whose folder name a clone or a tarball chose.
        'worktree $_hostile',
        'HEAD 4444444',
        'branch refs/heads/hostile',
        '',
        if (cut) 'JCUT',
      ]);
    }
    if (command.startsWith('sh -c ')) {
      // Never answered: the reader gives up by itself.
      return mute ? StreamController<String>().stream : Stream.value(probe);
    }
    if (command.contains("'ls-files'")) return said([]);
    // No remote. A fetch has an idle limit, under which a fake's stream does
    // not end on the test's clock.
    if (command.contains("'fetch'")) throw const GitException('No remote.');
    // Nothing half done: no merge, rebase or cherry-pick.
    if (command.contains('--git-path')) return const Stream.empty();
    final agent = command.contains("-C '$_agent'");
    if (command.contains("'commit'")) return said([]);
    if (command.contains("'--short'")) return said(['abc1234']);
    if (command.contains("'switch'")) {
      branch = 'feature';
      return said([]);
    }
    if (command.contains("'--abbrev-ref'")) {
      return said([agent ? 'agent' : branch]);
    }
    if (command.contains("'rev-list'") &&
        command.contains('@{upstream}...HEAD')) {
      return upstream
          ? said(['1\t1'])
          : said(['fatal: no upstream'], code: 128);
    }
    if (command.contains("'pull'")) {
      return pullConflicts
          ? said([
              'CONFLICT (content): Merge conflict in lib/main.dart',
            ], code: 1)
          : said([]);
    }
    if (command.contains("'push'")) {
      return pushRejected
          ? said(['! [rejected] main -> main (non-fast-forward)'], code: 1)
          : said([]);
    }
    if (command.contains("'status'")) {
      if (pullConflicts) return said(['UU lib/main.dart']);
      if (staged) return said(['M  lib/main.dart']);
      return said([
        if (agent) ' M lib/agent.dart' else if (dirty) ' M lib/main.dart',
      ]);
    }
    if (command.contains("'for-each-ref'")) {
      final main = !agent && branch == 'main';
      return said([
        '${main ? '*' : ' '}\trefs/heads/main\t',
        '${agent ? '*' : ' '}\trefs/heads/agent\t',
        '${!agent && branch == 'feature' ? '*' : ' '}\trefs/heads/feature\t',
        ' \trefs/remotes/origin/HEAD\trefs/remotes/origin/main',
        ' \trefs/remotes/origin/main\t',
      ]);
    }
    if (command.contains("'log'")) {
      return said([
        if (command.contains("'refs/heads/feature'") ||
            (!agent && branch == 'feature' && !command.contains("'refs/")))
          '3333333\tme\t5 minutes ago\tFeature work'
        else if (agent)
          '2222222\tme\t1 hour ago\tWork in the worktree'
        else
          '1111111\tme\t2 hours ago\tThe first commit',
      ]);
    }
    return said([]);
  }
}

/// How a search names the folder it looks from, inside its `sh -c`.
String _from(String folder) => "w='\\''$folder'\\''";

/// Lets the git commands finish. Not pumpAndSettle: the progress bar runs
/// while they do.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  late _Shell shell;
  late LiveSession session;
  late List<GitDiff> opened;
  late int shown;
  VoidCallback? closing;

  /// The list on [session], as the tab and the drawer build it.
  Future<void> show(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: TerminalGit(
          session: session,
          secrets: _NoSecrets(),
          onOpenDiff: opened.add,
          onOpenWeb: (_) {},
          onShowTerminal: () => shown++,
          onClose: closing,
        ),
      ),
    );
    await _settle(tester);
  }

  Future<void> pumpList(
    WidgetTester tester, {
    void Function(_Shell shell)? before,
    VoidCallback? onClose,
  }) async {
    shell = _Shell();
    before?.call(shell);
    opened = [];
    shown = 0;
    session = LiveSession(
      host: const HostProfile(
        id: 'host-1',
        label: 'box',
        host: '10.0.2.2',
        username: 'me',
      ),
      transport: (_, _) => shell,
    );
    addTearDown(session.dispose);
    await session.connect(secrets: _NoSecrets());
    closing = onClose;
    await show(tester);
  }

  /// The searches for repositories, each naming the folder it looked from.
  List<String> searches() => [
    for (final command in shell.ran)
      if (command.contains('--show-toplevel')) command,
  ];

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await _settle(tester);
  }

  GitModeController list(WidgetTester tester) =>
      tester.widget<GitMode>(find.byType(GitMode)).projects.single.controller;

  /// The commands run that hold [word].
  List<String> asked(String word) => [
    for (final command in shell.ran)
      if (command.contains(word)) command,
  ];

  /// The commands that change what is staged.
  List<String> staging() => [...asked("'add'"), ...asked("'restore'")];

  const moved = 'Git is on another repository now: nothing was changed.';

  Future<void> pickRepo(WidgetTester tester, String name) async {
    await tap(tester, find.text('Git · dev'));
    await tap(tester, find.textContaining(name).last);
  }

  testWidgets(
    'the list is of the folder the terminal is in, and moves with it',
    (tester) async {
      await pumpList(tester);
      expect(searches().single, contains(_from('/home/me')));
      expect(find.text('Git · dev'), findsOneWidget);
      expect(find.text('main.dart'), findsOneWidget);
      expect(find.byTooltip('Close'), findsNothing);

      shell.probe = 'sshbox\t42\t1\tbash\t/srv/web';
      await tap(tester, find.byTooltip('Git actions'));
      await tap(tester, find.text('Refresh'));
      expect(searches().last, contains(_from('/srv/web')));
    },
  );

  /// The commit box's words.
  String typed(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  Future<void> type(WidgetTester tester, String words) async {
    await tester.enterText(find.byType(TextField), words);
    await _settle(tester);
  }

  /// The commits run, each naming its repository by its `-C`.
  List<String> commits() => [
    for (final command in shell.ran)
      if (command.contains("'commit'")) command,
  ];

  Future<void> cd(WidgetTester tester, String folder) async {
    shell.probe = 'sshbox\t42\t1\tbash\t$folder';
    await tap(tester, find.byTooltip('Git actions'));
    await tap(tester, find.text('Refresh'));
  }

  testWidgets('each repository has a commit message of its own, after a cd and '
      'after a pick in the header', (tester) async {
    await pumpList(tester, before: (shell) => shell.staged = true);
    await type(tester, 'fix for dev');

    await cd(tester, _agent);
    expect(find.bySemanticsLabel('Branch agent'), findsOneWidget);
    expect(typed(tester), '');
    await type(tester, 'fix for the agent');

    await cd(tester, _main);
    expect(typed(tester), 'fix for dev');

    // Answered at once, with no frame between the two repositories.
    await pickRepo(tester, 'agent-x');
    expect(typed(tester), 'fix for the agent');
  });

  testWidgets('a commit sent empties its own repository\'s message alone', (
    tester,
  ) async {
    await pumpList(tester, before: (shell) => shell.staged = true);
    await type(tester, 'fix for dev');
    await cd(tester, _agent);
    await type(tester, 'fix for the agent');

    await tap(tester, find.text('Commit 1 file'));
    expect(commits().single, contains("-C '$_agent'"));
    expect(commits().single, contains('fix for the agent'));
    expect(typed(tester), '');
    await cd(tester, _main);
    expect(typed(tester), 'fix for dev');
  });

  testWidgets('a Commit pressed just as the repository changes commits '
      'nothing, and says so', (tester) async {
    await pumpList(tester, before: (shell) => shell.staged = true);
    await type(tester, 'fix for dev');
    shownToasts.clear();

    // The press lands on the box of the repository still drawn.
    list(tester).moveTo(_agent);
    await tap(tester, find.text('Commit 1 file'));

    expect(commits(), isEmpty);
    expect(shownToasts, [moved]);
    expect(typed(tester), '');
    // The toast lies over the header's menu until it goes.
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    await cd(tester, _main);
    expect(typed(tester), 'fix for dev');
  });

  testWidgets('a cd while a commit runs leaves it to the repository shown at '
      'the press, and the new one is read', (tester) async {
    await pumpList(tester, before: (shell) => shell.staged = true);
    await type(tester, 'fix for dev');
    final git = list(tester);
    shell.holdCommit = Completer<void>();
    await tap(tester, find.text('Commit 1 file'));

    // The new repository is slow to answer: its read is still under way as
    // the commit ends.
    shell.holdAgent = Completer<void>();
    git.moveTo(_agent);
    await _settle(tester);
    shell.holdCommit!.complete();
    await _settle(tester);
    shell.holdAgent!.complete();
    await _settle(tester);

    expect(commits().single, contains("-C '$_main'"));
    expect(find.bySemanticsLabel('Branch agent'), findsOneWidget);
    expect(typed(tester), '');
    expect(git.draft(_main).text, '');
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('words typed while a commit runs are kept', (tester) async {
    await pumpList(tester, before: (shell) => shell.staged = true);
    await type(tester, 'first');
    shell.holdCommit = Completer<void>();
    await tap(tester, find.text('Commit 1 file'));

    await type(tester, 'next');
    shell.holdCommit!.complete();
    await _settle(tester);

    expect(commits().single, contains('first'));
    expect(typed(tester), 'next');
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets(
    'a dropped shell turns off the repository menu, Back to and Pick a folder',
    (tester) async {
      await pumpList(tester, before: (shell) => shell.cut = true);
      list(tester).lookIn('/home/me/dev');
      await _settle(tester);
      expect(find.text('main.dart'), findsOneWidget);
      final searched = searches().length;

      (shell.status as ValueNotifier<SessionStatus>).value =
          SessionStatus.failed;
      await _settle(tester);

      // Repository name menu in _header stays off and keeps the list.
      await tap(tester, find.text('Git · dev'));
      expect(find.text('Search repositories and worktrees'), findsNothing);
      expect(find.text('main.dart'), findsOneWidget);

      // Back to… in _body is off and searches nothing.
      await tap(tester, find.text("Back to the terminal's folder"));
      expect(searches(), hasLength(searched));
      expect(find.text('main.dart'), findsOneWidget);

      // Pick a folder on the cut short card is off.
      final pickButton = tester.widget<TuiButton>(
        find.byWidgetPredicate(
          (w) => w is TuiButton && w.label == 'Pick a folder',
        ),
      );
      expect(pickButton.onPressed, isNull);
    },
  );

  testWidgets(
    'a sync that conflicts or is rejected after moving says nothing on the '
    'new repository',
    (tester) async {
      await pumpList(
        tester,
        before: (shell) {
          shell.upstream = true;
          shell.pullConflicts = true;
        },
      );
      shownToasts.clear();
      shell.holdPull = Completer<void>();
      await tap(tester, find.bySemanticsLabel('Sync'));
      expect(find.text('Syncing main…'), findsOneWidget);

      list(tester).moveTo(_agent);
      await _settle(tester);
      expect(find.bySemanticsLabel('Branch agent'), findsOneWidget);
      expect(find.text('Syncing main…'), findsNothing);

      shell.holdPull!.complete();
      for (var i = 0; i < 5 && list(tester).acting; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await _settle(tester);
      }
      expect(
        find.descendant(
          of: find.byType(GitMode),
          matching: find.text('Pull stopped: conflicts in 1 file'),
        ),
        findsNothing,
      );
      expect(list(tester).syncError, isNull);
      expect(list(tester).rejected, isFalse);
      expect(shownToasts, ['Pull stopped: conflicts in 1 file']);
      await tester.pump(const Duration(seconds: 6));

      // Now test rejected push after moving.
      shownToasts.clear();
      shell.pullConflicts = false;
      shell.pushRejected = true;
      shell.holdPull = null;
      shell.holdPush = Completer<void>();
      await tap(tester, find.bySemanticsLabel('Sync'));
      expect(find.text('Syncing agent…'), findsOneWidget);

      list(tester).moveTo(_main);
      await _settle(tester);
      expect(find.bySemanticsLabel('Branch main'), findsOneWidget);
      expect(find.text('Syncing agent…'), findsNothing);

      shell.holdPush!.complete();
      for (var i = 0; i < 5 && list(tester).acting; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await _settle(tester);
      }
      expect(
        find.descendant(
          of: find.byType(GitMode),
          matching: find.text(const GitPushRejected().message),
        ),
        findsNothing,
      );
      expect(list(tester).rejected, isFalse);
      expect(list(tester).syncError, isNull);
      expect(shownToasts, [const GitPushRejected().message]);
      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets(
    'Sync and Create branch pressed just as the repository changes do nothing '
    'and say so',
    (tester) async {
      await pumpList(tester, before: (shell) => shell.upstream = true);
      shownToasts.clear();
      final beforeSync = shell.ran.length;

      list(tester).moveTo(_agent);
      await tap(tester, find.bySemanticsLabel('Sync'));
      expect(
        shell.ran
            .skip(beforeSync)
            .where((c) => c.contains("'pull'") || c.contains("'push'")),
        isEmpty,
      );
      expect(shownToasts, [moved]);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();

      // Now test Create branch pressed just as the repository changes.
      await _settle(tester);
      await tap(tester, find.byTooltip('Git actions'));
      await tap(tester, find.text('New branch…'));
      await tester.enterText(
        find.descendant(
          of: find.widgetWithText(TuiInput, 'Branch name'),
          matching: find.byType(TextField),
        ),
        'stale',
      );
      await _settle(tester);
      shownToasts.clear();
      final beforeBranch = shell.ran.length;

      list(tester).moveTo(_main);
      await tap(tester, find.bySemanticsLabel('Create'));
      expect(
        shell.ran
            .skip(beforeBranch)
            .where((c) => c.contains("'checkout'") || c.contains("'--create=")),
        isEmpty,
      );
      expect(shownToasts, [moved]);
      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets('a read that fails as the shell drops leaves the list', (
    tester,
  ) async {
    await pumpList(tester);
    shell.holdStatus = Completer<void>();
    unawaited(list(tester).refresh());
    await _settle(tester);
    (shell.status as ValueNotifier<SessionStatus>).value = SessionStatus.failed;
    shell.holdStatus!.complete();
    await _settle(tester);
    expect(list(tester).readError, isNotNull);
    expect(find.text('main.dart'), findsOneWidget);
    expect(find.text('Could not read Git status'), findsNothing);
  });

  testWidgets('Stage picked from a menu its repository was left behind '
      'changes nothing', (tester) async {
    await pumpList(tester);
    await tester.longPress(find.text('main.dart'));
    await _settle(tester);
    shownToasts.clear();
    list(tester).moveTo(_agent);
    await _settle(tester);
    await tap(tester, find.text('Stage'));
    expect(staging(), isEmpty);
    expect(shownToasts, [moved]);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('Unstage pressed just as the repository changes changes '
      'nothing', (tester) async {
    await pumpList(tester, before: (shell) => shell.staged = true);
    shownToasts.clear();
    list(tester).moveTo(_agent);
    await tap(tester, find.byTooltip('Unstage lib/main.dart'));
    expect(staging(), isEmpty);
    expect(shownToasts, [moved]);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('Stage All pressed just as the repository changes changes '
      'nothing', (tester) async {
    await pumpList(tester);
    shownToasts.clear();
    list(tester).moveTo(_agent);
    await tap(tester, find.byTooltip('Stage All'));
    expect(staging(), isEmpty);
    expect(shownToasts, [moved]);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('shut and opened again, the list is on the repository picked, '
      'and then on the folder picked, with no new search or fetch', (
    tester,
  ) async {
    await pumpList(tester);
    await pickRepo(tester, 'agent-x');
    final searched = searches().length;
    final fetched = asked("'fetch'").length;

    await tester.pumpWidget(const SizedBox());
    await show(tester);
    expect(find.bySemanticsLabel('Branch agent'), findsOneWidget);
    expect(searches(), hasLength(searched));
    expect(asked("'fetch'"), hasLength(fetched));

    list(tester).lookIn('/srv/web');
    await _settle(tester);
    await tester.pumpWidget(const SizedBox());
    await show(tester);
    expect(find.text('Looking in /srv/web'), findsOneWidget);
  });

  testWidgets('a shell slow to say where it is does not move the list, shut '
      'and opened again or not', (tester) async {
    await pumpList(tester);
    await cd(tester, '/srv/web');
    shell.mute = true;
    await tap(tester, find.byTooltip('Git actions'));
    await tap(tester, find.text('Refresh'));
    await tester.pump(const Duration(seconds: 4));
    await _settle(tester);
    expect(list(tester).folder, '/srv/web');

    await tester.pumpWidget(const SizedBox());
    await show(tester);
    await tester.pump(const Duration(seconds: 4));
    await _settle(tester);
    expect(list(tester).folder, '/srv/web');
  });

  testWidgets('a cd asks no remote; the first read and Refresh do', (
    tester,
  ) async {
    await pumpList(tester);
    expect(asked("'fetch'"), hasLength(1));
    list(tester).moveTo(_agent);
    await _settle(tester);
    expect(find.bySemanticsLabel('Branch agent'), findsOneWidget);
    expect(asked("'fetch'"), hasLength(1));

    // Refresh that finds the shell moved fetches where it has moved to.
    shell.probe = 'sshbox\t42\t1\tbash\t$_main';
    await tap(tester, find.byTooltip('Git actions'));
    await tap(tester, find.text('Refresh'));
    expect(asked("'fetch'").last, contains("-C '$_main'"));
  });

  testWidgets('a folder that is gone says so', (tester) async {
    await pumpList(tester, before: (shell) => shell.gone = true);
    expect(find.text('Folder not found'), findsOneWidget);
    expect(find.text('me is gone, or cannot be opened.'), findsOneWidget);
    expect(find.text('Not a Git repository'), findsNothing);
    expect(find.text('Pick a folder'), findsOneWidget);
  });

  testWidgets('a change tapped asks for its diff', (tester) async {
    await pumpList(tester);
    await tap(tester, find.text('main.dart'));
    expect(opened.single.title, 'main.dart · diff');
  });

  testWidgets('a dropped shell keeps the list on screen with its actions off, '
      'and once it is back the folder is read again', (tester) async {
    await pumpList(tester);
    shownToasts.clear();
    (shell.status as ValueNotifier<SessionStatus>).value = SessionStatus.failed;
    await _settle(tester);
    expect(find.text('main.dart'), findsOneWidget);
    expect(find.text('Could not read Git status'), findsNothing);
    await tester.longPress(find.text('main.dart'));
    await _settle(tester);
    await tap(tester, find.text('Stage'));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    // Last: a button that is off lets the press fold its section.
    await tap(tester, find.byTooltip('Stage All'));
    expect(shownToasts, isEmpty);
    expect(staging(), isEmpty);
    await tap(tester, find.textContaining('Changes (1)'));
    expect(staging(), isEmpty);

    shell.probe = 'sshbox\t42\t1\tbash\t/srv/web';
    await tap(tester, find.text('Not connected. Reconnect'));
    // The sheet lets the old connection go first, which ends on the real
    // event loop.
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await _settle(tester);
    }
    expect(session.isConnected, isTrue);
    expect(searches().last, contains(_from('/srv/web')));
    expect(find.text('main.dart'), findsOneWidget);
  });

  testWidgets('in a drawer the header has a button that shuts it', (
    tester,
  ) async {
    var closed = 0;
    await pumpList(tester, onClose: () => closed++);
    await tap(tester, find.byTooltip('Close'));
    expect(closed, 1);
  });

  testWidgets('a search cut short says so, keeps what it found, and another '
      'folder can be picked, with the way back', (tester) async {
    await pumpList(tester, before: (shell) => shell.cut = true);
    expect(find.text('The search for repositories was cut short.'), findsOne);
    expect(find.text('main.dart'), findsOne);

    shell.cut = false;
    await tap(tester, find.text('Pick a folder'));
    await tap(tester, find.text('▸ dev'));
    await tap(tester, find.bySemanticsLabel('Use this folder'));
    expect(searches(), hasLength(2));
    expect(searches().last, contains(_from('/home/me/dev')));
    expect(
      find.text('The search for repositories was cut short.'),
      findsNothing,
    );

    expect(find.textContaining('Looking in '), findsOne);
    await tap(tester, find.text('Back to the terminal\'s folder'));
    expect(find.textContaining('Looking in '), findsNothing);
    expect(searches().last, contains(_from('/home/me')));
  });

  testWidgets('a folder picked with no repository says so, and offers '
      'another and the way back', (tester) async {
    await pumpList(tester, before: (shell) => shell.cut = true);
    await tap(tester, find.text('Pick a folder'));
    shell.cut = false;
    shell.nothing = true;
    await tap(tester, find.text('▸ dev'));
    await tap(tester, find.bySemanticsLabel('Use this folder'));
    expect(find.text('Not a Git repository'), findsOneWidget);
    expect(find.text('Pick a folder'), findsOneWidget);

    shell.nothing = false;
    await tap(tester, find.text('Back to the terminal\'s folder'));
    expect(find.text('main.dart'), findsOneWidget);
  });

  testWidgets('a search that fails outright offers another folder', (
    tester,
  ) async {
    await pumpList(tester, before: (shell) => shell.broken = true);
    expect(find.textContaining('the disk is gone'), findsOne);
    expect(find.text('Pick a folder'), findsOne);
  });

  testWidgets('a search under way is ended as the list goes', (tester) async {
    var hungUp = false;
    await pumpList(
      tester,
      before: (shell) =>
          shell.stuck = StreamController(onCancel: () => hungUp = true),
    );
    expect(hungUp, isFalse);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    expect(hungUp, isTrue);
  });

  testWidgets('a worktree is among the repositories, and picking it shows none '
      'of the last one\'s branch or changes', (tester) async {
    await pumpList(tester);
    expect(find.bySemanticsLabel('Branch main'), findsOneWidget);

    shell.holdAgent = Completer<void>();
    await pickRepo(tester, 'agent-x');
    expect(find.bySemanticsLabel('Branch main'), findsNothing);
    expect(find.text('main.dart'), findsNothing);

    shell.holdAgent!.complete();
    await _settle(tester);
    expect(find.bySemanticsLabel('Branch agent'), findsOneWidget);
    expect(find.text('agent.dart'), findsOneWidget);
    expect(shell.ran.last, contains("-C '$_agent'"));
  });

  testWidgets('Open in terminal takes the shell to the worktree picked and '
      'shows it, and is refused while a program holds the shell', (
    tester,
  ) async {
    await pumpList(tester);
    await pickRepo(tester, 'agent-x');

    shell.probe = 'sshbox\t42\t0\tclaude\t/home/me';
    await tap(tester, find.byTooltip('Open in terminal'));
    expect(find.text('claude is running — not moving the shell'), findsOne);
    expect(shell.sent, isEmpty);
    expect(shown, 0);
    // The toast sits over the header until it goes.
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();

    shell.probe = 'sshbox\t42\t1\tbash\t/home/me';
    await tap(tester, find.byTooltip('Open in terminal'));
    expect(shell.sent, ['cd $_agent\n']);
    expect(shown, 1);
  });

  testWidgets('Open in terminal types nothing for a worktree whose name holds '
      'a control character', (tester) async {
    await pumpList(tester);
    await pickRepo(tester, 'touch pwned');

    await tap(tester, find.byTooltip('Open in terminal'));
    expect(find.text(LiveSession.controlRefusal), findsOneWidget);
    expect(shell.sent, isEmpty);
    expect(shown, 0);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('the files drawer\'s Open in terminal types nothing for a folder '
      'whose name holds a control character', (tester) async {
    final shell = _Shell();
    final session = LiveSession(
      host: const HostProfile(
        id: 'host-1',
        label: 'box',
        host: '10.0.2.2',
        username: 'me',
      ),
      transport: (_, _) => shell,
    );
    addTearDown(session.dispose);
    await session.connect(secrets: _NoSecrets());
    final files = FakeFileBrowser();
    await files.makeDirectory(_hostile);
    final refused = <String?>[];
    // The terminal page's own link, minus its toast: Open in terminal reaches
    // the shell through the session's changeDirectory and nothing else.
    final link = TerminalLink(
      typePath: (_) {},
      changeDirectory: (path) async =>
          refused.add(await session.changeDirectory(path)),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: FileBrowserPage(
          browser: files,
          title: 'box',
          terminal: link,
          onClose: () {},
          onFileSelected: (_, {line}) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('x\u0015touch pwned #'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open in terminal'));
    await tester.pumpAndSettle();
    expect(refused, [LiveSession.controlRefusal]);
    expect(shell.sent, isEmpty);

    // What the old code typed, and what the session types now, each into an
    // interactive bash on a real terminal: the old line ran the command.
    Future<bool> ran(String typed) => tester
        .runAsync(() async {
          final dir = await Directory.systemTemp.createTemp('cd-pty');
          try {
            final bash = await Process.start(
              'script',
              ['-qfc', 'bash --norc --noprofile -i', '/dev/null'],
              workingDirectory: dir.path,
              environment: {'HOME': dir.path, 'PS1': r'$ ', 'TERM': 'dumb'},
            );
            bash.stdout.drain<void>();
            bash.stderr.drain<void>();
            bash.stdin.write(typed);
            await Future<void>.delayed(const Duration(milliseconds: 500));
            bash.stdin.write('exit\n');
            await bash.exitCode.timeout(const Duration(seconds: 10));
            return File('${dir.path}/pwned').existsSync();
          } finally {
            await dir.delete(recursive: true);
          }
        })
        .then((value) => value!);
    // util-linux's script; a Mac's takes other arguments.
    if (Platform.isLinux) {
      expect(await ran('cd ${LiveSession.shellQuote(_hostile)}\n'), isTrue);
      expect(await ran(shell.sent.join()), isFalse);
    }

    // An ordinary folder still goes.
    await tester.longPress(find.text('dev'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open in terminal'));
    await tester.pumpAndSettle();
    expect(refused.last, isNull);
    expect(shell.sent, ['cd /home/me/dev\n']);
  });
}
