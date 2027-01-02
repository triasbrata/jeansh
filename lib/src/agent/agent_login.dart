import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../models/os_info.dart';
import '../session/terminal_session.dart' show CommandChannel;
import 'workspace.dart';

/// Whether [event], one of Claude's own stream events, says it is not signed
/// in. Read from the event's structure, never from what the model wrote: an
/// assistant message carrying `error: authentication_failed`, or a `result`
/// that is an error and whose `result` text or `api_error_status` says
/// "Not logged in" / 401.
bool eventIsNotLoggedIn(Map<String, dynamic> event) {
  switch (event['type']) {
    case 'assistant':
      return event['error'] == 'authentication_failed';
    case 'result':
      if (event['is_error'] != true) return false;
      if (event['api_error_status'] == 401) return true;
      final text = event['result'];
      return text is String && text.trimLeft().startsWith('Not logged in');
  }
  return false;
}

/// What a person does about it, by the host's OS.
enum LoginHost { mac, other }

LoginHost loginHostOf(OsInfo? os) {
  if (os == null) return LoginHost.other;
  return os.id == 'macos' || os.kernel == 'Darwin'
      ? LoginHost.mac
      : LoginHost.other;
}

/// A macOS host keeps Claude Code's sign-in in the login Keychain, which is
/// locked in an SSH session: unlocking it in the project's terminal, where the
/// person types the account password themselves. The app never sees it.
const macUnlockCommand =
    'security unlock-keychain ~/Library/Keychains/login.keychain-db';

/// `claude setup-token` prints a long-lived token after the person signs in.
const tokenCommand = 'claude setup-token';

/// Official interactive Antigravity sign-in command for terminal fallback.
const agyLoginCommand = 'agy login';

/// Where jeansh-agent reads it from, and the command that stores one: the
/// token goes in on stdin and is never on a command line. `head -c N` reads
/// exactly the bytes sent, so no end of input is needed; the file is made
/// anew with umask 077 and mode 600.
const claudeEnvFile = '~/.config/jeansh/claude.env';

String _saveCommand(int bytes) =>
    "sh -c 'umask 077; d=\"\$HOME/.config/jeansh\"; "
    'mkdir -p "\$d" && chmod 700 "\$d" && rm -f "\$d/claude.env" && '
    'head -c $bytes >"\$d/claude.env" && chmod 600 "\$d/claude.env" && '
    "echo saved'";

/// A token as `claude setup-token` prints it: one run of printable characters.
bool plausibleToken(String token) =>
    token.isNotEmpty &&
    token.length <= 4096 &&
    !RegExp(r'[\s\x00-\x1f\x7f-\x9f]').hasMatch(token);

/// Stores [token] for jeansh-agent on the host through [open]. Returns null
/// on success, else a short reason that never holds the token. Nothing is
/// logged and nothing is kept: the caller clears its field after this.
Future<String?> saveClaudeToken(
  Future<CommandChannel> Function(String command) open,
  String token,
) async {
  if (!plausibleToken(token)) {
    return 'That is not a token: it has spaces or is empty.';
  }
  final payload = utf8.encode('CLAUDE_CODE_OAUTH_TOKEN=$token\n');
  try {
    final channel = await open(_saveCommand(payload.length));
    final said = Completer<String>();
    final buffer = StringBuffer();
    final sub = channel.output.listen(
      (bytes) {
        buffer.write(utf8.decode(bytes, allowMalformed: true));
        if (buffer.toString().contains('saved') && !said.isCompleted) {
          said.complete('saved');
        }
      },
      onDone: () {
        if (!said.isCompleted) said.complete(buffer.toString());
      },
    );
    channel.write(Uint8List.fromList(payload));
    final answer = await said.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () => 'timeout',
    );
    await sub.cancel();
    channel.close();
    return answer == 'saved' ? null : 'The host did not save it.';
  } catch (_) {
    return 'Could not reach the host to save it.';
  }
}

/// The one line about the keychain on a Mac.
const macKeychainNote =
    'Unlocking the login keychain is the other way, but over SSH it often is '
    'not enough.';

/// The relay's reason when it finds no claude on the host.
bool startErrorIsClaudeMissing(String reason) =>
    reason.contains('Claude Code is not installed');

/// The relay's reason when it finds no Antigravity (`agy`) on the host.
bool startErrorIsAgyMissing(String reason) =>
    reason.contains('Antigravity (agy) is not installed') ||
    reason.contains('agy is not installed');

/// The relay's reason when the backend CLI is missing on the host.
bool startErrorIsBackendMissing(
  String reason, {
  String backend = AgentBackend.defaultId,
}) {
  if (backend == AgentBackend.agy) return startErrorIsAgyMissing(reason);
  if (AgentBackend.isClaudeFamily(backend)) {
    return startErrorIsClaudeMissing(reason);
  }
  return false;
}

/// Detects which backend CLI is missing from a relay start error, or null.
String? missingBackendFromError(String reason) {
  if (startErrorIsAgyMissing(reason)) return AgentBackend.agy;
  if (startErrorIsClaudeMissing(reason)) return AgentBackend.claude;
  return null;
}

/// The official installers, typed into the project's terminal after a click
/// that named them: nothing is downloaded or bundled by the app.
const claudeInstallUnix = 'curl -fsSL https://claude.ai/install.sh | bash';
const claudeInstallWindows =
    'powershell -NoProfile -Command "irm https://claude.ai/install.ps1 | iex"';

/// The command and what to call it, for a host.
({String command, String name}) claudeInstallFor({required bool windows}) =>
    windows
    ? (command: claudeInstallWindows, name: 'https://claude.ai/install.ps1')
    : (command: claudeInstallUnix, name: 'https://claude.ai/install.sh');

/// The bare version in what `claude --version` or the relay's record holds:
/// "2.1.347 (Claude Code)" is 2.1.347. Null when there is none.
String? cleanClaudeVersion(String? raw) {
  if (raw == null) return null;
  final m = RegExp(r'\d+\.\d+\.\d+(?:[-+.][0-9A-Za-z.]+)?').firstMatch(raw);
  return m?.group(0);
}

/// How the card names the claude: path then version, or with no path
/// (an agent started before the relay recorded one) "Claude Code 2.1.347".
String describeClaude(String? path, String? version) {
  final v = cleanClaudeVersion(version);
  if (path != null && path.isNotEmpty) return v == null ? path : '$path · $v';
  return v == null ? '' : 'Claude Code $v';
}

/// How the card names the backend CLI: path then version, or fallback label.
String describeBackendCli(
  String? path,
  String? version, {
  String backend = AgentBackend.defaultId,
}) {
  if (backend == AgentBackend.agy) {
    final v = cleanClaudeVersion(version);
    if (path != null && path.isNotEmpty) return v == null ? path : '$path · $v';
    return v == null ? '' : 'Antigravity $v';
  }
  return describeClaude(path, version);
}

/// What a login shell of the person's runs `claude --version` as now, over
/// [open] (an exec channel). Null when it says nothing usable in time.
Future<String?> currentClaudeVersion(
  Future<CommandChannel> Function(String command) open,
) => currentBackendVersion(open, backend: AgentBackend.claude);

/// What a login shell of the person's runs `<cli> --version` as now, over
/// [open] (an exec channel). Null when it says nothing usable in time.
Future<String?> currentBackendVersion(
  Future<CommandChannel> Function(String command) open, {
  String backend = AgentBackend.defaultId,
}) async {
  final cli = backend == AgentBackend.agy ? 'agy' : 'claude';
  try {
    final channel = await open('"\$SHELL" -lc \'$cli --version\' 2>&1');
    final buffer = StringBuffer();
    final done = Completer<void>();
    final sub = channel.output.listen(
      (b) => buffer.write(utf8.decode(b, allowMalformed: true)),
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
    );
    await done.future.timeout(const Duration(seconds: 10), onTimeout: () {});
    await sub.cancel();
    channel.close();
    return cleanClaudeVersion(buffer.toString());
  } catch (_) {
    return null;
  }
}
