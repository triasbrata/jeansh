@TestOn('linux || mac-os')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/files/local_file_browser.dart';
import 'package:sshbox/src/files/project_search.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// [command] started as a real sh the way the host runs it: stdin open for as
/// long as the answer is wanted.
Future<Process> _start(String command, {String? path}) => Process.start(
  '/bin/sh',
  ['-c', command],
  environment: {'PATH': ?path, 'HOME': '/nonexistent'},
);

/// [command] run to its end, as the host would, with [path] as its PATH.
Future<List<String>> _run(String command, {String? path}) async {
  final process = await _start(command, path: path);
  unawaited(process.stderr.drain<void>());
  final lines = await process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .toList();
  unawaited(process.stdin.close());
  return lines;
}

/// Waits for [done], a few seconds at most.
Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 500 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

void main() {
  late Directory root;

  void write(String name, String text) => File('${root.path}/$name')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  setUp(() {
    // A name with a space, a quote and a $( ) in it.
    root = Directory.systemTemp.createTempSync("j it's \$(x) ");
  });
  tearDown(() => root.deleteSync(recursive: true));

  group('content search', () {
    setUp(() {
      write('internal/limiter.go', 'package x\nfunc (l) RateLimit(c)\n');
      write('internal/limiter_test.go', '  err := l.ratelimit()\n');
      write('.env', 'RATELIMIT=1\n');
      write('.gitignore', 'ignored.txt\n');
      write('ignored.txt', 'rateLimit\n');
      write('.git/config', 'rateLimit\n');
      write('node_modules/dep/index.js', 'rateLimit\n');
      write('image.bin', 'rateLimit\u0000\u0001\u0002');
      write('dash.txt', '-n a.c \$(touch pwned) it\'s\n');
    });

    Future<ProjectHits> search(
      String query, {
      int limit = searchCap,
      String? path,
    }) async {
      final lines = await _run(
        projectSearchCommand(root.path, query, limit: limit),
        path: path,
      );
      return parseProjectSearch(root.path, lines)!;
    }

    test('ignores case, skips .git and node_modules, keeps the rest', () async {
      final found = await search('rateLimit');

      final names = [
        for (final hit in found.hits)
          '${hit.path.substring(root.path.length + 1)}:${hit.line}',
      ];
      expect(names, [
        '.env:1',
        'ignored.txt:1',
        'internal/limiter.go:2',
        'internal/limiter_test.go:1',
      ]);
      expect(found.total, 4);
      expect(found.hits[2].preview, 'func (l) RateLimit(c)');
      expect(found.hits.last.preview, 'err := l.ratelimit()');
    });

    test(
      'takes the word as written, never as a pattern or a command',
      () async {
        expect((await search('a.c')).total, 1);
        expect((await search('aXc')).total, 0);
        expect((await search('-n')).total, 1);
        expect((await search('\$(touch pwned)')).total, 1);
        expect((await search("it's")).total, 1);
        expect(File('${root.path}/pwned').existsSync(), isFalse);
        expect(File('pwned').existsSync(), isFalse);
      },
    );

    test('sends at most the limit and says how many there were', () async {
      final found = await search('rateLimit', limit: 2);

      expect(found.hits, hasLength(2));
      expect(found.total, 4);
    });

    test('cuts a long line around its match', () async {
      write('min.js', '${'a' * 5000}rateLimit${'b' * 5000}\n');

      final hit = (await search('rateLimit')).hits
          .singleWhere((hit) => hit.path.endsWith('min.js'));

      expect(hit.preview.length, lessThan(260));
      expect(hit.preview, startsWith('…'));
      expect(hit.preview, contains('rateLimit'));
    });

    test('grep alone finds the same lines as ripgrep', () async {
      // Only the system's folders: no ripgrep there on a Mac or a runner
      // image that keeps it elsewhere. The extra folders the script adds are
      // dropped too, HOME pointing nowhere.
      final withGrep = await _run(
        projectSearchCommand(
          root.path,
          'rateLimit',
        ).replaceFirst('command -v rg ', 'command -v no-such-rg '),
      );
      final usual = await _run(
        projectSearchCommand(root.path, 'rateLimit'),
        path: Platform.environment['PATH'],
      );

      expect(withGrep, usual);
    });

    group('on a host with no ripgrep and a grep of its own', () {
      late Directory bin;
      late String path;

      /// A `grep` on the PATH that runs [script], first of every other.
      void grep(String script) {
        File('${bin.path}/grep').writeAsStringSync('#!/bin/sh\n$script\n');
        Process.runSync('chmod', ['+x', '${bin.path}/grep']);
      }

      /// As BusyBox's: no --exclude of any kind.
      const busybox =
          'for a; do case \$a in --exclude*) '
          'echo "grep: unrecognized option: \$a" >&2; exit 2;; esac; done\n'
          'exec /usr/bin/grep "\$@"';

      setUp(() {
        bin = Directory.systemTemp.createTempSync('bin');
        path = '${bin.path}:/usr/bin:/bin';
      });
      tearDown(() => bin.deleteSync(recursive: true));

      Future<ProjectHits?> look(String query) async {
        final command = projectSearchCommand(
          root.path,
          query,
        ).replaceFirst('command -v rg ', 'command -v no-such-rg ');
        return parseProjectSearch(root.path, await _run(command, path: path));
      }

      List<String> names(Iterable<SearchHit> hits) => [
        for (final hit in hits)
          '${hit.path.substring(root.path.length + 1)}:${hit.line}',
      ];

      Future<List<SearchHit>> drawer(String query) => LocalFileBrowser(
        process: (command) => Process.start(
          '/bin/sh',
          ['-c', command],
          environment: {'PATH': path},
          includeParentEnvironment: false,
        ),
      ).search(root: root.path, query: query).toList();

      test('one with no --exclude-dir still finds, and still skips', () async {
        grep(busybox);
        write('deep/er/node_modules/x.js', 'rateLimit\n');
        write('deep/er/.git/config', 'rateLimit\n');
        // A worktree's .git is a file.
        write('tree/.git', 'rateLimit\n');

        expect(names((await look('rateLimit'))!.hits), [
          '.env:1',
          'ignored.txt:1',
          'internal/limiter.go:2',
          'internal/limiter_test.go:1',
        ]);
      });

      test('one with no --exclude-dir takes the word as written', () async {
        grep(busybox);
        // BusyBox's find reads a {} anywhere in its own arguments, and takes
        // only one.
        File('${bin.path}/find').writeAsStringSync(
          '#!/bin/sh\nn=0\n'
          'for a; do case \$a in *"{}"*) n=\$((n+1));; esac; done\n'
          '[ \$n -le 1 ] || exit 1\n'
          'exec /usr/bin/find "\$@"\n',
        );
        Process.runSync('chmod', ['+x', '${bin.path}/find']);
        write('any.go', 'var x interface{}\n');

        expect((await look('interface{}'))!.total, 1);
        expect((await look('\$(touch pwned)'))!.total, 1);
        expect((await look("it's"))!.total, 1);
        expect(File('${root.path}/pwned').existsSync(), isFalse);
      });

      test('the drawer finds with one too, .git left out', () async {
        grep(busybox);

        final hits = await drawer('rateLimit');

        // The drawer's search minds the case, as it always has.
        expect(names(hits)..sort(), [
          'ignored.txt:1',
          'node_modules/dep/index.js:1',
        ]);
        expect(await drawer('zzzz'), isEmpty);
      });

      test('a grep that will not run is not "nothing matches"', () async {
        grep('echo "grep: broken" >&2; exit 2');

        expect(await look('rateLimit'), isNull);
        await expectLater(
          drawer('rateLimit'),
          throwsA(isA<FileBrowserException>()),
        );
      });

      test('a searcher killed halfway did not finish', () async {
        grep(
          'for a; do last=\$a; done\n'
          '[ "\$last" = /dev/null ] && exit 1\n'
          'echo "./a:1:x"; kill -9 \$\$',
        );

        expect(await look('x'), isNull);
      });

      test('no grep at all says so', () async {
        Link('${bin.path}/sh').createSync('/bin/sh');
        path = bin.path;

        expect(await look('rateLimit'), isNull);
        await expectLater(
          drawer('rateLimit'),
          throwsA(
            isA<FileBrowserException>().having(
              (e) => e.message,
              'message',
              contains('no grep'),
            ),
          ),
        );
      });
    });

    group('stopped', () {
      // A search that never finishes by itself, standing for one over a big
      // host: it says its pid and sleeps.
      late String path;
      late File said;

      setUp(() {
        // /dev/null is the try-out before the search, with no match in it.
        write(
          'bin/rg',
          '#!/bin/sh\nfor a; do last=\$a; done\n'
              '[ "\$last" = /dev/null ] && exit 1\n'
              'echo \$\$ > "\$0.pid"\nexec sleep 60\n',
        );
        Process.runSync('chmod', ['+x', '${root.path}/bin/rg']);
        said = File('${root.path}/bin/rg.pid');
        path = '${root.path}/bin:/usr/bin:/bin';
      });

      String pid() => said.readAsStringSync().trim();
      bool alive() =>
          Process.runSync('/bin/sh', [
            '-c',
            'kill -0 ${pid()} 2>/dev/null',
          ]).exitCode ==
          0;
      Future<void> started() async {
        await _until(
          () => said.existsSync() && said.readAsStringSync().endsWith('\n'),
        );
        addTearDown(() => Process.runSync('/bin/sh', ['-c', 'kill ${pid()}']));
        expect(alive(), isTrue);
      }

      test('the end of its stdin ends the searcher on the host', () async {
        final process = await _start(
          projectSearchCommand(root.path, 'x'),
          path: path,
        );
        unawaited(process.stdout.drain<void>());
        unawaited(process.stderr.drain<void>());
        await started();

        // What a closed channel gives the host.
        await process.stdin.close();

        await _until(() => !alive());
        await process.exitCode.timeout(const Duration(seconds: 5));
      });

      test('cancelling on a Local shell ends the searcher', () async {
        // Apart from the folder searched: a search of a home, or of what
        // holds one, is `find`'s.
        final home = Directory.systemTemp.createTempSync('j-home');
        addTearDown(() => home.deleteSync(recursive: true));
        final transport = LocalTransport(
          windows: false,
          environment: {'PATH': path, 'HOME': home.path},
        );
        final session = await transport.connect(
          host: localHost(),
          secrets: InMemorySecretStore(),
          columns: 80,
          rows: 24,
          shell: false,
        );
        addTearDown(session.dispose);
        final run = (session as CommandCapable)
            .run(projectSearchCommand(root.path, 'x'))
            .listen((_) {});
        await started();

        await run.cancel();

        await _until(() => !alive());
      });
    });

    test('a folder that is not there is missing, not an error', () async {
      final lines = await _run(projectSearchCommand('${root.path}/nope', 'x'));

      expect(parseProjectSearch('/nope', lines)!.missing, isTrue);
    });

    test('an answer with no end did not finish', () {
      expect(parseProjectSearch('/p', const []), isNull);
      expect(parseProjectSearch('/p', const ['./a:1:x']), isNull);
      expect(parseProjectSearch('/p', const ['JEND x']), isNull);
    });
  });

  group('file list', () {
    test('every folder and file, .git and node_modules not walked', () async {
      write('a.go', '');
      write('dir/b c.go', '');
      write('.env', '');
      write('.git/HEAD', '');
      write('node_modules/x.js', '');
      write('node_modules/deep/y.js', '');
      // A file by a skipped name, as a worktree's .git is: neither walked.
      write('sub/.git', '');
      Directory('${root.path}/empty').createSync();

      final files = parseProjectFiles(
        await _run(projectFilesCommand(root.path)),
      )!;

      expect(files..sort(), [
        '.env',
        '.git/',
        'a.go',
        'dir/',
        'dir/b c.go',
        'empty/',
        'node_modules/',
        'sub/',
      ]);
    });

    test('nothing for a folder gone, null when cut short', () async {
      expect(
        parseProjectFiles(await _run(projectFilesCommand('${root.path}/no'))),
        isEmpty,
      );
      expect(parseProjectFiles(const ['./a']), isNull);
      expect(parseProjectFiles(const []), isNull);
    });
  });

  group('git marks', () {
    Future<void> git(List<String> arguments) async {
      final result = await Process.run('git', [
        '-C',
        root.path,
        '-c',
        'user.name=t',
        '-c',
        'user.email=t@t',
        '-c',
        'commit.gpgsign=false',
        ...arguments,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }

    Future<Map<String, String>> marks(String folder) async =>
        parseProjectStatus(
          await _run(
            projectStatusCommand(folder),
            path: Platform.environment['PATH'],
          ),
        );

    test('new files are A, changed ones M, deleted ones D, relative to the '
        'folder', () async {
      write('svc/changed.go', 'one\n');
      write('svc/gone.go', 'one\n');
      write('outside.go', 'one\n');
      await git(['init', '-q']);
      await git(['add', '-A']);
      await git(['commit', '-qm', 'first']);
      write('svc/changed.go', 'two\n');
      write('svc/deep/untracked.go', 'new\n');
      write('svc/added.go', 'new\n');
      await git(['add', 'svc/added.go']);
      // A host set to say paths from the top of the repository.
      await git(['config', 'status.relativePaths', 'false']);
      File('${root.path}/svc/gone.go').deleteSync();
      write('outside.go', 'two\n');

      expect(await marks('${root.path}/svc'), {
        'changed.go': 'M',
        'added.go': 'A',
        'gone.go': 'D',
        'deep/untracked.go': 'A',
      });
    });

    test('a folder in no repository has none', () async {
      write('a.go', '');

      expect(await marks(root.path), isEmpty);
      expect(await marks('${root.path}/nope'), isEmpty);
    });
  });
}
