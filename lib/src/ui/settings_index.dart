import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_name.dart';
import '../dictation.dart';
import '../perf/perf.dart';
import '../platform.dart';
import 'termul/termul_theme.dart';

/// One section of the Settings page: a row in its list, and the settings
/// under it. [id] is what the page remembers and what each [SettingEntry]
/// names.
class SettingsSection {
  const SettingsSection({
    required this.id,
    required this.title,
    required this.summary,
    required this.icon,
    this.available = _always,
  });

  final String id;
  final String title;

  /// A line under the section's name on its page: what is inside.
  final String summary;

  /// Beside its name in the list.
  final IconData icon;

  /// Whether this platform has the section at all.
  final bool Function() available;
}

bool _always() => true;
bool _desktop() => isDesktop;
bool _mac() => defaultTargetPlatform == TargetPlatform.macOS;
bool _notWindows() =>
    isDesktop && defaultTargetPlatform != TargetPlatform.windows;
bool _twoLinkKeys() => switch (defaultTargetPlatform) {
  TargetPlatform.macOS ||
  TargetPlatform.linux ||
  TargetPlatform.windows => true,
  _ => false,
};

/// One setting, as search and the page's anchors know it. The page's widgets
/// wrap the setting in a [SettingAnchor] with the same [id], and a test holds
/// the two lists to each other, so a new setting cannot miss search.
class SettingEntry {
  const SettingEntry(
    this.id,
    this.label,
    this.sectionId, {
    this.help = '',
    this.keywords = const [],
    this.available = _always,
  });

  final String id;
  final String label;
  final String sectionId;

  /// What the setting does, in a few words; searched, not shown.
  final String help;
  final List<String> keywords;

  /// Whether this platform has the setting.
  final bool Function() available;
}

/// The sections in the order the list shows them.
final List<SettingsSection> settingsSections = [
  const SettingsSection(
    id: 'profiles',
    title: 'Profiles',
    summary:
        'Name and colour of this profile. The window, sidebar and terminal '
        'take the colour.',
    icon: Icons.person_outline,
  ),
  SettingsSection(
    id: 'sync',
    title: 'Sync',
    summary:
        'Keep your settings the same on your Macs through iCloud Drive.',
    icon: Icons.cloud_sync_outlined,
    available: _mac,
  ),
  const SettingsSection(
    id: 'theme',
    title: 'Theme',
    summary:
        'How $appName looks. Applies to every window on this device. System '
        'follows the device.',
    icon: Icons.palette_outlined,
  ),
  const SettingsSection(
    id: 'terminal',
    title: 'Terminal',
    summary: 'Font, cursor and scrollback for terminals.',
    icon: Icons.terminal,
  ),
  const SettingsSection(
    id: 'keyboard',
    title: 'Keyboard',
    summary: 'The key bar, links and closing.',
    icon: Icons.keyboard_outlined,
  ),
  const SettingsSection(
    id: 'tmux',
    title: 'tmux sessions',
    summary: 'What closing a tmux tab does, and a reminder.',
    icon: Icons.dynamic_feed_outlined,
  ),
  const SettingsSection(
    id: 'tabs',
    title: 'Tabs',
    summary: 'Where the open tabs are listed, and what Duplicate tab does.',
    icon: Icons.tab_outlined,
  ),
  const SettingsSection(
    id: 'git',
    title: 'Git',
    summary: 'Where the git panel opens.',
    icon: Icons.account_tree_outlined,
  ),
  const SettingsSection(
    id: 'database',
    title: 'Database',
    summary: 'What agents may do with your databases, and safe mode.',
    icon: Icons.storage_outlined,
  ),
  const SettingsSection(
    id: 'chat',
    title: 'Chat',
    summary: 'What sends a message.',
    icon: Icons.chat_bubble_outline,
  ),
  SettingsSection(
    id: 'dictation',
    title: 'Dictation',
    summary: 'Where speech becomes text.',
    icon: Icons.mic_none,
    available: () => dictationPlatform,
  ),
  const SettingsSection(
    id: 'agents',
    title: 'Agents',
    summary:
        'Defaults for new agents. Each agent can still change them in its '
        'own composer.',
    icon: Icons.auto_awesome_outlined,
  ),
  SettingsSection(
    id: 'local',
    title: 'Local shell',
    summary: 'tmux for local shells.',
    icon: Icons.dns_outlined,
    available: _desktop,
  ),
  const SettingsSection(
    id: 'notifications',
    title: 'Notifications',
    summary: 'The keys servers send notifications with.',
    icon: Icons.notifications_none,
  ),
  const SettingsSection(
    id: 'security',
    title: 'Security',
    summary: 'PIN, biometrics and the idle lock.',
    icon: Icons.lock_outline,
  ),
  const SettingsSection(
    id: 'privacy',
    title: 'Privacy',
    summary: 'Telemetry and reporting a bug.',
    icon: Icons.shield_outlined,
  ),
  SettingsSection(
    id: 'updates',
    title: 'Updates',
    summary: 'Check for a newer build.',
    icon: Icons.file_download_outlined,
    available: _desktop,
  ),
  SettingsSection(
    id: 'developer',
    title: 'Developer',
    summary: 'The performance overlay of this dev build.',
    icon: Icons.speed_outlined,
    available: () => perfBuild,
  ),
  const SettingsSection(
    id: 'about',
    title: 'About',
    summary: 'Credits and licences.',
    icon: Icons.info_outline,
  ),
];

/// Every setting. A new one goes here and is wrapped in a [SettingAnchor] of
/// the same id.
final List<SettingEntry> settingsIndex = [
  const SettingEntry(
    'profiles.name',
    'Profile name',
    'profiles',
    help: 'shown in the profile switcher',
    keywords: ['rename', 'space'],
  ),
  const SettingEntry(
    'profiles.colour',
    'Profile colour',
    'profiles',
    help: 'its dot, its accents and the sidebar\'s tint',
    keywords: [
      'space colour',
      'color',
      'accent',
      'tint',
      'sidebar',
      'strength',
      'grain',
    ],
  ),
  const SettingEntry(
    'profiles.setup',
    'Set up Wren again',
    'profiles',
    help: 'the first start\'s questions, with today\'s answers filled in',
    keywords: ['setup', 'wizard', 'onboarding', 'welcome', 'first run'],
  ),
  SettingEntry(
    'profiles.import',
    'Import from Jeansh',
    'profiles',
    help: 'its profiles, machines, databases and settings, added to these',
    keywords: ['migrate', 'plist', 'transfer', 'move', 'machines', 'hosts'],
    available: _mac,
  ),
  const SettingEntry(
    'profiles.terminal_colours',
    'Terminal colours',
    'profiles',
    help: 'the colour theme of terminals',
    keywords: [
      'color',
      'colors',
      'follow profile',
      'theme',
      'scheme',
      'palette',
      'wren',
      'dracula',
      'nord',
      'gruvbox',
      'solarized',
      'catppuccin',
      'tokyo',
      'paper',
      'phosphor',
    ],
  ),
  SettingEntry(
    'sync.icloud',
    'Sync with iCloud',
    'sync',
    help: 'keep settings in sync through iCloud Drive',
    keywords: ['icloud', 'drive', 'sync', 'mac', 'cloud', 'passwords', 'keys'],
    available: _mac,
  ),
  SettingEntry(
    'sync.profiles',
    'Profiles',
    'sync',
    help: 'names, colours, looks and order',
    keywords: ['sync', 'profiles', 'colour', 'look', 'order'],
    available: _mac,
  ),
  SettingEntry(
    'sync.machines',
    'Machines',
    'sync',
    help: 'hosts and connection settings, without passwords or keys',
    keywords: ['sync', 'machines', 'hosts', 'servers', 'ssh'],
    available: _mac,
  ),
  SettingEntry(
    'sync.appearance',
    'Appearance and terminal',
    'sync',
    help:
        'theme, fonts, sizes, terminal colours, cursor, scrollback and tab '
        'layout',
    keywords: [
      'sync',
      'appearance',
      'theme',
      'terminal',
      'font',
      'tabs',
      'cursor',
    ],
    available: _mac,
  ),
  SettingEntry(
    'sync.shortcuts',
    'Keyboard shortcuts',
    'sync',
    help: 'key bar, link key and Enter sends',
    keywords: ['sync', 'keyboard', 'shortcuts', 'key bar', 'keys'],
    available: _mac,
  ),
  SettingEntry(
    'sync.databases',
    'Databases',
    'sync',
    help: 'connections and saved queries, without passwords',
    keywords: ['sync', 'databases', 'sql', 'mongo', 'queries'],
    available: _mac,
  ),
  SettingEntry(
    'sync.devices',
    'Devices',
    'sync',
    help: 'Macs syncing with this iCloud Drive folder',
    keywords: ['sync', 'devices', 'macs', 'remove', 'forget'],
    available: _mac,
  ),
  const SettingEntry(
    'theme.mode',
    'Theme',
    'theme',
    help: 'light, dark or the system\'s',
    keywords: ['light', 'dark', 'system', 'appearance', 'mode', 'night'],
  ),
  const SettingEntry(
    'theme.ui_size',
    'UI text size',
    'theme',
    help: 'the size of tabs, menus, dialogs and settings',
    keywords: ['font', 'zoom', 'scale', 'interface', 'chrome', 'bigger'],
  ),
  const SettingEntry(
    'theme.text_size',
    'Text size',
    'theme',
    help: 'the size of text in chat, the editor, diffs and the database grid',
    keywords: ['font', 'zoom', 'editor', 'chat', 'content', 'bigger'],
  ),
  const SettingEntry(
    'theme.reduce_transparency',
    'Reduce transparency',
    'theme',
    help: 'solid panels instead of tinted ones',
    keywords: ['glass', 'solid', 'tint', 'contrast', 'backdrop'],
  ),
  const SettingEntry(
    'terminal.content_size',
    'Terminal text size',
    'terminal',
    help: 'the size of the text in terminals',
    keywords: ['font', 'size', 'zoom', 'bigger'],
  ),
  const SettingEntry(
    'terminal.font',
    'Terminal font',
    'terminal',
    help: 'the typeface of the terminal, installed fonts too',
    keywords: [
      'monospace',
      'nerd',
      'typeface',
      'jetbrains',
      'fira',
      'cascadia',
      'ligatures',
    ],
  ),
  const SettingEntry(
    'theme.uiFont',
    'UI font',
    'theme',
    help: 'what the app\'s own words are drawn in',
    keywords: ['inter', 'sans', 'interface'],
  ),
  const SettingEntry(
    'terminal.ligatures',
    'Font ligatures',
    'terminal',
    help: 'draw -> and != as single glyphs',
    keywords: ['glyph', 'arrow', 'font', 'fira', 'jetbrains', 'cascadia'],
  ),
  const SettingEntry(
    'terminal.cursor',
    'Cursor style',
    'terminal',
    help: 'a block, a bar or an underline',
    keywords: ['caret', 'block', 'bar', 'underline', 'beam'],
  ),
  const SettingEntry(
    'terminal.scrollback',
    'Scrollback lines',
    'terminal',
    help: 'how many lines a terminal keeps to scroll back to',
    keywords: ['history', 'buffer', 'memory', 'scroll'],
  ),
  const SettingEntry(
    'terminal.clipboard',
    'Programs may copy to the clipboard',
    'terminal',
    help: 'whether a program on the host can put text on the clipboard',
    keywords: ['osc 52', 'yank', 'copy', 'paste', 'ask', 'never'],
  ),
  SettingEntry(
    'terminal.copy_select',
    'Copy on select',
    'terminal',
    help:
        'text selected with the mouse in a terminal or an agent conversation '
        'goes to the clipboard',
    keywords: ['mouse', 'selection', 'clipboard', 'agent', 'chat'],
    available: _desktop,
  ),
  SettingEntry(
    'terminal.jeansh_command',
    'Add the jeansh command to this computer',
    'terminal',
    help: 'jeansh <file> in a terminal opens that file in a tab',
    keywords: ['open', 'file', 'cli', 'path', 'local bin', 'command'],
    available: _notWindows,
  ),
  const SettingEntry(
    'keyboard.keybar',
    'Key bar',
    'keyboard',
    help: 'the keys above the keyboard in a terminal, and their order',
    keywords: ['keys', 'toolbar', 'arrows', 'ctrl', 'esc', 'tab', 'custom'],
  ),
  SettingEntry(
    'keyboard.link_modifier',
    'Open links with',
    'keyboard',
    help: 'the key held with a click to open a link in the terminal',
    keywords: ['cmd', 'ctrl', 'alt', 'click', 'url', 'hyperlink', 'modifier'],
    available: _twoLinkKeys,
  ),
  const SettingEntry(
    'keyboard.ask_closing',
    'Ask before closing',
    'keyboard',
    help: 'asks first when a pane, tab or window is closed from the keyboard',
    keywords: ['confirm', 'close', 'quit', 'shortcut', 'accident'],
  ),
  const SettingEntry(
    'tmux.closing',
    'Closing a tmux tab',
    'tmux',
    help: 'end the session or keep it running on the host',
    keywords: [
      'tmux',
      'detach',
      'keep running',
      'session',
      'sessions',
      'close',
      'resume',
    ],
  ),
  const SettingEntry(
    'tmux.reminder',
    'Remind me when a computer has more than',
    'tmux',
    help: 'say so once after connecting when many sessions run',
    keywords: ['tmux', 'reminder', 'limit', 'sessions', 'session', 'count'],
  ),
  const SettingEntry(
    'tabs.position',
    'Tab layout',
    'tabs',
    help: 'tabs along the top or listed in the sidebar',
    keywords: [
      'horizontal',
      'vertical',
      'position',
      'top',
      'left',
      'side',
      'sidebar',
      'strip',
    ],
  ),
  const SettingEntry(
    'tabs.duplicate',
    'Duplicate tab',
    'tabs',
    help: 'open the same folder and run the program again, or an empty shell',
    keywords: ['duplicate', 'copy', 'folder', 'pwd', 'program', 'run', 'empty'],
  ),
  const SettingEntry(
    'tabs.duplicate_trust',
    'Trusted to run again',
    'tabs',
    help: 'programs and hosts Duplicate session runs without asking',
    keywords: ['duplicate', 'trust', 'forget', 'remove', 'program', 'host'],
  ),
  const SettingEntry(
    'git.panel',
    'Open the git panel as',
    'git',
    help: 'a tab beside the shell or a drawer over the terminal',
    keywords: ['tab', 'drawer', 'repository', 'diff', 'commit'],
  ),
  const SettingEntry(
    'database.ai_access',
    'AI database access',
    'database',
    help: 'whether an agent may ask to use a database, or never',
    keywords: ['agent', 'ask', 'never', 'claude', 'permission', 'host'],
  ),
  const SettingEntry(
    'database.biometrics',
    'Biometrics for safe mode',
    'database',
    help: 'ask the device\'s fingerprint or face before a protected command',
    keywords: [
      'safe mode',
      'fingerprint',
      'face id',
      'touch id',
      'hello',
      'biometric',
      'confirm',
      'read-only',
      'production',
    ],
  ),
  const SettingEntry(
    'chat.send',
    'Send a message with',
    'chat',
    help: 'Enter or the chord sends, the other makes a new line',
    keywords: ['enter', 'ctrl', 'cmd', 'newline', 'shift', 'submit', 'claude'],
  ),
  const SettingEntry(
    'dictation.engine',
    'Speech engine',
    'dictation',
    help: 'where speech is turned into text',
    keywords: ['voice', 'mic', 'microphone', 'speak', 'audio', 'dictate'],
  ),
  const SettingEntry(
    'agents.model',
    'Default model',
    'agents',
    help:
        'the model and effort a new agent starts with, unless the launcher'
        ' says otherwise',
    keywords: [
      'opus',
      'sonnet',
      'fable',
      'haiku',
      'effort',
      'thinking',
      'agent',
      'launcher',
    ],
  ),
  const SettingEntry(
    'agents.permission',
    'Default permission mode',
    'agents',
    help: 'Manual, Accept edits, Plan, Auto or Bypass for a new agent',
    keywords: ['manual', 'accept edits', 'plan', 'auto', 'bypass', 'agent'],
  ),
  const SettingEntry(
    'agents.idle',
    'Sleep when idle for',
    'agents',
    help: '5, 15, 30 or 60 minutes, or never: when an idle agent is put away',
    keywords: ['sleep', 'idle', 'never', 'timeout', 'agent', 'wake'],
  ),
  const SettingEntry(
    'agents.limit',
    'Continue when the usage limit resets',
    'agents',
    help: 'on each host, agents go on by themselves after the plan\'s limit',
    keywords: ['limit', 'usage', 'reset', 'continue', 'quota', 'agent'],
  ),
  const SettingEntry(
    'agents.providers',
    'API providers',
    'agents',
    help:
        'custom Anthropic-compatible API endpoints stored on each host with '
        '0600 API keys',
    keywords: [
      'api',
      'provider',
      'providers',
      'anthropic',
      'base url',
      'proxy',
      'endpoint',
      'key',
      'custom',
      'claude',
    ],
  ),
  const SettingEntry(
    'agents.notify',
    'Notify when an agent needs you',
    'agents',
    help: 'Permission requests and questions',
    keywords: ['notify', 'notification', 'permission', 'question', 'agent'],
  ),
  const SettingEntry(
    'agents.hooks',
    'Hooks per host',
    'agents',
    help: 'the wake hook in Claude Code\'s settings file on each host',
    keywords: ['hook', 'hooks', 'wake', 'settings.json', 'install', 'remove'],
  ),
  const SettingEntry(
    'agents.daemon',
    'Host daemon',
    'agents',
    help:
        'persistent jeansh-agent daemon status, active transport, restart and '
        'OS service',
    keywords: [
      'daemon',
      'grpc',
      'legacy',
      'transport',
      'restart',
      'launchagent',
      'systemd',
      'service',
      'background',
      'socket',
    ],
  ),
  SettingEntry(
    'local.tmux',
    'Use tmux in the Local shell',
    'local',
    help: 'panes split and sessions outlive the app where tmux is found',
    keywords: [
      'tmux',
      'detach',
      'session',
      'sessions',
      'multiplexer',
      'panes',
      'wsl',
    ],
    available: _desktop,
  ),
  SettingEntry(
    'local.tmux_path',
    'tmux binary',
    'local',
    help: 'the tmux to run, found by itself when empty',
    keywords: ['tmux', 'path', 'homebrew', 'executable'],
    available: _notWindows,
  ),
  const SettingEntry(
    'notifications.reset',
    'Reset notification keys',
    'notifications',
    help: 'revoke every host\'s relay key',
    keywords: ['push', 'relay', 'revoke', 'fcm', 'key', 'servers'],
  ),
  const SettingEntry(
    'security.app_lock',
    'App lock',
    'security',
    help: 'ask for a PIN or password to open $appName',
    keywords: [
      'lock',
      'biometric',
      'biometrics',
      'fingerprint',
      'face',
      'pin',
      'password',
      'idle',
      'screenshot',
      'app switcher',
    ],
  ),
  const SettingEntry(
    'privacy.telemetry',
    'Telemetry',
    'privacy',
    help: 'a daily count and crash reports, nothing about your hosts',
    keywords: ['analytics', 'crash', 'sentry', 'data', 'usage', 'tracking'],
  ),
  const SettingEntry(
    'privacy.report_bug',
    'Report a bug',
    'privacy',
    help: 'open an issue on GitHub or send one anonymously',
    keywords: ['issue', 'github', 'feedback', 'problem', 'support'],
  ),
  SettingEntry(
    'updates.check',
    'Check for updates',
    'updates',
    help: 'look for a newer build and install it',
    keywords: ['upgrade', 'version', 'release', 'download', 'restart'],
    available: _desktop,
  ),
  SettingEntry(
    'developer.perf_overlay',
    'Performance overlay',
    'developer',
    help: 'frames, memory and processor use in a corner',
    keywords: ['perf', 'fps', 'cpu', 'memory', 'frames', 'slow'],
    available: () => perfBuild,
  ),
  const SettingEntry(
    'about.termul',
    'Design based on termul by Iyan Qalbi',
    'about',
    help: 'the kit this look is built from',
    keywords: ['credit', 'author', 'design', 'github'],
  ),
  const SettingEntry(
    'about.author',
    'Iyan Qalbi on GitHub',
    'about',
    help: 'the author of termul',
    keywords: ['credit', 'author', 'github'],
  ),
  const SettingEntry(
    'about.licences',
    'Open-source licences',
    'about',
    help: 'the licence of every package and font $appName ships',
    keywords: ['license', 'licenses', 'legal', 'packages', 'oss'],
  ),
];

/// The sections this platform has.
List<SettingsSection> availableSections() => [
  for (final s in settingsSections)
    if (s.available()) s,
];

SettingsSection? settingsSectionById(String id) {
  for (final s in settingsSections) {
    if (s.id == id) return s;
  }
  return null;
}

SettingEntry? settingEntryById(String id) {
  for (final e in settingsIndex) {
    if (e.id == id) return e;
  }
  return null;
}

/// Whether the setting is on this platform: what its widget checks, so the
/// page and the index never disagree.
bool settingAvailable(String id) =>
    (settingEntryById(id) ?? (throw ArgumentError('no setting $id')))
        .available();

/// The settings that match [query], best first: every word typed must be in
/// the setting's label, its help, its section's name or a keyword; a word at
/// the start of the label ranks above one inside it, above one in a keyword,
/// above the rest. Nothing typed matches nothing.
List<SettingEntry> searchSettings(String query) {
  final words = query
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return const [];
  final scored = <(int, int, SettingEntry)>[];
  for (var i = 0; i < settingsIndex.length; i++) {
    final e = settingsIndex[i];
    final section = settingsSectionById(e.sectionId);
    if (!e.available() || section == null || !section.available()) continue;
    final label = e.label.toLowerCase();
    final keys = e.keywords.map((k) => k.toLowerCase()).toList();
    final help = e.help.toLowerCase();
    final sectionName = section.title.toLowerCase();
    var total = 0;
    var ok = true;
    for (final w in words) {
      final int score;
      if (label.startsWith(w) || label.contains(' $w')) {
        score = 0;
      } else if (label.contains(w)) {
        score = 1;
      } else if (keys.any((k) => k.contains(w))) {
        score = 2;
      } else if (sectionName.contains(w)) {
        score = 3;
      } else if (help.contains(w)) {
        score = 4;
      } else {
        ok = false;
        break;
      }
      total += score;
    }
    if (ok) scored.add((total, i, e));
  }
  scored.sort((a, b) {
    final c = a.$1.compareTo(b.$1);
    return c != 0 ? c : a.$2.compareTo(b.$2);
  });
  return [for (final s in scored) s.$3];
}

/// The last section opened in Settings, kept for the next time. `main` reads
/// the saved one in.
class SettingsSectionSetting extends ValueNotifier<String?> {
  SettingsSectionSetting() : super(null);

  static const _key = 'sshbox.settings.section';

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    value = prefs.getString(_key);
  }

  Future<void> choose(String id) async {
    value = id;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, id);
  }
}

/// The app's one.
final settingsSection = SettingsSectionSetting();

/// Where each [SettingAnchor] is, so a search result can scroll to its
/// setting and light it for a moment.
class SettingsAnchors {
  final Map<String, GlobalKey> _keys = {};
  final ValueNotifier<String?> highlighted = ValueNotifier(null);

  /// The settings the search in the field found: lit while it is there.
  final ValueNotifier<Set<String>> matches = ValueNotifier(const {});

  /// What is typed in the field, to pick out in a setting's name.
  final ValueNotifier<String> query = ValueNotifier('');
  Timer? _timer;
  bool _disposed = false;

  GlobalKey keyFor(String id) => _keys.putIfAbsent(id, GlobalKey.new);

  /// Scrolls to [id] once it is on screen, which may be a frame or two after
  /// its section was picked, and lights it for a moment.
  void reveal(String id, {int tries = 0}) {
    if (_disposed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      final context = _keys[id]?.currentContext;
      if (context != null && context.mounted) {
        Scrollable.ensureVisible(
          context,
          alignment: 0.1,
          duration: const Duration(milliseconds: 200),
        );
        highlighted.value = id;
        _timer?.cancel();
        _timer = Timer(const Duration(milliseconds: 1600), () {
          if (!_disposed && highlighted.value == id) highlighted.value = null;
        });
      } else if (tries < 12) {
        reveal(id, tries: tries + 1);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    highlighted.dispose();
    matches.dispose();
    query.dispose();
  }
}

class SettingsScope extends InheritedWidget {
  const SettingsScope({
    super.key,
    required this.anchors,
    this.wide = true,
    required super.child,
  });

  final SettingsAnchors anchors;

  /// Whether the page is wide: rows with hairlines rather than cards.
  final bool wide;

  static SettingsScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsScope>();

  static SettingsAnchors? maybeOf(BuildContext context) => of(context)?.anchors;

  @override
  bool updateShouldNotify(SettingsScope old) =>
      anchors != old.anchors || wide != old.wide;
}

/// Marks one setting in the page: the place a search result scrolls to and
/// lights. [id] must be in [settingsIndex].
class SettingAnchor extends StatelessWidget {
  const SettingAnchor({super.key, required this.id, required this.child})
    : assert(id != '');

  final String id;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    assert(
      settingEntryById(id) != null,
      'SettingAnchor "$id" is not in settingsIndex',
    );
    final anchors = SettingsScope.maybeOf(context);
    if (anchors == null) return child;
    final p = TermulThemeData.of(context).palette;
    return KeyedSubtree(
      key: anchors.keyFor(id),
      child: ListenableBuilder(
        listenable: Listenable.merge([anchors.highlighted, anchors.matches]),
        builder: (context, child) => AnimatedContainer(
          key: ValueKey('setting-highlight:$id'),
          duration: const Duration(milliseconds: 200),
          decoration: BoxDecoration(
            color:
                anchors.highlighted.value == id ||
                    anchors.matches.value.contains(id)
                ? p.selection
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: child,
        ),
        child: child,
      ),
    );
  }
}
