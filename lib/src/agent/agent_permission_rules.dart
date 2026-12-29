/// The allow rules behind "Allow once & retry" and "Allow always" in Agent mode:
/// which scope a rule is added to, which rule a call gets, and how a refused
/// call is told from one that merely failed.
library;

import 'dart:convert';

/// How long an Allow given to a call lasts.
enum AllowScope {
  /// This call, this time. Adds no rule.
  once,

  /// Every such call by this agent until it is stopped: Claude's
  /// `session` destination.
  session,

  /// Every such call by any agent in the project folder: Claude's
  /// `localSettings` destination, `.claude/settings.local.json` on the host.
  project;

  /// The `destination` of the update a rule goes in, or null for [once].
  String? get destination => switch (this) {
    AllowScope.once => null,
    AllowScope.session => 'session',
    AllowScope.project => 'localSettings',
  };

  String get label => switch (this) {
    AllowScope.once => 'Allow once',
    AllowScope.session => 'For this agent',
    AllowScope.project => 'Always for this project',
  };
}

/// One permission rule: a tool, and what of it, as Claude writes it in
/// settings: `Bash(go test:*)`, `Edit(//tmp/x.txt)`, `WebSearch`.
class PermissionRule {
  const PermissionRule(this.toolName, [this.content]);

  final String toolName;
  final String? content;

  String get text => content == null ? toolName : '$toolName($content)';

  Map<String, Object?> toJson() => {
    'toolName': toolName,
    if (content != null) 'ruleContent': content,
  };

  @override
  bool operator ==(Object other) =>
      other is PermissionRule &&
      other.toolName == toolName &&
      other.content == content;

  @override
  int get hashCode => Object.hash(toolName, content);
}

String? _str(Map<String, dynamic> input, String key) {
  final v = input[key];
  return v is String && v.trim().isNotEmpty ? v.trim() : null;
}

bool _plain(String s) => !s.contains(RegExp(r'[\x00-\x1f\x7f]'));

/// The narrowest rule that allows [tool] called with [input]: the exact
/// command for Bash (its first words, with a prefix match, when it spans
/// lines), the file for the edit and read tools, the site for WebFetch, and
/// the tool alone where nothing narrower is known. It is what the person is
/// shown before it is added, whenever Claude suggested none of its own.
PermissionRule narrowestRule(String tool, Map<String, dynamic> input) {
  switch (tool) {
    case 'Bash':
      final cmd = _str(input, 'command');
      if (cmd == null) return const PermissionRule('Bash');
      if (_plain(cmd) && cmd.length <= 300) return PermissionRule('Bash', cmd);
      final words = cmd
          .split(RegExp(r'\s+'))
          .where((w) => w.isNotEmpty && _plain(w) && w.length <= 80)
          .take(2);
      if (words.isEmpty) return const PermissionRule('Bash');
      return PermissionRule('Bash', '${words.join(' ')}:*');
    case 'Edit' || 'Write' || 'MultiEdit' || 'NotebookEdit':
      final path = _str(input, 'file_path') ?? _str(input, 'notebook_path');
      if (path == null || !_plain(path)) return const PermissionRule('Edit');
      return PermissionRule('Edit', _filePattern(path));
    case 'Read':
      final path = _str(input, 'file_path');
      if (path == null || !_plain(path)) return const PermissionRule('Read');
      return PermissionRule('Read', _filePattern(path));
    case 'WebFetch':
      final host = Uri.tryParse(_str(input, 'url') ?? '')?.host;
      if (host == null || host.isEmpty) return const PermissionRule('WebFetch');
      return PermissionRule('WebFetch', 'domain:$host');
  }
  return PermissionRule(tool);
}

/// Claude's file rules read a path starting with one slash as relative to the
/// project, and with two as from the filesystem's root.
String _filePattern(String path) => path.startsWith('/') ? '/$path' : path;

/// What makes two calls "the same call" when an Allow given for one is to
/// let the next one through: the command, the file or the address, and for
/// any other tool its whole input but the description Claude writes anew
/// each time.
String callKey(String tool, Map<String, dynamic> input) {
  String? pick(List<String> keys) {
    for (final k in keys) {
      final v = input[k];
      if (v is String && v.isNotEmpty) return v;
    }
    return null;
  }

  final one = switch (tool) {
    'Bash' => pick(['command']),
    'Edit' || 'Write' || 'MultiEdit' || 'Read' => pick(['file_path']),
    'NotebookEdit' => pick(['notebook_path']),
    'WebFetch' => pick(['url']),
    _ => null,
  };
  if (one != null) return '$tool\u0000$one';
  final rest = {
    for (final k in (input.keys.toList()..sort()))
      if (k != 'description') k: input[k],
  };
  return '$tool\u0000${_canon(rest)}';
}

String _canon(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => '$k').toList()..sort();
    return '{${keys.map((k) => '$k:${_canon(v[k])}').join(',')}}';
  }
  if (v is List) return '[${v.map(_canon).join(',')}]';
  return '$v';
}

/// Claude's own suggestions of allow rules, from a request's
/// `permission_suggestions`: only `addRules` updates that allow, nothing that
/// changes the mode or adds a folder, whatever else it suggests. A rule keeps
/// its tool name and content and nothing more.
List<Map<String, dynamic>> allowSuggestions(Object? raw) {
  if (raw is! List) return const [];
  final out = <Map<String, dynamic>>[];
  for (final u in raw) {
    if (u is! Map || u['type'] != 'addRules' || u['behavior'] != 'allow') {
      continue;
    }
    final rules = u['rules'];
    if (rules is! List) continue;
    final clean = <Map<String, Object?>>[];
    for (final r in rules) {
      if (r is! Map) continue;
      final name = r['toolName'];
      final content = r['ruleContent'];
      if (name is! String || name.isEmpty || !_plain(name)) continue;
      if (content != null && (content is! String || !_plain(content))) {
        continue;
      }
      clean.add({
        'toolName': name,
        if (content is String) 'ruleContent': content,
      });
    }
    if (clean.isNotEmpty) out.add({'rules': clean});
  }
  return out;
}

/// The rules the suggestions in [suggestions] hold, or [fallback] alone when
/// there are none.
List<PermissionRule> rulesOf(
  List<Map<String, dynamic>> suggestions,
  PermissionRule fallback,
) {
  final rules = [
    for (final u in suggestions)
      for (final r in (u['rules'] as List))
        PermissionRule(
          (r as Map)['toolName'] as String,
          r['ruleContent'] as String?,
        ),
  ];
  return rules.isEmpty ? [fallback] : rules;
}

/// The `updatedPermissions` that add [rules] as allow rules in [scope], or
/// null for [AllowScope.once].
List<Map<String, Object?>>? updatesFor(
  List<PermissionRule> rules,
  AllowScope scope,
) {
  final dest = scope.destination;
  if (dest == null) return null;
  return [
    {
      'type': 'addRules',
      'rules': [for (final r in rules) r.toJson()],
      'behavior': 'allow',
      'destination': dest,
    },
  ];
}

/// Whether a failed tool result is a refusal: the user's Deny, a permission
/// rule, or Auto mode's classifier, rather than an error of the tool itself
/// (a shell's own "Permission denied" is not one).
bool looksDenied(String result) {
  final t = result.toLowerCase();
  return t.contains("doesn't want to proceed") ||
      t.contains('the user denied') ||
      t.contains('auto mode') &&
          (t.contains('denied') || t.contains('block')) ||
      t.contains('permission') &&
          (t.contains('has been denied') ||
              t.contains('was denied') ||
              t.contains('denied by'));
}

/// The head of a refused call's row, from what Claude was told: who refused.
String refusedBy(String result) {
  final t = result.toLowerCase();
  if (t.contains('the user denied') || t.contains("doesn't want to proceed")) {
    return 'Denied by you';
  }
  return t.contains('auto mode')
      ? 'Blocked by Auto mode'
      : 'Blocked by a permission rule';
}

/// What would draw as nothing, or reorder what is around it: controls but tab
/// and newline, zero-width and direction marks, and the invisible tags.
final _unseen = RegExp(
  r'[\u0000-\u0008\u000B-\u001F\u007F-\u009F\u00AD\u034F\u061C\u115F\u1160'
  r'\u17B4\u17B5\u180B-\u180F\u200B-\u200F\u2028-\u202E\u2060-\u206F\u3164'
  r'\uFE00-\uFE0E\uFEFF\uFFA0\uFFF0-\uFFFB\u{E0000}-\u{E01EF}]',
  unicode: true,
);

/// [s] with all of those written out, so what is read is what is there.
String visibleText(String s) => s.replaceAllMapped(
  _unseen,
  (m) => '\\u{${m[0]!.runes.first.toRadixString(16).toUpperCase()}}',
);

/// [visibleText] on one line.
String visibleLine(String s) => visibleText(s).replaceAll('\n', ' ⏎ ');

/// What a call of [tool] would do, as its card shows it: [runs] is the command,
/// the plan or the whole input, never a description in their place; [said] is
/// the description; [notes] a command's other settings.
({String runs, String said, String notes, bool unsandboxed}) askedOf(
  String tool,
  Map<String, dynamic> input,
) {
  String text(Object? v) {
    if (v is String) return v;
    try {
      return const JsonEncoder.withIndent('  ').convert(v);
    } catch (_) {
      return '$v';
    }
  }

  final rest = {...input};
  final said = rest['description'] is String
      ? rest.remove('description') as String
      : '';
  final off = rest.remove('dangerouslyDisableSandbox');
  final head = switch (tool) {
    'Bash' => 'command',
    'ExitPlanMode' => 'plan',
    _ => null,
  };
  final main = rest[head] is String ? rest.remove(head) as String : null;
  final others = [
    for (final e in rest.entries) '${e.key}: ${text(e.value)}',
  ].join('\n');
  // A plan's other keys are read with it; a command's are not part of it.
  final apart = tool == 'Bash' && main != null;
  return (
    runs: visibleText(
      main == null
          ? others
          : apart || others.isEmpty
          ? main
          : '$main\n\n$others',
    ),
    said: visibleText(said.trim()),
    notes: apart ? visibleText(others) : '',
    unsandboxed: off != null && off != false && off != 'false',
  );
}
