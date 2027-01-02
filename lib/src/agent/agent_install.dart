import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../telemetry/app_log.dart';
import '../update/updater.dart' show buildVersion, isNewer;

/// Putting jeansh-agent (agent/) on a host and keeping it current: issue
/// #483. The binary comes from the app's own release on GitHub, pinned to
/// the app's version, checked against the release's `jeansh-agent.SHA256SUMS`
/// by the app (over HTTPS) and again by the host, and installed 0700 under
/// `~/.local/share/jeansh/`. Nothing here is called by a screen yet: Chat and
/// Agent mode will call `ensureAgent` (agent_ensure.dart).

/// A host `uname -sm` maps to one of these, the four builds a release holds.
enum AgentTarget {
  linuxAmd64('linux', 'amd64'),
  linuxArm64('linux', 'arm64'),
  darwinArm64('darwin', 'arm64'),
  darwinAmd64('darwin', 'amd64'),
  windowsAmd64('windows', 'amd64'),
  windowsArm64('windows', 'arm64');

  const AgentTarget(this.os, this.arch);
  final String os;
  final String arch;

  /// The file's name on the release.
  String get asset => 'jeansh-agent-$os-$arch${os == 'windows' ? '.exe' : ''}';

  /// "linux/amd64", as the dialog names it.
  String get label => '$os/$arch';
}

/// The target for `uname -sm`'s [output], or null for any host the agent is
/// not built for (Windows, BSD, 32-bit, an unknown answer).
AgentTarget? agentTargetFor(String output) {
  final line = output
      .split('\n')
      .map((l) => l.trim())
      .lastWhere((l) => l.isNotEmpty, orElse: () => '');
  final parts = line.split(RegExp(r'\s+'));
  if (parts.length != 2) return null;
  final os = switch (parts[0]) {
    'Linux' => 'linux',
    'Darwin' => 'darwin',
    _ => null,
  };
  final arch = switch (parts[1]) {
    'x86_64' || 'amd64' => 'amd64',
    'aarch64' || 'arm64' => 'arm64',
    _ => null,
  };
  if (os == null || arch == null) return null;
  return AgentTarget.values.where((t) => t.os == os && t.arch == arch).first;
}

/// Names to their SHA-256 (lowercase hex), from `sha256sum`'s output: one
/// `<hash>  <name>` or `<hash> *<name>` a line. A line that is not one is
/// skipped rather than trusted.
Map<String, String> parseSha256Sums(String text) {
  final out = <String, String>{};
  final line = RegExp(r'^([0-9a-fA-F]{64}) [ *]([^\s/\\]+)$');
  for (final raw in const LineSplitter().convert(text)) {
    final m = line.firstMatch(raw.trim());
    if (m != null) out[m.group(2)!] = m.group(1)!.toLowerCase();
  }
  return out;
}

/// What a release says, and where it is: the version the app pins the agent
/// to and the folder its files are downloaded from. Built from the app's own
/// version; only a test hands another [baseUrl].
class AgentRelease {
  const AgentRelease({required this.version, required this.baseUrl});

  /// `X.Y.Z` or `X.Y.Z-rc.N`, the app's own, which `jeansh-agent version` must
  /// report.
  final String version;

  /// Ends in `/`: `https://github.com/…/releases/download/vX.Y.Z/`.
  final String baseUrl;

  Uri asset(String name) => Uri.parse('$baseUrl$name');

  static const sumsName = 'jeansh-agent.SHA256SUMS';
}

const _agentBaseDefine = String.fromEnvironment('JEANSH_AGENT_BASE');

/// The release this build pins to, or null for a build with no release
/// version (debug, or built without JEANSH_VERSION). A non-release build may
/// point the download base at a local server with
/// `--dart-define JEANSH_AGENT_BASE=http://127.0.0.1:PORT/`; a release build
/// never reads it, and nothing from a host ever reaches it.
AgentRelease? currentAgentRelease() {
  final name = buildVersion.split('+').first;
  if (name.isEmpty) return null;
  final base = !kReleaseMode && _agentBaseDefine.isNotEmpty
      ? (_agentBaseDefine.endsWith('/')
            ? _agentBaseDefine
            : '$_agentBaseDefine/')
      : 'https://github.com/triasbrata/sshbox/releases/download/v$name/';
  return AgentRelease(version: name, baseUrl: base);
}

enum AgentAction { none, ask, install, update }

/// What to do about a host whose agent reads [installed] (null: none there)
/// for an app that pins [wanted]. An agent that is there and older is
/// updated without asking, as the user decided; one the same or newer is left
/// alone, never downgraded; a host with none asks unless [consented].
AgentAction decideAgentAction({
  required String? installed,
  required String wanted,
  required bool consented,
}) {
  if (installed == null) {
    return consented ? AgentAction.install : AgentAction.ask;
  }
  if (isNewer(wanted, installed)) return AgentAction.update;
  return AgentAction.none;
}

/// What a host is told apart by for this: its login, address, port and the
/// pinned host-key fingerprints, as Duplicate session's trust does, so a
/// host whose key changed is asked about again. Null where nothing pins it.
String? agentTrustKey({
  required String username,
  required String address,
  required int port,
  required Iterable<String> fingerprints,
}) {
  final prints = {...fingerprints}.toList()..sort();
  if (prints.isEmpty) return null;
  return '$username@$address:$port|${prints.join(',')}';
}

/// Which hosts said yes to an install, kept across runs; and which said Not
/// now, kept for this run alone. Both by [agentTrustKey].
class AgentConsent extends ChangeNotifier {
  static const _key = 'sshbox.agent.consent';
  static const _recordKey = 'sshbox.agent.records';

  final Set<String> _accepted = {};
  final Set<String> _declined = {};
  final Map<String, String> _records = {};

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _accepted
      ..clear()
      ..addAll(prefs.getStringList(_key) ?? const []);
    _records.clear();
    try {
      final json = jsonDecode(
        prefs.getString(_recordKey) ?? '{}',
      ) as Map<String, dynamic>;
      for (final e in json.entries) {
        _records[e.key] = '${e.value}';
      }
    } catch (_) {
      _records.clear();
    }
    notifyListeners();
  }

  bool accepted(String key) => _accepted.contains(key);
  bool declinedThisRun(String key) => _declined.contains(key);

  Future<void> accept(String key) async {
    _declined.remove(key);
    _accepted.add(key);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key, _accepted.toList());
    notifyListeners();
  }

  /// Not now: nothing is written anywhere, the app only remembers until it
  /// is closed.
  void decline(String key) {
    _declined.add(key);
    notifyListeners();
  }

  /// The version last seen installed on host [hostId], for its settings.
  String? installedVersion(String hostId) => _records[hostId];

  Future<void> record(String hostId, String? version) async {
    if (version == null) {
      _records.remove(hostId);
    } else {
      _records[hostId] = version;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_recordKey, jsonEncode(_records));
    notifyListeners();
  }

  /// Forgets a yes, as removing the agent from a server does.
  Future<void> forget(String key) async {
    _accepted.remove(key);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_key, _accepted.toList());
    notifyListeners();
  }
}

final agentConsent = AgentConsent();

/// How the installer reaches the host: one command with its standard input,
/// and one file sent by SFTP.
abstract class AgentRemote {
  /// Runs [command] (one `sh -c` line) with [stdin] written to it, and
  /// returns what it wrote, until it ends or [timeout] passes.
  Future<String> exec(
    String command, {
    String stdin = '',
    Duration timeout = const Duration(seconds: 150),
  });

  /// The login's home folder, absolute.
  Future<String> home();

  /// Sends the local file at [localPath] to [remotePath], exclusively.
  Future<void> upload(String localPath, String remotePath);
}

/// Fetches [uri] into memory, refusing more than [maxBytes]; the app's own
/// HTTPS download, replaced by tests only.
typedef AgentFetch = Future<Uint8List> Function(
  Uri uri, {
  required int maxBytes,
});

/// The size [uri] says it is, or null when the server does not say.
typedef AgentSize = Future<int?> Function(Uri uri);

const maxAgentSums = 64 * 1024;
const maxAgentBinary = 64 * 1024 * 1024;

/// [defaultAgentFetch] that tells how many bytes have come so far.
Future<Uint8List> defaultAgentFetch(
  Uri uri, {
  required int maxBytes,
  void Function(int received)? onBytes,
}) async {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..userAgent = 'jeansh';
  try {
    final request = await client.getUrl(uri);
    final response = await request.close().timeout(const Duration(seconds: 60));
    if (response.statusCode != 200) {
      await response.drain<void>();
      throw AgentInstallException('GitHub answered ${response.statusCode}.');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 60))) {
      builder.add(chunk);
      onBytes?.call(builder.length);
      if (builder.length > maxBytes) {
        throw const AgentInstallException(
          'The download was larger than expected.',
        );
      }
    }
    return builder.takeBytes();
  } on AgentInstallException {
    rethrow;
  } catch (error) {
    throw AgentInstallException('Could not download it: ${error.runtimeType}.');
  } finally {
    client.close(force: true);
  }
}

Future<int?> defaultAgentSize(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client.openUrl('HEAD', uri);
    final response = await request.close().timeout(const Duration(seconds: 15));
    await response.drain<void>();
    final length = response.contentLength;
    return response.statusCode == 200 && length > 0 ? length : null;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

/// What an install is at, for a card that shows it.
enum AgentStep { download, verify, install, start }

/// Tells an install in progress to stop. The install checks it between its
/// steps and a host command waits on it; what was written to the host's
/// folder is cleaned up by [AgentInstaller.clean].
class AgentCancel {
  final _done = Completer<void>();
  bool get cancelled => _done.isCompleted;

  /// Completes when [cancel] is called.
  Future<void> get whenCancelled => _done.future;

  void cancel() {
    if (!_done.isCompleted) _done.complete();
  }
}

/// Thrown by an install that was told to stop.
class AgentInstallCancelled implements Exception {
  const AgentInstallCancelled();
}

/// How `ensureAgent` talks to a card of the app, instead of its own dialog:
/// it asks the question there, and tells it where the install is.
abstract class AgentInstallUi {
  /// Told to stop by the user; the install ends and its temp files go.
  AgentCancel get cancel;

  /// The question before an install: true to go on. The card names where,
  /// how big, from where and how it is checked.
  Future<bool> ask({
    required String hostName,
    required AgentTarget target,
    required int? size,
    bool local = false,
    String? windowsDir,
  });

  /// The install reached [step]. [done] and [total] are bytes, where the app
  /// itself downloads; null where the host does and the app cannot see.
  void step(AgentStep step, {int? done, int? total});

  /// Setting up did not come to an end, in one sentence; nothing more is
  /// asked of this card, and no toast is made in its place.
  void failed(String message);
}

class AgentInstallException implements Exception {
  const AgentInstallException(this.message);
  final String message;
  @override
  String toString() => message;
}

enum AgentStatus { installed, declined, failed }

/// What `ensureAgent` came to.
class AgentInstall {
  const AgentInstall.installed({
    required this.path,
    required this.version,
    this.updated = false,
  }) : status = AgentStatus.installed,
       message = null;
  const AgentInstall.declined()
    : status = AgentStatus.declined,
      path = null,
      version = null,
      updated = false,
      message = null;
  const AgentInstall.failed(this.message)
    : status = AgentStatus.failed,
      path = null,
      version = null,
      updated = false;

  final AgentStatus status;

  /// Where the binary is on the host, absolute.
  final String? path;
  final String? version;
  final bool updated;
  final String? message;
}

/// The words the install script ends on: a fixed set, and the only thing of
/// the host's the app logs.
const agentWords = {
  'installed',
  'checksum mismatch',
  'no downloader',
  'download failed',
  'no sha256 tool',
  'cleaned',
  'folder is a link',
  'target is a link',
  'ready',
};

/// The install script, run as `sh -c` on the host, reading four lines of its
/// standard input: the mode (`fetch`, `prep`, `finish` or `clean`), the url (`-` when
/// not downloading), the expected SHA-256 and the temp name (`-` unless
/// `finish`). Nothing from the host or the user is on its command line.
///
/// `fetch` downloads to a temp file in the folder with curl or wget; `prep`
/// names a temp file for the app to send by SFTP; `finish` takes what was
/// sent. Both then verify the hash, and only a match is made 0700 and
/// renamed into place. `clean` ends a download still going and removes the temp files of an
/// install that was stopped, and nothing else. Its last line is one of [agentWords].
String agentInstallScript() {
  const script = r'''
IFS= read -r mode
IFS= read -r url
IFS= read -r sum
IFS= read -r name
case $mode in fetch|prep|finish|clean) ;; *) exit 1 ;; esac
if [ "$mode" = clean ]; then
  d="$HOME/.local/share/jeansh"
  if [ -d "$d" ] && [ ! -L "$d" ]; then
    # A download still going is ended first, or it would finish and install
    # what was stopped.
    if [ -f "$d/.fetching" ] && [ ! -L "$d/.fetching" ]; then
      read -r a b < "$d/.fetching"
      case "$a$b" in *[!0-9]*|'') ;; *) kill $a $b 2>/dev/null ;; esac
      rm -f "$d/.fetching"
    fi
    rm -f "$d"/jeansh-agent.*
  fi
  echo cleaned; exit 0
fi
case $sum in *[!0-9a-f]*|'') exit 1 ;; esac
[ ${#sum} -eq 64 ] || exit 1
case $name in
  -) ;;
  jeansh-agent.*) case ${name#jeansh-agent.} in ''|*[!A-Za-z0-9]*) exit 1 ;; esac ;;
  *) exit 1 ;;
esac
case $url in
  -) ;;
  https://*|http://127.0.0.1:*) case $url in *[!A-Za-z0-9._~:/%-]*) exit 1 ;; esac ;;
  *) exit 1 ;;
esac
umask 077
d="$HOME/.local/share/jeansh"
t="$d/jeansh-agent"
if [ -L "$d" ]; then echo "folder is a link"; exit 0; fi
mkdir -p "$d" && chmod 700 "$d" || exit 1
if [ -L "$t" ]; then echo "target is a link"; exit 0; fi
sum_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1
  else return 1; fi
}
case $mode in
  prep)
    n="jeansh-agent.$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
    [ ! -e "$d/$n" ] || exit 1
    echo "ready $n"; exit 0 ;;
  fetch)
    f=$(mktemp "$d/jeansh-agent.XXXXXX") || exit 1
    if command -v curl >/dev/null 2>&1; then
      curl -fsSL --max-time 300 -o "$f" "$url" &
    elif command -v wget >/dev/null 2>&1; then
      wget -qO "$f" -T 300 "$url" &
    else
      rm -f "$f"; echo "no downloader"; exit 0
    fi
    p=$!
    echo "$$ $p" > "$d/.fetching"
    wait $p || { rm -f "$f" "$d/.fetching"; echo "download failed"; exit 0; }
    rm -f "$d/.fetching" ;;
  finish)
    f="$d/$name"
    if [ -L "$f" ] || [ ! -f "$f" ]; then rm -f "$f"; exit 1; fi ;;
esac
chmod 600 "$f"
got=$(sum_of "$f") || { rm -f "$f"; echo "no sha256 tool"; exit 0; }
if [ "$got" != "$sum" ]; then rm -f "$f"; echo "checksum mismatch"; exit 0; fi
chmod 700 "$f" && mv -f "$f" "$t" && echo installed || { rm -f "$f"; exit 1; }
''';
  return "sh -c '${script.replaceAll("'", r"'\''")}'";
}

/// `uname -sm`, for [agentTargetFor].
const agentUnameCommand = 'uname -sm';

/// Asks the installed agent for its version, printing `none` when there is
/// none or it will not run.
const agentVersionCommand =
    r'''sh -c '"$HOME/.local/share/jeansh/jeansh-agent" version 2>/dev/null || echo none' ''';

/// The version in `jeansh-agent version`'s answer, or null. A release
/// candidate's helper answers `X.Y.Z` with `pre: rc.N` beside it, not in it:
/// an app from before 2.0 reads `version` alone, takes anything but `X.Y.Z`
/// for no agent at all, and would put its own over a candidate's.
String? parseAgentVersion(String output) {
  for (final line in output.split('\n').reversed) {
    final t = line.trim();
    if (!t.startsWith('{')) continue;
    try {
      final answer = jsonDecode(t) as Map;
      final v = answer['version'];
      if (v is! String || !RegExp(r'^\d+\.\d+\.\d+$').hasMatch(v)) continue;
      final pre = answer['pre'];
      if (pre is String && RegExp(r'^rc\.\d+$').hasMatch(pre)) return '$v-$pre';
      return v;
    } catch (_) {}
  }
  return null;
}

/// The last non-empty line of [output], the script's answer.
String lastWord(String output) => output
    .split('\n')
    .map((l) => l.trim())
    .lastWhere((l) => l.isNotEmpty, orElse: () => '');

/// Installs and updates jeansh-agent on one host through [remote].
class AgentInstaller {
  AgentInstaller({
    required this.remote,
    required this.release,
    AgentFetch? fetch,
    AgentSize? size,
  }) : _fetch = fetch ?? defaultAgentFetch,
       _counts = fetch == null,
       _size = size ?? defaultAgentSize;

  final AgentRemote remote;
  final AgentRelease release;
  final AgentFetch _fetch;
  final AgentSize _size;

  /// Whether the download is the app's own, which can say how far it is.
  final bool _counts;

  /// The target and the installed version, before anything is decided.
  /// Throws [AgentInstallException] for a host the agent is not built for.
  Future<({AgentTarget target, String? installed})> inspect() async {
    final uname = await remote.exec(agentUnameCommand);
    final target = agentTargetFor(uname);
    if (target == null) {
      final seen = lastWord(uname);
      throw AgentInstallException(
        'jeansh-agent is not supported on '
        '${seen.isEmpty ? 'this host' : _plain(seen)}.',
      );
    }
    final installed = parseAgentVersion(await remote.exec(agentVersionCommand));
    return (target: target, installed: installed);
  }

  static String _plain(String text) =>
      text.replaceAll(RegExp(r'[^A-Za-z0-9_. /-]'), '?');

  /// The size the dialog names, in bytes, or null.
  Future<int?> sizeOf(AgentTarget target) => _size(release.asset(target.asset));

  /// Puts the release's agent for [target] on the host. Throws
  /// [AgentInstallException] saying why, with nothing installed.
  ///
  /// With [ui], tells it each step and stops when its cancel is called, with
  /// [AgentInstallCancelled]; what is left of a stopped one is [clean]'s.
  Future<void> install(AgentTarget target, {AgentInstallUi? ui}) async {
    final cancel = ui?.cancel;
    ui?.step(AgentStep.download);
    final sums = parseSha256Sums(
      utf8.decode(
        await _until(
          _fetch(release.asset(AgentRelease.sumsName), maxBytes: maxAgentSums),
          cancel,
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
    final url = release.asset(target.asset).toString();
    final answer = lastWord(
      await _until(
        remote.exec(agentInstallScript(), stdin: 'fetch\n$url\n$hash\n-\n'),
        cancel,
      ),
    );
    appLog.add('agent install: host download said ${_logged(answer)}');
    switch (answer) {
      case 'installed':
        ui?.step(AgentStep.verify);
        ui?.step(AgentStep.install);
        return;
      case 'checksum mismatch':
        throw const AgentInstallException(
          'The downloaded file did not match its checksum, so it was not installed.',
        );
      case 'folder is a link' || 'target is a link':
        throw AgentInstallException(_linkMessage(answer));
      case 'no downloader' || 'download failed':
        await _viaSftp(target, hash, ui);
      default:
        throw const AgentInstallException(
          'The host could not install it (no details to show).',
        );
    }
  }

  static String _logged(String answer) =>
      agentWords.contains(answer) || answer.startsWith('ready ')
      ? answer
      : 'something else';

  static String _linkMessage(String word) => word == 'folder is a link'
      ? '~/.local/share/jeansh is a link, so nothing was installed there.'
      : '~/.local/share/jeansh/jeansh-agent is a link, so nothing was installed.';

  /// The host cannot download: the app does, checks the hash, sends it, and
  /// the host checks it again.
  Future<void> _viaSftp(
    AgentTarget target,
    String hash, [
    AgentInstallUi? ui,
  ]) async {
    final cancel = ui?.cancel;
    final asset = release.asset(target.asset);
    final Uint8List bytes;
    if (ui != null && _counts) {
      final total = await _until(_size(asset), cancel);
      ui.step(AgentStep.download, done: 0, total: total);
      bytes = await _until(
        defaultAgentFetch(
          asset,
          maxBytes: maxAgentBinary,
          onBytes: (n) => ui.step(AgentStep.download, done: n, total: total),
        ),
        cancel,
      );
    } else {
      bytes = await _until(_fetch(asset, maxBytes: maxAgentBinary), cancel);
    }
    ui?.step(AgentStep.verify);
    if (sha256.convert(bytes).toString() != hash) {
      throw const AgentInstallException(
        'The downloaded file did not match its checksum, so it was not installed.',
      );
    }
    final prep = lastWord(
      await _until(
        remote.exec(agentInstallScript(), stdin: 'prep\n-\n$hash\n-\n'),
        cancel,
      ),
    );
    ui?.step(AgentStep.install);
    if (prep == 'folder is a link' || prep == 'target is a link') {
      throw AgentInstallException(_linkMessage(prep));
    }
    if (!prep.startsWith('ready jeansh-agent.')) {
      throw const AgentInstallException('The host could not take the file.');
    }
    final name = prep.substring('ready '.length);
    final home = await remote.home();
    final dir = await Directory.systemTemp.createTemp('jeansh-agent');
    try {
      final local = File('${dir.path}/$name');
      await local.writeAsBytes(bytes, flush: true);
      await _until(
        remote.upload(local.path, '$home/.local/share/jeansh/$name'),
        cancel,
      );
    } finally {
      await dir.delete(recursive: true);
    }
    final done = lastWord(
      await _until(
        remote.exec(agentInstallScript(), stdin: 'finish\n-\n$hash\n$name\n'),
        cancel,
      ),
    );
    appLog.add('agent install: sftp path said ${_logged(done)}');
    if (done == 'checksum mismatch') {
      throw const AgentInstallException(
        'The host found the sent file did not match its checksum, so it was not installed.',
      );
    }
    if (done != 'installed') {
      throw const AgentInstallException(
        'The host could not finish the install.',
      );
    }
  }

  /// Waits for [work], or for [cancel], which ends the wait with
  /// [AgentInstallCancelled] and leaves [work] to finish unheard.
  static Future<T> _until<T>(Future<T> work, AgentCancel? cancel) async {
    if (cancel == null) return work;
    if (cancel.cancelled) {
      unawaited(work.then<void>((_) {}, onError: (_) {}));
      throw const AgentInstallCancelled();
    }
    final stopped = cancel.whenCancelled.then<T>(
      (_) => throw const AgentInstallCancelled(),
    );
    unawaited(work.then<void>((_) {}, onError: (_) {}));
    return Future.any([work, stopped]);
  }

  /// Takes the temp files of an install that was stopped off the host, and
  /// nothing else: an agent already installed stays. Never throws.
  Future<void> clean() async {
    try {
      await remote.exec(
        agentInstallScript(),
        stdin: 'clean\n-\n${'0' * 64}\n-\n',
        timeout: const Duration(seconds: 20),
      );
      appLog.add('agent install: cleaned after a stop');
    } catch (_) {
      appLog.add('agent install: clean after a stop failed');
    }
  }

  /// The version the host's agent reports now, or null.
  Future<String?> installedVersion() async =>
      parseAgentVersion(await remote.exec(agentVersionCommand));

  /// Stops every agent running there (and the persistent daemon), uninstalls
  /// jeansh-agent's Claude hooks, removes the OS service unit, deletes the
  /// binary and its state/indexes, and with [deleteWorkspaces] the saved
  /// workspaces, prefs, closed-tab list and DB grants too.
  ///
  /// Symlinks are never followed, and foreign files or folders that are not
  /// ours are left alone.
  Future<void> remove({required bool deleteWorkspaces}) async {
    final list = await remote.exec(
      r'''sh -c 'if [ ! -L "$HOME/.local" ] && [ ! -L "$HOME/.local/share" ] && [ ! -L "$HOME/.local/share/jeansh" ] && [ ! -L "$HOME/.local/share/jeansh/jeansh-agent" ] && [ -x "$HOME/.local/share/jeansh/jeansh-agent" ]; then "$HOME/.local/share/jeansh/jeansh-agent" list 2>/dev/null || true; fi' ''',
    );
    final id = RegExp(r'^[a-z0-9-]{1,64}$');
    for (final line in list.split('\n')) {
      final t = line.trim();
      if (!t.startsWith('{')) continue;
      try {
        final agents = (jsonDecode(t) as Map)['agents'];
        if (agents is! List) continue;
        for (final a in agents) {
          if (a is! Map || a['alive'] != true) continue;
          final ws = '${a['ws']}', tab = '${a['tab']}';
          if (!id.hasMatch(ws) || !id.hasMatch(tab)) continue;
          await remote.exec(
            '''sh -c 'if [ ! -L "\$HOME/.local" ] && [ ! -L "\$HOME/.local/share" ] && [ ! -L "\$HOME/.local/share/jeansh" ] && [ ! -L "\$HOME/.local/share/jeansh/jeansh-agent" ] && [ -x "\$HOME/.local/share/jeansh/jeansh-agent" ]; then "\$HOME/.local/share/jeansh/jeansh-agent" stop --ws $ws --tab $tab >/dev/null 2>&1 || true; fi' ''',
          );
        }
      } catch (_) {}
    }
    final answer = lastWord(
      await remote.exec(
        "sh -c '${_removeScript(deleteWorkspaces).replaceAll("'", r"'\''")}'",
      ),
    );
    if (answer != 'removed') {
      throw const AgentInstallException('The host could not remove it.');
    }
  }

  static String _removeScript(bool workspaces) =>
      r'''
rm_file() {
  [ ! -L "$1" ] && [ -e "$1" ] && [ ! -d "$1" ] && rm -f -- "$1"
}
rm_glob() {
  for _p in "$@"; do
    rm_file "$_p"
  done
}
d="$HOME/.local/share/jeansh"
s="$HOME/.local/state/jeansh"
if [ ! -L "$HOME/.local" ] && [ ! -L "$HOME/.local/share" ] && [ ! -L "$d" ] && [ -d "$d" ]; then
  b="$d/jeansh-agent"
  if [ ! -L "$b" ] && [ -x "$b" ]; then
    "$b" daemon stop >/dev/null 2>&1 || true
    "$b" hook uninstall >/dev/null 2>&1 || true
  fi
fi
if [ ! -L "$HOME/Library" ] && [ ! -L "$HOME/Library/LaunchAgents" ]; then
  plist="$HOME/Library/LaunchAgents/dev.triasbrata.wren-agent.plist"
  if [ ! -L "$plist" ] && [ -f "$plist" ]; then
    if command -v launchctl >/dev/null 2>&1; then
      launchctl bootout "gui/$(id -u)/dev.triasbrata.wren-agent" >/dev/null 2>&1 || true
    fi
    rm -f -- "$plist"
  fi
fi
if [ ! -L "$HOME/.config" ] && [ ! -L "$HOME/.config/systemd" ] && [ ! -L "$HOME/.config/systemd/user" ]; then
  unit="$HOME/.config/systemd/user/wren-agent.service"
  if [ ! -L "$unit" ] && [ -f "$unit" ]; then
    if command -v systemctl >/dev/null 2>&1; then
      systemctl --user disable --now wren-agent.service >/dev/null 2>&1 || true
    fi
    rm -f -- "$unit"
    if command -v systemctl >/dev/null 2>&1; then
      systemctl --user daemon-reload >/dev/null 2>&1 || true
    fi
  fi
fi
if [ ! -L "$HOME/.local" ] && [ ! -L "$HOME/.local/state" ] && [ ! -L "$s" ] && [ -d "$s" ]; then
  if [ ! -L "$s/agents" ] && [ -d "$s/agents" ]; then
    for _ws in "$s/agents"/*; do
      if [ ! -L "$_ws" ] && [ -d "$_ws" ]; then
        for _tab in "$_ws"/*; do
          if [ ! -L "$_tab" ] && [ -d "$_tab" ]; then
            _ours=0
            for _m in meta.json sock pid ready ledger.jsonl startup.err mcp.json settings.json outbox.json jobs claude-info.json acp-info.json rules.json limit.json restore.json sched.json wakeup idle; do
              if [ -e "$_tab/$_m" ] || [ -L "$_tab/$_m" ]; then
                _ours=1
                break
              fi
            done
            if [ "$_ours" -eq 1 ]; then
              rm -rf -- "$_tab"
            else
              rmdir -- "$_tab" 2>/dev/null || true
            fi
          fi
        done
        rmdir -- "$_ws" 2>/dev/null || true
      fi
    done
    rmdir -- "$s/agents" 2>/dev/null || true
  fi
  if [ ! -L "$s/search" ] && [ -d "$s/search" ]; then
    rm_glob "$s/search/words.db" "$s/search/words.db-wal" "$s/search/words.db-shm" "$s/search/words.db-journal" "$s/search/lock"
    rmdir -- "$s/search" 2>/dev/null || true
  fi
  if [ ! -L "$s/index" ] && [ -d "$s/index" ]; then
    rm_glob "$s/index"/*.idx "$s/index"/*.idx.tmp-* "$s/index"/*.lock
    rmdir -- "$s/index" 2>/dev/null || true
  fi
  if [ ! -L "$s/locks" ] && [ -d "$s/locks" ]; then
    rm_glob "$s/locks"/settings-*
    rmdir -- "$s/locks" 2>/dev/null || true
  fi
  if [ ! -L "$s/pictures" ] && [ -d "$s/pictures" ]; then
    for _pic in "$s/pictures"/*; do
      _base="${_pic##*/}"
      case "$_base" in
        *.tmp-*) rm_file "$_pic" ;;
        *)
          if [ "${#_base}" -eq 64 ] && [ -z "$(printf '%s' "$_base" | tr -d '0-9a-f')" ]; then
            rm_file "$_pic"
          fi
          ;;
      esac
    done
    rmdir -- "$s/pictures" 2>/dev/null || true
  fi
  rm_glob "$s/signin" "$s"/signin.tmp-* "$s/daemon.sock" "$s/daemon.lock" "$s/daemon.pid" "$s"/daemon.pid.tmp-* "$s/daemon_tabs.json" "$s"/daemon_tabs.json.tmp-* "$s/providers.json" "$s"/providers.json.tmp-* "$s/provider_secrets.json" "$s"/provider_secrets.json.tmp-* "$s/providers.lock"
  rmdir -- "$s" 2>/dev/null || true
fi
if [ ! -L "$HOME/.local" ] && [ ! -L "$HOME/.local/share" ] && [ ! -L "$d" ] && [ -d "$d" ]; then
  rm_glob "$d/jeansh-agent" "$d"/jeansh-agent.* "$d/claude-hooks.json" "$d"/claude-hooks.json.tmp-* "$d/claude-shell.sh" "$d"/claude-shell.sh.tmp-*
  if [ ! -L "$d/db" ] && [ -d "$d/db" ]; then
    if [ ! -L "$d/db/bridges" ] && [ -d "$d/db/bridges" ]; then
      for _sock in "$d/db/bridges"/*; do
        [ ! -L "$_sock" ] && [ -S "$_sock" ] && rm -f -- "$_sock"
      done
      rmdir -- "$d/db/bridges" 2>/dev/null || true
    fi
    rmdir -- "$d/db" 2>/dev/null || true
  fi
''' +
      (workspaces
          ? r'''  if [ ! -L "$d/workspaces" ] && [ -d "$d/workspaces" ]; then
    rm_glob "$d/workspaces"/*.json "$d/workspaces"/*.json.tmp-* "$d/workspaces/.lock"
    rmdir -- "$d/workspaces" 2>/dev/null || true
  fi
  rm_glob "$d/prefs.json" "$d"/prefs.json.tmp-* "$d/closed.json" "$d"/closed.json.tmp-*
  if [ ! -L "$d/db" ] && [ -d "$d/db" ]; then
    rm_glob "$d/db"/*.json "$d/db"/*.json.tmp-* "$d/db/.lock"
    rmdir -- "$d/db" 2>/dev/null || true
  fi
'''
          : '') +
      r'''  rmdir -- "$d" 2>/dev/null || true
fi
echo removed
''';
}
