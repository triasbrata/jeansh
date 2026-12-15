import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../telemetry/app_log.dart';
import 'agent_install.dart';
import 'agent_program.dart' show windowsSshAgentCommand;

/// jeansh-agent on this Windows machine (issue #516): the same release
/// binary as a server's, `jeansh-agent-windows-<arch>.exe`, checked against
/// the release's SHA-256 by the app and placed in `%LOCALAPPDATA%\jeansh`,
/// where its workspaces and state live too. Nothing here needs a shell: the
/// download, the check and the file moves are the app's own.
class WindowsAgentPlace {
  WindowsAgentPlace({String? localAppData, String? arch, this.sep = r'\'})
    : localAppData =
          localAppData ??
          Platform.environment['LOCALAPPDATA'] ??
          '${Platform.environment['USERPROFILE'] ?? ''}\\AppData\\Local',
      arch = arch ?? windowsArch(Platform.environment);

  final String localAppData;
  final String arch;

  /// The folder separator: a backslash, but for a test on another system.
  final String sep;

  String get dir => '$localAppData${sep}jeansh';
  String get exe => '$dir${sep}jeansh-agent.exe';

  AgentTarget? get target => switch (arch) {
    'amd64' => AgentTarget.windowsAmd64,
    'arm64' => AgentTarget.windowsArm64,
    _ => null,
  };
}

/// `amd64` or `arm64` from the processor variables Windows sets; anything
/// else (32-bit, an unknown answer) is not one the agent is built for.
String windowsArch(Map<String, String> env) {
  final a =
      (env['PROCESSOR_ARCHITEW6432'] ?? env['PROCESSOR_ARCHITECTURE'] ?? '')
          .toUpperCase();
  return switch (a) {
    'AMD64' || 'X64' => 'amd64',
    'ARM64' => 'arm64',
    _ => '',
  };
}

typedef RunExe = Future<String> Function(String exe, List<String> args);

Future<String> _runExe(String exe, List<String> args) async {
  final r = await Process.run(exe, args);
  return '${r.stdout}';
}

/// Installs and asks the agent on this machine.
class WindowsAgentInstaller {
  WindowsAgentInstaller({
    required this.place,
    required this.release,
    AgentFetch? fetch,
    AgentSize? size,
    RunExe? run,
  }) : _fetch = fetch ?? defaultAgentFetch,
       _size = size ?? defaultAgentSize,
       _run = run ?? _runExe;

  final WindowsAgentPlace place;
  final AgentRelease release;
  final AgentFetch _fetch;
  final AgentSize _size;
  final RunExe _run;

  /// The version `jeansh-agent.exe version` reports, or null when there is
  /// none there or it will not run.
  Future<String?> installedVersion() async {
    if (!File(place.exe).existsSync()) return null;
    try {
      return parseAgentVersion(await _run(place.exe, const ['version']));
    } catch (_) {
      return null;
    }
  }

  Future<int?> sizeOf(AgentTarget target) => _size(release.asset(target.asset));

  /// Downloads [target]'s binary, checks it against the release's sums and
  /// puts it in place. A running agent holds its file, which Windows lets be
  /// renamed but not overwritten, so the old one is moved aside first.
  Future<void> install(AgentTarget target) async {
    final bytes = await fetchVerifiedAgent(release, target, _fetch);
    try {
      Directory(place.dir).createSync(recursive: true);
      final fresh = File('${place.exe}.new');
      await fresh.writeAsBytes(bytes, flush: true);
      final old = File(place.exe);
      if (old.existsSync()) {
        final aside = File('${place.exe}.old');
        if (aside.existsSync()) {
          try {
            aside.deleteSync();
          } on FileSystemException {
            // Still running from an earlier update: a new name instead.
          }
        }
        old.renameSync(
          aside.existsSync()
              ? '${place.exe}.old-${DateTime.now().microsecondsSinceEpoch}'
              : aside.path,
        );
      }
      fresh.renameSync(place.exe);
    } on FileSystemException catch (e) {
      throw AgentInstallException(
        'Could not write ${place.exe}: ${e.osError?.message ?? e.message}.',
      );
    }
    appLog.add('agent install: windows download said installed');
  }
}

/// [target]'s binary from the release, checked against the release's sums:
/// nothing is returned, or sent anywhere, that does not match.
Future<Uint8List> fetchVerifiedAgent(
  AgentRelease release,
  AgentTarget target,
  AgentFetch fetch,
) async {
  final sums = parseSha256Sums(
    utf8.decode(
      await fetch(release.asset(AgentRelease.sumsName), maxBytes: maxAgentSums),
      allowMalformed: true,
    ),
  );
  final hash = sums[target.asset];
  if (hash == null) {
    throw AgentInstallException(
      'The release lists no checksum for ${target.asset}.',
    );
  }
  final bytes = await fetch(
    release.asset(target.asset),
    maxBytes: maxAgentBinary,
  );
  if (sha256.convert(bytes).toString() != hash) {
    appLog.add('agent install: windows download said checksum mismatch');
    throw const AgentInstallException(
      'The downloaded file did not match its checksum, so it was not installed.',
    );
  }
  return bytes;
}

/// Whether an SFTP home folder is a Windows OpenSSH one: `/C:/Users/me`.
bool isWindowsSftpHome(String home) => RegExp(r'^/[A-Za-z]:/').hasMatch(home);

/// What the installer does to a host's files without a shell.
abstract class RemoteFiles {
  Future<bool> exists(String path);
  Future<void> mkdir(String path);
  Future<void> remove(String path);
  Future<void> rename(String from, String to);
}

/// jeansh-agent on a Windows machine reached over SSH (issue #516, step 3).
/// No shell is assumed: Windows OpenSSH starts cmd, or PowerShell where the
/// user changed it, so nothing here is `sh`. The program is run by a
/// relative path from the profile folder where the login starts (the same
/// spelling in both) with its arguments on stdin (`-argv-stdin`); the binary
/// goes over SFTP after the app has checked it and is moved into place by SFTP
/// too.
class WindowsSshAgentInstaller {
  WindowsSshAgentInstaller({
    required this.remote,
    required this.files,
    required this.release,
    required this.arch,
    this.archSaid = '',
    AgentFetch? fetch,
    AgentSize? size,
  }) : _fetch = fetch ?? defaultAgentFetch,
       _size = size ?? defaultAgentSize;

  /// What the host answered when asked its processor, for a refusal to quote.
  final String archSaid;

  final AgentRemote remote;

  /// The same host's files, over SFTP.
  final RemoteFiles files;
  final AgentRelease release;

  /// `amd64` or `arm64`.
  final String arch;
  final AgentFetch _fetch;
  final AgentSize _size;

  static const dir = r'AppData\Local\jeansh';
  static const exe = r'AppData\Local\jeansh\jeansh-agent.exe';

  AgentTarget? get target => switch (arch) {
    'amd64' => AgentTarget.windowsAmd64,
    'arm64' => AgentTarget.windowsArm64,
    _ => null,
  };

  Future<int?> sizeOf(AgentTarget t) => _size(release.asset(t.asset));

  Future<String> _agent(List<String> args) => remote.exec(
    windowsSshAgentCommand,
    stdin: '${jsonEncode(args)}\n',
    timeout: const Duration(seconds: 30),
  );

  Future<String?> installedVersion() async =>
      parseAgentVersion(await _agent(const ['version']));

  /// The machine's processor, as Windows says it. The login's shell is not
  /// known, so both of its spellings are tried: cmd's `%VAR%`, which
  /// PowerShell prints as it is, and PowerShell's `$env:VAR`. (Nothing
  /// nested, `cmd /c` inside the `cmd /c` sshd already wraps a command in
  /// loses a quote.)
  static Future<({String arch, String said})> archOf(AgentRemote remote) async {
    var said = '';
    for (final c in const [
      'echo %PROCESSOR_ARCHITECTURE%',
      r'echo $env:PROCESSOR_ARCHITECTURE',
    ]) {
      final out = await remote.exec(c, timeout: const Duration(seconds: 30));
      said = out.trim().replaceAll(RegExp(r'\s+'), ' ');
      final arch = windowsArch({'PROCESSOR_ARCHITECTURE': lastWord(out)});
      if (arch.isNotEmpty) return (arch: arch, said: said);
    }
    return (arch: '', said: said);
  }

  /// Sends the checked binary as `.new` over SFTP and moves it into place by
  /// SFTP too, the old one aside: no shell word is run at all.
  Future<void> install(AgentTarget t) async {
    final bytes = await fetchVerifiedAgent(release, t, _fetch);
    final base = '${await remote.home()}/AppData/Local/jeansh';
    if (!await files.exists(base)) await files.mkdir(base);
    final fresh = '$base/jeansh-agent.exe.new';
    final live = '$base/jeansh-agent.exe';
    final aside = '$base/jeansh-agent.exe.old';
    if (await files.exists(fresh)) await files.remove(fresh);
    final tmp = await Directory.systemTemp.createTemp('jeansh-agent');
    try {
      final file = File('${tmp.path}/jeansh-agent.exe');
      await file.writeAsBytes(bytes, flush: true);
      await remote.upload(file.path, fresh);
    } finally {
      await tmp.delete(recursive: true);
    }
    // A running agent's file may be renamed, not overwritten.
    if (await files.exists(aside)) await files.remove(aside);
    if (await files.exists(live)) await files.rename(live, aside);
    await files.rename(fresh, live);
    appLog.add('agent install: windows ssh said installed');
  }
}
