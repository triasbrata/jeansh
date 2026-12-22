import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

/// What the person said, per host, to Jeansh adding the hooks that wake a
/// sleeping agent when another Claude session messages it (#569) to the
/// host's ~/.claude/settings.json: `installed`, or `declined`. Nothing before
/// the question was answered.
class AgentWakeHooks {
  const AgentWakeHooks._();

  static String key(String hostId) => 'sshbox.agent.wakeHooks.$hostId';

  /// A test that is not about the question has it answered Not now.
  @visibleForTesting
  static bool declineByDefault = false;

  static Future<String?> answer(String hostId) async =>
      (await SharedPreferences.getInstance()).getString(key(hostId)) ??
      (declineByDefault ? 'declined' : null);

  static Future<void> remember(String hostId, String answer) async =>
      (await SharedPreferences.getInstance()).setString(key(hostId), answer);
}
