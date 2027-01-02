import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_ensure.dart';
import 'package:sshbox/src/agent/agent_install.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/session_manager.dart';

/// jeansh-agent's install (#483): the pure parts, then the real install
/// script and removal run by a real `sh` over a private home, against a
/// local HTTP server standing in for the release.

const _fakeAgent = r'''#!/bin/sh
case "$1" in
  version) echo '{"version":"1.2.3","protocol":1}' ;;
  list) echo '{"agents":[{"ws":"w1","tab":"t1","alive":true},{"ws":"w2","tab":"t2","alive":false},{"ws":"BAD ws","tab":"t3","alive":true}]}' ;;
  stop) echo "$*" >> "$HOME/stops.log" ;;
esac
''';

const _systemDirs = ['/usr/bin', '/bin', '/usr/sbin', '/sbin'];

/// A system tool, from where the system keeps them and not from the PATH of
/// whoever runs the tests: that may put a stand-in first (a shell guard's
/// `rm`), which need not run with PATH cut down to a folder of links.
String? _systemTool(String name) {
  for (final dir in _systemDirs) {
    if (File('$dir/$name').existsSync()) return '$dir/$name';
  }
  return null;
}

/// A host that is only a script of answers, for the widget tests, which
/// cannot wait on a real process. It knows the words the real script says.
class FakeRemote implements AgentRemote {
  FakeRemote({this.installed, this.uname = 'Linux x86_64'});
  String? installed;
  final String uname;
  final List<String> modes = [];
  String afterInstall = '1.2.3';

  /// Set to have the download wait, and to hear that it began.
  Completer<void>? hold;
  Completer<void>? started;

  @override
  Future<String> exec(
    String command, {
    String stdin = '',
    Duration timeout = const Duration(seconds: 150),
  }) async {
    if (command == agentUnameCommand) return '$uname\n';
    if (command == agentVersionCommand) {
      return installed == null ? 'none\n' : '{"version":"$installed"}\n';
    }
    if (command == agentInstallScript()) {
      final mode = stdin.split('\n').first;
      modes.add(mode);
      if (mode == 'clean') return 'cleaned\n';
      if (mode == 'fetch') {
        started?.complete();
        await hold?.future;
      }
      installed = afterInstall;
      return 'installed\n';
    }
    return '';
  }

  @override
  Future<String> home() async => '/home/me';

  @override
  Future<void> upload(String localPath, String remotePath) async {}
}

/// A host that is this machine's own `sh`, in a home of its own, with PATH
/// cut down to [tools] (so no curl or wget when they are left out).
class ShellRemote implements AgentRemote {
  ShellRemote(this.homePath, {this.path, this.unameOverride});
  final String homePath;
  final String? path;
  final String? unameOverride;
  int uploads = 0;

  @override
  Future<String> exec(
    String command, {
    String stdin = '',
    Duration timeout = const Duration(seconds: 150),
  }) async {
    if (unameOverride != null && command == agentUnameCommand) {
      return '$unameOverride\n';
    }
    final p = await Process.start(
      '/bin/sh',
      ['-c', command],
      environment: {'HOME': homePath, 'PATH': path ?? _systemDirs.join(':')},
      includeParentEnvironment: false,
    );
    p.stdin.write(stdin);
    unawaited(p.stdin.close().catchError((_) {}));
    final out = await utf8.decoder.bind(p.stdout).join();
    unawaited(p.stderr.drain<void>());
    await p.exitCode;
    return out;
  }

  @override
  Future<String> home() async => homePath;

  @override
  Future<void> upload(String localPath, String remotePath) async {
    uploads++;
    final target = File(remotePath);
    if (target.existsSync()) throw StateError('exists');
    File(localPath).copySync(remotePath);
  }
}

/// What a card of the app is told while an install goes on.
class RecordingUi implements AgentInstallUi {
  RecordingUi({this.yes = true});

  final bool yes;
  @override
  final AgentCancel cancel = AgentCancel();
  final steps = <AgentStep>[];
  final counts = <(int?, int?)>[];
  final asked = <String>[];
  final failures = <String>[];

  @override
  Future<bool> ask({
    required String hostName,
    required AgentTarget target,
    required int? size,
    bool local = false,
    String? windowsDir,
  }) async {
    asked.add(hostName);
    return yes;
  }

  @override
  void step(AgentStep step, {int? done, int? total}) {
    steps.add(step);
    if (step == AgentStep.download) counts.add((done, total));
  }

  @override
  void failed(String message) => failures.add(message);
}

/// A host whose answers wait on [gate] for the install script, as a download
/// that is still going does; nothing reaches the real host before it opens.
class GatedRemote implements AgentRemote {
  GatedRemote(this.inner);
  final AgentRemote inner;
  final gate = Completer<void>();
  bool waiting = false;

  @override
  Future<String> exec(
    String command, {
    String stdin = '',
    Duration timeout = const Duration(seconds: 150),
  }) async {
    if (command == agentInstallScript() && stdin.startsWith('fetch')) {
      waiting = true;
      await gate.future;
    }
    return inner.exec(command, stdin: stdin, timeout: timeout);
  }

  @override
  Future<String> home() => inner.home();

  @override
  Future<void> upload(String localPath, String remotePath) =>
      inner.upload(localPath, remotePath);
}

void main() {
  setUpAll(() => HttpOverrides.global = null);
  group('pure parts', () {
    test('uname maps to the four builds and nothing else', () {
      expect(agentTargetFor('Linux x86_64\n'), AgentTarget.linuxAmd64);
      expect(agentTargetFor('Linux aarch64'), AgentTarget.linuxArm64);
      expect(agentTargetFor('Darwin arm64\n'), AgentTarget.darwinArm64);
      expect(agentTargetFor('Darwin x86_64'), AgentTarget.darwinAmd64);
      expect(
        agentTargetFor('motd noise\nLinux x86_64\n'),
        AgentTarget.linuxAmd64,
      );
      expect(agentTargetFor('FreeBSD amd64'), isNull);
      expect(agentTargetFor('Linux armv7l'), isNull);
      expect(agentTargetFor('Linux i686'), isNull);
      expect(agentTargetFor('Windows_NT x86_64'), isNull);
      expect(agentTargetFor(''), isNull);
      expect(AgentTarget.linuxArm64.asset, 'jeansh-agent-linux-arm64');
    });

    test('SHA256SUMS: text and binary mode, junk and odd names skipped', () {
      final h = 'a' * 64;
      final sums = parseSha256Sums(
        '$h  jeansh-agent-linux-amd64\n'
        '${'B' * 64} *jeansh-agent-darwin-arm64\n'
        'short  jeansh-agent-x\n'
        '$h  ../evil\n'
        '$h  dir/evil\n'
        '\n',
      );
      expect(sums, {
        'jeansh-agent-linux-amd64': h,
        'jeansh-agent-darwin-arm64': 'b' * 64,
      });
    });

    test('the trust key is login, address, port and sorted fingerprints', () {
      expect(
        agentTrustKey(
          username: 'me',
          address: 'box',
          port: 22,
          fingerprints: ['SHA256:b', 'SHA256:a', 'SHA256:b'],
        ),
        'me@box:22|SHA256:a,SHA256:b',
      );
      expect(
        agentTrustKey(
          username: 'me',
          address: 'box',
          port: 22,
          fingerprints: const [],
        ),
        isNull,
      );
    });

    test('install, update and leave alone: never a silent downgrade', () {
      AgentAction go(String? installed, String wanted, bool yes) =>
          decideAgentAction(
            installed: installed,
            wanted: wanted,
            consented: yes,
          );
      expect(go(null, '1.0.5', false), AgentAction.ask);
      expect(go(null, '1.0.5', true), AgentAction.install);
      expect(go('1.0.4', '1.0.5', false), AgentAction.update);
      expect(go('1.0.9', '1.0.10', false), AgentAction.update);
      expect(go('1.0.5', '1.0.5', true), AgentAction.none);
      expect(go('1.0.6', '1.0.5', true), AgentAction.none);
      expect(go('1.0.10', '1.0.9', false), AgentAction.none);
    });

    test('jeansh-agent version is read from its JSON, and only that', () {
      expect(parseAgentVersion('{"protocol":1,"version":"0.3.1"}\n'), '0.3.1');
      // A release candidate's helper gives its rc beside the version: an app
      // from before 2.0 reads `version` alone and leaves the helper be.
      expect(
        parseAgentVersion('{"version":"2.0.0","pre":"rc.2","protocol":1}\n'),
        '2.0.0-rc.2',
      );
      expect(
        parseAgentVersion('{"version":"2.0.0","pre":"rc.x; rm -rf /"}'),
        '2.0.0',
      );
      AgentAction rcAction(String installed, String wanted) =>
          decideAgentAction(
            installed: installed,
            wanted: wanted,
            consented: true,
          );
      expect(rcAction('2.0.0-rc.1', '1.0.178'), AgentAction.none);
      expect(rcAction('2.0.0-rc.1', '2.0.0-rc.2'), AgentAction.update);
      expect(rcAction('2.0.0-rc.2', '2.0.0-rc.1'), AgentAction.none);
      expect(rcAction('2.0.0-rc.2', '2.0.0'), AgentAction.update);
      expect(rcAction('2.0.0', '2.0.0-rc.2'), AgentAction.none);
      expect(parseAgentVersion('none\n'), isNull);
      expect(parseAgentVersion('{"version":"x; rm -rf /"}'), isNull);
      expect(parseAgentVersion(''), isNull);
    });

    test('an unstamped dev agent is not a version: it is replaced, never "up to date"', () {
      expect(parseAgentVersion('{"protocol":1,"version":"dev"}\n'), isNull);
      expect(
        decideAgentAction(
          installed: parseAgentVersion('{"protocol":1,"version":"dev"}'),
          wanted: '1.0.70',
          consented: true,
        ),
        AgentAction.install,
      );
      // a release-stamped agent older than the app is updated
      expect(
        decideAgentAction(
          installed: parseAgentVersion('{"protocol":2,"version":"1.0.69"}'),
          wanted: '1.0.70',
          consented: false,
        ),
        AgentAction.update,
      );
    });

    test('a debug build has no release to pin to', () {
      expect(currentAgentRelease(), isNull);
    });

    test('yes is remembered per host key across runs, no is not', () async {
      SharedPreferences.setMockInitialValues({});
      final a = AgentConsent();
      await a.load();
      const key = 'me@box:22|SHA256:a';
      expect(a.accepted(key), isFalse);
      a.decline(key);
      expect(a.declinedThisRun(key), isTrue);
      await a.accept(key);
      expect(a.declinedThisRun(key), isFalse);
      await a.record('h1', '1.2.3');
      // Next run.
      final b = AgentConsent();
      await b.load();
      expect(b.accepted(key), isTrue);
      expect(b.accepted('me@box:22|SHA256:CHANGED'), isFalse);
      expect(b.declinedThisRun(key), isFalse);
      expect(b.installedVersion('h1'), '1.2.3');
      await b.forget(key);
      await b.record('h1', null);
      final c = AgentConsent();
      await c.load();
      expect(c.accepted(key), isFalse);
      expect(c.installedVersion('h1'), isNull);
    });
  });

  group('the install, run by a real sh', () {
    late Directory dir;
    late String home;
    late HttpServer server;
    late AgentRelease release;
    late Map<String, Uint8List> files;
    var hits = <String>[];
    late AgentTarget target;

    Uint8List bytes(String text) => Uint8List.fromList(utf8.encode(text));

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('jeansh-agent-test');
      home = '${dir.path}/home';
      Directory(home).createSync();
      final probe = await Process.run('uname', ['-sm']);
      final t = agentTargetFor('${probe.stdout}');
      if (t == null) {
        markTestSkipped('this machine is not a build target');
      }
      target = t ?? AgentTarget.linuxAmd64;
      files = {
        target.asset: bytes(_fakeAgent),
        AgentRelease.sumsName: bytes(
          '${sha256.convert(bytes(_fakeAgent))}  ${target.asset}\n',
        ),
      };
      hits = [];
      server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((request) {
        hits.add(request.uri.path);
        final name = request.uri.pathSegments.last;
        final body = files[name];
        if (body == null) {
          request.response.statusCode = 404;
        } else {
          request.response.contentLength = body.length;
          request.response.add(body);
        }
        request.response.close();
      });
      release = AgentRelease(
        version: '1.2.3',
        baseUrl: 'http://127.0.0.1:${server.port}/v1.2.3/',
      );
    });

    tearDown(() async {
      await server.close(force: true);
      dir.deleteSync(recursive: true);
    });

    AgentInstaller installer(AgentRemote remote) =>
        AgentInstaller(remote: remote, release: release);

    String binary() => '$home/.local/share/jeansh/jeansh-agent';

    List<String> leftovers() =>
        Directory('$home/.local/share/jeansh')
            .listSync()
            .map((e) => e.path.split('/').last)
            .where((n) => n != 'jeansh-agent')
            .toList();

    test('the host downloads, verifies and installs it 0700', () async {
      final remote = ShellRemote(home);
      await installer(remote).install(target);
      expect(File(binary()).readAsStringSync(), _fakeAgent);
      expect(File(binary()).statSync().mode & 0x1ff, 0x1c0);
      expect(
        Directory('$home/.local/share/jeansh').statSync().mode & 0x1ff,
        0x1c0,
      );
      expect(leftovers(), isEmpty);
      expect(remote.uploads, 0);
      expect(await installer(remote).installedVersion(), '1.2.3');
    });

    test('an install told to report says each step, in order', () async {
      final ui = RecordingUi();
      await installer(ShellRemote(home)).install(target, ui: ui);
      expect(ui.steps, [
        AgentStep.download,
        AgentStep.verify,
        AgentStep.install,
      ]);
    });

    test('over SFTP the app counts the bytes it has downloaded', () async {
      final bin = Directory('${dir.path}/bin')..createSync();
      for (final tool in [
        'sh',
        'uname',
        'od',
        'tr',
        'cut',
        'mktemp',
        'chmod',
        'mv',
        'rm',
        'mkdir',
        'cat',
        'rmdir',
        'sha256sum',
        'shasum',
        'echo',
        'test',
        'env',
      ]) {
        final path = _systemTool(tool);
        if (path != null) Link('${bin.path}/$tool').createSync(path);
      }
      final ui = RecordingUi();
      await installer(ShellRemote(home, path: bin.path))
          .install(target, ui: ui);
      expect(ui.steps.first, AgentStep.download);
      final last = ui.counts.last;
      expect(last.$1, _fakeAgent.length, reason: 'all of it came down');
      expect(last.$2, _fakeAgent.length, reason: 'of the size the host said');
      expect(ui.steps, contains(AgentStep.verify));
      expect(ui.steps.last, AgentStep.install);
    });

    test('told to stop, the install ends with nothing installed', () async {
      final remote = GatedRemote(ShellRemote(home));
      final ui = RecordingUi();
      final run = installer(remote).install(target, ui: ui);
      final ended = expectLater(run, throwsA(isA<AgentInstallCancelled>()));
      while (!remote.waiting) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      ui.cancel.cancel();
      await ended;
      expect(File(binary()).existsSync(), isFalse);
    });

    test(
      'clean takes the temp files off the host and keeps the agent',
      () async {
        final remote = ShellRemote(home);
        await installer(remote).install(target);
        final folder = '$home/.local/share/jeansh';
        File('$folder/jeansh-agent.abc123').writeAsStringSync('half');
        File('$folder/jeansh-agent.XYZ789').writeAsStringSync('half');
        File('$folder/workspaces-note').writeAsStringSync('mine');
        await installer(remote).clean();
        expect(leftovers(), ['workspaces-note']);
        expect(File(binary()).readAsStringSync(), _fakeAgent);
      },
    );

    test('clean ends a download the host is still making, which would '
        'otherwise finish and install what was stopped', () async {
      final bin = Directory('${dir.path}/bin')..createSync();
      for (final tool in [
        'sh',
        'uname',
        'od',
        'tr',
        'cut',
        'mktemp',
        'chmod',
        'mv',
        'rm',
        'mkdir',
        'cat',
        'sleep',
        'sha256sum',
        'shasum',
        'echo',
      ]) {
        final path = _systemTool(tool);
        if (path != null) Link('${bin.path}/$tool').createSync(path);
      }
      // A curl that takes its time, and writes the file only at its end.
      File('${bin.path}/curl')
        ..writeAsStringSync(
          '#!/bin/sh\nwhile [ \$# -gt 0 ]; do '
          '[ "\$1" = -o ] && out=\$2; shift; done\n'
          'sleep 3\ncat \'${bin.path}/payload\' > "\$out"\n',
        )
        ..createSync();
      File('${bin.path}/payload').writeAsStringSync(_fakeAgent);
      Process.runSync('chmod', ['755', '${bin.path}/curl']);
      final remote = ShellRemote(home, path: bin.path);
      final ui = RecordingUi();
      final run = installer(remote).install(target, ui: ui);
      final ended = expectLater(run, throwsA(isA<AgentInstallCancelled>()));
      final fetching = File('$home/.local/share/jeansh/.fetching');
      while (!fetching.existsSync()) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      ui.cancel.cancel();
      await ended;
      await installer(remote).clean();
      expect(fetching.existsSync(), isFalse);
      await Future<void>.delayed(const Duration(seconds: 4));
      expect(File(binary()).existsSync(), isFalse);
      expect(leftovers(), isEmpty);
    });

    test(
      'clean says nothing and touches nothing where no folder exists',
      () async {
        await installer(ShellRemote(home)).clean();
        expect(Directory('$home/.local').existsSync(), isFalse);
      },
    );

    test('clean will not walk a folder that is a link', () async {
      final elsewhere = Directory('${dir.path}/elsewhere')..createSync();
      File('${elsewhere.path}/jeansh-agent.keep').writeAsStringSync('x');
      Directory('$home/.local/share').createSync(recursive: true);
      Link('$home/.local/share/jeansh').createSync(elsewhere.path);
      await installer(ShellRemote(home)).clean();
      expect(File('${elsewhere.path}/jeansh-agent.keep').existsSync(), isTrue);
    });

    test(
      'a host with no curl or wget gets it over SFTP, verified twice',
      () async {
        // Only what the script needs, none of curl, wget.
        final bin = Directory('${dir.path}/bin')..createSync();
        for (final tool in [
          'sh',
          'uname',
          'od',
          'tr',
          'cut',
          'mktemp',
          'chmod',
          'mv',
          'rm',
          'mkdir',
          'cat',
          'rmdir',
          'sha256sum',
          'shasum',
          'echo',
          'test',
          'env',
        ]) {
          final path = _systemTool(tool);
          if (path != null) Link('${bin.path}/$tool').createSync(path);
        }
        expect(File('${bin.path}/curl').existsSync(), isFalse);
        final remote = ShellRemote(home, path: bin.path);
        await installer(remote).install(target);
        expect(remote.uploads, 1);
        expect(File(binary()).readAsStringSync(), _fakeAgent);
        expect(File(binary()).statSync().mode & 0x1ff, 0x1c0);
        expect(leftovers(), isEmpty);
        // The app fetched the file itself, over HTTP here, once.
        expect(hits.where((p) => p.endsWith(target.asset)), isNotEmpty);
      },
    );

    test(
      'a download that does not match its checksum is never installed',
      () async {
        files[target.asset] = bytes('#!/bin/sh\necho tampered\n');
        final remote = ShellRemote(home);
        await expectLater(
          installer(remote).install(target),
          throwsA(
            isA<AgentInstallException>().having(
              (e) => e.message,
              'message',
              contains('checksum'),
            ),
          ),
        );
        expect(File(binary()).existsSync(), isFalse);
        expect(leftovers(), isEmpty);
        expect(remote.uploads, 0);
      },
    );

    test('the app refuses a tampered download before sending it', () async {
      files[target.asset] = bytes('#!/bin/sh\necho tampered\n');
      final bin = Directory('${dir.path}/bin')..createSync();
      for (final tool in [
        'sh',
        'uname',
        'od',
        'tr',
        'cut',
        'mktemp',
        'chmod',
        'mv',
        'rm',
        'mkdir',
        'cat',
        'rmdir',
        'sha256sum',
        'shasum',
      ]) {
        final path = _systemTool(tool);
        if (path != null) Link('${bin.path}/$tool').createSync(path);
      }
      final remote = ShellRemote(home, path: bin.path);
      await expectLater(
        installer(remote).install(target),
        throwsA(isA<AgentInstallException>()),
      );
      expect(remote.uploads, 0);
      expect(File(binary()).existsSync(), isFalse);
    });

    test(
      'a release with no checksum for this build installs nothing',
      () async {
        files[AgentRelease.sumsName] = bytes('${'a' * 64}  other-file\n');
        final remote = ShellRemote(home);
        await expectLater(
          installer(remote).install(target),
          throwsA(isA<AgentInstallException>()),
        );
        expect(Directory('$home/.local').existsSync(), isFalse);
      },
    );

    test(
      'a symlinked folder is refused and nothing is written through it',
      () async {
        final elsewhere = Directory('${dir.path}/elsewhere')..createSync();
        Directory('$home/.local/share').createSync(recursive: true);
        Link('$home/.local/share/jeansh').createSync(elsewhere.path);
        await expectLater(
          installer(ShellRemote(home)).install(target),
          throwsA(
            isA<AgentInstallException>().having(
              (e) => e.message,
              'message',
              contains('is a link'),
            ),
          ),
        );
        expect(elsewhere.listSync(), isEmpty);
      },
    );

    test('a symlinked target is refused', () async {
      Directory('$home/.local/share/jeansh').createSync(recursive: true);
      File('${dir.path}/victim').writeAsStringSync('mine');
      Link(binary()).createSync('${dir.path}/victim');
      await expectLater(
        installer(ShellRemote(home)).install(target),
        throwsA(isA<AgentInstallException>()),
      );
      expect(File('${dir.path}/victim').readAsStringSync(), 'mine');
    });

    test('an unsupported host says so and writes nothing', () async {
      final remote = ShellRemote(home, unameOverride: 'FreeBSD amd64');
      await expectLater(
        installer(remote).inspect(),
        throwsA(
          isA<AgentInstallException>().having(
            (e) => e.message,
            'message',
            'jeansh-agent is not supported on FreeBSD amd64.',
          ),
        ),
      );
      expect(Directory('$home/.local').existsSync(), isFalse);
      expect(hits, isEmpty);
    });

    test(
      'Remove stops running agents, deletes it, keeps workspaces by default',
      () async {
        final remote = ShellRemote(home);
        await installer(remote).install(target);
        Directory('$home/.local/state/jeansh/agents/w1/t1')
            .createSync(recursive: true);
        File('$home/.local/state/jeansh/search/words.db')
            .createSync(recursive: true);
        File('$home/.local/state/jeansh/pictures/${'a' * 64}')
            .createSync(recursive: true);
        Directory('$home/.local/share/jeansh/workspaces').createSync();
        File('$home/.local/share/jeansh/workspaces/a.json')
            .writeAsStringSync('{}');
        await installer(remote).remove(deleteWorkspaces: false);
        // Only the live agent with a valid name was stopped.
        expect(
          File('$home/stops.log').readAsStringSync().trim(),
          'stop --ws w1 --tab t1',
        );
        expect(File(binary()).existsSync(), isFalse);
        expect(
          Directory('$home/.local/state/jeansh/agents').existsSync(),
          isFalse,
        );
        // The words of the conversations go with it.
        expect(
          Directory('$home/.local/state/jeansh/search').existsSync(),
          isFalse,
        );
        // And the pictures of them.
        expect(
          Directory('$home/.local/state/jeansh/pictures').existsSync(),
          isFalse,
        );
        expect(
          File('$home/.local/share/jeansh/workspaces/a.json').existsSync(),
          isTrue,
        );
        // And with the second box ticked.
        await installer(remote).install(target);
        await installer(remote).remove(deleteWorkspaces: true);
        expect(Directory('$home/.local/share/jeansh').existsSync(), isFalse);
      },
    );

    test('Remove in temp HOME leaves exactly what the UI text names as kept', () async {
      final remote = ShellRemote(home);
      await installer(remote).install(target);

      void touch(String rel, [String body = 'x']) {
        final f = File('$home/$rel');
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(body);
      }

      // Everything jeansh-agent writes on a host during normal use:
      // 1. State & indexes (~/.local/state/jeansh/)
      touch('.local/state/jeansh/agents/w1/t1/meta.json', '{}');
      touch('.local/state/jeansh/agents/w1/t1/ledger.jsonl', '{}\n');
      touch('.local/state/jeansh/search/words.db');
      touch('.local/state/jeansh/search/words.db-wal');
      touch('.local/state/jeansh/search/words.db-shm');
      touch('.local/state/jeansh/search/lock');
      touch(
        '.local/state/jeansh/index/11111111-1111-4111-8111-111111111111.idx',
        'JIDX conversation words',
      );
      touch(
        '.local/state/jeansh/index/11111111-1111-4111-8111-111111111111.lock',
      );
      touch(
        '.local/state/jeansh/locks/settings-0123456789abcdef0123456789abcdef',
      );
      touch('.local/state/jeansh/pictures/${'a' * 64}');
      touch('.local/state/jeansh/signin', '12345');
      touch('.local/state/jeansh/daemon.lock', '999');
      touch('.local/state/jeansh/daemon.pid', '999');
      touch('.local/state/jeansh/daemon_tabs.json', '[]');
      touch('.local/state/jeansh/providers.json', '{}');
      touch('.local/state/jeansh/provider_secrets.json', '{}');
      touch('.local/state/jeansh/providers.lock');

      // 2. Program & helpers (~/.local/share/jeansh/)
      touch('.local/share/jeansh/claude-hooks.json', '{}');
      touch('.local/share/jeansh/claude-shell.sh', '#!/bin/sh\n');
      Directory('$home/.local/share/jeansh/db/bridges')
          .createSync(recursive: true);

      // 3. Workspaces, prefs, closed tabs & DB grants (~/.local/share/jeansh/)
      touch('.local/share/jeansh/workspaces/w1.json', '{}');
      touch('.local/share/jeansh/workspaces/.lock');
      touch('.local/share/jeansh/prefs.json', '{}');
      touch('.local/share/jeansh/closed.json', '[]');
      touch('.local/share/jeansh/db/w1.json', '{}');
      touch('.local/share/jeansh/db/.lock');

      // 4. OS service units (launchd / systemd)
      touch('Library/LaunchAgents/dev.triasbrata.wren-agent.plist', '<plist/>');
      touch('.config/systemd/user/wren-agent.service', '[Unit]\n');

      // 5. Kept host config (~/.config/jeansh/)
      touch('.config/jeansh/agent.json', '{"idle":"15m"}');
      touch('.config/jeansh/claude.env', 'TOKEN=abc');

      // 6. Never-touched Claude Code files & user project folders
      touch('.claude/settings.json', '{"theme":"dark"}');
      touch('.claude/projects/p1/11111111-1111-4111-8111-111111111111.jsonl');
      touch('projects/my-app/README.md', '# My App');

      List<String> remainingFiles() {
        final out = <String>[];
        for (final e in Directory(
          home,
        ).listSync(recursive: true, followLinks: false)) {
          if (e is File) {
            final rel = e.path.substring(home.length + 1);
            if (rel == 'stops.log') continue;
            out.add(rel);
          }
        }
        out.sort();
        return out;
      }

      // First: default remove (keeps workspaces, prefs, closed tabs, DB grants,
      // ~/.config/jeansh/, ~/.claude/, and project folders).
      await installer(remote).remove(deleteWorkspaces: false);
      expect(Directory('$home/.local/state/jeansh').existsSync(), isFalse);
      expect(remainingFiles(), [
        '.claude/projects/p1/11111111-1111-4111-8111-111111111111.jsonl',
        '.claude/settings.json',
        '.config/jeansh/agent.json',
        '.config/jeansh/claude.env',
        '.local/share/jeansh/closed.json',
        '.local/share/jeansh/db/.lock',
        '.local/share/jeansh/db/w1.json',
        '.local/share/jeansh/prefs.json',
        '.local/share/jeansh/workspaces/.lock',
        '.local/share/jeansh/workspaces/w1.json',
        'projects/my-app/README.md',
      ]);

      // Second: remove with deleteWorkspaces: true.
      await installer(remote).install(target);
      await installer(remote).remove(deleteWorkspaces: true);
      expect(Directory('$home/.local/share/jeansh').existsSync(), isFalse);
      expect(Directory('$home/.local/state/jeansh').existsSync(), isFalse);
      expect(remainingFiles(), [
        '.claude/projects/p1/11111111-1111-4111-8111-111111111111.jsonl',
        '.claude/settings.json',
        '.config/jeansh/agent.json',
        '.config/jeansh/claude.env',
        'projects/my-app/README.md',
      ]);
    });

    test(
      'Remove never follows symlinks and leaves foreign folders alone',
      () async {
        final remote = ShellRemote(home);

        // 1. Symlinked ~/.local/state/jeansh and ~/.local/share/jeansh
        final victimState = Directory('${dir.path}/victim-state')..createSync();
        File('${victimState.path}/index/keep.idx')
          ..createSync(recursive: true)
          ..writeAsStringSync('victim');
        final victimShare = Directory('${dir.path}/victim-share')..createSync();
        File('${victimShare.path}/jeansh-agent').writeAsStringSync('victim');
        Directory('$home/.local/state').createSync(recursive: true);
        Directory('$home/.local/share').createSync(recursive: true);
        Link('$home/.local/state/jeansh').createSync(victimState.path);
        Link('$home/.local/share/jeansh').createSync(victimShare.path);

        final victimPlist = File('${dir.path}/victim.plist')
          ..writeAsStringSync('victim');
        Directory('$home/Library/LaunchAgents').createSync(recursive: true);
        Link('$home/Library/LaunchAgents/dev.triasbrata.wren-agent.plist')
            .createSync(victimPlist.path);

        await installer(remote).remove(deleteWorkspaces: true);
        expect(
          File('${victimState.path}/index/keep.idx').readAsStringSync(),
          'victim',
        );
        expect(
          File('${victimShare.path}/jeansh-agent').readAsStringSync(),
          'victim',
        );
        expect(victimPlist.readAsStringSync(), 'victim');

        // 2. Real dirs, but symlinked child dir/file + foreign folders/files
        Link('$home/.local/state/jeansh').deleteSync();
        Link('$home/.local/share/jeansh').deleteSync();
        Directory('$home/.local/state/jeansh').createSync(recursive: true);
        Directory('$home/.local/share/jeansh').createSync(recursive: true);

        final victimIndexDir = Directory('${dir.path}/victim-index')
          ..createSync();
        File('${victimIndexDir.path}/a.idx').writeAsStringSync('victim');
        Link('$home/.local/state/jeansh/index').createSync(victimIndexDir.path);

        final victimFile = File('${dir.path}/victim-file.txt')
          ..writeAsStringSync('victim');
        Directory('$home/.local/state/jeansh/search').createSync();
        Link('$home/.local/state/jeansh/search/words.db')
            .createSync(victimFile.path);

        // Foreign files in folders of the same name
        void touchForeign(String rel) {
          final f = File('$home/$rel');
          f.parent.createSync(recursive: true);
          f.writeAsStringSync('foreign');
        }

        touchForeign('.local/state/jeansh/search/not-ours.txt');
        touchForeign('.local/state/jeansh/agents/other-app/tab/notes.txt');
        touchForeign('.local/state/jeansh/pictures/vacation.jpg');
        touchForeign('.local/state/jeansh/locks/other.lock');
        touchForeign('.local/state/jeansh/records/pane.rec');
        touchForeign('.local/share/jeansh/other-tool.dat');
        touchForeign('.local/share/jeansh/workspaces/readme.txt');

        await installer(remote).remove(deleteWorkspaces: true);

        expect(
          File('${victimIndexDir.path}/a.idx').readAsStringSync(),
          'victim',
        );
        expect(victimFile.readAsStringSync(), 'victim');
        for (final rel in [
          '.local/state/jeansh/search/not-ours.txt',
          '.local/state/jeansh/agents/other-app/tab/notes.txt',
          '.local/state/jeansh/pictures/vacation.jpg',
          '.local/state/jeansh/locks/other.lock',
          '.local/state/jeansh/records/pane.rec',
          '.local/share/jeansh/other-tool.dat',
          '.local/share/jeansh/workspaces/readme.txt',
        ]) {
          expect(
            File('$home/$rel').readAsStringSync(),
            'foreign',
            reason: '$rel must not be deleted',
          );
        }
      },
    );
  });

  group('ensureAgent', () {
    late AgentConsent consent;
    late LiveSession session;
    late List<Uri> fetched;
    final release = AgentRelease(
      version: '1.2.3',
      baseUrl: 'http://127.0.0.1:1/v1.2.3/',
    );
    const key = 'me@box.example:22|SHA256:one';

    Future<Uint8List> fetch(Uri uri, {required int maxBytes}) async {
      fetched.add(uri);
      return Uint8List.fromList(
        utf8.encode('${'a' * 64}  jeansh-agent-linux-amd64\n'),
      );
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      consent = AgentConsent();
      await consent.load();
      fetched = [];
      agentPinsFor = (host) async => [
        (
          host: host.host,
          port: host.port,
          keyType: 'ed25519',
          fingerprint: 'SHA256:one',
        ),
      ];
      session = SessionManager().create(
        const HostProfile(
          id: 'h1',
          label: 'box',
          host: 'box.example',
          username: 'me',
        ),
      );
    });

    tearDown(() => agentPinsFor = null);

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
    }

    Future<BuildContext> mount(WidgetTester tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              ctx = c;
              return const Scaffold(body: SizedBox());
            },
          ),
        ),
      );
      return ctx;
    }

    Future<AgentInstall> ensure(BuildContext ctx, FakeRemote remote) =>
        ensureAgent(
          session,
          ctx: ctx,
          release: release,
          installer: AgentInstaller(
            remote: remote,
            release: release,
            fetch: fetch,
            size: (_) async => 3 * 1024 * 1024,
          ),
          consent: consent,
        );

    testWidgets('asks first and says what and where; Install installs and '
        'is remembered', (tester) async {
      final ctx = await mount(tester);
      final remote = FakeRemote();
      final result = ensure(ctx, remote);
      await settle(tester);
      expect(
        find.textContaining('Install jeansh-agent on box', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('~/.local/share/jeansh/', findRichText: true),
        findsWidgets,
      );
      expect(
        find.textContaining('No sudo', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining('3.0 MB', findRichText: true), findsOneWidget);
      expect(
        find.textContaining(
          'github.com/triasbrata/sshbox/releases',
          findRichText: true,
        ),
        findsOneWidget,
      );
      // Nothing was fetched or run on the host before the answer.
      expect(remote.modes, isEmpty);
      expect(fetched, isEmpty);
      await tester.tap(find.text('Install', findRichText: true));
      await tester.pumpAndSettle();
      final done = await result;
      expect(done.status, AgentStatus.installed, reason: '${done.message}');
      expect(done.version, '1.2.3');
      expect(done.path, '/home/me/.local/share/jeansh/jeansh-agent');
      expect(remote.modes, ['fetch']);
      expect(consent.accepted(key), isTrue);
      expect(consent.installedVersion('h1'), '1.2.3');
    });

    testWidgets('Not now installs nothing and is not asked again this run', (
      tester,
    ) async {
      final ctx = await mount(tester);
      final remote = FakeRemote();
      final first = ensure(ctx, remote);
      await settle(tester);
      await tester.tap(find.text('Not now', findRichText: true));
      await tester.pumpAndSettle();
      expect((await first).status, AgentStatus.declined);
      expect(remote.modes, isEmpty);
      expect(fetched, isEmpty);
      expect(consent.accepted(key), isFalse);
      final second = await ensure(ctx, remote);
      await tester.pumpAndSettle();
      expect(find.text('Not now', findRichText: true), findsNothing);
      expect(second.status, AgentStatus.declined);
      expect(remote.modes, isEmpty);
      // A new run starts with no memory of it.
      final next = AgentConsent();
      await next.load();
      expect(next.declinedThisRun(key), isFalse);
    });

    testWidgets('a yes for another host key does not carry over', (
      tester,
    ) async {
      await consent.accept('me@box.example:22|SHA256:old');
      final ctx = await mount(tester);
      final remote = FakeRemote();
      final result = ensure(ctx, remote);
      await settle(tester);
      expect(find.text('Not now', findRichText: true), findsOneWidget);
      await tester.tap(find.text('Not now', findRichText: true));
      await tester.pumpAndSettle();
      expect((await result).status, AgentStatus.declined);
      expect(remote.modes, isEmpty);
    });

    testWidgets('after a yes it installs without asking', (tester) async {
      await consent.accept(key);
      final ctx = await mount(tester);
      final remote = FakeRemote();
      final done = await ensure(ctx, remote);
      await tester.pump();
      expect(find.text('Install', findRichText: true), findsNothing);
      expect(done.status, AgentStatus.installed);
      expect(remote.modes, ['fetch']);
    });

    testWidgets('an older agent is updated without asking, with a notice', (
      tester,
    ) async {
      final ctx = await mount(tester);
      final remote = FakeRemote(installed: '1.2.0');
      final done = await ensure(ctx, remote);
      await tester.pump();
      expect(find.text('Install', findRichText: true), findsNothing);
      expect(done.status, AgentStatus.installed);
      expect(done.updated, isTrue);
      expect(done.version, '1.2.3');
      expect(remote.modes, ['fetch']);
      expect(
        find.text('jeansh-agent updated to 1.2.3 on box', findRichText: true),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('a current or newer agent is left alone: nothing fetched', (
      tester,
    ) async {
      final ctx = await mount(tester);
      for (final v in ['1.2.3', '9.0.0']) {
        final remote = FakeRemote(installed: v);
        final done = await ensure(ctx, remote);
        expect(done.status, AgentStatus.installed);
        expect(done.version, v);
        expect(done.updated, isFalse);
        expect(remote.modes, isEmpty);
      }
      expect(fetched, isEmpty);
    });

    testWidgets('an unsupported host fails plainly and asks nothing', (
      tester,
    ) async {
      final ctx = await mount(tester);
      final remote = FakeRemote(uname: 'SunOS sun4v');
      final done = await ensure(ctx, remote);
      await tester.pump();
      expect(done.status, AgentStatus.failed);
      expect(done.message, 'jeansh-agent is not supported on SunOS sun4v.');
      expect(find.text('Install', findRichText: true), findsNothing);
      expect(remote.modes, isEmpty);
      expect(fetched, isEmpty);
    });

    testWidgets('a host that installs but will not run it is a failure', (
      tester,
    ) async {
      await consent.accept(key);
      final ctx = await mount(tester);
      final remote = FakeRemote()..afterInstall = 'garbage';
      final done = await ensure(ctx, remote);
      expect(done.status, AgentStatus.failed);
    });

    testWidgets(
      'a debug build with no release fails without touching the host',
      (tester) async {
        final ctx = await mount(tester);
        final done = await ensureAgent(session, ctx: ctx, consent: consent);
        expect(done.status, AgentStatus.failed);
        expect(done.message, contains('no release version'));
      },
    );

    testWidgets('a WSL distro is not installed into from here', (tester) async {
      final ctx = await mount(tester);
      final wsl = SessionManager().create(
        const HostProfile(id: 'wsl:Ubuntu', label: 'U', host: '', username: ''),
      );
      final done = await ensureAgent(
        wsl,
        ctx: ctx,
        release: release,
        consent: consent,
      );
      expect(done.status, AgentStatus.failed);
      expect(done.message, contains('WSL'));
    });

    testWidgets('this machine asks in its own words, keeps the yes under the '
        'login alone, and installs through the same steps', (tester) async {
      final ctx = await mount(tester);
      final local = SessionManager().create(
        localAgentHost().copyWith(username: 'me'),
      );
      final remote = FakeRemote();
      Future<AgentInstall> run() => ensureAgent(
        local,
        ctx: ctx,
        release: release,
        installer: AgentInstaller(
          remote: remote,
          release: release,
          fetch: fetch,
          size: (_) async => 3 * 1024 * 1024,
        ),
        consent: consent,
      );
      final result = run();
      await settle(tester);
      expect(
        find.textContaining(
          'Install jeansh-agent on this machine',
          findRichText: true,
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('even when Wren is closed', findRichText: true),
        findsOneWidget,
      );
      // Both folders: the helper's, and its state/search/history indexes.
      expect(
        find.textContaining(
          'delete ~/.local/share/jeansh/ and ~/.local/state/jeansh/ '
          '(agents, search, index, pictures)',
          findRichText: true,
        ),
        findsOneWidget,
      );
      // No server wording, no host-settings remove.
      expect(
        find.textContaining("host's settings", findRichText: true),
        findsNothing,
      );
      expect(remote.modes, isEmpty);
      await tester.tap(find.text('Install', findRichText: true));
      await tester.pumpAndSettle();
      final done = await result;
      expect(done.status, AgentStatus.installed, reason: '${done.message}');
      expect(consent.accepted(localAgentTrustKey('me')), isTrue);
      // The yes is remembered: asked no more.
      final again = await run();
      expect(again.status, AgentStatus.installed);
      expect(find.text('Install', findRichText: true), findsNothing);
    });
  });

  group('ensureAgent on a card of the app', () {
    late AgentConsent consent;
    late LiveSession session;
    late AgentRelease release;
    const key = 'me@box.example:22|SHA256:one';
    const host = HostProfile(
      id: 'h1',
      label: 'box',
      host: 'box.example',
      username: 'me',
    );

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      consent = AgentConsent();
      await consent.load();
      release = AgentRelease(
        version: '1.2.3',
        baseUrl: 'http://127.0.0.1:1/v1.2.3/',
      );
      agentPinsFor = (host) async => [
        (
          host: host.host,
          port: host.port,
          keyType: 'ed25519',
          fingerprint: 'SHA256:one',
        ),
      ];
      session = SessionManager().create(host);
    });

    tearDown(() => agentPinsFor = null);

    Future<BuildContext> mount(WidgetTester tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              ctx = c;
              return const Scaffold(body: SizedBox());
            },
          ),
        ),
      );
      return ctx;
    }

    Future<AgentInstall> run(
      BuildContext ctx,
      FakeRemote remote,
      RecordingUi ui,
    ) => ensureAgent(
      session,
      ctx: ctx,
      release: release,
      installer: AgentInstaller(
        remote: remote,
        release: release,
        fetch: (uri, {required maxBytes}) async => Uint8List.fromList(
          utf8.encode('${'a' * 64}  ${AgentTarget.linuxAmd64.asset}\n'),
        ),
        size: (_) async => 3 * 1024 * 1024,
      ),
      consent: consent,
      ui: ui,
    );

    testWidgets('the card is asked, not a dialog, and told each step', (
      tester,
    ) async {
      final ctx = await mount(tester);
      final remote = FakeRemote();
      final ui = RecordingUi();
      final done = await run(ctx, remote, ui);
      expect(done.status, AgentStatus.installed, reason: '${done.message}');
      expect(ui.asked, ['box']);
      expect(find.byType(Dialog), findsNothing);
      expect(ui.steps.first, AgentStep.download);
      expect(ui.steps.last, AgentStep.start);
      expect(consent.accepted(key), isTrue);
    });

    testWidgets('a no on the card installs nothing and is asked again next '
        'time', (tester) async {
      final ctx = await mount(tester);
      final remote = FakeRemote();
      final no = RecordingUi(yes: false);
      expect((await run(ctx, remote, no)).status, AgentStatus.declined);
      expect(remote.modes, isEmpty);
      expect(consent.accepted(key), isFalse);
      expect(consent.declinedThisRun(key), isFalse);
      final again = RecordingUi();
      expect((await run(ctx, remote, again)).status, AgentStatus.installed);
      expect(again.asked, ['box'], reason: 'asked again, not turned away');
    });

    testWidgets('stopped while it downloads: the temp files are cleaned off '
        'and the yes is taken back', (tester) async {
      final ctx = await mount(tester);
      final remote = FakeRemote()
        ..hold = Completer<void>()
        ..started = Completer<void>();
      final ui = RecordingUi();
      final result = run(ctx, remote, ui);
      await remote.started!.future;
      expect(consent.accepted(key), isTrue);
      ui.cancel.cancel();
      expect((await result).status, AgentStatus.declined);
      expect(remote.modes, ['fetch', 'clean']);
      expect(consent.accepted(key), isFalse);
      expect(consent.installedVersion('h1'), isNull);
    });
  });

  group('host settings row', () {
    testWidgets('shows only once installed, and Remove asks to connect first', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final consent = AgentConsent();
      await consent.load();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AgentHostRow(hostId: 'h1', session: null, consent: consent),
          ),
        ),
      );
      expect(
        find.textContaining('jeansh-agent', findRichText: true),
        findsNothing,
      );
      await consent.record('h1', '1.2.3');
      await tester.pump();
      expect(
        find.text('jeansh-agent: installed, version 1.2.3', findRichText: true),
        findsOneWidget,
      );
      await tester.tap(find.text('Remove from server', findRichText: true));
      await tester.pump();
      expect(
        find.textContaining('Connect to the host first', findRichText: true),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('Remove dialog names index and every removed/kept location', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final consent = AgentConsent();
      await consent.load();
      final session = SessionManager().create(
        const HostProfile(
          id: 'h1',
          label: 'box',
          host: 'box.example',
          username: 'me',
        ),
      );
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              ctx = c;
              return const Scaffold(body: SizedBox());
            },
          ),
        ),
      );
      final done = removeAgentFromServer(ctx, session, consent: consent);
      await tester.pumpAndSettle();

      expect(
        find.textContaining('~/.local/state/jeansh/', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('index', findRichText: true),
        findsAtLeastNWidgets(1),
      );
      expect(
        find.textContaining('~/.config/jeansh/', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('~/.claude/', findRichText: true),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel', findRichText: true));
      await tester.pumpAndSettle();
      expect(await done, isFalse);
    });
  });
}
