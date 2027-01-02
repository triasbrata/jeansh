/// The allow rules behind "Allow once" and "Allow always" in Agent mode:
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

/// Whether Auto mode checks a call although [rule] allows it: Claude drops an
/// allow rule that wide before Auto mode reads it (measured on 2.1.358).
bool autoModeChecks(PermissionRule rule) {
  final content = rule.content;
  switch (rule.toolName) {
    case 'Agent' || 'Task':
      return true;
    case 'Edit' || 'Write':
      return content?.contains('/.claude/') ?? false;
    case 'Bash':
      if (content == null) return true;
      if (!content.contains('*')) return false;
      final words = content
          .substring(0, content.indexOf('*'))
          .replaceFirst(RegExp(r':$'), '')
          .trim()
          .split(RegExp(r'\s+'));
      if (words.first.isEmpty || words.first == 'sudo') return true;
      if (words.length == 2 &&
          words.last == 'run' &&
          const {'npm', 'bun', 'yarn', 'pnpm'}.contains(words.first)) {
        return true;
      }
      // An interpreter with nothing named to run but its flags.
      return _runners.contains(words.first) &&
          words.skip(1).every((w) => w.startsWith('-'));
  }
  return false;
}

const _runners = {
  'python', 'python3', 'node', 'ruby', 'perl', 'php', 'sh', 'bash', 'zsh', //
  'deno', 'bun', 'ssh', 'env', 'xargs', 'eval', 'exec', 'npx', 'bunx', 'lua',
  'tsx', 'osascript', 'nohup', 'time', 'timeout',
};

String? _str(Map<String, dynamic> input, String key) {
  final v = input[key];
  return v is String && v.trim().isNotEmpty ? v.trim() : null;
}

bool _plain(String s) => !s.contains(RegExp(r'[\x00-\x1f\x7f]'));

/// The narrowest rule that allows [tool] called with [input]: the exact
/// command for Bash, the file for the edit and read tools. Null where a rule
/// would allow more than the call, which is never widened here: a command
/// that reads as a pattern, spans lines or is too long to name whole, a path
/// that is not one file, and every other tool, whose rule is the whole tool
/// or a whole site. It is what the person is shown before it is added,
/// whenever Claude suggested none of its own.
PermissionRule? narrowestRule(String tool, Map<String, dynamic> input) {
  switch (tool) {
    case 'Bash':
      final cmd = _str(input, 'command');
      if (cmd == null || !_plain(cmd) || cmd.length > 300) return null;
      // Claude reads a `*` as "anything".
      return cmd.contains('*') ? null : PermissionRule('Bash', cmd);
    case 'Edit' || 'Write' || 'MultiEdit' || 'NotebookEdit':
      final path = _oneFile(input['file_path'] ?? input['notebook_path']);
      return path == null ? null : PermissionRule('Edit', path);
    case 'Read':
      final path = _oneFile(input['file_path']);
      return path == null ? null : PermissionRule('Read', path);
  }
  return null;
}

/// [path] as a file rule that names that one file, or null: Claude reads the
/// rule as a gitignore pattern, so `*`, `?` and `[` match other files, a path
/// with no folder the same name everywhere, and a folder all that is in it.
/// One slash at the start means the project's folder to it, two the
/// filesystem's root.
String? _oneFile(Object? path) {
  if (path is! String || !_plain(path) || path != path.trim()) return null;
  if (path.contains(RegExp(r'[*?\[]')) || path.endsWith('/')) return null;
  if (RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path)) return path;
  if (path.contains(r'\')) return null;
  if (path.startsWith('/')) return '/$path';
  return path.startsWith('~/') ? path : null;
}

/// What the menu says of a file's rule, which allows more than the call that
/// was asked about: the file's later changes, or reads, too. Null unless
/// [rules] are one rule that names one file.
String? fileRuleNote(List<PermissionRule> rules) {
  if (rules.length != 1) return null;
  final PermissionRule(:toolName, :content) = rules.single;
  final later = switch (toolName) {
    'Edit' => 'changes',
    'Read' => 'reads',
    _ => null,
  };
  if (later == null ||
      content == null ||
      content.contains(RegExp(r'[*?\[]')) ||
      content.endsWith('/') ||
      !content.startsWith(RegExp(r'/|~/|[A-Za-z]:[\\/]'))) {
    return null;
  }
  return 'Also allows later $later of this file.';
}

/// What makes two calls "the same call" when an Allow given for one is to
/// let the next one through unasked: the tool and its whole input, less the
/// description Claude writes anew for a command.
String callKey(String tool, Map<String, dynamic> input) =>
    '$tool\u0000${jsonEncode(_sorted({for (final e in input.entries)
      if (tool != 'Bash' || e.key != 'description') e.key: e.value}))}';

Object? _sorted(Object? v) => switch (v) {
  Map() => {
    for (final k in v.keys.map((k) => '$k').toList()..sort()) k: _sorted(v[k]),
  },
  List() => [for (final x in v) _sorted(x)],
  _ => v,
};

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

/// Whether [rule] may be offered. A content of `*` alone allows nothing in a
/// running Claude and, read again from text (`Bash(*)`), the whole tool.
bool _offered(PermissionRule rule) => rule.content != '*';

/// The rules the suggestions in [suggestions] hold, or [fallback] alone when
/// there are none; none at all where no rule may be offered.
List<PermissionRule> rulesOf(
  List<Map<String, dynamic>> suggestions,
  PermissionRule? fallback,
) {
  final rules = [
    for (final u in suggestions)
      for (final r in (u['rules'] as List))
        PermissionRule(
          (r as Map)['toolName'] as String,
          r['ruleContent'] as String?,
        ),
  ];
  final offered = rules.where(_offered).toList();
  return offered.isEmpty ? [?fallback].where(_offered).toList() : offered;
}

/// The `updatedPermissions` that add [rules] as allow rules in [scope], or
/// null for [AllowScope.once] and for no rules.
List<Map<String, Object?>>? updatesFor(
  List<PermissionRule> rules,
  AllowScope scope,
) {
  final dest = scope.destination;
  if (dest == null || rules.isEmpty) return null;
  return [
    {
      'type': 'addRules',
      'rules': [for (final r in rules) r.toJson()],
      'behavior': 'allow',
      'destination': dest,
    },
  ];
}

/// Structured permission verdict carried by Claude Code 2.1.358+ (and
/// jeansh-agent's own HTTP/ACP backends) in a `user` event's
/// `tool_result_meta` array for [toolUseId].
///
/// Command stdout/stderr cannot write this field. Returns:
/// - `true` when the CLI/relay explicitly refused the call
///   (`permission_decision.decision == 'reject'` or
///   `non_execution_kind == 'permission-rule'`).
/// - `false` when the CLI/relay explicitly reported a non-refusal verdict
///   (`permission_decision.decision == 'accept'`, or `call_ended` such as
///   `target_unavailable` for a disabled tool).
/// - `null` when [ev] carries no `tool_result_meta` verdict for [toolUseId]
///   (e.g. older Claude Code CLIs or transcripts read from disk).
bool? toolResultMetaDenied(Map<String, dynamic> ev, String toolUseId) {
  final raw = ev['tool_result_meta'];
  if (raw is! List) return null;
  for (final item in raw) {
    if (item is! Map || item['id'] != toolUseId) continue;
    final decision = item['permission_decision'];
    if (decision is Map) {
      final d = decision['decision'];
      if (d == 'reject') return true;
      if (d == 'accept') return false;
    }
    if (item['non_execution_kind'] == 'permission-rule') return true;
    if (item['call_ended'] != null) return false;
    return null;
  }
  return null;
}

/// Text fallback for whether a failed tool result is a refusal: the user's
/// Deny, a permission rule, or Auto mode's classifier, rather than an error of
/// the tool itself (a shell's own "Permission denied" is not one).
///
/// Only used when neither this device's deny record, a CLI/relay denial event,
/// nor [toolResultMetaDenied] gives an authoritative verdict.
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

/// Claude Code's own safety check refused the call, which no allow rule lifts
/// (seen: the rule added, and the retry refused again).
bool safetyRefused(String result) =>
    result.toLowerCase().contains('built-in claude code safety check');

/// The head of a refused call's row, from what Claude was told: who refused.
String refusedBy(String result) {
  final t = result.toLowerCase();
  if (t.contains('the user denied') || t.contains("doesn't want to proceed")) {
    return 'Denied by you';
  }
  if (safetyRefused(result)) return 'Blocked by a safety check';
  return t.contains('auto mode')
      ? 'Blocked by Auto mode'
      : 'Blocked by a permission rule';
}

/// What would draw as nothing or blank, or reorder what is around it, by
/// Unicode's own properties: controls, format characters, line and paragraph
/// separators, spaces, and what is ignored by default. Tab, newline, the plain
/// space and the emoji selector U+FE0F stay. No property names the blank
/// braille pattern U+2800, so it alone is named.
final _unseen = RegExp(
  r'(?![\t\n \uFE0F])'
  r'[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Zs}\p{Default_Ignorable_Code_Point}\u2800]',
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
  final others = [for (final e in rest.entries) '${e.key}: ${text(e.value)}']
      .join('\n');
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
