import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../agent/agent_permission_rules.dart';
import '../../chat/claude_chat.dart';
import '../../windows/windows.dart';
import '../tui.dart';
import 'allow_scope_menu.dart';

const _unsandboxed = 'Runs outside the sandbox (dangerouslyDisableSandbox)';

/// Whom Enter answers, for a card's hint: see [TuiAskCard.hint].
enum EnterFor {
  /// This card.
  here,

  /// Another card first.
  other,

  /// Nothing: the focus is not on the conversation.
  away,

  /// Nothing: there are words in the message box.
  words,

  /// What has the focus on this card, not Allow.
  button,
}

/// Where the mouse last was, and null before it moved.
class _Mouse {
  static Offset? at;
  static bool _heard = false;

  static void hear() {
    if (_heard) return;
    _heard = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
      if (e.kind != PointerDeviceKind.mouse) return;
      at = e is PointerRemovedEvent ? null : e.position;
    });
  }
}

class _Life with WidgetsBindingObserver {
  _Life(this.changed);

  final VoidCallback changed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => changed();
}

/// What every Allow waits for, by click or by key: nothing is allowed that the
/// user has not had time to see, or cannot see whole. For [settles] the card or
/// row has been painted and uncovered, in an active window, with the same
/// requests waiting, and nothing has brought Allow under the pointer; and a
/// command that is cut has been opened or scrolled to its end.
mixin AskGate<W extends StatefulWidget> on State<W> {
  static const settles = Duration(milliseconds: 500);

  /// Allow's node, and its arrow's: the keys that would press them come here
  /// first. Neither is ever focused but by the user.
  final allowFocus = FocusNode();
  final moreFocus = FocusNode();

  /// On the command, for where its end is.
  final commandKey = GlobalKey();

  /// The command is opened to all of it, and has been in view.
  bool open = false;
  bool seen = false;

  /// A click came too soon: the buttons read as not ready.
  bool early = false;

  /// Whom Enter answers, and whether this card is read enough for it.
  (EnterFor, bool) hint = (EnterFor.here, true);

  Object? _was;
  bool _settled = false;
  Timer? _settling;
  Timer? _early;
  Timer? _picking;
  Rect? _at;

  /// The card's start, and its command's end, have each been in view.
  bool _startSeen = false;
  bool _endSeen = false;

  late final _life = _Life(_again);
  Listenable? _window;

  /// What is waiting, and what else the conversation says must start the wait
  /// over: a request that came or went puts another card under the pointer and
  /// the keys.
  String get asks;

  /// Whom Enter answers now.
  EnterFor get keys => EnterFor.here;

  /// Still something to allow.
  bool get waiting => true;

  /// The plain Allow, as a click on it.
  void allow();

  bool allows(FocusNode node) => node == allowFocus || node == moreFocus;

  @override
  void initState() {
    super.initState();
    _Mouse.hear();
    WidgetsBinding.instance.addObserver(_life);
    FocusManager.instance.addListener(_look);
    _watch();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Told the moment the window turns, which a rebuild can trail by seconds.
    final turns = WindowKey.maybeOf(context)?.turns;
    if (turns == _window) return;
    _window?.removeListener(_again);
    _window = turns?..addListener(_again);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(_life);
    FocusManager.instance.removeListener(_look);
    _window?.removeListener(_again);
    _settling?.cancel();
    _early?.cancel();
    _picking?.cancel();
    allowFocus.dispose();
    moreFocus.dispose();
    super.dispose();
  }

  void _watch() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || !waiting) return;
    settled();
    _see();
    _look();
    _watch();
  });

  /// The window or the app turned: the wait starts over.
  void _again() {
    if (!mounted || !waiting) return;
    _was = null;
    settled();
  }

  /// Keeps [hint] true.
  void _look() {
    if (!mounted || !waiting) return;
    final now = (keys, seen && _readable);
    if (now != hint) setState(() => hint = now);
  }

  /// True once nothing changed for [settles]. Coming back into view or out
  /// from under something, the window or the conversation answering again,
  /// opening, and Allow coming under the pointer each start the wait over.
  bool settled() {
    _moved();
    final now = (asks, _shown, _answerable, _clear, _whole, open);
    if (now != _was) {
      if (_was case (_, _, _, _, _, final bool was) when was != open) {
        _endSeen = false;
      }
      _was = now;
      _settled = false;
      _settling?.cancel();
      _settling = Timer(settles, () => _settled = true);
    }
    return _settled;
  }

  /// A move matters where it brings Allow under a pointer that was not on it.
  /// A finger rests nowhere, so with no mouse only a leap counts, not a line
  /// of new text.
  void _moved() {
    final was = _at;
    final now = _at = _allow;
    if (was == null || now == null || was == now) return;
    final at = _Mouse.at;
    final under = at == null
        ? (now.center - was.center).distance > now.height * 2
        : now.contains(at) && !was.contains(at);
    if (under) _was = null;
  }

  void _see() {
    if (!_shown || !_clear) return;
    if (_place case (final box, final view)) {
      if (box.top >= view.top - 1 && box.top <= view.bottom) _startSeen = true;
      final command = _rect(commandKey.currentContext);
      final end = command?.bottom;
      if (end != null && end >= view.top && end <= view.bottom + 1) {
        _endSeen = true;
      }
    }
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

  /// The window is the active one, with no dialog, menu or drawer over the
  /// conversation.
  bool get _answerable {
    final window = WindowKey.maybeOf(context);
    final life = WidgetsBinding.instance.lifecycleState;
    final drawers = Scaffold.maybeOf(context);
    return (window?.isKeyNow?.call() ?? window?.isKey ?? true) &&
        (life == null || life == AppLifecycleState.resumed) &&
        ModalRoute.of(context)?.isCurrent != false &&
        !(drawers?.isDrawerOpen ?? false) &&
        !(drawers?.isEndDrawerOpen ?? false);
  }

  static Rect? _rect(BuildContext? of) {
    final box = of?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// Allow and its arrow.
  Rect? get _allow {
    final main = _rect(allowFocus.context);
    final more = _rect(moreFocus.context);
    if (main == null || more == null) return main;
    return main.expandToInclude(more);
  }

  /// Where it is, and where the list it scrolls in shows.
  (Rect, Rect)? get _place {
    final card = _rect(context);
    if (card == null) return null;
    var view = Offset.zero & MediaQuery.sizeOf(context);
    final port = RenderAbstractViewport.maybeOf(context.findRenderObject());
    if (port case final RenderBox port) {
      view = view.intersect(port.localToGlobal(Offset.zero) & port.size);
    }
    return (card, view);
  }

  static bool _within(Rect view, Rect box) {
    final within = view.inflate(1);
    return within.contains(box.topLeft) && within.contains(box.bottomRight);
  }

  bool get _whole {
    if (_place case (final box, final view)) return _within(view, box);
    return false;
  }

  /// Read enough for a key: all of it on screen. One taller than the window
  /// never is, so for it: its start and its command's end each seen, and Allow
  /// on screen.
  bool get _readable {
    if (_place case (final box, final view)) {
      if (_within(view, box)) return true;
      final allow = _allow;
      return box.height > view.height &&
          _startSeen &&
          _endSeen &&
          allow != null &&
          _within(view, allow);
    }
    return false;
  }

  /// Some of it is in view.
  bool get onScreen {
    if (!_shown) return false;
    if (_place case (final box, final view)) return view.overlaps(box);
    return false;
  }

  /// Nothing lies over what is in view of it: no dialog, drawer, menu or
  /// maximized terminal.
  bool get _clear {
    final place = _place;
    if (place == null || !place.$1.overlaps(place.$2)) return false;
    final part = place.$1.intersect(place.$2);
    final inset = part.deflate(part.shortestSide > 16 ? 8 : 0);
    final box = context.findRenderObject()!;
    final view = View.of(context).viewId;
    return [inset.center, inset.topLeft, inset.bottomRight].every((at) {
      final hit = HitTestResult();
      WidgetsBinding.instance.hitTestInView(hit, at, view);
      return hit.path.any((e) => e.target == box);
    });
  }

  /// Whether a key may allow now.
  bool keyReady() => settled() && seen && _shown && _readable && _clear;

  /// A click on Allow or its arrow: too soon, the buttons say so, and a
  /// command still cut is opened first.
  void allowing(VoidCallback go) {
    if (!settled()) return _tooSoon();
    if (!seen) {
      _say('The whole command is open. Allow again to allow it.');
      return setState(() => open = true);
    }
    go();
  }

  void _say(String words) => unawaited(
    SemanticsService.sendAnnouncement(
      View.of(context),
      words,
      Directionality.of(context),
    ),
  );

  void _tooSoon() {
    _say('Not ready yet.');
    _early?.cancel();
    _early = Timer(settles, () {
      if (mounted) setState(() => early = false);
    });
    setState(() => early = true);
  }

  /// The menu's pick, or null when it came before [settles] was up: the second
  /// click of a double one can land on a row that opened under the pointer.
  Future<AllowScope?> picked(Future<AllowScope?> menu) async {
    var ready = false;
    _picking?.cancel();
    _picking = Timer(settles, () => ready = true);
    final scope = await menu;
    _picking?.cancel();
    if (ready || scope == null || !mounted) return ready ? scope : null;
    _tooSoon();
    return null;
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
    this.keys,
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

  /// See [AskGate.keys].
  final EnterFor Function()? keys;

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
  EnterFor get keys =>
      _tell != null ? EnterFor.button : widget.keys?.call() ?? EnterFor.here;

  @override
  bool get waiting => widget.request.pending;

  /// What the card says of the keys, so that it is never untrue.
  String get _hint => switch (hint) {
    (EnterFor.here, true) => '⏎ allow · esc deny',
    (EnterFor.here, false) => 'Read to the end to allow with ⏎ · esc deny',
    (EnterFor.other, _) => '',
    (EnterFor.away, _) => 'Click the conversation to use ⏎ and esc',
    (EnterFor.words, _) => 'Clear the message box to use ⏎ and esc',
    (EnterFor.button, _) => '',
  };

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
          commandKey: commandKey,
          hint: _hint,
          unready: early,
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
          words: 'Answered on ${visibleLine(r.answeredBy ?? 'another device')}',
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
        commandKey: commandKey,
        actions: [
          TuiButton(
            label: 'Allow once & retry',
            unready: early,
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
              unready: early,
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
