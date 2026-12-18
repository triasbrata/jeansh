import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../chat/claude_chat.dart' show ChatModel;
import '../../telemetry/app_log.dart' show appLog;
import '../composer_chips.dart' show composerModes;

/// What a new agent starts with when the launcher is not told otherwise: the
/// model and the permission mode, set in Settings › New agents and kept on
/// this device. [permission] is a `--permission-mode` flag, `default` being
/// Manual.
class AgentDefaults extends ValueNotifier<({String model, String permission})> {
  AgentDefaults()
    : super((model: ChatModel.defaultAlias, permission: 'default'));

  static const _modelKey = 'sshbox.agent.defaultModel';
  static const _permissionKey = 'sshbox.agent.defaultPermission';

  static String _model(String? v) =>
      ChatModel.known(v) ?? ChatModel.defaultAlias;

  static String _permission(String? v) =>
      composerModes.any((m) => m.flag == v) ? v! : 'default';

  /// Reads the saved choices; what is missing or unknown is the default.
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    value = (
      model: _model(prefs.getString(_modelKey)),
      permission: _permission(prefs.getString(_permissionKey)),
    );
  }

  Future<void> setModel(String alias) async {
    value = (model: _model(alias), permission: value.permission);
    appLog.add('setting new agent model ${value.model}');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_modelKey, value.model);
  }

  Future<void> setPermission(String flag) async {
    value = (model: value.model, permission: _permission(flag));
    appLog.add('setting new agent permission ${value.permission}');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_permissionKey, value.permission);
  }
}

/// The app's one; `main` reads the saved choices into it.
final agentDefaults = AgentDefaults();
