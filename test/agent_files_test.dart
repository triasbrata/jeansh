import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_files.dart';
import 'package:sshbox/src/agent/agent_git.dart';
import 'package:sshbox/src/chat/claude_chat.dart';

ChatToolRun _run(
  String name,
  Map<String, dynamic> input, {
  String? result = 'ok',
  bool failed = false,
}) => ChatToolRun(id: '$name${input.hashCode}', name: name, input: input)
  ..result = result
  ..failed = failed;

void main() {
  group('changed files', () {
    test('Write, Edit, MultiEdit and NotebookEdit give files with their '
        'lines added and removed, newest first', () {
      final entries = <ChatEntry>[
        _run('Write', {'file_path': '/p/a.go', 'content': 'one\ntwo\nthree\n'}),
        _run('Edit', {
          'file_path': 'b.go',
          'old_string': 'x\ny',
          'new_string': 'x\ny\nz',
        }),
        _run('MultiEdit', {
          'file_path': '/p/a.go',
          'edits': [
            {'old_string': 'one', 'new_string': 'uno'},
            {'old_string': 'two\nthree', 'new_string': 'dos'},
          ],
        }),
        _run('NotebookEdit', {
          'notebook_path': '/p/n.ipynb',
          'new_source': 'a\nb',
        }),
        ChatSaid('words', mine: false),
        _run('Read', {'file_path': '/p/c.go'}),
      ];
      final c = changedFiles(entries, root: '/p');
      expect([for (final f in c) f.path], ['/p/n.ipynb', '/p/a.go', '/p/b.go']);
      final a = c.firstWhere((f) => f.path == '/p/a.go');
      expect(a.added, 3 + 1 + 1);
      expect(a.removed, 0 + 1 + 2);
      expect(a.edits, hasLength(3));
      final b = c.firstWhere((f) => f.path == '/p/b.go');
      expect((b.added, b.removed), (3, 2));
      expect(b.edits.single.before, 'x\ny');
      // A file only read is not changed.
      expect(c.any((f) => f.path.endsWith('c.go')), isFalse);
    });

    test('agy Write/Edit/MultiEdit capitalized keys give accurate counts and '
        'diffs retroactively', () {
      final entries = <ChatEntry>[
        // agy write_file recorded as Write with Content.
        _run('Write', {
          'Path': '/p/w.dart',
          'Content': 'line1\nline2\nline3\n',
        }),
        // agy write_file mapped to Edit (kind: "edit") with Content.
        _run('Edit', {'file_path': '/p/we.dart', 'Content': 'alpha\nbeta\n'}),
        // agy edit_file with Target / Replacement.
        _run('Edit', {
          'file_path': '/p/e.dart',
          'Target': 'old1\nold2',
          'Replacement': 'new1\nnew2\nnew3',
        }),
        // agy edit_file with Edits list of Target / Replacement items.
        _run('Edit', {
          'file_path': '/p/me.dart',
          'Edits': [
            {'Target': 'a', 'Replacement': 'A\nAA'},
            {'Target': 'b\nc', 'Replacement': 'B'},
          ],
        }),
        // agy replace_file_content with TargetContent / ReplacementContent.
        _run('Edit', {
          'TargetFile': '/p/rc.dart',
          'TargetContent': 'foo',
          'ReplacementContent': 'bar\nbaz',
        }),
        // agy multi_replace_file_content with ReplacementChunks.
        _run('Edit', {
          'file_path': '/p/mrc.dart',
          'ReplacementChunks': [
            {'TargetContent': 'x', 'ReplacementContent': 'X'},
            {'TargetContent': 'y\nz', 'ReplacementContent': ''},
          ],
        }),
        // MultiEdit with Edits list and mixed key pairs.
        _run('MultiEdit', {
          'file_path': '/p/m.dart',
          'Edits': [
            {'Target': 'one', 'Replacement': '1'},
            {'TargetContent': 'two', 'ReplacementContent': '2\n22'},
          ],
        }),
        // Pure deletion via Replacement: "".
        _run('Edit', {
          'file_path': '/p/del.dart',
          'Target': 'gone1\ngone2',
          'Replacement': '',
        }),
      ];
      final c = changedFiles(entries, root: '/p');
      ChangedFile by(String name) => c.firstWhere((f) => f.path == '/p/$name');

      final w = by('w.dart');
      expect((w.added, w.removed), (3, 0));
      expect(w.edits.single.before, '');
      expect(w.edits.single.after, 'line1\nline2\nline3\n');
      expect(editsDiff('w.dart', w.edits), contains('+line1'));

      final we = by('we.dart');
      expect((we.added, we.removed), (2, 0));
      expect(we.edits.single.before, '');
      expect(we.edits.single.after, 'alpha\nbeta\n');
      expect(editsDiff('we.dart', we.edits), contains('+alpha'));

      final e = by('e.dart');
      expect((e.added, e.removed), (3, 2));
      expect(e.edits.single.before, 'old1\nold2');
      expect(e.edits.single.after, 'new1\nnew2\nnew3');
      expect(editsDiff('e.dart', e.edits), contains('-old1'));
      expect(editsDiff('e.dart', e.edits), contains('+new3'));

      final me = by('me.dart');
      expect((me.added, me.removed), (3, 3));
      expect(me.edits, hasLength(2));
      expect(me.edits[0].before, 'a');
      expect(me.edits[0].after, 'A\nAA');
      expect(me.edits[1].before, 'b\nc');
      expect(me.edits[1].after, 'B');
      expect(editsDiff('me.dart', me.edits), contains('Change 2 of 2'));

      final rc = by('rc.dart');
      expect((rc.added, rc.removed), (2, 1));
      expect(rc.edits.single.before, 'foo');
      expect(rc.edits.single.after, 'bar\nbaz');

      final mrc = by('mrc.dart');
      expect((mrc.added, mrc.removed), (1, 3));
      expect(mrc.edits, hasLength(2));
      expect(mrc.edits[1].before, 'y\nz');
      expect(mrc.edits[1].after, '');

      final m = by('m.dart');
      expect((m.added, m.removed), (3, 2));
      expect(m.edits, hasLength(2));
      expect(m.edits[0].before, 'one');
      expect(m.edits[0].after, '1');
      expect(m.edits[1].before, 'two');
      expect(m.edits[1].after, '2\n22');

      final del = by('del.dart');
      expect((del.added, del.removed), (0, 2));
      expect(del.edits.single.before, 'gone1\ngone2');
      expect(del.edits.single.after, '');
    });

    test(
      'a call that failed, was refused or is still running changed nothing',
      () {
        final c = changedFiles([
          _run('Edit', {
            'file_path': '/p/x',
            'old_string': 'a',
            'new_string': 'b',
          }, failed: true),
          _run('Write', {'file_path': '/p/y', 'content': 'z'}, result: null),
          _run('Write', {'file_path': '/p/z', 'content': 'z'}),
        ]);
        expect([for (final f in c) f.path], ['/p/z']);
      },
    );

    test('paths are resolved against the project folder', () {
      expect(
        resolveAgentPath('src/../lib/./a.dart', '/srv/app'),
        '/srv/app/lib/a.dart',
      );
      expect(resolveAgentPath('/etc/x', '/srv/app'), '/etc/x');
      expect(resolveAgentPath('~/n.md', '/srv/app'), '~/n.md');
      expect(resolveAgentPath('a.md', '~/dev/app'), '~/dev/app/a.md');
    });

    test('a Windows machine\'s paths are named as its SFTP names them', () {
      const root = r'C:\proj\app';
      expect(
        resolveAgentPath(r'C:\proj\app\a.txt', root),
        '/C:/proj/app/a.txt',
      );
      expect(resolveAgentPath('C:/proj/app/a.txt', root), '/C:/proj/app/a.txt');
      expect(
        resolveAgentPath(r'src\..\lib\a.dart', root),
        '/C:/proj/app/lib/a.dart',
      );
      expect(resolveAgentPath('lib/a.dart', root), '/C:/proj/app/lib/a.dart');
      expect(
        resolveAgentPath('/C:/proj/app/a.txt', root),
        '/C:/proj/app/a.txt',
      );
      expect(resolveAgentPath(r'D:\other\x', root), '/D:/other/x');
      expect(
        resolveAgentPath('a.txt', r'\\srv\share\p'),
        '//srv/share/p/a.txt'.replaceFirst('//', '/'),
      );
    });
  });

  group('paths in text', () {
    test('finds paths and lines, not URLs, versions or sentences', () {
      final found = findPaths(
        'See src/auth.go:42, @lib/main.dart and ~/notes.md. Not https://x.io/a.js '
        'or v1.2.3 or e.g. this. Also README.md and ../up/b.ts:7.',
      );
      expect(
        [for (final m in found) m.path],
        [
          'src/auth.go',
          'lib/main.dart',
          '~/notes.md',
          'README.md',
          '../up/b.ts',
        ],
      );
      expect([for (final m in found) m.line], [42, null, null, null, 7]);
    });

    test('linkify makes prose paths links and leaves code alone', () {
      const text =
          'Changed src/auth.go:42 and `src/inline.go` here.\n'
          '```\nsrc/fenced.go\n```\n'
          'Already [src/linked.go](http://x) stays.';
      final out = linkifyPaths(text);
      expect(out, contains('[src/auth.go:42](jeansh-file:src%2Fauth.go#L42)'));
      expect(out, contains('`src/inline.go`'));
      expect(out, contains('\nsrc/fenced.go\n'));
      expect(out, contains('[src/linked.go](http://x)'));
      expect(out.endsWith('stays.'), isTrue);
    });

    test('a link comes back as its path and line; others are not ours', () {
      final r = parseFileLink('jeansh-file:src%2Fauth.go#L42')!;
      expect((r.path, r.line), ('src/auth.go', 42));
      expect(parseFileLink('jeansh-file:a.go')!.line, isNull);
      expect(parseFileLink('https://x.io'), isNull);
      expect(parseFileLink(null), isNull);
    });
  });

  group('git status', () {
    test('branch, ahead and behind, renames, untracked, staged and unstaged '
        'together, conflicts and counts', () {
      const status = '''
# branch.oid abc
# branch.head feature/x
# branch.upstream origin/feature/x
# branch.ab +2 -1
1 M. N... 100644 100644 100644 a b src/staged.go
1 .M N... 100644 100644 100644 a b src/unstaged.go
1 MM N... 100644 100644 100644 a b src/both.go
1 .D N... 100644 100644 000000 a b with space.txt
2 R. N... 100644 100644 100644 a b R100 new/name.go\told/name.go
u UU N... 100644 100644 100644 100644 a b c conflict.go
? notes/new file.md
''';
      const numstat = '''
3\t1\tsrc/staged.go
0\t7\tsrc/unstaged.go
10\t2\tsrc/both.go
-\t-\timg.png
1\t0\tnew/{old => name}.go
''';
      final s = parseGitStatus(status, numstat: numstat);
      expect(s.branch, 'feature/x');
      expect(s.upstream, 'origin/feature/x');
      expect((s.ahead, s.behind), (2, 1));
      GitFile f(String p) => s.files.firstWhere((x) => x.path == p);
      expect(
        (f('src/staged.go').staged, f('src/staged.go').unstaged),
        ('M', null),
      );
      expect(
        (f('src/unstaged.go').staged, f('src/unstaged.go').unstaged),
        (null, 'M'),
      );
      expect((f('src/both.go').staged, f('src/both.go').unstaged), ('M', 'M'));
      expect((f('src/both.go').added, f('src/both.go').removed), (10, 2));
      expect(f('with space.txt').unstaged, 'D');
      expect(f('new/name.go').from, 'old/name.go');
      expect(f('new/name.go').mark, 'R');
      expect(f('conflict.go').conflicted, isTrue);
      expect(f('notes/new file.md').untracked, isTrue);
      expect(f('notes/new file.md').added, isNull);
      expect(f('notes/new file.md').mark, '?');
      expect(s.files, hasLength(7));
    });

    test('a branch with no upstream and a detached head', () {
      final s = parseGitStatus('# branch.oid x\n# branch.head (detached)\n');
      expect(s.branch, '(detached)');
      expect(s.upstream, isNull);
      expect((s.ahead, s.behind), (0, 0));
      expect(s.files, isEmpty);
    });

    test('numstat paths: renames in braces, arrows and binaries', () {
      final m = parseNumstat(
        '1\t2\ta/{b => c}/d.go\n3\t4\told.go => new.go\n-\t-\tx.bin\n',
      );
      expect(m['a/c/d.go'], (1, 2));
      expect(m['new.go'], (3, 4));
      expect(m['x.bin'], (null, null));
    });

    test('the probe says nothing for a folder that is no work tree', () {
      expect(parseGitProbe('NOGIT\n'), isNull);
      final s = parseGitProbe(
        'GITSTATUS\n# branch.head main\n1 .M N... 1 1 1 a b f.go\nGITNUMSTAT\n2\t1\tf.go\nGITEND\n',
      )!;
      expect(s.files.single.added, 2);
    });
  });

  group('against a real git', () {
    final git = Process.runSync('which', ['git']).exitCode == 0;
    late Directory dir;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('agent-git');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    Future<String> sh(String cmd) async {
      final r = await Process.run('sh', ['-c', cmd]);
      return '${r.stdout}';
    }

    void run(String script) {
      final r = Process.runSync(
        'sh',
        ['-c', 'cd "${dir.path}" && $script'],
        environment: {
          'GIT_AUTHOR_NAME': 't',
          'GIT_AUTHOR_EMAIL': 't@t',
          'GIT_COMMITTER_NAME': 't',
          'GIT_COMMITTER_EMAIL': 't@t',
          'HOME': dir.path,
          'PATH': Platform.environment['PATH']!,
        },
      );
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }

    test('status, counts, a rename, an untracked file and the diff, from a '
        'folder with spaces, and nothing for a plain folder', () async {
      run(
        'git init -q -b main . && printf "a\\nb\\nc\\n" > one.txt '
        '&& printf "x\\n" > two.txt && git add . && git commit -qm init',
      );
      run(
        'printf "a\\nB\\nc\\nd\\n" > one.txt && git mv two.txt "tw o.txt" '
        '&& printf "n\\n" > "new file.txt" && printf "s\\n" > staged.txt '
        '&& git add staged.txt',
      );
      final out = await sh(gitProbeCommand(dir.path));
      final s = parseGitProbe(out)!;
      expect(s.branch, 'main');
      final one = s.files.firstWhere((f) => f.path == 'one.txt');
      expect((one.added, one.removed), (2, 1));
      expect(one.unstaged, 'M');
      final renamed = s.files.firstWhere((f) => f.path == 'tw o.txt');
      expect(renamed.from, 'two.txt');
      expect(
        s.files.firstWhere((f) => f.path == 'new file.txt').untracked,
        isTrue,
      );
      expect(s.files.firstWhere((f) => f.path == 'staged.txt').staged, 'A');
      final diff = await sh(gitDiffCommand(dir.path, 'one.txt'));
      expect(diff, contains('-b'));
      expect(diff, contains('+B'));

      final plain = Directory.systemTemp.createTempSync('agent-plain');
      addTearDown(() => plain.deleteSync(recursive: true));
      expect(parseGitProbe(await sh(gitProbeCommand(plain.path))), isNull);
      expect(
        parseGitProbe(await sh(gitProbeCommand('/no/such/folder'))),
        isNull,
      );
    }, skip: git ? false : 'no git here');
  });
}
