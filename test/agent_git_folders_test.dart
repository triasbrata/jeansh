import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_git.dart';

/// The Git panel's folder cases, against a real git and a real sh.
void main() {
  late Directory repo;
  Future<String> sh(String script, {String? dir}) async {
    final r = await Process.run('sh', ['-c', script], workingDirectory: dir);
    return '${r.stdout}';
  }

  setUp(() async {
    repo = await Directory.systemTemp.createTemp('git-folders');
    await sh(
      'git init -q . && git config user.email a@b && git config user.name n '
      '&& echo 1 > tracked.txt && git add . && git commit -qm c '
      "&& mkdir -p .claude/sub 'my dir' && echo a > .claude/a.md "
      "&& echo b > .claude/sub/b.md && echo c > 'my dir/plain.txt'",
      dir: repo.path,
    );
    File('${repo.path}/my dir/it\'s.txt').writeAsStringSync('q');
  });
  tearDown(() => repo.delete(recursive: true));

  test('status shows an untracked folder as a folder, and the list gives its '
      'files, spaces and quotes included', () async {
    final probe = parseGitProbe(await sh(gitProbeCommand(repo.path)))!;
    final dirs = {for (final f in probe.files.where((f) => f.isDir)) f.path};
    expect(dirs, {'.claude', 'my dir'});
    expect(probe.files.every((f) => !f.isSubmodule), isTrue);

    final claude = parseGitList(await sh(gitListCommand(repo.path, '.claude')));
    expect(claude..sort(), ['.claude/a.md', '.claude/sub/b.md']);
    final spaced = parseGitList(await sh(gitListCommand(repo.path, 'my dir')));
    expect(spaced..sort(), ["my dir/it's.txt", 'my dir/plain.txt']);
  });

  test('a renamed or deleted folder lists its files as changes, never as a '
      'folder', () async {
    await sh(
      "mkdir old && echo x > old/f.txt && git add old && git commit -qm o "
      "&& git mv old new && rm -r new/f.txt",
      dir: repo.path,
    );
    final probe = parseGitProbe(await sh(gitProbeCommand(repo.path)))!;
    expect(probe.files.where((f) => f.path.startsWith('new')), isNotEmpty);
    expect(
      probe.files.where((f) => f.path.startsWith('new')).every((f) => !f.isDir),
      isTrue,
    );
  });

  test('a submodule is marked as one', () {
    final s = parseGitStatus(
      '1 .M S.M. 160000 160000 160000 a b libs/dep\n'
      '1 .M N... 100644 100644 100644 a b x.txt',
    );
    expect(s.files.firstWhere((f) => f.path == 'libs/dep').isSubmodule, isTrue);
    expect(s.files.firstWhere((f) => f.path == 'x.txt').isSubmodule, isFalse);
  });
}
