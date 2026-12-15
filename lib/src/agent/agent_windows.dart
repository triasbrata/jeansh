import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../telemetry/app_log.dart';
import 'agent_install.dart';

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
    final sums = parseSha256Sums(
      utf8.decode(
        await _fetch(
          release.asset(AgentRelease.sumsName),
          maxBytes: maxAgentSums,
        ),
        allowMalformed: true,
      ),
    );
    final hash = sums[target.asset];
    if (hash == null) {
      throw AgentInstallException(
        'The release lists no checksum for ${target.asset}.',
      );
    }
    final Uint8List bytes = await _fetch(
      release.asset(target.asset),
      maxBytes: maxAgentBinary,
    );
    if (sha256.convert(bytes).toString() != hash) {
      appLog.add('agent install: windows download said checksum mismatch');
      throw const AgentInstallException(
        'The downloaded file did not match its checksum, so it was not installed.',
      );
    }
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
