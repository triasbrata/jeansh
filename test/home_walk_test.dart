@TestOn('linux || mac-os')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/files/grep_fallback.dart';
import 'package:sshbox/src/files/home_walk.dart';
import 'package:sshbox/src/files/project_search.dart';
import 'package:sshbox/src/git/git_repo.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// Waits for [done], a few seconds at most.
Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 500 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

/// Every walk here is of a made-up home, never of this machine's own.
void main() {
  late Directory temp;
  late String home;
  late String bin;

  void write(String name, [String text = 'needle\n']) => File('$home/$name')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  /// A program of the test's own, ahead of the system's on PATH.
  void standIn(String name, String script) {
    File('$bin/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n$script\n');
    Process.runSync('chmod', ['+x', '$bin/$name']);
  }

  void system(String name) => standIn('uname', 'echo $name');

  Map<String, String> env() => {'HOME': home, 'PATH': '$bin:/usr/bin:/bin'};

  Future<Process> start(String command) => Process.start(
    '/bin/sh',
    ['-c', command],
    environment: env(),
    includeParentEnvironment: false,
  );

  /// [command]'s lines, its stdin open for as long as they come.
  Stream<String> run(String command) async* {
    final process = await start(command);
    unawaited(process.stderr.drain<void>());
    try {
      yield* process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter());
    } finally {
      process.stdin.close().ignore();
    }
  }

  setUp(() {
    temp = Directory.systemTemp.createTempSync('home-walk');
    // A name that a -path pattern would read as more than itself.
    home = '${temp.resolveSymbolicLinksSync()}/me [1]';
    bin = '${temp.path}/bin';
    Directory(home).createSync();
    Directory(bin).createSync();
  });
  tearDown(() => temp.deleteSync(recursive: true));

  const guarded = [
    'Library',
    'Music',
    'Pictures',
    'Movies',
    'Desktop',
    'Documents',
    'Downloads',
    'Public',
    '.Trash',
    'Dropbox',
    'Google Drive',
    'OneDrive - Work',
  ];
  const caches = [
    '.cache/pip',
    'node_modules/dep',
    'code/node_modules',
    '.cargo/git',
    '.pub-cache/git',
    'go/pkg',
  ];

  group('the search for repositories', () {
    setUp(() {
      // git itself is only asked about the home, which is no checkout.
      standIn('git', 'exit 1');
      for (final folder in [...guarded, ...caches, 'code/app', 'w/Documents']) {
        Directory('$home/$folder/.git').createSync(recursive: true);
      }
    });

    Future<List<String>> found(String from) async {
      final repos = GitRepos(run: run, start: from);
      await repos.discover();
      expect(repos.failed, isFalse, reason: repos.problem);
      expect(repos.cut, isFalse);
      return [
        for (final repo in repos.repos) repo.root.replaceFirst('$home/', ''),
      ]..sort();
    }

    test('from the home, a Mac keeps out of the guarded folders and the '
        'caches', () async {
      system('Darwin');

      expect(await found(home), ['code/app', 'w/Documents']);
      expect(await found(GitRepos.loginHome), ['code/app', 'w/Documents']);
      expect(await found('$home/'), ['code/app', 'w/Documents']);
    });

    test('elsewhere the guarded names are folders like any other', () async {
      system('Linux');

      expect(
        await found(home),
        [...guarded, 'code/app', 'w/Documents']..sort(),
      );
    });

    test('from above the home, the home is kept out of the same way', () async {
      system('Darwin');
      Directory('${temp.path}/me [1]/.git').createSync();

      final from = home.substring(0, home.lastIndexOf('/'));
      // Three levels from there reach no further than the home's folders.
      expect(await found(from), isNot(contains('Documents')));
      expect(await found(from), isNot(contains('Pictures')));
      expect(await found(from), isNot(contains('.Trash')));
      expect(await found(from), contains(home));
    });

    test('a guarded folder the person opened is searched whole', () async {
      system('Darwin');
      Directory('$home/Documents/w/node_modules/.git')
          .createSync(recursive: true);

      expect(await found('$home/Documents'), ['Documents/w/node_modules']);
    });

    test(
      'a search that stands still is ended, and shows what it had',
      () async {
        system('Darwin');
        standIn(
          'find',
          'echo \$\$ > "$bin/find.pid"\necho "$home/code/app"\nexec sleep 60',
        );
        final repos = GitRepos(run: run, start: home, seconds: 1);

        final took = Stopwatch()..start();
        await repos.discover();

        expect(took.elapsed, lessThan(const Duration(seconds: 30)));
        expect(repos.cut, isTrue);
        expect(repos.repos.map((repo) => repo.root), ['$home/code/app']);
        expect(repos.problem, isNull);
      },
    );

    test('one ended with nothing found says it was cut short', () async {
      system('Linux');
      standIn('find', 'exec sleep 60');
      final repos = GitRepos(run: run, start: home, seconds: 1);

      await repos.discover();

      expect(repos.cut, isTrue);
      expect(repos.problem, contains('cut short'));
    });

    group('leaves nothing running', () {
      /// Each program of the search says its pid, so that all can be asked
      /// after.
      setUp(() {
        system('Darwin');
        for (final name in ['find', 'sleep', 'cat']) {
          standIn(
            name,
            'echo \$\$ >> "$bin/pids"\n'
            '${name == 'find' ? 'exec /bin/sleep 60' : 'exec /bin/$name "\$@"'}',
          );
        }
      });

      List<String> pids() {
        final said = File('$bin/pids');
        return said.existsSync() ? said.readAsLinesSync() : const [];
      }

      bool gone(String pid) =>
          Process.runSync('/bin/sh', [
            '-c',
            'kill -0 $pid 2>/dev/null',
          ]).exitCode !=
          0;

      /// find, the limit's sleep and the watcher's cat are all up.
      Future<void> searching() async {
        await _until(() => pids().length == 3);
        addTearDown(
          () => Process.runSync('/bin/sh', ['-c', 'kill ${pids().join(' ')}']),
        );
        expect(pids().where(gone), isEmpty);
      }

      Future<(SessionTransport, TerminalSession)> local() async {
        final transport = LocalTransport(windows: false, environment: env());
        final session = await transport.connect(
          host: localHost(),
          secrets: InMemorySecretStore(),
          columns: 80,
          rows: 24,
          shell: false,
        );
        addTearDown(session.dispose);
        return (transport, session);
      }

      test('when the panel is closed, on this machine', () async {
        final (_, session) = await local();
        final repos = GitRepos(
          run: (session as CommandCapable).run,
          start: home,
          seconds: 40,
        );
        final search = repos.discover();
        await searching();

        repos.dispose();

        await search;
        await _until(() => pids().every(gone));
      });

      test('when stdin ends, which is what a host gets of a dropped '
          'connection or a quit app', () async {
        String? command;
        final asked = GitRepos(
          run: (line) {
            command = line;
            return const Stream.empty();
          },
          start: home,
          seconds: 40,
        );
        await asked.discover();
        final process = await start(command!);
        unawaited(process.stdout.drain<void>());
        unawaited(process.stderr.drain<void>());
        await searching();

        await process.stdin.close();

        await _until(() => pids().every(gone));
        await process.exitCode.timeout(const Duration(seconds: 5));
      });

      test('when the search ends by itself', () async {
        // Quick, but not before both watchers are up.
        standIn('find', 'echo \$\$ >> "$bin/pids"\nexec /bin/sleep 1');
        final repos = GitRepos(run: run, start: home, seconds: 40);

        await repos.discover();

        expect(repos.cut, isFalse);
        expect(pids(), hasLength(3));
        await _until(() => pids().every(gone));
      });
    });
  });

  group('the other walks', () {
    setUp(() {
      system('Darwin');
      for (final folder in [...guarded, ...caches, 'code/app', 'w/Documents']) {
        write('$folder/a.txt');
      }
    });

    const kept = ['code/app/a.txt', 'w/Documents/a.txt'];

    Future<List<String>> lines(String command) => run(command).toList();

    test('the content search of a home keeps out, and finds in a folder '
        'opened', () async {
      Future<List<String>> hits(String folder) async => [
        for (final hit in parseProjectSearch(
          folder,
          await lines(projectSearchCommand(folder, 'needle')),
        )!.hits)
          hit.path.replaceFirst('$home/', ''),
      ];

      expect(await hits(home), kept);
      expect(await hits('$home/Documents'), ['Documents/a.txt']);
    });

    test('the names of a home are read without them', () async {
      final names = parseProjectFiles(await lines(projectFilesCommand(home)))!;

      expect(
        names.where((name) => name.endsWith('a.txt')).toList()..sort(),
        kept,
      );
      expect(names, isNot(contains('Documents/a.txt')));
      expect(
        parseProjectFiles(await lines(projectFilesCommand('$home/Documents'))),
        ['a.txt'],
      );
    });

    test('the files drawer searches a home without them', () async {
      Future<List<String>> hits(String root) async => [
        for (final line in await lines(treeSearchCommand(root, 'needle')))
          line.split(':').first.replaceFirst('$home/', ''),
      ]..sort();

      expect(await hits(home), kept);
      expect(await hits('$home/Music'), ['Music/a.txt']);
    });
  });

  test('a walk outside the home prunes nothing of its own', () async {
    system('Darwin');
    final said = await run(
      'sh -c \'${homePrune('"\$1"').replaceAll("'", r"'\''")}'
      'echo "\$away \$*"\' sh /usr',
    ).toList();

    expect(said.single.trim(), '-path /dev/null/x');
  });
}
