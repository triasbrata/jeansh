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

  Future<Process> start(String command, {Map<String, String>? environment}) =>
      Process.start(
        '/bin/sh',
        ['-c', command],
        environment: environment ?? env(),
        includeParentEnvironment: false,
      );

  /// [command]'s lines, its stdin open for as long as they come.
  Stream<String> run(
    String command, {
    Map<String, String>? environment,
  }) async* {
    final process = await start(command, environment: environment);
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

  /// Whether this disk takes a name in any letter case, as a Mac's does.
  final caseless = () {
    final probe = Directory.systemTemp.createTempSync('case-probe');
    final found = Directory(probe.path.toUpperCase()).existsSync();
    probe.deleteSync();
    return found;
  }();

  group('the search for repositories', () {
    setUp(() {
      // git itself is only asked about the home, which is no checkout.
      standIn('git', 'exit 1');
      for (final folder in [...guarded, ...caches, 'code/app', 'w/Documents']) {
        Directory('$home/$folder/.git').createSync(recursive: true);
      }
    });

    /// What the search from [from] runs.
    Future<String> asked(String from) async {
      late final String command;
      await GitRepos(
        run: (line) {
          command = line;
          return const Stream.empty();
        },
        start: from,
      ).discover();
      return command;
    }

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

    test('a home that is a link is searched, and kept out of the same '
        'way', () async {
      system('Darwin');
      final link = '${temp.path}/link';
      Link(link).createSync(home);
      final said = await run(
        await asked(GitRepos.loginHome),
        environment: {...env(), 'HOME': link},
      ).toList();

      expect(said.where((line) => line.startsWith('/')).toList()..sort(), [
        '$home/code/app',
        '$home/w/Documents',
      ]);
    });

    test('a home typed in another letter case is the home', () async {
      system('Darwin');
      final typed = '${temp.resolveSymbolicLinksSync()}/ME [1]';

      expect(await found(typed), ['$typed/code/app', '$typed/w/Documents']);
    }, skip: caseless ? false : 'this disk minds the letter case');

    test('one that finds nothing says what was not searched', () async {
      Directory('$home/code').deleteSync(recursive: true);
      Directory('$home/w').deleteSync(recursive: true);
      for (final name in caches) {
        final top = '$home/${name.split('/').first}';
        if (Directory(top).existsSync()) {
          Directory(top).deleteSync(recursive: true);
        }
      }

      system('Darwin');
      final mac = GitRepos(run: run, start: GitRepos.loginHome);
      await mac.discover();
      expect(mac.skipped, isTrue);
      expect(
        mac.problem,
        'No git repository in your home folder on this host. $skippedNote',
      );

      system('Linux');
      for (final name in guarded) {
        Directory('$home/$name').deleteSync(recursive: true);
      }
      final linux = GitRepos(run: run, start: GitRepos.loginHome);
      await linux.discover();
      expect(linux.skipped, isFalse);
      expect(linux.problem, isNot(contains(skippedNote)));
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

  group('a content search stopped', () {
    setUp(() {
      system('Darwin');
      write('code/a.txt');
      // Stands still over the files, as grep does over a big one. The probes
      // of it, on /dev/null, find nothing.
      standIn(
        'grep',
        'for a; do last=\$a; done\n'
            '[ "\$last" != /dev/null ] || exit 1\n'
            'echo \$\$ > "$bin/grep.pid"\n'
            'exec /bin/sleep 30',
      );
    });

    Future<void> stops(String command, void Function(Process) stop) async {
      final process = await start(command);
      unawaited(process.stdout.drain<void>());
      unawaited(process.stderr.drain<void>());
      final said = File('$bin/grep.pid');
      await _until(
        () => said.existsSync() && said.readAsStringSync().endsWith('\n'),
      );
      final pid = said.readAsStringSync().trim();
      bool gone() =>
          Process.runSync('/bin/sh', ['-c', 'kill -0 $pid']).exitCode != 0;
      addTearDown(() => Process.runSync('/bin/sh', ['-c', 'kill $pid']));
      expect(gone(), isFalse);

      stop(process);

      await _until(gone);
      await process.exitCode.timeout(const Duration(seconds: 5));
    }

    /// Files mode's search, on a host with no rg.
    String files(String folder) => projectSearchCommand(
      folder,
      'needle',
    ).replaceFirst('command -v rg ', 'command -v no-such-rg ');

    test('in Files, ends the grep of find', () async {
      await stops(files(home), (process) => process.stdin.close());
    });

    test('in the drawer, over SSH, ends the grep of find', () async {
      await stops(
        treeSearchCommand(home, 'needle'),
        (process) => process.stdin.close(),
      );
    });

    test('in the drawer, on this machine, ends the grep of find', () async {
      await stops(
        treeSearchCommand(home, 'needle'),
        (process) => process.kill(),
      );
    });

    test('in the drawer away from the home, ends grep', () async {
      await stops(
        treeSearchCommand('$home/code', 'needle'),
        (process) => process.stdin.close(),
      );
    });
  });

  group('the content search of a home with ripgrep', () {
    test('is rg\'s, told what to stay out of', () async {
      system('Darwin');
      standIn('rg', 'printf "%s\\n" "\$@" >> "$bin/rg.args"\nexit 1');
      standIn('find', 'exit 9');
      Future<List<String>> args(String folder) async {
        final said = File('$bin/rg.args');
        if (said.existsSync()) said.deleteSync();
        final lines = await run(projectSearchCommand(folder, 'x')).toList();
        expect(parseProjectSearch(folder, lines), isNotNull);
        return said.readAsLinesSync();
      }

      write('Documents/a.txt');

      expect(
        await args(home),
        containsAll(['!/Library', '!/Documents', '!.cache', '!/go/pkg']),
      );
      expect(await args('$home/Documents'), isNot(contains('!/Library')));
      // fish, as a login shell, reads two backslashes as one even in single
      // quotes, so the script has none side by side.
      expect(homePrune('.'), isNot(contains(r'\\')));
      expect(homePrune('.', rg: true), isNot(contains(r'\\')));
    });

    const names = [
      'me [1]',
      'st*r?',
      '{a,b}',
      r'back\slash',
      "it's",
      'dq"x',
      r'$HOME',
      'sp ace ',
      '!bang',
      '#hash',
      'new\nline',
      'éa',
    ];
    final hasRg = [
      '/opt/homebrew/bin/rg',
      '/usr/local/bin/rg',
      '/usr/bin/rg',
    ].any((path) => File(path).existsSync());

    for (final name in names) {
      test('finds what find finds, in ${jsonEncode(name)}', () async {
        final top = temp.resolveSymbolicLinksSync();
        home = '$top/$name';
        for (final folder in [
          ...guarded,
          ...caches,
          'code/app',
          'w/Documents',
          'w/go/pkg',
          'code/.hidden',
        ]) {
          write('$folder/a.txt');
        }
        // Files the guarded names take too.
        write('Dropbox notes.txt');
        write('code/Downloads.txt');

        for (final os in ['Darwin', 'Linux']) {
          system(os);
          for (final from in [home, top]) {
            final command = projectSearchCommand(from, 'needle');
            standIn('find', 'exec /usr/bin/find "\$@"');
            final byFind = await run(
              command.replaceFirst('command -v rg ', 'command -v no-such-rg '),
            ).toList();
            standIn('find', 'exit 9');
            final byRg = await run(command).toList();

            expect(byRg, byFind, reason: '$os from $from');
            expect(byFind.last, startsWith('JEND '));
            expect(byFind.length, greaterThan(3));
          }
        }
      }, skip: hasRg ? false : 'no ripgrep here');
    }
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
