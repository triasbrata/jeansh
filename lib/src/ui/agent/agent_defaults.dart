import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../agent/agent_idle.dart' show idleChoices, idleFallback;
import '../../chat/claude_chat.dart' show ChatEffort, ChatModel;
import '../../telemetry/app_log.dart' show appLog;
import '../composer_chips.dart' show composerModes;

/// What a new agent starts with when the launcher is not told otherwise: the
/// model, the effort and the permission mode, set in Settings › Agents and kept on
/// this device. [permission] is a `--permission-mode` flag, `default` being
/// Manual.
class AgentDefaults extends ValueNotifier<({String model, String permission})> {
  AgentDefaults()
    : super((model: ChatModel.defaultAlias, permission: 'default'));

  static const _modelKey = 'sshbox.agent.defaultModel';
  static const _permissionKey = 'sshbox.agent.defaultPermission';
  static const _effortKey = 'sshbox.agent.defaultEffort';
  static const _idleKey = 'sshbox.agent.defaultIdle';
  static const _idleSeqKey = 'sshbox.agent.defaultIdleSeq';
  static const _idleHandedKey = 'sshbox.agent.idleHanded.';
  static const _notifyKey = 'sshbox.agent.notifyNeedsYou';

  /// Whether a notification says that an agent waits for a permission or a
  /// question. On until turned off.
  final notify = ValueNotifier<bool>(true);

  /// How hard a new agent thinks: a [ChatEffort.levels] level, or null for
  /// the model's own.
  final effort = ValueNotifier<String?>(null);

  /// How long an agent sits idle before it sleeps (`5m`, `1h`, `never`). The
  /// open agent windows hand it to their host, which keeps it for every
  /// device and every agent that has none of its own.
  final idle = ValueNotifier<String>(idleFallback);

  /// Whether a person picked [idle] on this device. The fallback is not a
  /// choice: handed to a host that has none, it would override the host's own
  /// `JEANSH_AGENT_IDLE`.
  bool get idleChosen => _idleChosen;
  bool _idleChosen = false;

  /// How many times a time was picked here: a host that was handed an older
  /// pick is owed the new one, though it has a time of its own by now.
  int get idleSeq => _idleSeq;
  int _idleSeq = 0;

  static String _idle(String? v) =>
      idleChoices.any((c) => c.value == v) ? v! : idleFallback;

  /// Any model of Claude's own list, so long as it may reach a command line.
  static String _model(String? v) =>
      ChatModel.sendable(v) ?? ChatModel.defaultAlias;

  static String _permission(String? v) =>
      composerModes.any((m) => m.flag == v) ? v! : 'default';

  /// Reads the saved choices; what is missing or unknown is the default.
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    value = (
      model: _model(prefs.getString(_modelKey)),
      permission: _permission(prefs.getString(_permissionKey)),
    );
    effort.value = ChatEffort.known(prefs.getString(_effortKey));
    final saved = prefs.getString(_idleKey);
    _idleChosen = idleChoices.any((c) => c.value == saved);
    _idleSeq = prefs.getInt(_idleSeqKey) ?? 0;
    idle.value = _idle(saved);
    notify.value = prefs.getBool(_notifyKey) ?? true;
  }

  Future<void> setNotify(bool on) async {
    notify.value = on;
    appLog.add('setting agent notify when needed ${on ? 'on' : 'off'}');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_notifyKey, on);
  }

  Future<void> setModel(String alias) async {
    value = (model: _model(alias), permission: value.permission);
    appLog.add('setting new agent model ${value.model}');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_modelKey, value.model);
  }

  /// Null, or anything not a level, takes a pick back.
  Future<void> setEffort(String? level) async {
    effort.value = ChatEffort.known(level);
    appLog.add('setting new agent effort ${effort.value ?? 'default'}');
    final prefs = await SharedPreferences.getInstance();
    if (effort.value case final picked?) {
      await prefs.setString(_effortKey, picked);
    } else {
      await prefs.remove(_effortKey);
    }
  }

  Future<void> setPermission(String flag) async {
    value = (model: value.model, permission: _permission(flag));
    appLog.add('setting new agent permission ${value.permission}');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_permissionKey, value.permission);
  }

  Future<void> setIdle(String v) async {
    _idleChosen = true;
    _idleSeq++;
    idle.value = _idle(v);
    appLog.add('setting agent sleep when idle ${idle.value}');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_idleKey, idle.value);
    await prefs.setInt(_idleSeqKey, _idleSeq);
  }

  /// The [idleSeq] that host [hostId] was last brought up to, null for never.
  Future<int?> idleHandedTo(String hostId) async =>
      (await SharedPreferences.getInstance()).getInt('$_idleHandedKey$hostId');

  Future<void> markIdleHanded(String hostId, int seq) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('$_idleHandedKey$hostId', seq);
  }
}

/// The app's one; `main` reads the saved choices into it.
final agentDefaults = AgentDefaults();
