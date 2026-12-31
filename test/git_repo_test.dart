import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/git/git_diff.dart';
import 'package:sshbox/src/git/git_repo.dart';

/// A host that answers each command from a script, and remembers what it was
/// asked. Every answer ends the way the real one does: the status line the
/// repo reads the exit code from.
class _Host {
  _Host(this.answers);

  /// What to say, by the first git subcommand in the command line — or
  /// `find`, for the discovery pass.
  final Map<String, ({List<String> lines, int status})> answers;

  final asked = <String>[];

  Stream<String> run(String command) async* {
    asked.add(command);
    final answer = answers.entries
        .where((entry) => command.contains(entry.key))
        .firstOrNull
        ?.value;
    for (final line in answer?.lines ?? const <String>[]) {
      yield line;
    }
    // The discovery command has no status line of its own: it is read as
    // plain output, so a script for it says so with a negative status.
    if ((answer?.status ?? 0) >= 0) {
      yield '__jeansh_git_status:${answer?.status ?? 0}';
    }
  }
}

void main() {
  group('status', () {
    test('reads the index and the working tree as two columns', () async {
      final host = _Host({
        'porcelain': (
          // As `-z` writes them: one after another, each ended by a NUL.
          lines: [
            'M  lib/a.dart\u0000'
                ' M lib/b.dart\u0000'
                'MM lib/c.dart\u0000'
                '?? notes.txt\u0000'
                'D  gone.txt\u0000',
          ],
          status: 0,
        ),
      });
      final repo = GitRepo(root: '/home/me/app', run: host.run);

      final status = await repo.status();

      expect(status.map((entry) => entry.path), [
        'gone.txt',
        'lib/a.dart',
        'lib/b.dart',
        'lib/c.dart',
        'notes.txt',
      ]);
      // Staged only.
      final a = status.firstWhere((entry) => entry.path == 'lib/a.dart');
      expect(a.staged, GitChange.modified);
      expect(a.worktree, isNull);
      // Changed since it was staged: both columns, which is why the same path
      // can show in both lists.
      final c = status.firstWhere((entry) => entry.path == 'lib/c.dart');
      expect(c.staged, GitChange.modified);
      expect(c.worktree, GitChange.modified);
      // Untracked is a working-tree change and nothing in the index.
      final notes = status.firstWhere((entry) => entry.path == 'notes.txt');
      expect(notes.staged, GitChange.untracked);
      expect(notes.worktree, GitChange.untracked);
    });

    test('names a rename by where it landed', () async {
      final host = _Host({
        'porcelain': (lines: ['R  new.dart\u0000old.dart\u0000'], status: 0),
      });
      final repo = GitRepo(root: '/app', run: host.run);

      final status = await repo.status();

      expect(status.single.path, 'new.dart');
      expect(status.single.staged, GitChange.renamed);
    });

    test('reads past what git warned about on stderr', () async {
      final host = _Host({
        'porcelain': (
          lines: [
            "warning: could not open directory 'x/': Permission denied",
            ' M a.dart\u0000warning: something between',
            '?? b.dart\u0000',
            'warning: and after',
          ],
          status: 0,
        ),
      });
      final repo = GitRepo(root: '/app', run: host.run);

      expect((await repo.status()).map((entry) => entry.path), [
        'a.dart',
        'b.dart',
      ]);
    });

    test('runs against the root, wherever the shell is standing', () async {
      final host = _Host({'status --porcelain': (lines: const [], status: 0)});
      final repo = GitRepo(root: "/home/me/it's mine", run: host.run);

      await repo.status();

      // Quoted, so a space or an apostrophe in the path is still one word.
      expect(host.asked.single, contains(r"-C '/home/me/it'\''s mine'"));
      expect(host.asked.single, contains('--no-pager'));
    });
  });

  group('what git refuses', () {
    test('comes back in git\'s own words', () async {
      final host = _Host({
        'commit': (lines: ['nothing to commit, working tree clean'], status: 1),
      });
      final repo = GitRepo(root: '/app', run: host.run);

      await expectLater(
        repo.commit('a message'),
        throwsA(
          isA<GitException>().having(
            (error) => error.message,
            'message',
            'nothing to commit, working tree clean',
          ),
        ),
      );
    });

    test('a commit with no message never reaches the host', () async {
      final host = _Host(const {});
      final repo = GitRepo(root: '/app', run: host.run);

      await expectLater(repo.commit('  '), throwsA(isA<GitException>()));
      expect(host.asked, isEmpty);
    });
  });

  test('a history whose last line has no newline still reads, through a '
      'real shell', () async {
    // The scripted host above always puts the status marker on a line of its
    // own, which a real shell does not promise: git log --pretty=format:
    // ends its last commit with no newline, and the marker used to land on
    // that line and never be found. So this one runs the very command the
    // repo builds, through sh, with a git that answers as that git does.
    final bin = await Directory.systemTemp.createTemp('git-shell');
    addTearDown(() => bin.delete(recursive: true));
    final git = File('${bin.path}/git')
      ..writeAsStringSync(
        '#!/bin/sh\n'
        r"printf 'c470bf5\tAda\t2 days ago\tfix wrong path\n"
        r"454e7f5\tAda\t3 days ago\tfirst'"
        '\n',
      );
    await Process.run('chmod', ['+x', git.path]);

    Stream<String> run(String command) async* {
      final process = await Process.start(
        'sh',
        ['-c', command],
        environment: {'PATH': '${bin.path}:/usr/bin:/bin'},
      );
      yield* process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter());
    }

    final log = await GitRepo(root: '/app', run: run).log();

    expect(log.map((commit) => commit.sha), ['c470bf5', '454e7f5']);
    expect(log.last.subject, 'first');
  });

  test('the history is read a commit to a line', () async {
    final host = _Host({
      'log': (
        lines: [
          'c470bf5\tTrias\t9 months ago\tfix wrong path',
          '454e7f5\tTrias\t9 months ago\tadd read database\twith a tab in it',
        ],
        status: 0,
      ),
    });
    final repo = GitRepo(root: '/app', run: host.run);

    final log = await repo.log();

    expect(log.first.sha, 'c470bf5');
    expect(log.first.subject, 'fix wrong path');
    expect(log.first.author, 'Trias');
    expect(log.first.when, '9 months ago');
    // A subject may hold the separator; only the first three fields are
    // fixed.
    expect(log.last.subject, 'add read database\twith a tab in it');
  });

  group('finding the repositories', () {
    test('takes the enclosing one and the ones checked out inside', () async {
      final host = _Host({
        'find': (
          lines: [
            '/home/me/work',
            '/home/me/work/packages/api',
            '/home/me/work/packages/web',
          ],
          status: -1,
        ),
      });
      final repos = GitRepos(run: host.run, start: '/home/me/work');

      await repos.discover();

      expect(repos.repos.map((repo) => repo.name), ['work', 'api', 'web']);
      expect(repos.selected?.root, '/home/me/work');
      expect(repos.problem, isNull);
    });

    test('keeps the repository already picked across a second look', () async {
      final host = _Host({
        'find': (lines: ['/w', '/w/a', '/w/b'], status: -1),
      });
      final repos = GitRepos(run: host.run, start: '/w');
      await repos.discover();
      repos.select(repos.repos.firstWhere((repo) => repo.root == '/w/b'));

      await repos.discover();

      expect(repos.selected?.root, '/w/b');
    });

    test('says so when the host has none', () async {
      final host = _Host({'find': (lines: const [], status: -1)});
      final repos = GitRepos(run: host.run, start: '/home/me');

      await repos.discover();

      expect(repos.repos, isEmpty);
      expect(repos.problem, contains('/home/me'));
    });

    test(
      'lets the shell expand the login home, rather than quoting it',
      () async {
        final host = _Host({
          'find': (lines: ['/root/app'], status: -1),
        });
        final repos = GitRepos(run: host.run, start: GitRepos.loginHome);

        await repos.discover();

        // Single quotes would send the shell a folder with a dollar in its
        // name, and nothing would ever be found on a host with no root set.
        expect(host.asked.single, contains(r'"$HOME"'));
        expect(host.asked.single, isNot(contains(r"'$HOME'")));
        expect(repos.repos.single.root, '/root/app');
      },
    );

    test('asks nothing more once the tab that owned it has gone', () async {
      final host = _Host({
        'find': (lines: ['/w'], status: -1),
      });
      final repos = GitRepos(run: host.run, start: '/w');
      await repos.discover();
      final asked = host.asked.length;

      // Closing the git tab disposes it while the page is still listening,
      // and the page's own listener asks for one more search on the way out.
      repos.dispose();

      await repos.discover();
      expect(host.asked, hasLength(asked));
    });
  });

  /// A real git, in a folder of its own, run the way a host runs it: every
  /// command the repo builds goes through sh, so what is proved is what the
  /// shell does with it and not what its text looks like.
  group('on a real git, through a real shell', () {
    late Directory sandbox;
    late Map<String, String> env;

    /// A folder name holding what a shell reads: a quote, a command
    /// substitution, a backtick and a semicolon. Anything that reaches sh
    /// unquoted leaves a file called pwned behind.
    const nasty = r"it's $(touch>pwned) `touch>pwned2`; x";

    Future<void> git(String dir, List<String> args) async {
      final result = await Process.run(
        'git',
        args,
        workingDirectory: dir,
        environment: env,
      );
      if (result.exitCode != 0) {
        fail('git ${args.join(' ')}: ${result.stderr}');
      }
    }

    Stream<String> run(String command) async* {
      final process = await Process.start(
        'sh',
        ['-c', command],
        workingDirectory: sandbox.path,
        environment: env,
      );
      yield* process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter());
    }

    /// Whatever the shell was tricked into making, anywhere in the sandbox.
    List<String> planted() => [
      for (final entity in sandbox.listSync(recursive: true))
        if (entity.path.split('/').last.startsWith('pwned')) entity.path,
    ];

    setUp(() async {
      // Resolved, because git answers with real paths: a Mac's temp folder is
      // reached through a link, and the paths would never compare equal.
      final temp = await Directory.systemTemp.createTemp('git-real');
      sandbox = Directory(await temp.resolveSymbolicLinks());
      // None of this machine's own config: no hooks, no signing.
      env = {
        'HOME': sandbox.path,
        'XDG_CONFIG_HOME': sandbox.path,
        'GIT_CONFIG_NOSYSTEM': '1',
        'GIT_AUTHOR_NAME': 'Ada',
        'GIT_AUTHOR_EMAIL': 'ada@example.com',
        'GIT_COMMITTER_NAME': 'Ada',
        'GIT_COMMITTER_EMAIL': 'ada@example.com',
      };
    });

    tearDown(() => sandbox.delete(recursive: true));

    /// A repository with one commit on main.
    Future<String> repository(String path) async {
      await Directory(path).create(recursive: true);
      await git(path, ['init', '--quiet', '--initial-branch=main']);
      await git(path, ['commit', '--quiet', '--allow-empty', '-m', 'first']);
      return path;
    }

    test('a name with a space or an accent is staged, shown and unstaged by '
        'the name status gives', () async {
      final root = await repository('${sandbox.path}/spaces');
      const names = ['my notes.txt', 'r\u00e9sum\u00e9.txt', 'say "hi".txt'];
      for (final name in names) {
        await File('$root/$name').writeAsString('one\n');
      }
      final repo = GitRepo(root: root, run: run);

      var status = await repo.status();
      expect(status.map((entry) => entry.path), names);

      for (final entry in status) {
        expect(await repo.diff(entry.path, staged: false), contains('+one'));
        await repo.stage(entry.path);
      }
      status = await repo.status();
      expect(
        [for (final e in status) e.staged],
        [for (final _ in names) GitChange.added],
      );
      for (final entry in status) {
        await repo.unstage(entry.path);
      }
      expect(
        [for (final e in await repo.status()) e.staged],
        [for (final _ in names) GitChange.untracked],
      );

      // A rename names two files; only where it landed is a row.
      await repo.stageAll();
      await git(root, ['commit', '--quiet', '-m', 'names']);
      await git(root, ['mv', 'my notes.txt', 'your notes.txt']);
      final renamed = await repo.status();
      expect(renamed.single.path, 'your notes.txt');
      expect(renamed.single.staged, GitChange.renamed);
    });

    test('an untracked folder is one entry, counted without its names, and '
        'listed only when asked', () async {
      final root = await repository('${sandbox.path}/wide');
      await Directory('$root/node_modules').create();
      for (var i = 0; i < 5000; i++) {
        File('$root/node_modules/module_$i.js').writeAsStringSync('');
      }
      // Bytes of the answers, as the host sends them.
      var answered = 0;
      final repo = GitRepo(
        root: root,
        run: (command) => run(command).map((line) {
          answered += utf8.encode(line).length + 1;
          return line;
        }),
      );

      expect(await repo.status(), hasLength(5000));
      final before = answered;
      answered = 0;
      final status = await repo.status(folders: true);
      expect(status.single.path, 'node_modules/');
      expect(status.single.worktree, GitChange.untracked);
      expect(await repo.folderCounts(), {
        'node_modules/': (files: 5000, repos: 0),
      });
      final after = answered;
      printOnFailure('answered: $before bytes before, $after after');
      expect(before, greaterThan(100000));
      expect(after, lessThan(100));
      expect(await repo.folderFiles('node_modules/'), hasLength(5000));
    });

    test('a folder is counted and listed however it is named, and a '
        'repository inside stays one', () async {
      final root = await repository('${sandbox.path}/odd');
      const folders = ['my dir', 'say "hi"', 'r\u00e9sum\u00e9', '[id]', nasty];
      for (final folder in folders) {
        await Directory('$root/$folder/sub').create(recursive: true);
        await File("$root/$folder/it's a.txt").writeAsString('a');
        await File('$root/$folder/sub/b.txt').writeAsString('b');
        // Ignored: neither counted nor listed.
        await File('$root/$folder/c.log').writeAsString('c');
      }
      await File('$root/.gitignore').writeAsString('*.log\n');
      await repository('$root/clone');
      await Directory('$root/outer').create();
      await File('$root/outer/x').writeAsString('x');
      await repository('$root/outer/inner');
      final repo = GitRepo(root: root, run: run);

      final paths = [
        for (final entry in await repo.status(folders: true))
          if (entry.path.endsWith('/')) entry.path,
      ];
      expect(
        paths,
        unorderedEquals([
          for (final folder in folders) '$folder/',
          'clone/',
          'outer/',
        ]),
      );
      expect(await repo.folderCounts(), {
        for (final folder in folders) '$folder/': (files: 2, repos: 0),
        // Its own repository: git does not look into it.
        'clone/': null,
        'outer/': (files: 1, repos: 1),
      });
      for (final folder in folders) {
        expect(await repo.folderFiles('$folder/'), [
          "$folder/it's a.txt",
          '$folder/sub/b.txt',
        ]);
      }
      expect(await repo.folderFiles('outer/'), ['outer/inner/', 'outer/x']);

      await repo.discard('outer/', untracked: true);
      expect(File('$root/outer/x').existsSync(), isFalse);
      expect(Directory('$root/outer/inner/.git').existsSync(), isTrue);
      await repo.stage('$nasty/');
      expect(
        (await repo.status(folders: true))
            .where((e) => e.staged == GitChange.added),
        hasLength(2),
      );
      expect(planted(), isEmpty);
    });

    test('many folders are counted by one command, whatever the shell says as '
        'it starts', () async {
      final root = await repository('${sandbox.path}/many');
      for (var i = 0; i < 300; i++) {
        await Directory('$root/packages_$i').create();
        File('$root/packages_$i/x').writeAsStringSync('');
      }
      final asked = <String>[];
      final repo = GitRepo(
        root: root,
        run: (command) async* {
          asked.add(command);
          yield 'Welcome to the host';
          yield* run(command);
        },
      );

      final counts = await repo.folderCounts();
      expect(counts, hasLength(300));
      expect(counts.values.toSet(), {(files: 1, repos: 0)});
      expect(asked, hasLength(1));
      // Its length does not grow with the folders.
      expect(asked.single, isNot(contains('packages_')));
      expect((await repo.cleanFolder('packages_7/'))!.files, 1);
      expect(await repo.folderFiles('packages_7/'), ['packages_7/x']);
    });

    /// Every file under [dir], but not what is in a `.git` folder.
    Set<String> files(String dir) => {
      for (final entity in Directory(
        dir,
      ).listSync(recursive: true, followLinks: false))
        if (entity is! Directory && !entity.path.contains('/.git/'))
          entity.path.substring(dir.length + 1),
    };

    test('what is told of a folder is what a discard deletes, and what looks '
        'like a repository and goes is named', () async {
      final root = await repository('${sandbox.path}/mix');
      await File('$root/.gitignore').writeAsString('*.log\nig/\n');
      for (final file in [
        'out/$nasty/a',
        'out/sub/b',
        'out/x.log',
        'out/ig/c',
        'only/x.log',
      ]) {
        await File('$root/$file').create(recursive: true);
      }
      await Link('$root/out/link').create(sandbox.path);
      await repository('$root/out/inner');
      await repository('$root/only/inner');
      await git(root, ['worktree', 'add', '--quiet', 'out/linked']);
      await git('$root/out', ['init', '--quiet', '--bare', 'mirror.git']);
      // Worktrees whose repository is gone, one of them holding nothing else.
      for (final gone in ['out/gone', 'out/empty']) {
        await File('$root/$gone/.git').create(recursive: true);
        await File('$root/$gone/.git').writeAsString('gitdir: /gone/x\n');
      }
      await File('$root/out/gone/d').writeAsString('d');
      final repo = GitRepo(root: root, run: run);

      final only = (await repo.cleanFolder('only/'))!;
      expect(only.files, 0);
      expect(only.kept, ['only/inner/']);

      var told = (await repo.cleanFolder('out/'))!;
      expect(told.kept, unorderedEquals(['out/inner/', 'out/linked/']));
      expect(told.bare, ['out/mirror.git/']);
      expect(told.broken, unorderedEquals(['out/gone/', 'out/empty/']));

      // Another file since: nothing goes, and the answer is the new one.
      await File('$root/out/later').writeAsString('precious');
      final before = files(root);
      final now = (await repo.cleanFolder('out/', told: told))!;
      expect(now.files, told.files + 1);
      expect(files(root), before);

      expect(await repo.cleanFolder('out/', told: now), isNull);
      final gone = before.difference(files(root));
      // The `.git` files are not counted: their folders are named.
      expect(gone.where((f) => !f.endsWith('/.git')), hasLength(now.files));
      expect(Directory('$root/out/inner/.git').existsSync(), isTrue);
      expect(File('$root/out/linked/.git').existsSync(), isTrue);
      expect(File('$root/out/x.log').existsSync(), isTrue);
      expect(Directory('$root/out/mirror.git').existsSync(), isFalse);
      expect(Directory('$root/out/empty').existsSync(), isFalse);
      expect(planted(), isEmpty);
    });

    test(
      'looking is a script of its own, with nothing in it that deletes',
      () async {
        final asked = <String>[];
        final repo = GitRepo(
          root: '${sandbox.path}/none',
          run: (command) {
            asked.add(command);
            return const Stream.empty();
          },
        );
        await expectLater(
          repo.cleanFolder('out/'),
          throwsA(isA<GitException>()),
        );
        expect(asked.single, isNot(contains(' clean ')));
      },
    );

    test('a tool that fails or is missing deletes nothing, looking or '
        'discarding', () async {
      final root = await repository('${sandbox.path}/tools');
      await File('$root/out/aa').create(recursive: true);
      final repo = GitRepo(root: root, run: run);
      final told = (await repo.cleanFolder('out/'))!;
      final path = Platform.environment['PATH']!;
      final real = (await Process.run('sh', [
        '-c',
        'command -v git',
      ])).stdout.toString().trim();
      // The sum's own tool is git: failing it, or saying nothing for it.
      String summing(String then) =>
          'for a; do [ "\$a" = hash-object ] && $then; done; exec $real "\$@"';
      final broken = {
        for (final tool in ['mktemp', 'tr', 'awk', 'sed', 'find', 'cat'])
          tool: (tool, 'exit 1'),
        'no checksum': ('git', summing('exit 127')),
        'an empty checksum': ('git', summing('exit 0')),
      };
      for (final MapEntry(key: name, value: (tool, body)) in broken.entries) {
        final bin = Directory('${sandbox.path}/bin $name')..createSync();
        File('${bin.path}/$tool').writeAsStringSync('#!/bin/sh\n$body\n');
        await Process.run('chmod', ['+x', '${bin.path}/$tool']);
        env['PATH'] = '${bin.path}:$path';
        for (final asked in [null, told]) {
          await expectLater(
            repo.cleanFolder('out/', told: asked),
            throwsA(isA<GitException>()),
            reason: name,
          );
          expect(File('$root/out/aa').existsSync(), isTrue, reason: name);
        }
        env['PATH'] = path;
      }
      expect(await repo.cleanFolder('out/', told: told), isNull);
    }, testOn: '!windows');

    test('a file swapped for another since asked keeps both', () async {
      final root = await repository('${sandbox.path}/swap');
      await File('$root/out/aa').create(recursive: true);
      final repo = GitRepo(root: root, run: run);
      final told = (await repo.cleanFolder('out/'))!;
      await File('$root/out/aa').rename('$root/kept');
      await File('$root/out/precious').writeAsString('p');

      final now = (await repo.cleanFolder('out/', told: told))!;

      expect(now.files, told.files);
      expect(File('$root/out/precious').existsSync(), isTrue);
    });

    test(
      'a discard whose answer is lost says the result is not known',
      () async {
        final root = await repository('${sandbox.path}/lost');
        await File('$root/out/aa').create(recursive: true);
        final told = (await GitRepo(root: root, run: run).cleanFolder('out/'))!;
        final notKnown = throwsA(
          isA<GitException>().having(
            (e) => e.message,
            'message',
            contains('not known whether the files were deleted'),
          ),
        );
        for (final lost in <GitRunner>[
          (command) async* {
            await run(command).drain<void>();
          },
          (command) async* {
            await run(command).drain<void>();
            throw StateError('the channel closed');
          },
        ]) {
          await expectLater(
            GitRepo(root: root, run: lost).cleanFolder('out/', told: told),
            notKnown,
          );
        }
      },
    );

    test('a file that has become a folder is not discarded, a submodule '
        'still is', () async {
      final root = await repository('${sandbox.path}/turned');
      final other = await repository('${sandbox.path}/other');
      await File('$root/tracked').writeAsString('t');
      await git(root, ['add', 'tracked']);
      await git(root, [
        '-c',
        'protocol.file.allow=always',
        'submodule',
        'add',
        '--quiet',
        other,
        'sub',
      ]);
      await git(root, ['commit', '--quiet', '-m', 'two']);
      await File('$root/tracked').delete();
      for (final file in ['loose/inside', 'tracked/inside']) {
        await File('$root/$file').create(recursive: true);
      }
      final repo = GitRepo(root: root, run: run);

      for (final (path, untracked) in [('loose', true), ('tracked', false)]) {
        await expectLater(
          repo.discard(path, untracked: untracked),
          throwsA(
            isA<GitException>().having(
              (e) => e.message,
              'message',
              '$path is a folder now: nothing was discarded.',
            ),
          ),
        );
        expect(File('$root/$path/inside').existsSync(), isTrue);
      }
      await repo.discard('sub', untracked: false);
    });

    test('a find that reports success for what failed still deletes '
        'nothing', () async {
      final root = await repository('${sandbox.path}/openwrt');
      await File('$root/out/gone/.git').create(recursive: true);
      await File('$root/out/gone/.git').writeAsString('gitdir: /gone/x\n');
      await File('$root/out/aa').create();
      final repo = GitRepo(root: root, run: run);
      Future<String> where(String tool) async => (await Process.run('sh', [
        '-c',
        'command -v $tool',
      ])).stdout.toString().trim();
      final bin = Directory('${sandbox.path}/bin')..createSync();
      File(
        '${bin.path}/find',
      ).writeAsStringSync('#!/bin/sh\n${await where('find')} "\$@"\nexit 0\n');
      File('${bin.path}/git').writeAsStringSync(
        '#!/bin/sh\nfor a; do [ "\$a" = check-ignore ] && exit 128; done\n'
        'exec ${await where('git')} "\$@"\n',
      );
      await Process.run('chmod', ['+x', '${bin.path}/find', '${bin.path}/git']);
      env['PATH'] = '${bin.path}:${Platform.environment['PATH']}';

      await expectLater(repo.cleanFolder('out/'), throwsA(isA<GitException>()));
    }, testOn: '!windows');

    test('a clean that fails without a word is still said', () async {
      final root = await repository('${sandbox.path}/mute');
      await File('$root/out/aa').create(recursive: true);
      final repo = GitRepo(root: root, run: run);
      final told = (await repo.cleanFolder('out/'))!;
      final real = (await Process.run('sh', [
        '-c',
        'command -v git',
      ])).stdout.toString().trim();
      final bin = Directory('${sandbox.path}/bin')..createSync();
      File('${bin.path}/git').writeAsStringSync(
        '#!/bin/sh\nfor a; do [ "\$a" = clean ] && exit 1; done\n'
        'exec $real "\$@"\n',
      );
      await Process.run('chmod', ['+x', '${bin.path}/git']);
      env['PATH'] = '${bin.path}:${Platform.environment['PATH']}';

      await expectLater(
        repo.cleanFolder('out/', told: told),
        throwsA(
          isA<GitException>().having(
            (e) => e.message,
            'message',
            'git clean failed with status 1: some files may be left.',
          ),
        ),
      );
    }, testOn: '!windows');

    test('a deleted file is not put back over what has taken its folder', () async {
      final root = await repository('${sandbox.path}/parents');
      await File('$root/d/e/tr').create(recursive: true);
      await git(root, ['add', 'd']);
      await git(root, ['commit', '--quiet', '-m', 'two']);
      final elsewhere = Directory('${sandbox.path}/elsewhere')..createSync();
      final repo = GitRepo(root: root, run: run);
      final refused = throwsA(
        isA<GitException>().having(
          (e) => e.message,
          'message',
          'A folder on the way to d/e/tr is a file or a link now: nothing was '
              'discarded.',
        ),
      );

      // A file where the first folder was, then where the second was.
      for (final taken in ['d', 'd/e']) {
        await Directory('$root/d').delete(recursive: true);
        await File('$root/$taken').create(recursive: true);
        await File('$root/$taken').writeAsString('precious');
        await expectLater(repo.discard('d/e/tr', untracked: false), refused);
        expect(await File('$root/$taken').readAsString(), 'precious');
        await File('$root/$taken').delete();
        await Directory('$root/d').create();
      }
      // A link to a folder counts as no folder.
      await Directory('$root/d').delete(recursive: true);
      await Link('$root/d').create(elsewhere.path);
      await expectLater(repo.discard('d/e/tr', untracked: false), refused);
      expect(await Link('$root/d').exists(), isTrue);

      // Gone altogether, it is put back.
      await Link('$root/d').delete();
      await repo.discard('d/e/tr', untracked: false);
      expect(File('$root/d/e/tr').existsSync(), isTrue);
    }, testOn: '!windows');

    test('folders with a newline in the name are told apart as any', () async {
      final root = await repository('${sandbox.path}/newline');
      await File('$root/out/nl\nx/f').create(recursive: true);
      await repository('$root/out/nl\nx/rep');
      await File('$root/out/nl\nx/gone/.git').create(recursive: true);
      await File('$root/out/nl\nx/gone/.git')
          .writeAsString('gitdir: /gone/x\n');
      await git('$root/out/nl\nx', ['init', '--quiet', '--bare', 'mirror.git']);

      final told = (await GitRepo(root: root, run: run).cleanFolder('out/'))!;

      expect(told.kept, ['out/nl_x/rep/']);
      expect(told.broken, ['out/nl_x/gone/']);
      expect(told.bare, ['out/nl_x/mirror.git/']);
    }, testOn: '!windows');

    test('a discard git cannot finish says why', () async {
      final root = await repository('${sandbox.path}/shut');
      await File('$root/out/shut/a').create(recursive: true);
      await Process.run('chmod', ['555', '$root/out/shut']);
      final repo = GitRepo(root: root, run: run);
      final told = (await repo.cleanFolder('out/'))!;
      try {
        await expectLater(
          repo.cleanFolder('out/', told: told),
          throwsA(isA<GitException>()),
        );
      } finally {
        await Process.run('chmod', ['755', '$root/out/shut']);
      }
    }, testOn: '!windows');

    test('finds every worktree of a repository, nested deep or outside the '
        'folder, and leaves out one whose folder is gone', () async {
      final base = '${sandbox.path}/$nasty';
      final proj = await repository('$base/proj');
      // Where Claude Code puts them: .git four levels below the repository,
      // one deeper than the search looks.
      await git(proj, [
        'worktree',
        'add',
        '--quiet',
        '-b',
        'agent',
        '.claude/worktrees/agent-x',
      ]);
      // Where `git worktree add ../x` puts them: beside the repository, and
      // outside the folder being browsed altogether.
      final side = '$base/side $nasty';
      await git(proj, ['worktree', 'add', '--quiet', '-b', 'side', side]);
      // A worktree deleted by hand and never pruned: git still lists it, and
      // picking it could only fail.
      await git(proj, [
        'worktree',
        'add',
        '--quiet',
        '-b',
        'gone',
        '$base/gone',
      ]);
      await Directory('$base/gone').delete(recursive: true);

      final repos = GitRepos(run: run, start: proj);
      await repos.discover();

      expect(repos.problem, isNull);
      expect(repos.repos.map((repo) => repo.root), [
        proj,
        '$proj/.claude/worktrees/agent-x',
        side,
      ]);
      expect(repos.repos.map((repo) => repo.mainRoot), [null, proj, proj]);
      expect(repos.selected?.root, proj);
      // Each one answers as the checkout it is.
      expect(await repos.repos.last.branch(), 'side');
      expect(planted(), isEmpty);
    });

    test('starts on the worktree the session is in, not on its '
        'repository', () async {
      final proj = await repository('${sandbox.path}/proj');
      final agent = '$proj/.claude/worktrees/agent-x';
      await git(proj, ['worktree', 'add', '--quiet', '-b', 'agent', agent]);

      final repos = GitRepos(run: run, start: agent);
      await repos.discover();

      expect(repos.repos.map((repo) => repo.root), [proj, agent]);
      expect(repos.selected?.root, agent);
    });

    test('shows a branch it is not on, however the branch is named, and '
        'changes nothing on disk', () async {
      final proj = await repository('${sandbox.path}/proj');
      // A quote, a command substitution, a backtick and a semicolon: every
      // one of them allowed in a branch name.
      const evil = r"q'$(touch>pwned)`touch>pwned2`;x";
      await git(proj, ['switch', '--quiet', '-c', evil]);
      File('$proj/evil.txt').writeAsStringSync('from the evil branch\n');
      await git(proj, ['add', 'evil.txt']);
      await git(proj, ['commit', '--quiet', '-m', 'on the evil branch']);
      await git(proj, ['switch', '--quiet', 'main']);
      // Named like an option. `git branch` refuses a leading dash, update-ref
      // does not, and `git log --output=` writes wherever it is told.
      await git(proj, ['update-ref', 'refs/heads/--output=pwned3', 'HEAD']);

      final repo = GitRepo(root: proj, run: run);
      final branches = await repo.branches();

      expect(branches.map((branch) => branch.name), [
        '--output=pwned3',
        'main',
        evil,
      ]);
      expect(branches.where((branch) => branch.current).single.name, 'main');

      final bad = branches.firstWhere((branch) => branch.name == evil);
      expect((await repo.log(ref: bad.ref)).map((commit) => commit.subject), [
        'on the evil branch',
        'first',
      ]);
      expect(await repo.compare(bad.ref), contains('+from the evil branch'));

      final option = branches.first;
      expect((await repo.log(ref: option.ref)).single.subject, 'first');

      // Looked at, not checked out: the branch and the files are as they
      // were, and the shell made nothing it was not asked to.
      expect(await repo.branch(), 'main');
      expect(File('$proj/evil.txt').existsSync(), isFalse);
      expect(planted(), isEmpty);
    });

    test('switches to a local branch and to a remote one, however either is '
        'named, tracking the remote one', () async {
      final origin = await repository('${sandbox.path}/$nasty/origin');
      const evil = r"q'$(touch>pwned)`touch>pwned2`;x";
      for (final name in ['feature', evil]) {
        await git(origin, ['branch', name]);
      }
      final proj = '${sandbox.path}/$nasty/proj';
      await git(sandbox.path, ['clone', '--quiet', origin, proj]);
      await git(proj, ['branch', 'local']);
      // Named like an option, which `git switch` would read as one if it
      // came before `--`.
      await git(proj, ['update-ref', 'refs/heads/--output=pwned3', 'HEAD']);

      final repo = GitRepo(root: proj, run: run);
      GitBranch named(List<GitBranch> all, String name) =>
          all.firstWhere((branch) => branch.name == name);

      await repo.switchTo(named(await repo.branches(), 'local'));
      expect(await repo.branch(), 'local');
      await repo.switchTo(named(await repo.branches(), '--output=pwned3'));
      expect(await repo.branch(), '--output=pwned3');

      // A remote branch: a local one tracking it is made the first time, and
      // is the one switched to the next.
      for (var i = 0; i < 2; i++) {
        await repo.switchTo(named(await repo.branches(), 'origin/$evil'));
        expect(await repo.branch(), evil);
        await repo.switchTo(named(await repo.branches(), 'main'));
      }
      final upstream = await Process.run(
        'git',
        ['rev-parse', '--abbrev-ref', '$evil@{upstream}'],
        workingDirectory: proj,
        environment: env,
      );
      expect((upstream.stdout as String).trim(), 'origin/$evil');
      await repo.switchTo(named(await repo.branches(), 'origin/feature'));
      expect(await repo.branch(), 'feature');

      expect(planted(), isEmpty);
    });

    test('refuses to switch with anything uncommitted, untracked files '
        'included, or in the middle of a merge', () async {
      final proj = await repository('${sandbox.path}/$nasty/proj');
      File('$proj/a.txt').writeAsStringSync('one\n');
      await git(proj, ['add', 'a.txt']);
      await git(proj, ['commit', '--quiet', '-m', 'a']);
      await git(proj, ['branch', 'other']);
      final repo = GitRepo(root: proj, run: run);
      Future<GitBranch> other() async => (await repo.branches()).firstWhere(
        (branch) => branch.name == 'other',
      );

      Future<void> refused(String reason) async {
        await expectLater(
          repo.switchTo(await other()),
          throwsA(
            isA<GitException>().having((e) => e.message, 'message', reason),
          ),
        );
        expect(await repo.branch(), 'main');
      }

      // A change that git would carry across to the other branch untouched.
      File('$proj/a.txt').writeAsStringSync('two\n');
      await refused(
        '1 uncommitted change — commit or discard it before switching '
        'branches.',
      );
      await git(proj, ['checkout', '--', 'a.txt']);

      File('$proj/new.txt').writeAsStringSync('new\n');
      await refused(
        '1 uncommitted change — commit or discard it before switching '
        'branches.',
      );
      await File('$proj/new.txt').delete();

      // A merge stopped before its commit with nothing to show in the status:
      // only MERGE_HEAD says it is under way.
      await git(proj, ['switch', '--quiet', 'other']);
      await git(proj, ['commit', '--quiet', '--allow-empty', '-m', 'empty']);
      await git(proj, ['switch', '--quiet', 'main']);
      await git(proj, ['merge', '--quiet', '--no-commit', '--no-ff', 'other']);
      expect(await repo.status(), isEmpty);
      await refused(
        'A merge is in progress — finish or abort it before switching '
        'branches.',
      );

      await git(proj, ['merge', '--abort']);
      await repo.switchTo(await other());
      expect(await repo.branch(), 'other');
      expect(planted(), isEmpty);
    });

    test('every kind of diff reads as git\'s plain format whatever the host '
        'config says, and its old blob holds the lines around its hunks, '
        'however the file is named', () async {
      final proj = await repository('${sandbox.path}/$nasty/proj');
      const name = r"it's $(touch>pwned) `touch>pwned2`; x.kt";
      final file = File('$proj/$name');
      final lines = [for (var n = 1; n <= 40; n++) 'line $n'];
      void write() => file.writeAsStringSync('${lines.join('\n')}\n');
      write();
      await git(proj, ['add', '--', name]);
      await git(proj, ['commit', '--quiet', '-m', 'forty lines']);

      // Everything a host's config can do to a diff that the tab could not
      // read: colour codes, i/ and w/ where a/ and b/ go, and an external
      // tool — this one leaves a file behind if it is ever run.
      await git(proj, ['config', 'color.ui', 'always']);
      await git(proj, ['config', 'diff.mnemonicPrefix', 'true']);
      await git(proj, ['config', 'diff.external', 'touch pwned-by-ext']);

      // Line 20 changed and staged, then line 30 changed on top of it.
      lines[19] = 'line 20, staged';
      write();
      await git(proj, ['add', '--', name]);
      lines[29] = 'line 30, not staged';
      write();

      final repo = GitRepo(root: proj, run: run);

      /// The one file of [text], checked the way the tab relies on it: its
      /// kept lines are the old blob's lines at the same numbers.
      Future<List<String>> old(String text) async {
        expect(text, isNot(contains('\x1b')));
        final diff = parseDiff(text);
        final changed = diff.files.single;
        expect(changed.oldPath, name);
        expect(changed.newPath, name);
        expect(changed.expandable, isTrue);
        // The whole id, not one git abbreviated to what is unique today.
        expect(changed.oldBlob, hasLength(40));
        final blob = (await repo.blob(changed.oldBlob!)).split('\n');
        for (final line in changed.hunks.expand((hunk) => hunk.lines)) {
          if (line.kind == DiffLineKind.context) {
            expect(blob[line.oldNo! - 1], line.text);
          }
        }
        return blob;
      }

      // Unstaged: against the index, which holds the staged line 20.
      final unstaged = await old(await repo.diff(name, staged: false));
      expect(unstaged[19], 'line 20, staged');
      expect(unstaged[29], 'line 30');
      // Staged: against HEAD.
      final staged = await old(await repo.diff(name, staged: true));
      expect(staged[19], 'line 20');

      // A commit: against its parent.
      await git(proj, ['commit', '--quiet', '-m', 'line 20']);
      final sha = (await repo.log()).first.sha;
      final committed = await old(await repo.show(sha));
      expect(committed[19], 'line 20');

      // An untracked file is all new, and has no old side to read.
      File('$proj/new $name').writeAsStringSync('fresh\n');
      final fresh = parseDiff(await repo.diff('new $name', staged: false))
          .files
          .single;
      expect(fresh.isNew, isTrue);
      expect(fresh.path, 'new $name');
      expect(fresh.expandable, isFalse);
      expect(fresh.hunks.single.lines.single.text, 'fresh');

      // An id is held to what an id looks like before it reaches the host.
      await expectLater(
        repo.blob(r"abc'; touch pwned3; '"),
        throwsA(isA<GitException>()),
      );
      await expectLater(
        repo.blob('--output=pwned4'),
        throwsA(isA<GitException>()),
      );

      expect(planted(), isEmpty);
    });

    test('a picture reads in the version each diff speaks of: the index, '
        'HEAD, a commit or the checkout', () async {
      final proj = await repository('${sandbox.path}/$nasty/proj');
      const name = r"it's $(touch>pwned) `touch>pwned2`; x.png";
      final repo = GitRepo(root: proj, run: run);
      // Binary by their zeros; the bytes are what matters here.
      List<int> bytes(int n) => [
        137,
        80,
        78,
        71,
        0,
        n,
        0,
        ...List.filled(n, n),
      ];
      void write(String path, int n) =>
          File('$proj/$path').writeAsBytesSync(bytes(n));
      Future<DiffFile> only(String text) async => parseDiff(text).files.single;

      write(name, 1);
      await git(proj, ['add', '--', name]);
      await git(proj, ['commit', '--quiet', '-m', 'one']);
      write(name, 2);
      await git(proj, ['add', '--', name]);
      write(name, 3);

      // Unstaged: the index's picture, and the file as it stands.
      final unstaged = await only(await repo.diff(name, staged: false));
      expect(unstaged.binary, isTrue);
      expect(await repo.version(unstaged.oldBlob!, name), bytes(2));
      expect(await repo.version(unstaged.newBlob!, name), bytes(3));

      // Staged: HEAD's and the index's.
      final staged = await only(await repo.diff(name, staged: true));
      expect(await repo.version(staged.oldBlob!, name), bytes(1));
      expect(await repo.version(staged.newBlob!, name), bytes(2));

      // A commit: its parent's and its own, whatever the checkout holds.
      await git(proj, ['commit', '--quiet', '-m', 'two']);
      final sha = (await repo.log()).first.sha;
      final committed = await only(await repo.show(sha));
      expect(await repo.version(committed.oldBlob!, name), bytes(1));
      expect(await repo.version(committed.newBlob!, name), bytes(2));

      // Untracked: only the file.
      write('new.png', 4);
      final fresh = await only(await repo.diff('new.png', staged: false));
      expect(fresh.isNew, isTrue);
      expect(await repo.version(fresh.newBlob!, 'new.png'), bytes(4));

      // Changed since the diff was read: not passed off as that version.
      write('new.png', 5);
      await expectLater(
        repo.version(fresh.newBlob!, 'new.png'),
        throwsA(
          isA<GitException>().having(
            (e) => e.message,
            'message',
            contains('has changed since'),
          ),
        ),
      );
      // A link in the checkout is not followed.
      Link('$proj/link.png').createSync('new.png');
      await expectLater(
        repo.version('f' * 40, 'link.png'),
        throwsA(
          isA<GitException>().having(
            (e) => e.message,
            'message',
            'Not a file that can be shown here.',
          ),
        ),
      );
      // Past the cap nothing is sent, stored or not.
      File('$proj/big.png').writeAsBytesSync(List.filled(21 << 20, 0));
      final big = await only(await repo.diff('big.png', staged: false));
      final asked = <String>[];
      final watched = GitRepo(
        root: proj,
        run: (command) {
          asked.add(command);
          return run(command);
        },
      );
      Future<void> tooLarge() => expectLater(
        watched.version(big.newBlob!, 'big.png'),
        throwsA(
          isA<GitException>().having(
            (e) => e.message,
            'message',
            contains('too large'),
          ),
        ),
      );
      await tooLarge();
      await git(proj, ['add', '--', 'big.png']);
      await tooLarge();
      expect(asked.where((c) => c.contains('base64')), isEmpty);

      await expectLater(
        repo.version(r"abc'; touch pwned3; '", name),
        throwsA(isA<GitException>()),
      );
      expect(planted(), isEmpty);
    });

    test('a picture that grows while it is read is not read on', () async {
      final proj = await repository('${sandbox.path}/grows');
      File('$proj/a.png').writeAsBytesSync([0, 1, 2, 3]);
      final repo = GitRepo(root: proj, run: run);
      final diff = parseDiff(await repo.diff('a.png', staged: false))
          .files
          .single;
      var received = 0;
      final grows = GitRepo(
        root: proj,
        run: (command) async* {
          // Between the size it was measured at and the read of it.
          if (command.startsWith('head -c')) {
            File('$proj/a.png').writeAsBytesSync(List.filled(4 << 20, 1));
          }
          await for (final line in run(command)) {
            received += line.length;
            yield line;
          }
        },
      );

      await expectLater(
        grows.version(diff.newBlob!, 'a.png'),
        throwsA(
          isA<GitException>().having(
            (e) => e.message,
            'message',
            contains('did not arrive whole'),
          ),
        ),
      );
      expect(received, lessThan(1000));
    });

    test(
      'a picture a partial clone has not got is not fetched for it',
      () async {
        final source = await repository('${sandbox.path}/source');
        await git(source, ['config', 'uploadpack.allowfilter', 'true']);
        File('$source/a.png').writeAsBytesSync([0, 1]);
        await git(source, ['add', '--', 'a.png']);
        await git(source, ['commit', '--quiet', '-m', 'one']);
        Future<String> said(String dir, List<String> args) async =>
            (await Process.run(
              'git',
              args,
              workingDirectory: dir,
              environment: env,
            )).stdout.toString().trim();
        await git(source, ['config', 'uploadpack.allowanysha1inwant', 'true']);
        final old = await said(source, ['rev-parse', 'HEAD:a.png']);
        expect(old, hasLength(40));
        File('$source/a.png').writeAsBytesSync([0, 2, 2]);
        await git(source, ['commit', '--quiet', '-am', 'two']);

        // The remote's own program, noting every time it is asked.
        final log = File('${sandbox.path}/fetches');
        final upload = File('${sandbox.path}/upload-pack')
          ..writeAsStringSync(
            '#!/bin/sh\necho >> ${log.path}\nexec git-upload-pack "\$@"\n',
          );
        await Process.run('chmod', ['+x', upload.path]);
        final clone = '${sandbox.path}/clone';
        await git(sandbox.path, [
          'clone',
          '--quiet',
          '--filter=blob:none',
          '--upload-pack',
          upload.path,
          'file://$source',
          clone,
        ]);
        await git(clone, ['config', 'remote.origin.uploadpack', upload.path]);
        final before = log.readAsLinesSync().length;

        await expectLater(
          GitRepo(root: clone, run: run).version(old, 'a.png'),
          throwsA(isA<GitException>()),
        );
        expect(log.readAsLinesSync().length, before);
        // It was there to be fetched: git itself gets it.
        expect(await said(clone, ['cat-file', '-s', old]), '2');
        expect(log.readAsLinesSync().length, greaterThan(before));
      },
    );
  });
}
