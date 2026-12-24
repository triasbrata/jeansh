import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_ensure.dart';
import 'package:sshbox/src/agent/agent_install.dart';
import 'package:sshbox/src/agent/agent_program.dart';
import 'package:sshbox/src/agent/agent_windows.dart';
import 'package:sshbox/src/session/local_transport.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/update/release_keys.dart';

import 'support/feed_signing.dart';

void main() {
  setUp(() => debugReleaseKeys = [testReleaseKey]);
  tearDown(() => debugReleaseKeys = null);
  group('where and what', () {
    test('the arch comes from the processor variables, 64-bit only', () {
      expect(windowsArch({'PROCESSOR_ARCHITECTURE': 'AMD64'}), 'amd64');
      expect(windowsArch({'PROCESSOR_ARCHITECTURE': 'ARM64'}), 'arm64');
      // A 32-bit app on a 64-bit system says so in the other variable.
      expect(
        windowsArch({
          'PROCESSOR_ARCHITECTURE': 'x86',
          'PROCESSOR_ARCHITEW6432': 'AMD64',
        }),
        'amd64',
      );
      expect(windowsArch({'PROCESSOR_ARCHITECTURE': 'x86'}), '');
      expect(windowsArch({}), '');
    });

    test(
      'the place is %LOCALAPPDATA%\\jeansh, the target follows the arch',
      () {
        final p = WindowsAgentPlace(localAppData: r'C:\L', arch: 'arm64');
        expect(p.dir, r'C:\L\jeansh');
        expect(p.exe, r'C:\L\jeansh\jeansh-agent.exe');
        expect(p.target, AgentTarget.windowsArm64);
        expect(p.target!.asset, 'jeansh-agent-windows-arm64.exe');
        expect(
          WindowsAgentPlace(localAppData: 'x', arch: 'amd64').target!.asset,
          'jeansh-agent-windows-amd64.exe',
        );
        expect(WindowsAgentPlace(localAppData: 'x', arch: '').target, isNull);
        // Unix targets keep their plain names.
        expect(AgentTarget.linuxAmd64.asset, 'jeansh-agent-linux-amd64');
      },
    );

    test('the agent program is swapped only when a path is given', () {
      const c = '$agentProgramToken ws list';
      expect(withAgentProgram(c, null), c);
      expect(
        withAgentProgram(
          c,
          r'C:\Users\a b\AppData\Local\jeansh\jeansh-agent.exe',
        ),
        '"C:/Users/a b/AppData/Local/jeansh/jeansh-agent.exe" ws list',
      );
      expect(withAgentProgram('git status', r'C:\x.exe'), 'git status');
    });

    test('Git bash is found by Claude Code\'s own variable first', () {
      final seen = <String>{
        r'D:\gb\bash.exe',
        r'C:\Program Files\Git\bin\bash.exe',
        r'C:\Program Files (x86)\Git\bin\bash.exe',
      };
      bool has(String p) => seen.contains(p);
      expect(
        windowsGitBash({
          'CLAUDE_CODE_GIT_BASH_PATH': r'D:\gb\bash.exe',
          'ProgramFiles': r'C:\Program Files',
        }, exists: has),
        r'D:\gb\bash.exe',
      );
      expect(
        windowsGitBash({'ProgramFiles': r'C:\Program Files'}, exists: has),
        r'C:\Program Files\Git\bin\bash.exe',
      );
      expect(
        windowsGitBash({
          'CLAUDE_CODE_GIT_BASH_PATH': r'Z:\gone.exe',
          'ProgramFiles(x86)': r'C:\Program Files (x86)',
        }, exists: has),
        r'C:\Program Files (x86)\Git\bin\bash.exe',
      );
      expect(windowsGitBash({}, exists: has), isNull);
    });
  });

  group('the installer', () {
    late Directory tmp;
    late WindowsAgentPlace place;
    late List<Uri> fetched;
    var tampered = false;
    final body = Uint8List.fromList(List.generate(64, (i) => i));
    final sum = sha256.convert(body).toString();
    final release = AgentRelease(version: '1.2.3', baseUrl: 'http://x/v/');

    Future<Uint8List> fetch(Uri uri, {required int maxBytes}) async {
      fetched.add(uri);
      final sums = signedSums(
        '1.2.3',
        '$sum  jeansh-agent-windows-amd64.exe\n',
      )[uri.pathSegments.last];
      if (sums != null) return sums;
      return tampered ? Uint8List.fromList([...body]..[3] ^= 0xff) : body;
    }

    WindowsAgentInstaller installer({String? version}) => WindowsAgentInstaller(
      place: place,
      release: release,
      fetch: fetch,
      size: (_) async => 1234,
      run: (exe, args) async =>
          version == null ? '' : '{"version":"$version","protocol":1}',
    );

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('winagent');
      place = WindowsAgentPlace(
        localAppData: tmp.path,
        arch: 'amd64',
        sep: '/',
      );
      fetched = [];
      tampered = false;
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test(
      'a checked download is put in place, an older one moved aside',
      () async {
        final i = installer();
        expect(await i.installedVersion(), isNull, reason: 'nothing there yet');
        await i.install(AgentTarget.windowsAmd64);
        expect(File(place.exe).readAsBytesSync(), body);
        expect(File('${place.exe}.new').existsSync(), isFalse);
        expect(await installer(version: '1.2.3').installedVersion(), '1.2.3');
        // Updating: the running file is moved, not overwritten.
        await i.install(AgentTarget.windowsAmd64);
        expect(File('${place.exe}.old').existsSync(), isTrue);
        await i.install(AgentTarget.windowsAmd64);
        expect(File(place.exe).readAsBytesSync(), body);
        expect(await i.sizeOf(AgentTarget.windowsAmd64), 1234);
      },
    );

    test('a download that does not match is never written', () async {
      tampered = true;
      await expectLater(
        installer().install(AgentTarget.windowsAmd64),
        throwsA(
          isA<AgentInstallException>().having(
            (e) => e.message,
            'message',
            contains('did not match its checksum'),
          ),
        ),
      );
      expect(File(place.exe).existsSync(), isFalse);
      expect(Directory(place.dir).existsSync(), isFalse);
    });

    test('a release with no sum for the file installs nothing', () async {
      final i = WindowsAgentInstaller(
        place: place,
        release: release,
        fetch: (uri, {required maxBytes}) async =>
            Uint8List.fromList(utf8.encode('')),
      );
      await expectLater(
        i.install(AgentTarget.windowsAmd64),
        throwsA(isA<AgentInstallException>()),
      );
    });

    test('a folder that cannot be made says so', () async {
      File('${tmp.path}/jeansh').writeAsStringSync('a file, not a folder');
      await expectLater(
        installer().install(AgentTarget.windowsAmd64),
        throwsA(
          isA<AgentInstallException>().having(
            (e) => e.message,
            'message',
            contains('Could not write'),
          ),
        ),
      );
    });

    test('an agent that will not run reads as none', () async {
      Directory(place.dir).createSync();
      File(place.exe).writeAsBytesSync(body);
      final i = WindowsAgentInstaller(
        place: place,
        release: release,
        run: (_, _) async => throw const ProcessException('x', []),
      );
      expect(await i.installedVersion(), isNull);
    });
  });

  group('ensureAgent on this Windows machine', () {
    late Directory tmp;
    late WindowsAgentPlace place;
    late AgentConsent consent;
    late LiveSession session;
    final body = Uint8List.fromList(List.generate(32, (i) => i * 3));
    final release = AgentRelease(version: '1.2.3', baseUrl: 'http://x/v/');
    var version = '';

    WindowsAgentInstaller inst({String arch = 'amd64'}) {
      place = WindowsAgentPlace(localAppData: tmp.path, arch: arch, sep: '/');
      return WindowsAgentInstaller(
        place: place,
        release: release,
        fetch: (uri, {required maxBytes}) async =>
            signedSums(
              '1.2.3',
              '${sha256.convert(body)}  jeansh-agent-windows-amd64.exe\n',
            )[uri.pathSegments.last] ??
            body,
        size: (_) async => 2 * 1024 * 1024,
        run: (exe, args) async {
          if (!File(exe).existsSync()) return '';
          return version.isEmpty ? '' : '{"version":"$version","protocol":1}';
        },
      );
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      consent = AgentConsent();
      await consent.load();
      tmp = Directory.systemTemp.createTempSync('winensure');
      session = SessionManager().create(
        localAgentHost().copyWith(username: 'me'),
      );
      version = '';
    });
    tearDown(() => tmp.deleteSync(recursive: true));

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

    testWidgets('asks with the Windows folder, installs, and the session '
        'then names the exe', (tester) async {
      final ctx = await mount(tester);
      final i = inst();
      late Future<AgentInstall> result;
      await tester.runAsync(() async {
        result = ensureAgent(
          session,
          ctx: ctx,
          release: release,
          windows: true,
          winInstaller: i,
          consent: consent,
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'INSTALL JEANSH-AGENT ON THIS MACHINE',
          findRichText: true,
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('${tmp.path}/jeansh', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('~/.local/share', findRichText: true),
        findsNothing,
      );
      expect(session.agentExe, isNull, reason: 'nothing before the answer');
      version = '1.2.3';
      await tester.tap(find.text('INSTALL', findRichText: true));
      await tester.runAsync(() async => await result);
      final done = await tester.runAsync(() => result);
      expect(done!.status, AgentStatus.installed, reason: '${done.message}');
      expect(done.path, place.exe);
      expect(session.agentExe, place.exe);
      expect(File(place.exe).existsSync(), isTrue);
    });

    testWidgets('Not now installs nothing', (tester) async {
      final ctx = await mount(tester);
      late Future<AgentInstall> result;
      await tester.runAsync(() async {
        result = ensureAgent(
          session,
          ctx: ctx,
          release: release,
          windows: true,
          winInstaller: inst(),
          consent: consent,
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('NOT NOW', findRichText: true));
      final done = await tester.runAsync(() => result);
      expect(done!.status, AgentStatus.declined);
      expect(File(place.exe).existsSync(), isFalse);
      expect(session.agentExe, isNull);
    });

    testWidgets('an older agent is updated with no question, a current one '
        'left alone', (tester) async {
      final ctx = await mount(tester);
      await consent.accept(localAgentTrustKey('me'));
      final i = inst();
      Directory(place.dir).createSync(recursive: true);
      File(place.exe).writeAsBytesSync([1, 2, 3]);
      version = '1.0.0';
      final up = await tester.runAsync(
        () => ensureAgent(
          session,
          ctx: ctx,
          release: release,
          windows: true,
          winInstaller: i,
          consent: consent,
        ),
      );
      // The fake run reports what is "installed" after the swap.
      expect(up!.status, AgentStatus.installed);
      expect(up.updated, isTrue);
      expect(File(place.exe).readAsBytesSync(), body);
      version = '1.2.3';
      final same = await tester.runAsync(
        () => ensureAgent(
          session,
          ctx: ctx,
          release: release,
          windows: true,
          winInstaller: i,
          consent: consent,
        ),
      );
      expect(same!.updated, isFalse);
      await tester.pumpAndSettle();
    });

    testWidgets('a processor the agent is not built for says so', (
      tester,
    ) async {
      final ctx = await mount(tester);
      final done = await tester.runAsync(
        () => ensureAgent(
          session,
          ctx: ctx,
          release: release,
          windows: true,
          winInstaller: inst(arch: ''),
          consent: consent,
        ),
      );
      expect(done!.status, AgentStatus.failed);
      expect(done.message, contains('64-bit Windows'));
    });

    testWidgets('an install that leaves nothing runnable fails', (
      tester,
    ) async {
      final ctx = await mount(tester);
      await consent.accept(localAgentTrustKey('me'));
      version = ''; // the agent will not report a version
      final done = await tester.runAsync(
        () => ensureAgent(
          session,
          ctx: ctx,
          release: release,
          windows: true,
          winInstaller: inst(),
          consent: consent,
        ),
      );
      expect(done!.status, AgentStatus.failed);
      expect(session.agentExe, isNull);
    });
  });
}
