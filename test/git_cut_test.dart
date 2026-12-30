import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/git/git_repo.dart';
import 'package:sshbox/src/ui/v2/git_mode.dart';

/// A host whose search for repositories answers as the test says.
class _Host {
  /// The searches asked for, the last one's lines added by the test.
  final searches = <StreamController<String>>[];
  final asked = <String>[];
  var hungUp = 0;

  Stream<String> run(String command) {
    asked.add(command);
    if (!command.contains('--show-toplevel')) {
      return Stream.fromIterable(['', '__jeansh_git_status:0']);
    }
    final search = StreamController<String>(onCancel: () => hungUp++);
    searches.add(search);
    return search.stream;
  }

  String folderAsked() => asked.lastWhere((c) => c.contains('--show-toplevel'));
}

void main() {
  late _Host host;
  late GitModeController git;

  setUp(() {
    host = _Host();
    git = GitModeController(run: host.run, folder: '/home/me');
    addTearDown(git.dispose);
  });

  testWidgets('a search under way is ended once nothing shows it', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GitMode(
            projects: [
              (
                controller: git,
                title: null,
                picked: true,
                onOpenTerminal: null,
              ),
            ],
            view: GitViewState(),
            hostName: 'box',
            connected: true,
            onRetry: () async {},
            onOpenDiff: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(host.searches, hasLength(1));
    expect(host.hungUp, 0);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    expect(host.hungUp, 1);
    expect(git.reading, isFalse);
    expect(git.readError, isNull);
  });

  testWidgets('a host that says no more is not waited for', (tester) async {
    var hungUp = 0;
    final said = StreamController<String>(onCancel: () => hungUp++);
    final repos = GitRepos(run: (_) => said.stream, start: '/w');
    addTearDown(repos.dispose);
    unawaited(repos.discover());

    // Counted from the last line, so one still talking is waited for.
    await tester.pump(const Duration(seconds: 8));
    said.add('/w/app');
    await tester.pump(const Duration(seconds: 8));
    expect(repos.loading, isTrue);

    await tester.pump(const Duration(seconds: 3));

    expect(repos.loading, isFalse);
    expect(repos.cut, isTrue);
    expect(repos.repos.map((repo) => repo.root), ['/w/app']);
    expect(hungUp, 1);
  });

  test('a search stopped as it ends says nothing', () async {
    late final GitRepos repos;
    repos = GitRepos(
      run: (_) => Stream<String>.value('/w/app').transform(
        StreamTransformer.fromHandlers(
          handleDone: (sink) {
            sink.close();
            // Ended, and discover not yet run on.
            repos.stop();
          },
        ),
      ),
      start: '/w',
    );
    addTearDown(repos.dispose);

    await repos.discover();

    expect(repos.loading, isFalse);
    expect(repos.repos, isEmpty);
  });

  test('a folder picked stands until the followed terminal moves', () async {
    Future<void> answer() async {
      await pumpEventQueue();
      final search = host.searches.last;
      search.add('JCUT');
      await search.close();
      await pumpEventQueue();
    }

    unawaited(git.refresh());
    await answer();
    expect(git.cut, isTrue);
    expect(git.notRepository, isTrue);

    git.lookIn('/srv/code');
    await answer();
    expect(host.folderAsked(), contains('/srv/code'));

    // The terminal is read again every few seconds, where it was.
    git.moveTo('/home/me');
    expect(git.folder, '/srv/code');
    git.moveTo('/tmp');
    expect(git.folder, '/tmp');
    await answer();
    expect(host.folderAsked(), contains('/tmp'));

    // Picked again, the same folder is searched again.
    final before = host.searches.length;
    git.lookIn('/tmp');
    await answer();
    expect(host.searches, hasLength(before + 1));
  });
}
