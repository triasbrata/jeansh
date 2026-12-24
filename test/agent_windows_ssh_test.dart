import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_ensure.dart';
import 'package:sshbox/src/agent/agent_install.dart';
import 'package:sshbox/src/agent/agent_program.dart';
import 'package:sshbox/src/agent/agent_windows.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/update/release_keys.dart';

import 'support/feed_signing.dart';

/// Every command the app builds for the agent, as a Windows OpenSSH login
/// would be told it: arguments as a JSON line, the body inside it.
void main() {
  setUp(() => debugReleaseKeys = [testReleaseKey]);
  tearDown(() => debugReleaseKeys = null);
  group('the commands, as arguments', () {
    List<String>? args(String c) => windowsAgentCall(c)?.args;

    test('each builder gives its own arguments back, quotes and all', () {
      expect(args(AgentCommands.wsList()), ['ws', 'list']);
      expect(args(AgentCommands.list()), ['list']);
      expect(args(AgentCommands.list('a-b')), ['list', '--ws', 'a-b']);
      expect(args(AgentCommands.wsDelete('w1')), ['ws', 'delete', 'w1']);
      expect(args(AgentCommands.stop('w', 't')), [
        'stop', '--ws', 'w', '--tab', 't', //
      ]);
      expect(
        args(
          AgentCommands.start(
            ws: 'w',
            tab: 't',
            cwd: r"C:\Users\O'Neil\my proj",
            name: r'a "b" $c',
            model: 'opus',
            permissionMode: 'plan',
            resume: 'abc',
          ),
        ),
        [
          'start',
          '--ws',
          'w',
          '--tab',
          't',
          '--cwd',
          r"C:\Users\O'Neil\my proj",
          '--name',
          r'a "b" $c',
          '--model',
          'opus',
          '--permission-mode',
          'plan',
          '--resume',
          'abc',
        ],
      );
      expect(args(AgentCommands.search("it's -x", limit: 7)), [
        'search', '--limit', '7', '--', "it's -x", //
      ]);
      expect(args(AgentCommands.attach('w', 't', from: 5, label: "Pad's")), [
        'attach',
        '--ws',
        'w',
        '--tab',
        't',
        '--from',
        '5',
        '--label',
        "Pad's",
      ]);
    });

    test('ws put carries its body, with every character a shell would eat', () {
      const body = '{"a":"it\'s | & ; \$x `y` \\\\ \\"q\\"","b":"\\u00e9"}';
      final call = windowsAgentCall(
        AgentCommands.wsPut('ws-1', body, ifUpdated: 'new'),
      )!;
      expect(call.args, ['ws', 'put', 'ws-1', '--if-updated', 'new']);
      expect(call.stdin, body);
      final line = jsonDecode(call.firstLine.trim()) as Map;
      expect(line['argv'], call.args);
      expect(line['stdin'], body);
      expect(call.firstLine.endsWith('\n'), isTrue);
      expect(call.firstLine.indexOf('\n'), call.firstLine.length - 1);
      // Without a body the line is the plain array, so attach stays live.
      expect(
        windowsAgentCall(AgentCommands.wsList())!.firstLine,
        '["ws","list"]\n',
      );
    });

    test('the panel\'s git questions are the agent\'s own commands', () {
      expect(args(AgentCommands.gitProbe(r'C:\My Proj')), [
        'gitprobe', '--cwd', r'C:\My Proj', //
      ]);
      expect(args(AgentCommands.gitDiff(r"C:\it's", 'a b.txt')), [
        'gitdiff', '--cwd', r"C:\it's", '--file', 'a b.txt', //
      ]);
    });

    test('anything else is left alone', () {
      expect(windowsAgentCall('git status'), isNull);
      expect(windowsAgentCall('$agentProgramToken ws list; rm -rf x'), isNull);
      expect(windowsAgentCall("$agentProgramToken ws 'unclosed"), isNull);
      expect(windowsAgentCall(r'sh -c "$HOME/x"'), isNull);
    });

    test('a Windows SFTP home is told by its drive', () {
      expect(isWindowsSftpHome('/C:/Users/me'), isTrue);
      expect(isWindowsSftpHome('/d:/x'), isTrue);
      expect(isWindowsSftpHome('/home/me'), isFalse);
      expect(isWindowsSftpHome('/'), isFalse);
    });
  });

  group('the channel', () {
    test('an agent command is opened by the relative exe with its arguments '
        'written first, other commands untouched', () async {
      final host = _Win();
      final session = SessionManager().create(_box, transport: (_, _) => host);
      await session.connect(secrets: InMemorySecretStore());
      (await session.openChannel('$agentProgramToken ws list')).close();
      expect(host.opened.last, '$agentProgramToken ws list');
      session.agentWindowsSsh = true;
      expect(session.agentOnWindows, isTrue);
      (await session.openChannel('$agentProgramToken ws list')).close();
      expect(host.opened.last, windowsSshAgentCommand);
      expect(host.written.last, '["ws","list"]\n');
      (await session.openChannel('cmd /c echo hi')).close();
      expect(host.opened.last, 'cmd /c echo hi');
      session.agentWindowsSsh = false;
      expect(session.agentOnWindows, isFalse);
    });
  });

  group('the install, through a stand-in host', () {
    final body = Uint8List.fromList(List.generate(48, (i) => i + 1));
    final release = AgentRelease(version: '1.2.3', baseUrl: 'http://x/v/');
    var tampered = false;
    late _Remote remote;

    Future<Uint8List> fetch(Uri uri, {required int maxBytes}) async =>
        signedSums(
          '1.2.3',
          '${sha256.convert(body)}  jeansh-agent-windows-arm64.exe\n',
        )[uri.pathSegments.last] ??
        (tampered ? Uint8List.fromList([...body]..[0] ^= 1) : body);

    WindowsSshAgentInstaller installer([String arch = 'arm64']) =>
        WindowsSshAgentInstaller(
          remote: remote,
          files: remote,
          release: release,
          arch: arch,
          fetch: fetch,
          size: (_) async => 99,
        );

    setUp(() {
      remote = _Remote();
      tampered = false;
    });

    test('the arch is asked of cmd and read as Windows says it', () async {
      remote.arch = 'ARM64';
      expect((await WindowsSshAgentInstaller.archOf(remote)).arch, 'arm64');
      remote.arch = 'AMD64';
      expect((await WindowsSshAgentInstaller.archOf(remote)).arch, 'amd64');
      // A PowerShell login prints the %VAR% as it is: its own spelling asked.
      remote.powershell = true;
      remote.arch = 'ARM64';
      expect((await WindowsSshAgentInstaller.archOf(remote)).arch, 'arm64');
      remote.powershell = false;
      remote.arch = 'x86';
      expect((await WindowsSshAgentInstaller.archOf(remote)).arch, '');
      remote.arch = '';
      expect((await WindowsSshAgentInstaller.archOf(remote)).said, '');
      expect((await WindowsSshAgentInstaller.archOf(remote)).arch, '');
      expect(installer('').target, isNull);
      expect(installer('amd64').target, AgentTarget.windowsAmd64);
      expect(await installer().sizeOf(AgentTarget.windowsArm64), 99);
    });

    test('the version is asked with its arguments on stdin', () async {
      remote.version = '1.2.3';
      expect(await installer().installedVersion(), '1.2.3');
      expect(remote.calls.single.$1, windowsSshAgentCommand);
      expect(remote.calls.single.$2, '["version"]\n');
      remote.version = null;
      expect(await installer().installedVersion(), isNull);
    });

    test('a checked binary is sent as .new and moved into place by SFTP, '
        'the old one aside, with no shell word run', () async {
      const base = '/C:/Users/me/AppData/Local/jeansh';
      remote.present.addAll([
        '$base/jeansh-agent.exe',
        '$base/jeansh-agent.exe.old',
        '$base/jeansh-agent.exe.new',
        base,
      ]);
      await installer().install(AgentTarget.windowsArm64);
      expect(remote.uploads.single.$2, '$base/jeansh-agent.exe.new');
      expect(remote.uploaded, body);
      expect(remote.ops, [
        'remove $base/jeansh-agent.exe.new',
        'remove $base/jeansh-agent.exe.old',
        'rename $base/jeansh-agent.exe $base/jeansh-agent.exe.old',
        'rename $base/jeansh-agent.exe.new $base/jeansh-agent.exe',
      ]);
      expect(remote.calls, isEmpty);
    });

    test('a first install makes the folder', () async {
      await installer().install(AgentTarget.windowsArm64);
      expect(remote.ops.first, 'mkdir /C:/Users/me/AppData/Local/jeansh');
      expect(remote.ops.last, startsWith('rename '));
    });

    test('a download that does not match is never sent', () async {
      tampered = true;
      await expectLater(
        installer().install(AgentTarget.windowsArm64),
        throwsA(isA<AgentInstallException>()),
      );
      expect(remote.uploads, isEmpty);
      expect(remote.calls, isEmpty);
    });
  });

  group('ensureAgent on a Windows host over SSH', () {
    late AgentConsent consent;
    late LiveSession session;
    late _Remote remote;
    final body = Uint8List.fromList(List.generate(32, (i) => i * 5));
    final release = AgentRelease(version: '1.2.3', baseUrl: 'http://x/v/');

    WindowsSshAgentInstaller inst({String arch = 'amd64'}) =>
        WindowsSshAgentInstaller(
          remote: remote,
          files: remote,
          release: release,
          arch: arch,
          fetch: (uri, {required maxBytes}) async =>
              signedSums(
                '1.2.3',
                '${sha256.convert(body)}  jeansh-agent-windows-amd64.exe\n',
              )[uri.pathSegments.last] ??
              body,
          size: (_) async => 5 * 1024 * 1024,
        );

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      consent = AgentConsent();
      await consent.load();
      agentPinsFor = (host) async => [
        (
          host: host.host,
          port: host.port,
          keyType: 'ed25519',
          fingerprint: 'SHA256:win',
        ),
      ];
      session = SessionManager().create(_box);
      remote = _Remote();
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

    testWidgets('asks naming the profile folder, installs, and the session '
        'then runs the agent by its relative path', (tester) async {
      final ctx = await mount(tester);
      late Future<AgentInstall> result;
      await tester.runAsync(() async {
        result = ensureAgent(
          session,
          ctx: ctx,
          release: release,
          winSshInstaller: inst(),
          consent: consent,
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
      expect(
        find.textContaining('INSTALL JEANSH-AGENT ON BOX', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          r'AppData\Local\jeansh in your profile folder',
          findRichText: true,
        ),
        findsOneWidget,
      );
      expect(remote.uploads, isEmpty, reason: 'nothing before the answer');
      remote.version = '1.2.3';
      await tester.tap(find.text('INSTALL', findRichText: true));
      final done = await tester.runAsync(() => result);
      expect(done!.status, AgentStatus.installed, reason: '${done.message}');
      expect(session.agentWindowsSsh, isTrue);
      expect(remote.uploads, hasLength(1));
    });

    testWidgets('Not now installs nothing and leaves the session as it was', (
      tester,
    ) async {
      final ctx = await mount(tester);
      late Future<AgentInstall> result;
      await tester.runAsync(() async {
        result = ensureAgent(
          session,
          ctx: ctx,
          release: release,
          winSshInstaller: inst(),
          consent: consent,
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('NOT NOW', findRichText: true));
      final done = await tester.runAsync(() => result);
      expect(done!.status, AgentStatus.declined);
      await tester.pumpAndSettle();
      expect(session.agentWindowsSsh, isFalse);
      expect(remote.uploads, isEmpty);
      // And not asked again this run.
      final again = await tester.runAsync(
        () => ensureAgent(
          session,
          ctx: ctx,
          release: release,
          winSshInstaller: inst(),
          consent: consent,
        ),
      );
      expect(again!.status, AgentStatus.declined);
      expect(find.text('INSTALL', findRichText: true), findsNothing);
    });

    testWidgets('an older agent is updated with no question, a current one '
        'left alone, one that will not run is a failure', (tester) async {
      final ctx = await mount(tester);
      final key = agentTrustKey(
        username: 'me',
        address: 'box.example',
        port: 22,
        fingerprints: ['SHA256:win'],
      )!;
      await consent.accept(key);
      remote.version = '1.0.0';
      remote.afterInstall = '1.2.3';
      final up = await tester.runAsync(
        () => ensureAgent(
          session,
          ctx: ctx,
          release: release,
          winSshInstaller: inst(),
          consent: consent,
        ),
      );
      expect(up!.updated, isTrue);
      expect(up.version, '1.2.3');
      remote.uploads.clear();
      final same = await tester.runAsync(
        () => ensureAgent(
          session,
          ctx: ctx,
          release: release,
          winSshInstaller: inst(),
          consent: consent,
        ),
      );
      expect(same!.updated, isFalse);
      expect(remote.uploads, isEmpty);
      remote.version = null;
      remote.afterInstall = null;
      final bad = await tester.runAsync(
        () => ensureAgent(
          session,
          ctx: ctx,
          release: release,
          winSshInstaller: inst(),
          consent: consent,
        ),
      );
      expect(bad!.status, AgentStatus.failed);
      expect(session.agentWindowsSsh, isFalse);
      await tester.pumpAndSettle();
    });

    testWidgets('a processor the agent is not built for, and a host that '
        'will not answer, say so', (tester) async {
      final ctx = await mount(tester);
      final arch = await tester.runAsync(
        () => ensureAgent(
          session,
          ctx: ctx,
          release: release,
          winSshInstaller: inst(arch: ''),
          consent: consent,
        ),
      );
      expect(arch!.message, contains('64-bit Windows'));
      expect(
        (await tester.runAsync(
          () => ensureAgent(
            session,
            ctx: ctx,
            release: release,
            winSshInstaller: WindowsSshAgentInstaller(
              remote: remote,
              files: remote,
              release: release,
              arch: '',
              archSaid: "'cmd' <not> found",
            ),
            consent: consent,
          ),
        ))!.message,
        contains('(the host said "?cmd? ?not? found")'),
      );
      remote.fail = true;
      final down = await tester.runAsync(
        () => ensureAgent(
          session,
          ctx: ctx,
          release: release,
          winSshInstaller: inst(),
          consent: consent,
        ),
      );
      expect(down!.status, AgentStatus.failed);
      expect(session.agentWindowsSsh, isFalse);
    });
  });
}

const _box = HostProfile(
  id: 'winbox',
  label: 'box',
  host: 'box.example',
  username: 'me',
);

/// What a Windows OpenSSH login looks like to the app: an exec channel that
/// records what it was opened on and what was written to it.
class _Remote implements AgentRemote, RemoteFiles {
  String? version;
  String? afterInstall;
  String arch = 'AMD64';
  bool fail = false;
  bool powershell = false;
  final ops = <String>[];
  final present = <String>{};
  final calls = <(String, String)>[];
  final uploads = <(String, String)>[];
  Uint8List? uploaded;

  @override
  Future<String> exec(
    String command, {
    String stdin = '',
    Duration timeout = const Duration(seconds: 150),
  }) async {
    if (fail) throw const AgentInstallException('down');
    calls.add((command, stdin));
    if (command == windowsSshAgentCommand) {
      return version == null
          ? "'x' is not recognized\n"
          : '{"version":"$version","protocol":1}\n';
    }
    // cmd prints the value; PowerShell prints cmd's %VAR% as it is.
    if (command == 'echo %PROCESSOR_ARCHITECTURE%') {
      return powershell ? '%PROCESSOR_ARCHITECTURE%\n' : '$arch\n';
    }
    if (command == r'echo $env:PROCESSOR_ARCHITECTURE') return '$arch\n';
    return '';
  }

  @override
  Future<String> home() async => '/C:/Users/me';

  @override
  Future<bool> exists(String path) async => present.contains(path);

  @override
  Future<void> mkdir(String path) async {
    ops.add('mkdir $path');
    present.add(path);
  }

  @override
  Future<void> remove(String path) async {
    ops.add('remove $path');
    present.remove(path);
  }

  @override
  Future<void> rename(String from, String to) async {
    ops.add('rename $from $to');
    present.remove(from);
    present.add(to);
    if (to.endsWith('jeansh-agent.exe') && afterInstall != null) {
      version = afterInstall;
    }
  }

  @override
  Future<void> upload(String localPath, String remotePath) async {
    uploads.add((localPath, remotePath));
    present.add(remotePath);
    uploaded = await File(localPath).readAsBytes();
  }
}

class _Win implements SessionTransport, TerminalSession, ChannelCapable {
  final opened = <String>[];
  final written = <String>[];

  @override
  Future<CommandChannel> open(String command) async {
    opened.add(command);
    final out = StreamController<Uint8List>();
    return (
      output: out.stream,
      write: (data) => written.add(utf8.decode(data)),
      close: () {},
    );
  }

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async => this;

  @override
  final status = ValueNotifier(SessionStatus.connected);

  @override
  Stream<String> get output => const Stream.empty();

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
