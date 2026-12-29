import 'dart:convert';

import 'package:flutter/material.dart';

import '../../agent/agent_permission_rules.dart';
import '../../chat/claude_chat.dart';
import '../tui.dart';
import 'allow_scope_menu.dart';

/// Claude asks to use a tool: Allow (with its scopes), Deny or a few words of
/// why not, answered from any device. Once answered, here or elsewhere, it is
/// one line saying what became of it.
class PermissionCard extends StatefulWidget {
  const PermissionCard({
    super.key,
    required this.request,
    required this.onAllow,
    required this.onDeny,
    this.onAllowScope,
    this.onTell,
    this.rules = const [],
    this.project = 'this project',
    this.allowFocus,
    this.onShown,
    this.onTelling,
  });

  final ChatPermissionRequest request;
  final VoidCallback onAllow;
  final VoidCallback onDeny;

  /// Allow with a scope beyond this call. Null leaves Allow without its arrow.
  final void Function(AllowScope scope)? onAllowScope;

  /// Deny with the person's words as the reason; false when it was not sent,
  /// and the words stay. Null leaves "Tell Claude…" out.
  final bool Function(String words)? onTell;

  /// What those scopes would add, shown in the menu.
  final List<PermissionRule> rules;

  /// The project's name, in the menu and the answered line.
  final String project;

  /// Allow's node, for a caller that puts the focus there.
  final FocusNode? allowFocus;

  /// The card has been drawn while it waits.
  final VoidCallback? onShown;

  /// "Tell Claude…" was opened or closed.
  final ValueChanged<bool>? onTelling;

  /// What the card says it would run: the whole command, else the one line a
  /// tool row would show.
  static String command(ChatToolRun run) {
    final c = run.input['command'];
    final s = run.name == 'Bash' && c is String ? c : run.summary;
    return s.length > 2000 ? '${s.substring(0, 2000)}…' : s;
  }

  @override
  State<PermissionCard> createState() => _PermissionCardState();
}

class _PermissionCardState extends State<PermissionCard>
    with AutomaticKeepAliveClientMixin {
  /// "Tell Claude…" is open. Kept while the card scrolls off, words and all.
  TextEditingController? _tell;

  @override
  bool get wantKeepAlive => _tell != null;

  @override
  void initState() {
    super.initState();
    if (widget.request.pending) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onShown?.call();
      });
    }
  }

  @override
  void dispose() {
    _tell?.dispose();
    super.dispose();
  }

  void _toggleTell() {
    final open = _tell;
    setState(() => _tell = open == null ? TextEditingController() : null);
    // Let go once the field is off the tree.
    WidgetsBinding.instance.addPostFrameCallback((_) => open?.dispose());
    updateKeepAlive();
    widget.onTelling?.call(open == null);
  }

  /// The call's whole input, when the command line is not all of it.
  String? get _details {
    final input = widget.request.input;
    final shown = widget.request.tool == 'Bash'
        ? const {'command', 'description'}
        : const <String>{};
    if (input.keys.every(shown.contains)) return null;
    try {
      final j = const JsonEncoder.withIndent('  ').convert(input);
      return j.length > 1200 ? '${j.substring(0, 1200)}…' : j;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final r = widget.request;
    final run = ChatToolRun(id: '', name: r.tool, input: r.input);
    final command = PermissionCard.command(run);
    final call = '${r.tool}(${run.summary})';
    return KeyedSubtree(
      key: ValueKey('permission-${r.requestId}'),
      child: switch (r.state) {
        PermissionState.pending => TuiAskCard(
          tool: r.tool,
          command: command,
          details: _details,
          onAllow: widget.onAllow,
          onDeny: widget.onDeny,
          allowFocus: widget.allowFocus,
          moreKey: ValueKey('allow-menu-${r.requestId}'),
          onMore: widget.onAllowScope == null
              ? null
              : (anchor) async {
                  final scope = await pickAllowScope(
                    anchor,
                    rules: widget.rules,
                    project: widget.project,
                    withOnce: true,
                  );
                  // It may have been answered while the menu was open.
                  if (scope == null || !mounted || !r.pending) return;
                  widget.onAllowScope!(scope);
                },
          tell: _tell,
          onTellToggle: _toggleTell,
          onTell: widget.onTell == null
              ? null
              : (words) {
                  final said = words.trim();
                  if (said.isNotEmpty) widget.onTell!(said);
                },
        ),
        PermissionState.allowed => TuiAskRow(
          end: TuiAskEnd.allowed,
          words: switch (r.scope) {
            AllowScope.once => 'Allowed once',
            AllowScope.session => 'Allowed for this agent',
            AllowScope.project => 'Always allowed in ${widget.project}',
          },
          detail: r.rules.isEmpty ? call : r.rules,
        ),
        PermissionState.denied => TuiDeniedRow(
          title: 'Denied by you',
          command: command,
        ),
        PermissionState.answeredElsewhere => TuiAskRow(
          end: TuiAskEnd.elsewhere,
          words: 'Answered on ${r.answeredBy ?? 'another device'}',
          detail: call,
        ),
        PermissionState.withdrawn => TuiAskRow(
          end: TuiAskEnd.expired,
          words: 'No longer needed',
          detail: call,
        ),
      },
    );
  }
}

/// A refused call's row: allow it after all and have it tried again, once or
/// from now on.
class RefusedRow extends StatelessWidget {
  const RefusedRow({
    super.key,
    required this.run,
    required this.rules,
    required this.onRetry,
    this.project = 'this project',
  });

  final ChatToolRun run;
  final List<PermissionRule> rules;
  final void Function(AllowScope scope) onRetry;
  final String project;

  @override
  Widget build(BuildContext context) {
    final title = refusedBy(run.rawResult ?? run.result ?? '');
    final command = PermissionCard.command(run);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: TuiDeniedRow(
        title: title,
        command: command.isEmpty ? run.title : '${run.title}: $command',
        reason: run.result ?? '',
        whyLabel: title == 'Denied by you' ? 'Details' : 'Why?',
        actions: [
          TuiButton(
            label: 'Allow once & retry',
            logName: 'Agent allow retry',
            variant: TuiButtonVariant.secondary,
            size: TuiButtonSize.small,
            focusable: true,
            onPressed: () => onRetry(AllowScope.once),
          ),
          Builder(
            builder: (anchor) => TuiButton(
              label: 'Allow always…',
              logName: 'Agent allow always',
              variant: TermulCards.phone(anchor)
                  ? TuiButtonVariant.link
                  : TuiButtonVariant.ghost,
              size: TuiButtonSize.small,
              focusable: true,
              onPressed: () async {
                final scope = await pickAllowScope(
                  anchor,
                  rules: rules,
                  project: project,
                  withOnce: false,
                );
                if (scope != null) onRetry(scope);
              },
            ),
          ),
        ],
      ),
    );
  }
}
