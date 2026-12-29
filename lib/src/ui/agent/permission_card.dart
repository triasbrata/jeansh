import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../agent/agent_permission_rules.dart';
import '../../chat/claude_chat.dart';
import '../tui.dart';
import 'allow_scope_menu.dart';

const _unsandboxed = 'Runs outside the sandbox (dangerouslyDisableSandbox)';

/// What every Allow waits for, by click or by key: nothing is allowed that the
/// user has not had time to see, or cannot see whole. The card or row is up,
/// unmoved and with the same requests waiting, for [settles], and a command
/// that is cut has been opened or scrolled to its end.
mixin AskGate<W extends StatefulWidget> on State<W> {
  static const settles = Duration(milliseconds: 500);

  /// Allow's node, and its arrow's: the keys that would press them come here
  /// first. Neither is ever focused but by the user.
  final allowFocus = FocusNode();
  final moreFocus = FocusNode();

  /// The command is opened to all of it, and has been in view.
  bool open = false;
  bool seen = false;

  Object? _was;
  bool _settled = false;
  Timer? _settling;
  Timer? _picking;

  /// The requests waiting now: one that came or went puts another card under
  /// the pointer and the keys.
  String get asks;

  /// Still something to allow.
  bool get waiting => true;

  /// The plain Allow, as a click on it.
  void allow();

  bool allows(FocusNode node) => node == allowFocus || node == moreFocus;

  @override
  void initState() {
    super.initState();
    _watch();
  }

  @override
  void dispose() {
    _settling?.cancel();
    _picking?.cancel();
    allowFocus.dispose();
    moreFocus.dispose();
    super.dispose();
  }

  void _watch() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || !waiting) return;
    settled();
    _watch();
  });

  /// True once nothing changed for [settles]; a change, such as coming into
  /// view, moving or opening, starts the wait again.
  bool settled() {
    final now = (asks, _shown, _whole, _place?.$1, open);
    if (now != _was) {
      _was = now;
      _settled = false;
      _settling?.cancel();
      _settling = Timer(settles, () => _settled = true);
    }
    return _settled;
  }

  /// Not under an [Offstage], a hidden tab or anything else kept unpainted.
  bool get _shown {
    var shown =
        TickerMode.getValuesNotifier(context).value.enabled &&
        Visibility.of(context);
    context.visitAncestorElements((e) {
      if (e.widget case Offstage(offstage: true)) shown = false;
      return shown;
    });
    return shown;
  }

  /// Where it is, and where the list it scrolls in shows.
  (Rect, Rect)? get _place {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    var view = Offset.zero & MediaQuery.sizeOf(context);
    if (RenderAbstractViewport.maybeOf(box) case final RenderBox port) {
      view = view.intersect(port.localToGlobal(Offset.zero) & port.size);
    }
    return (box.localToGlobal(Offset.zero) & box.size, view);
  }

  bool get _whole {
    if (_place case (final box, final view)) {
      final within = view.inflate(1);
      return within.contains(box.topLeft) && within.contains(box.bottomRight);
    }
    return false;
  }

  /// Some of it is in view.
  bool get onScreen {
    if (!_shown) return false;
    if (_place case (final box, final view)) return view.overlaps(box);
    return false;
  }

  /// Nothing lies over it: no dialog, drawer, menu or maximized terminal.
  bool get _uncovered {
    final box = context.findRenderObject()! as RenderBox;
    final view = View.of(context).viewId;
    return [
      box.size.center(Offset.zero),
      const Offset(8, 8),
      box.size.bottomRight(const Offset(-8, -8)),
    ].every((at) {
      final hit = HitTestResult();
      WidgetsBinding.instance.hitTestInView(hit, box.localToGlobal(at), view);
      return hit.path.any((e) => e.target == box);
    });
  }

  /// Whether a key may allow now.
  bool keyReady() => settled() && seen && _shown && _whole && _uncovered;

  /// A click on Allow or its arrow: nothing while the card settles, and a
  /// command still cut is opened first.
  void allowing(VoidCallback go) {
    if (!settled()) return;
    if (!seen) return setState(() => open = true);
    go();
  }

  /// The menu's pick, or null when it came before [settles] was up: the second
  /// click of a double one can land on a row that opened under the pointer.
  Future<AllowScope?> picked(Future<AllowScope?> menu) async {
    var ready = false;
    _picking?.cancel();
    _picking = Timer(settles, () => ready = true);
    final scope = await menu;
    _picking?.cancel();
    return ready ? scope : null;
  }
}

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
    this.asks,
    this.onGate,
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

  /// See [AskGate.asks].
  final String Function()? asks;

  /// Handed the card's gate, for a caller that answers from the keyboard.
  final ValueChanged<AskGate>? onGate;

  /// "Tell Claude…" was opened or closed.
  final ValueChanged<bool>? onTelling;

  @override
  State<PermissionCard> createState() => _PermissionCardState();
}

class _PermissionCardState extends State<PermissionCard>
    with AskGate<PermissionCard>, AutomaticKeepAliveClientMixin {
  /// "Tell Claude…" is open. Kept while the card scrolls off, words and all.
  TextEditingController? _tell;

  @override
  bool get wantKeepAlive => _tell != null;

  @override
  String get asks => widget.asks?.call() ?? '';

  @override
  bool get waiting => widget.request.pending;

  @override
  void allow() => allowing(widget.onAllow);

  @override
  void initState() {
    super.initState();
    widget.onGate?.call(this);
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

  Future<void> _more(BuildContext anchor) async {
    final r = widget.request;
    final scope = await picked(
      pickAllowScope(
        anchor,
        rules: widget.rules,
        project: widget.project,
        withOnce: true,
      ),
    );
    // It may have been answered while the menu was open.
    if (scope == null || !mounted || !r.pending) return;
    widget.onAllowScope!(scope);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final r = widget.request;
    final run = ChatToolRun(id: '', name: r.tool, input: r.input);
    final tool = visibleLine(run.title);
    final asked = askedOf(r.tool, r.input);
    // Nothing to read is read.
    if (asked.runs.isEmpty) seen = true;
    // What ran, not what Claude called it.
    final call = '$tool(${asked.runs.replaceAll('\n', ' ⏎ ')})';
    return KeyedSubtree(
      key: ValueKey('permission-${r.requestId}'),
      child: switch (r.state) {
        PermissionState.pending => TuiAskCard(
          tool: tool,
          command: asked.runs,
          said: asked.said,
          notes: asked.notes,
          warning: asked.unsandboxed ? _unsandboxed : '',
          open: open,
          onOpen: () => setState(() => open = true),
          onSeen: () => seen = true,
          onAllow: allow,
          onDeny: widget.onDeny,
          allowFocus: allowFocus,
          moreFocus: moreFocus,
          moreKey: ValueKey('allow-menu-${r.requestId}'),
          onMore: widget.onAllowScope == null
              ? null
              : (anchor) => allowing(() => unawaited(_more(anchor))),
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
            AllowScope.project =>
              'Always allowed in ${visibleLine(widget.project)}',
          },
          detail: r.rules.isEmpty ? call : r.rules.map(visibleLine).join('\n'),
          whole: r.rules.isNotEmpty,
        ),
        PermissionState.denied => TuiDeniedRow(
          title: 'Denied by you',
          command: asked.runs,
          open: open,
          onOpen: () => setState(() => open = true),
        ),
        PermissionState.answeredElsewhere => TuiAskRow(
          end: TuiAskEnd.elsewhere,
          words:
              'Answered on ${visibleLine(r.answeredBy ?? 'another device')}',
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
/// from now on. The same gate as a card's stands before both.
class RefusedRow extends StatefulWidget {
  const RefusedRow({
    super.key,
    required this.run,
    required this.rules,
    required this.onRetry,
    this.project = 'this project',
    this.asks,
  });

  final ChatToolRun run;
  final List<PermissionRule> rules;
  final void Function(AllowScope scope) onRetry;
  final String project;

  /// See [AskGate.asks].
  final String Function()? asks;

  @override
  State<RefusedRow> createState() => _RefusedRowState();
}

class _RefusedRowState extends State<RefusedRow> with AskGate<RefusedRow> {
  @override
  String get asks => widget.asks?.call() ?? '';

  @override
  void allow() => allowing(() => widget.onRetry(AllowScope.once));

  Future<void> _always(BuildContext anchor) async {
    final scope = await picked(
      pickAllowScope(
        anchor,
        rules: widget.rules,
        project: widget.project,
        withOnce: false,
      ),
    );
    if (scope != null && mounted) widget.onRetry(scope);
  }

  @override
  Widget build(BuildContext context) {
    final run = widget.run;
    final title = refusedBy(run.rawResult ?? run.result ?? '');
    final asked = askedOf(run.name, run.input);
    final tool = visibleLine(run.title);
    final all = [asked.runs, asked.notes].where((s) => s.isNotEmpty).join('\n');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: TuiDeniedRow(
        title: title,
        command: all.isEmpty ? tool : '$tool: $all',
        warning: asked.unsandboxed ? _unsandboxed : '',
        reason: visibleText(run.result ?? ''),
        whyLabel: title == 'Denied by you' ? 'Details' : 'Why?',
        open: open,
        onOpen: () => setState(() => open = true),
        onSeen: () => seen = true,
        actions: [
          TuiButton(
            label: 'Allow once & retry',
            logName: 'Agent allow retry',
            variant: TuiButtonVariant.secondary,
            size: TuiButtonSize.small,
            focusable: true,
            focusNode: allowFocus,
            onPressed: allow,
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
              focusNode: moreFocus,
              onPressed: () => allowing(() => unawaited(_always(anchor))),
            ),
          ),
        ],
      ),
    );
  }
}
