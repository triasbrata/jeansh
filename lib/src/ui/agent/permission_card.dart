import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../agent/agent_chat.dart' show Retried, RuleSave;
import '../../agent/agent_permission_rules.dart';
import '../../agent/workspace.dart';
import '../../chat/claude_chat.dart';
import '../../windows/windows.dart';
import '../termul/tui_covered.dart';
import '../tui.dart';
import 'allow_scope_menu.dart';

const _unsandboxed = 'Runs outside the sandbox (dangerouslyDisableSandbox)';
const _safety =
    'Claude Code\'s own safety check refused this, which allowing does not '
    'change: the agent can send it again in a simpler form.';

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

  /// Nothing: dictation has the keys.
  dictating,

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
/// command that is cut has been opened or scrolled to its end. A key also wants
/// every part of it to have been in view. A press is judged as it goes down
/// too, see [aimed].
mixin AskGate<W extends StatefulWidget> on State<W> {
  static const settles = Duration(milliseconds: 500);

  /// How long Allow has to have been under a finger before its tap counts.
  static const aims = Duration(milliseconds: 250);

  /// Allow's node, and its arrow's: the keys that would press them come here
  /// first. Neither is ever focused but by the user.
  final allowFocus = FocusNode();
  final moreFocus = FocusNode();

  /// The command is opened to all of it, and has been in view.
  bool open = false;
  bool seen = false;

  /// Every line of the command has been in view, or it is opened.
  bool read = false;

  /// A click came too soon: the buttons read as not ready.
  bool early = false;

  /// What the last click that did not allow has to say, for a card to show.
  /// A click too soon says nothing here: its buttons dim, and words would move
  /// them from under the pointer.
  String told = '';

  /// Whom Enter answers, whether this card is read enough for it, whether it
  /// would answer now (false during the wait or with something over it, null
  /// where no key reaches it), and whether what is unread was jumped over
  /// rather than still to come.
  (EnterFor, bool, bool?, bool) hint = (EnterFor.here, true, false, false);

  Object? _was;
  bool _settled = false;
  Timer? _settling;
  Timer? _early;
  Timer? _picking;
  Rect? _at;

  /// Where Allow was before each move of the last [settles], and until when.
  final _trail = <(Duration, Rect)>[];

  /// Where else Allow was in the last [aims], each until its timer is up.
  final _lately = <Timer, Rect>{};

  /// The pointers that are down, or just lifted, whose press on Allow came
  /// too soon or where Allow had only just come.
  final _missed = <int>{};

  /// What of the card has been in view, from its top, and the layout that
  /// holds for.
  final _covered = TuiSeen();
  Object? _shape;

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

  /// Told when a cut command is opened to be read.
  VoidCallback? get opening => null;

  /// The plain Allow, as a click on it.
  void allow();

  bool allows(FocusNode node) => node == allowFocus || node == moreFocus;

  /// [button], an Allow that takes no focus, with [allowFocus] around it: the
  /// gate sees where it is all the same.
  Widget marked(Widget button) => Focus(
    focusNode: allowFocus,
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    child: button,
  );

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
    for (final timer in _lately.keys) {
      timer.cancel();
    }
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
    _look();
  }

  /// Keeps [hint] true.
  void _look() {
    if (!mounted || !waiting) return;
    final now = (
      keys,
      seen && read && _readable,
      _shown && _answerable ? _settled && _clear : null,
      _skipped,
    );
    if (now != hint) setState(() => hint = now);
  }

  /// Opens a cut command, at its start where it does not fit.
  void openUp() {
    setState(() => open = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_whole) {
        unawaited(
          Scrollable.maybeOf(context)?.position
              .ensureVisible(context.findRenderObject()!),
        );
      }
      // What showed for that one frame was not read.
      _covered.clear();
    });
    opening?.call();
  }

  /// True once nothing changed for [settles]. Coming back into view or out
  /// from under something, the window or the conversation answering again,
  /// opening, and Allow coming under the pointer each start the wait over.
  bool settled() {
    _moved();
    final now = (asks, _shown, _answerable, _clear, _whole, open);
    if (now != _was) {
      _was = now;
      _settled = false;
      _settling?.cancel();
      _settling = Timer(settles, () {
        _settled = true;
        _look();
      });
    }
    return _settled;
  }

  /// A move matters where it brings Allow under a pointer that was not on it.
  /// A finger rests nowhere, so with no mouse it matters where Allow is more
  /// than a button's height from where it was [settles] ago, however small the
  /// steps: enough for another card's Allow to arrive under the finger. A line
  /// of new text now and then is not.
  void _moved() {
    final was = _at;
    final now = _at = _allow;
    if (was == null || now == null || was == now) return;
    final time = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    _trail
      ..removeWhere((p) => time - p.$1 >= settles)
      ..add((time, was));
    late final Timer gone;
    gone = Timer(aims, () => _lately.remove(gone));
    _lately[gone] = was;
    final at = _Mouse.at;
    // A finger's button, so that a smaller one is not held back by less.
    final height = math.max(
      _rect(allowFocus.context)!.height,
      TermulButtons.phone.height,
    );
    final under = at == null
        ? (now.center - _trail.first.$2.center).distance > height + .5
        : now.contains(at) && !was.contains(at);
    if (under) _was = null;
  }

  /// Each press on Allow is judged by its own pointer, as it goes down, so
  /// that holding it does not wait the wait out. A finger or a pen, wherever a
  /// mouse was left, does not count on an Allow that was not under it [aims]
  /// ago either, such as one that just took the place of another card's, or of
  /// "Tell Claude…". A mouse is seen on its way, so its rule is in [_moved].
  Widget aimed(Widget child) => Listener(
    onPointerDown: (e) {
      if (!(_allow?.contains(e.position) ?? false)) return;
      // [settled] first: it notes where Allow has just been.
      if (!settled() ||
          e.kind != PointerDeviceKind.mouse &&
              !_lately.values.every((was) => was.contains(e.position))) {
        _missed.add(e.pointer);
      }
    },
    onPointerUp: _lifted,
    onPointerCancel: _lifted,
    child: child,
  );

  /// Not at once: the tap the same event makes comes after this.
  void _lifted(PointerEvent e) =>
      scheduleMicrotask(() => _missed.remove(e.pointer));

  void _see() {
    if (_place case (final box, final view)) {
      final shape = (box.width, open, MediaQuery.textScalerOf(context));
      if (shape != _shape) {
        _shape = shape;
        _covered.clear();
      }
      if (!_shown || !_clear || !view.overlaps(box)) return;
      final part = view.intersect(box);
      _covered.add(part.top - box.top, part.bottom - box.top);
    }
  }

  /// Not under an [Offstage], a hidden tab or anything else kept unpainted.
  bool get _shown {
    var shown =
        TickerMode.getValuesNotifier(context).value.enabled &&
        Visibility.of(context) &&
        !TuiCovered.of(context);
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
    // A node keeps its context when its button has left the card.
    final box = of != null && of.mounted ? of.findRenderObject() : null;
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
  /// never is, so for it: every part of it seen, and Allow on screen.
  bool get _readable {
    if (_place case (final box, final view)) {
      if (_within(view, box)) return true;
      final allow = _allow;
      return box.height > view.height &&
          _covered.all(box.height) &&
          allow != null &&
          _within(view, allow);
    }
    return false;
  }

  /// The end has been shown, and something before it never was.
  bool get _skipped {
    if (seen && !read) return true;
    if (_place case (final box, final view)) {
      return box.height > view.height &&
          _covered.end(box.height) &&
          !_covered.all(box.height);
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
  bool keyReady() => settled() && seen && read && _shown && _readable && _clear;

  /// A click on Allow or its arrow: too soon, the buttons say so, and a
  /// command still cut is opened first.
  void allowing(VoidCallback go) {
    // A press that missed starts the wait over: the buttons are not ready
    // for as long as they look it.
    if (_missed.isNotEmpty) _was = null;
    if (!settled()) return _tooSoon();
    if (!seen) {
      _say('The whole command is open. Allow again to allow it.');
      _tellCard('Read the whole call, then press again.');
      return openUp();
    }
    _tellCard('');
    go();
  }

  void _tellCard(String words) {
    if (mounted && words != told) setState(() => told = words);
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

/// [AskGate] for a card whose Allow is a click and nothing else, such as a
/// database's: [builder] draws the card, puts that button in [AskGate.marked],
/// dims it while [AskGate.early] and presses it through [AskGate.allowing].
class AskGated extends StatefulWidget {
  const AskGated({super.key, required this.builder, this.asks});

  final Widget Function(AskGate gate) builder;

  /// See [AskGate.asks].
  final String Function()? asks;

  @override
  State<AskGated> createState() => _AskGatedState();
}

class _AskGatedState extends State<AskGated> with AskGate<AskGated> {
  @override
  String get asks => widget.asks?.call() ?? '';

  /// No key reaches its Allow.
  @override
  void allow() {}

  @override
  void initState() {
    super.initState();
    // Nothing of it is cut.
    seen = read = true;
  }

  @override
  Widget build(BuildContext context) => aimed(widget.builder(this));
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
    this.backend = AgentBackend.defaultId,
    this.asks,
    this.keys,
    this.onGate,
    this.onTelling,
    this.onOpening,
  });

  final ChatPermissionRequest request;
  final VoidCallback onAllow;
  final VoidCallback onDeny;

  /// Allow with a scope beyond this call. Null, or no [rules], leaves Allow
  /// without its arrow.
  final void Function(AllowScope scope)? onAllowScope;

  /// Deny with the person's words as the reason; false when it was not sent,
  /// and the words stay. Null leaves "Tell Claude…" out.
  final bool Function(String words)? onTell;

  /// What those scopes would add, shown in the menu.
  final List<PermissionRule> rules;

  /// The project's name, in the menu and the answered line.
  final String project;

  /// Active agent backend id (e.g. `claude`, `agy`) for the "Tell …" label.
  final String? backend;

  /// See [AskGate.asks].
  final String Function()? asks;

  /// See [AskGate.keys].
  final EnterFor Function()? keys;

  /// Handed the card's gate, for a caller that answers from the keyboard.
  final ValueChanged<AskGate>? onGate;

  /// "Tell Claude…" was opened or closed.
  final ValueChanged<bool>? onTelling;

  /// A cut command is being opened, to be read from its start.
  final VoidCallback? onOpening;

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

  @override
  VoidCallback? get opening => widget.onOpening;

  /// What the card says of the keys, so that it is never untrue.
  String get _hint => switch (hint) {
    (_, _, null, _) => '',
    // No longer than the one below, or the card grows where that one does
    // not, and Allow moves.
    (EnterFor.here, false, _, true) =>
      'Read skipped lines to allow ⏎ · esc deny',
    (EnterFor.here, false, _, false) =>
      'Read to the end to allow with ⏎ · esc deny',
    (EnterFor.here, true, true, _) => TuiAskCard.keysHint,
    (EnterFor.here, true, false, _) => 'esc deny',
    (EnterFor.away, _, _, _) => 'Click the conversation to use ⏎ and esc',
    (EnterFor.words, _, _, _) => 'Clear the message box to use ⏎ and esc',
    (EnterFor.other || EnterFor.button || EnterFor.dictating, _, _, _) => '',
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
    if (asked.runs.isEmpty) seen = read = true;
    // What ran, not what Claude called it.
    final call = '$tool(${asked.runs.replaceAll('\n', ' ⏎ ')})';
    return KeyedSubtree(
      key: ValueKey('permission-${r.requestId}'),
      child: aimed(switch (r.state) {
        PermissionState.pending => TuiAskCard(
          tool: tool,
          command: asked.runs,
          said: asked.said,
          notes: asked.notes,
          warning: asked.unsandboxed ? _unsandboxed : '',
          open: open,
          onOpen: openUp,
          onSeen: () => seen = true,
          onRead: () => read = true,
          hint: _hint,
          unready: early,
          onAllow: allow,
          onDeny: widget.onDeny,
          allowFocus: allowFocus,
          moreFocus: moreFocus,
          moreKey: ValueKey('allow-menu-${r.requestId}'),
          onMore: widget.onAllowScope == null || widget.rules.isEmpty
              ? null
              : (anchor) => allowing(() => unawaited(_more(anchor))),
          tell: _tell,
          agentName: AgentBackend.label(AgentBackend.normalize(widget.backend)),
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
          onOpen: openUp,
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
      }),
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
    this.retried,
    this.allowedLater = false,
    this.auto = false,
    this.project = 'this project',
    this.asks,
    this.onOpening,
  });

  final ChatToolRun run;
  final List<PermissionRule> rules;

  /// Has the call tried again. False when nothing could be sent.
  final dynamic Function(AllowScope scope) onRetry;
  final String project;

  /// The retry has been asked for: the row does not ask twice.
  final Retried? retried;

  /// The same call went through later: there is nothing left to allow.
  final bool allowedLater;

  /// The agent is in Auto mode.
  final bool auto;

  /// See [AskGate.asks].
  final String Function()? asks;

  /// See [PermissionCard.onOpening].
  final VoidCallback? onOpening;

  @override
  State<RefusedRow> createState() => _RefusedRowState();
}

class _RefusedRowState extends State<RefusedRow> with AskGate<RefusedRow> {
  @override
  String get asks => widget.asks?.call() ?? '';

  @override
  VoidCallback? get opening => widget.onOpening;

  @override
  void allow() => allowing(() => _retry(AllowScope.once));

  void _retry(AllowScope scope) {
    // Sent even from a row the list has let go of while its menu was open.
    if (widget.onRetry(scope) == false) {
      _tellCard('Not sent: the agent is not connected. Press again.');
    }
  }

  static String _answer(Retried r, String project, bool checked) {
    if (r.rule == RuleSave.saving) return 'Saving the rule…';
    if (!r.told) {
      return 'The rule is saved. The agent was not told to try again.';
    }
    if (r.rule == RuleSave.unsaved) {
      return 'Allowed, trying again. The rule was not saved: ${r.why}';
    }
    if (r.rule == RuleSave.notLive) {
      return 'Allowed, trying again. The rule is saved, but the running '
          'Claude did not take it: it holds from its next start.';
    }
    if (r.scope != AllowScope.once && checked) {
      return 'Allowed, trying again. Auto mode still checks this kind of '
          'call and may block it again.';
    }
    final how = switch (r.scope) {
      AllowScope.once => 'Allowed once',
      AllowScope.session => 'Allowed for this agent',
      AllowScope.project => 'Always allowed in $project',
    };
    return '$how, trying again';
  }

  Future<void> _always(BuildContext anchor) async {
    final scope = await picked(
      pickAllowScope(
        anchor,
        rules: widget.rules,
        project: widget.project,
        withOnce: false,
      ),
    );
    if (scope != null) _retry(scope);
  }

  @override
  Widget build(BuildContext context) {
    final run = widget.run;
    final title = refusedBy(run.rawResult ?? run.result ?? '');
    final asked = askedOf(run.name, run.input);
    final tool = visibleLine(run.title);
    final all = [asked.runs, asked.notes].where((s) => s.isNotEmpty).join('\n');
    final retried = widget.retried;
    // Nothing to press: an Allow does not lift Claude Code's own check.
    final safety = safetyRefused(run.rawResult ?? run.result ?? '');
    final offer = retried == null && !safety;
    // A saved rule whose words never arrived.
    final untold =
        retried != null && !retried.told && retried.rule != RuleSave.saving;
    final once = run.name == 'Bash' ? 'This command' : 'This call';
    if (widget.allowedLater) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: TuiAskRow(
          end: TuiAskEnd.allowed,
          words: 'Blocked, then allowed',
          detail: all.isEmpty ? tool : '$tool: $all',
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: aimed(
        TuiDeniedRow(
          title: title,
          command: all.isEmpty ? tool : '$tool: $all',
          warning: [
            if (asked.unsandboxed) _unsandboxed,
            if (safety) _safety,
          ].join('\n'),
          note: retried == null ? told : '',
          answer: retried == null
              ? (offer && widget.rules.isEmpty
                    ? '$once cannot be allowed for good: a rule would allow '
                          'more than it.'
                    : '')
              : _answer(
                  retried,
                  widget.project,
                  widget.auto && widget.rules.any(autoModeChecks),
                ),
          reason: visibleText(run.result ?? ''),
          whyLabel: title == 'Denied by you' ? 'Details' : 'Why?',
          open: open,
          onOpen: openUp,
          onSeen: () => seen = true,
          onRead: () => read = true,
          actions: [
            if (untold)
              TuiButton(
                label: 'Tell the agent',
                unready: early,
                logName: 'Agent allow retry',
                variant: TuiButtonVariant.secondary,
                size: TuiButtonSize.small,
                focusable: true,
                focusNode: allowFocus,
                onPressed: allow,
              ),
            if (offer)
              TuiButton(
                label: 'Allow once',
                unready: early,
                logName: 'Agent allow retry',
                variant: TuiButtonVariant.secondary,
                size: TuiButtonSize.small,
                focusable: true,
                focusNode: allowFocus,
                onPressed: allow,
              ),
            if (offer && widget.rules.isNotEmpty)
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
      ),
    );
  }
}
