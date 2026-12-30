import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_git.dart';
import 'package:sshbox/src/files/project_search.dart';
import 'package:sshbox/src/git/git_repo.dart';

/// Git as Wren runs it for itself never starts a `git fsmonitor--daemon`
/// (#1178): every command the app builds, through a real sh and a real git, in
/// a repository of its own whose config turns `core.fsmonitor` on.
void main() {
  late Directory sandbox;
  late String repo;
  late Map<String, String> env;

  Future<ProcessResult> git(List<String> args) => Process.run(
    'git',
    args,
    workingDirectory: repo,
    environment: env,
    includeParentEnvironment: false,
  );

  Future<void> must(List<String> args) async {
    final result = await git(args);
    if (result.exitCode != 0) fail('git ${args.join(' ')}: ${result.stderr}');
  }

  Stream<String> run(String command) async* {
    final process = await Process.start(
      'sh',
      ['-c', command],
      workingDirectory: sandbox.path,
      environment: env,
      includeParentEnvironment: false,
    );
    yield* process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter());
  }

  void write(String name, String text) =>
      File('$repo/$name').writeAsStringSync(text);

  /// Every command the app has for a repository: the Git panel's, the agent
  /// panel's and the Files marks.
  Future<void> everyOwnCommand() async {
    write('tracked.txt', 'two\n');
    write('new.txt', 'new\n');

    final repos = GitRepos(run: run, start: repo);
    await repos.discover();
    final panel = repos.selected!;
    repos.dispose();
    await panel.branch();
    await panel.status();
    await panel.counts(staged: false);
    await panel.diff('tracked.txt', staged: false);
    await panel.diff('new.txt', staged: false);
    await panel.stage('new.txt');
    await panel.unstage('new.txt');
    await panel.discard('new.txt', untracked: true);
    await panel.stageAll();
    await panel.commit('two');
    await panel.log();
    await panel.createBranch('other');
    await panel.switchTo(
      (await panel.branches()).firstWhere((b) => b.name == 'main'),
    );

    // Changed again, so the panels below have a file to say something about.
    write('tracked.txt', 'three\n');
    expect(
      (await run(gitProbeCommand(repo)).toList()).join('\n'),
      contains('tracked.txt'),
    );
    await run(gitDiffCommand(repo, 'tracked.txt')).drain<void>();
    await run(gitListCommand(repo, '.')).drain<void>();
    expect(
      parseProjectStatus(await run(projectStatusCommand(repo)).toList()),
      containsPair('tracked.txt', 'M'),
    );
  }

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('git-fsm');
    sandbox = Directory(await temp.resolveSymbolicLinks());
    repo = '${sandbox.path}/repo';
    Directory(repo).createSync();
    // None of this machine's own config: only what the test's repository says.
    env = {
      'PATH': Platform.environment['PATH']!,
      'HOME': sandbox.path,
      'XDG_CONFIG_HOME': sandbox.path,
      'GIT_CONFIG_NOSYSTEM': '1',
      'GIT_AUTHOR_NAME': 'Ada',
      'GIT_AUTHOR_EMAIL': 'ada@example.com',
      'GIT_COMMITTER_NAME': 'Ada',
      'GIT_COMMITTER_EMAIL': 'ada@example.com',
    };
    await must(['init', '-q', '-b', 'main']);
    write('tracked.txt', 'one\n');
    await must(['add', 'tracked.txt']);
    await must(['commit', '-q', '-m', 'one']);
  });

  tearDown(() async {
    // Only ever this test's own repository, so only a daemon it started.
    await git(['fsmonitor--daemon', 'stop']);
    await sandbox.delete(recursive: true);
  });

  // A hook in `core.fsmonitor` is run wherever a daemon would have been asked,
  // so this holds on Linux too, where git has no daemon of its own.
  test('no command of the app reads the tree through core.fsmonitor', () async {
    final ran = File('${sandbox.path}/hook-ran');
    final hook = File('${sandbox.path}/hook.sh')
      ..writeAsStringSync('#!/bin/sh\necho ran >>\'${ran.path}\'\nexit 1\n');
    await Process.run('chmod', ['+x', hook.path]);
    await must(['config', 'core.fsmonitor', hook.path]);

    await everyOwnCommand();
    expect(ran.existsSync(), isFalse);

    // The same hook does run for git as the user types it.
    await must(['status']);
    expect(ran.existsSync(), isTrue);
  }, skip: Platform.isWindows);

  test('reading leaves the index byte for byte', () async {
    // Where git has a daemon, the index now holds its fsmonitor data.
    await must(['config', 'core.fsmonitor', 'true']);
    write('other.txt', 'one\n');
    await must(['add', 'other.txt']);
    await must(['commit', '-q', '-m', 'other']);
    await must(['status']);
    await must(['status']);
    // Touched and not changed beside changed: what makes git refresh it.
    File('$repo/other.txt').setLastModifiedSync(DateTime(2020));
    write('tracked.txt', 'two\n');
    final index = File('$repo/.git/index');
    final before = index.readAsBytesSync();

    final repos = GitRepos(run: run, start: repo);
    await repos.discover();
    final panel = repos.selected!;
    repos.dispose();
    await panel.branch();
    final status = await panel.status();
    expect(status.map((e) => e.path), ['tracked.txt']);
    final counts = await panel.counts(staged: false);
    expect(counts.keys, ['tracked.txt']);
    await panel.counts(staged: true);
    await panel.diff('tracked.txt', staged: false);
    await panel.diff('other.txt', staged: false);
    await panel.log();
    await panel.sync();
    final probe = parseGitProbe(
      (await run(gitProbeCommand(repo)).toList()).join('\n'),
    )!;
    expect(probe.files.map((f) => f.path), ['tracked.txt']);
    await run(gitDiffCommand(repo, 'tracked.txt')).drain<void>();
    // A diff of the file only touched: the one git would refresh the index for.
    expect(await run(gitDiffCommand(repo, 'other.txt')).toList(), isEmpty);
    await run(gitListCommand(repo, '.')).drain<void>();
    expect(parseProjectStatus(await run(projectStatusCommand(repo)).toList()), {
      'tracked.txt': 'M',
    });
    expect(index.readAsBytesSync(), before);

    // Staging and committing still write it.
    await panel.stage('tracked.txt');
    await panel.commit('two');
    expect(await panel.status(), isEmpty);
    expect((await panel.log()).first.subject, 'two');
  }, skip: Platform.isWindows);

  test('no daemon watches the repository after them', () async {
    await must(['config', 'core.fsmonitor', 'true']);
    Future<bool> watched() async =>
        (await git(['fsmonitor--daemon', 'status'])).exitCode == 0;

    await everyOwnCommand();
    expect(await watched(), isFalse);

    // git as the user types it does start one, where git has a daemon at all.
    await must(['status']);
    if (!await watched()) markTestSkipped('this git has no fsmonitor daemon');
  }, skip: Platform.isWindows);
}
