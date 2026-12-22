import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/git/git_repo.dart';

/// What the sidebar's Git mode asks of a repository beyond the panel: counts,
/// the remote, discarding and branching, all against a real git through a
/// real shell.
void main() {
  late Directory sandbox;
  late Map<String, String> env;

  Future<String> git(String dir, List<String> args) async {
    final result = await Process.run(
      'git',
      args,
      workingDirectory: dir,
      environment: env,
    );
    if (result.exitCode != 0) {
      fail('git ${args.join(' ')}: ${result.stdout}${result.stderr}');
    }
    return (result.stdout as String).trim();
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

  GitRepo repo(String root) => GitRepo(root: root, run: run);

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('git-sync');
    sandbox = Directory(await temp.resolveSymbolicLinks());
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

  Future<void> write(String root, String name, String text) =>
      File('$root/$name').writeAsString(text);

  Future<void> commit(String root, String name, String text) async {
    await write(root, name, text);
    await git(root, ['add', '--all']);
    await git(root, ['commit', '--quiet', '-m', 'edit $name']);
  }

  Future<String> repository(String name) async {
    final path = '${sandbox.path}/$name';
    await Directory(path).create();
    await git(path, ['init', '--quiet', '--initial-branch=main']);
    await commit(path, 'a.txt', 'one\n');
    return path;
  }

  /// A bare remote, and two clones of it.
  Future<(String, String)> clones() async {
    final seed = await repository('seed');
    final origin = '${sandbox.path}/origin.git';
    await git(sandbox.path, ['clone', '--quiet', '--bare', seed, origin]);
    final mine = '${sandbox.path}/mine';
    final theirs = '${sandbox.path}/theirs';
    for (final to in [mine, theirs]) {
      await git(sandbox.path, ['clone', '--quiet', origin, to]);
    }
    return (mine, theirs);
  }

  test('counts lines by path, staged apart from not, a rename by its new name '
      'and a binary without any', () async {
    final root = await repository('counts');
    await commit(root, 'move me.txt', 'a\nb\nc\nd\ne\n');
    await write(root, 'a.txt', 'one\ntwo\nthree\n');
    await git(root, ['mv', 'move me.txt', 'moved now.txt']);
    await File('$root/pic.bin').writeAsBytes([0, 1, 2, 3]);
    await git(root, ['add', 'pic.bin']);

    final unstaged = await repo(root).counts(staged: false);
    final staged = await repo(root).counts(staged: true);

    expect(unstaged, {'a.txt': (added: 2, removed: 0)});
    expect(staged.keys, unorderedEquals(['moved now.txt', 'pic.bin']));
    expect(staged['moved now.txt'], (added: 0, removed: 0));
    expect(staged['pic.bin'], (added: null, removed: null));

    await git(root, ['add', '--all']);
    await git(root, ['commit', '--quiet', '-m', 'all']);
    final head = await repo(root).head();
    expect(head, await git(root, ['rev-parse', '--short', 'HEAD']));
    final counts = await repo(root).commitCounts(head);
    expect(counts.keys, hasLength(3));
    expect(counts['a.txt'], (added: 2, removed: 0));
  });

  test('a first push publishes the branch; then ahead and behind follow the '
      'remote as fetched', () async {
    final (mine, theirs) = await clones();
    await git(mine, ['switch', '--quiet', '-c', 'feature']);
    var state = await repo(mine).sync();
    expect(state, (upstream: false, publishTo: 'origin', ahead: 0, behind: 0));

    await commit(mine, 'b.txt', 'b\n');
    await repo(mine).push();
    state = await repo(mine).sync();
    expect(state, (upstream: true, publishTo: null, ahead: 0, behind: 0));

    await commit(mine, 'c.txt', 'c\n');
    await git(theirs, ['fetch', '--quiet']);
    await git(theirs, ['switch', '--quiet', 'feature']);
    await commit(theirs, 'd.txt', 'd\n');
    await git(theirs, ['push', '--quiet']);
    expect((await repo(mine).sync()).behind, 0, reason: 'not fetched yet');
    await repo(mine).fetch();
    state = await repo(mine).sync();
    expect((state.ahead, state.behind), (1, 1));
  });

  test('a push the remote is ahead of is rejected, never forced; a pull merges '
      'and the push then goes', () async {
    final (mine, theirs) = await clones();
    await commit(theirs, 'theirs.txt', 't\n');
    await git(theirs, ['push', '--quiet']);
    final sha = await git(theirs, ['rev-parse', 'HEAD']);
    await commit(mine, 'mine.txt', 'm\n');

    await expectLater(repo(mine).push(), throwsA(isA<GitPushRejected>()));
    expect(await git('${sandbox.path}/origin.git', ['rev-parse', 'main']), sha);

    await repo(mine).pull();
    expect(await git(mine, ['log', '--merges', '--oneline']), isNotEmpty);
    await repo(mine).push();
    expect((await repo(mine).sync()).ahead, 0);
  });

  test('a pull rebases where the host is set to', () async {
    final (mine, theirs) = await clones();
    await git(mine, ['config', 'pull.rebase', 'true']);
    await commit(theirs, 'theirs.txt', 't\n');
    await git(theirs, ['push', '--quiet']);
    await commit(mine, 'mine.txt', 'm\n');

    await repo(mine).pull();

    expect(await git(mine, ['log', '--merges', '--oneline']), isEmpty);
    expect(await File('$mine/theirs.txt').exists(), isTrue);
  });

  test('a pull that conflicts says how many files, leaves them, and status '
      'marks them in the working tree alone', () async {
    final (mine, theirs) = await clones();
    await commit(theirs, 'a.txt', 'theirs\n');
    await commit(theirs, 'both.txt', 'theirs\n');
    await git(theirs, ['push', '--quiet']);
    await commit(mine, 'a.txt', 'mine\n');
    await commit(mine, 'both.txt', 'mine\n');

    await expectLater(
      repo(mine).pull(),
      throwsA(
        isA<GitConflicts>().having(
          (error) => error.message,
          'message',
          'Pull stopped: conflicts in 2 files',
        ),
      ),
    );

    final status = await repo(mine).status();
    expect(status.map((e) => (e.path, e.staged, e.worktree)), [
      ('a.txt', null, GitChange.conflicted),
      ('both.txt', null, GitChange.conflicted),
    ]);
    expect(await File('$mine/a.txt').readAsString(), contains('<<<<<<<'));
  });

  test('a pull that fails otherwise says git\'s own words', () async {
    final root = await repository('alone');
    await expectLater(
      repo(root).pull(),
      throwsA(
        isA<GitException>().having(
          (error) => error.message,
          'message',
          contains('no tracking information'),
        ),
      ),
    );
  });

  test('with no remote there is nowhere to push, and a detached head has no '
      'branch to publish', () async {
    final root = await repository('alone');
    expect((await repo(root).sync()).publishTo, isNull);
    await expectLater(repo(root).push(), throwsA(isA<GitException>()));
    final (mine, _) = await clones();
    await git(mine, ['switch', '--quiet', '--detach']);
    expect((await repo(mine).sync()).publishTo, isNull);
  });

  test('discard puts one file back and deletes an untracked one, taking the '
      'name literally', () async {
    final root = await repository('discard');
    const names = ['[id].tsx', 'i.tsx'];
    for (final name in names) {
      await commit(root, name, 'kept\n');
    }
    for (final name in names) {
      await write(root, name, 'edited\n');
    }
    await write(root, 'new[1].txt', 'x');
    await write(root, 'new1.txt', 'x');

    await repo(root).discard('[id].tsx', untracked: false);
    await repo(root).discard('new[1].txt', untracked: true);

    expect(await File('$root/[id].tsx').readAsString(), 'kept\n');
    expect(await File('$root/i.tsx').readAsString(), 'edited\n');
    expect(await File('$root/new[1].txt').exists(), isFalse);
    expect(await File('$root/new1.txt').exists(), isTrue);

    await repo(root).stage('[id].tsx');
    await repo(root).stage('i.tsx');
    await repo(root).unstage('[id].tsx');
    expect(await git(root, ['diff', '--cached', '--name-only']), 'i.tsx');
  });

  test('a new branch takes the uncommitted changes with it, and a name there '
      'already is refused', () async {
    final root = await repository('branches');
    await write(root, 'a.txt', 'edited\n');

    await repo(root).createBranch(' feature/x ');
    expect(await repo(root).branch(), 'feature/x');
    expect(await File('$root/a.txt').readAsString(), 'edited\n');

    await expectLater(
      repo(root).createBranch('main'),
      throwsA(
        isA<GitException>().having(
          (error) => error.message,
          'message',
          contains('already exists'),
        ),
      ),
    );
    await expectLater(
      repo(root).createBranch('  '),
      throwsA(isA<GitException>()),
    );
  });

  test('a folder just put under git has a branch, no history, and unstages '
      'with no commit', () async {
    final root = '${sandbox.path}/fresh';
    await Directory(root).create();
    env['GIT_CONFIG_COUNT'] = '1';
    env['GIT_CONFIG_KEY_0'] = 'init.defaultBranch';
    env['GIT_CONFIG_VALUE_0'] = 'trunk';

    await repo(root).init();
    await write(root, 'a.txt', 'one\n');

    expect(await repo(root).branch(), 'trunk');
    expect(await repo(root).log(), isEmpty);
    expect((await repo(root).sync()).publishTo, isNull);
    await repo(root).stage('a.txt');
    await repo(root).unstage('a.txt');
    expect((await repo(root).status()).single.staged, GitChange.untracked);
    expect(await repo(root).userName(), isNull);
    await git(root, ['config', 'user.name', 'Ada']);
    expect(await repo(root).userName(), 'Ada');
  });

  test('a remote that says nothing is given up on', () async {
    final silent = GitRepo(
      root: '/nowhere',
      run: (_) => Stream<String>.periodic(const Duration(days: 1), (_) => ''),
    );
    // The fetch's own patience is half a minute.
    await expectLater(
      silent.fetch(),
      throwsA(
        isA<GitException>().having(
          (error) => error.message,
          'message',
          'The remote did not answer in time.',
        ),
      ),
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
