// The composer's two chips and what they open, shared by Chat mode and the
// Agent mode tab: a mode chip (Claude Code's permission mode) and an info chip
// ("Opus 5.5 · med · ◔ 28%") whose click shows the session's details.
//
// Everything shown is what Claude itself reported; a figure it did not report
// is left out, never drawn as 0.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../chat/claude_chat.dart';
import '../platform.dart';
import 'model_menu.dart';
import 'owned_routes.dart';
import 'tui.dart';

/// Below this width the pickers and the details are bottom sheets.
const composerSheetBelow = 600.0;

/// Whether the mode chip keeps its name below [composerSheetBelow] (true), or
/// shows its icon alone there (false). One switch for the phone design choice.
const composerPhoneModeLabel = false;

/// What the info chip and its popover show. Each field is null or empty when
/// Claude did not report it.
class ComposerInfo {
  const ComposerInfo({
    this.modelId,
    this.modelName,
    this.modelAlias,
    this.effort,
    this.catalog = ModelCatalog.fallback,
    this.recommendedEffort,
    this.appliedEffort,
    this.effortUnknown = false,
    this.ultracode,
    this.contextTokens,
    this.contextWindow,
    this.contextRecounting = false,
    this.tokensIn,
    this.tokensOut,
    this.costUsd,
    this.limits = const [],
    this.running,
    this.title,
    this.canPickModel = false,
    this.canPickEffort = false,
    this.canCompact = false,
    this.pickHint,
    this.effortPickHint,
    this.effortHint,
    this.limitsAsOf,
    this.limitsNotReported = false,
  });

  /// From a chat: only what its events and its quota say.
  factory ComposerInfo.fromChat(
    ClaudeChat chat, {
    String? running,
    String? title,
  }) {
    final context = chat.context;
    final starting = chat.modelStarting;
    return ComposerInfo(
      modelId: chat.modelId,
      modelAlias: chat.modelAlias,
      modelName: chat.modelName,
      effort: chat.effort,
      catalog: chat.catalog,
      recommendedEffort: chat.recommendedEffort,
      appliedEffort: chat.appliedEffort,
      effortUnknown: chat.effortUnknown,
      ultracode: chat.ultracode,
      contextTokens: context != null && !context.recounting
          ? context.tokens
          : null,
      contextWindow: context?.window,
      contextRecounting: context?.recounting ?? false,
      tokensIn: chat.tokensIn,
      tokensOut: chat.tokensOut,
      costUsd: chat.costUsd,
      limits: chat.quota?.windows ?? const [],
      running: running,
      title: title,
      canPickModel: chat.canPickModel && !starting,
      canPickEffort: chat.canPickEffort && !starting,
      canCompact: chat.canCompact,
      pickHint: starting
          ? 'Claude is starting; pick once it is up.'
          : chat.canPickModel
          ? null
          : ClaudeChat.modelReadOnlyHint,
      effortPickHint: starting || chat.canPickEffort
          ? null
          : ClaudeChat.effortReadOnlyHint,
      effortHint: chat.canPickEffort ? chat.effortHint : null,
      limitsAsOf: chat.quota?.asOf,
      limitsNotReported: chat.quotaNotReported && chat.quota == null,
    );
  }

  final String? modelId;
  final String? modelName;

  /// The alias the picker marks: the one picked, else the family of the id.
  final String? modelAlias;
  final String? effort;

  /// The models to pick from, the level Claude uses with no pick, and whether
  /// Ultracode is on: null where each is not known or not offered.
  final ModelCatalog catalog;
  final String? recommendedEffort;
  final bool? ultracode;

  /// The level Claude says it applies, and whether nothing has said what the
  /// session is on. [effort] is what was picked; [effortInUse] is what to show.
  final String? appliedEffort;
  final bool effortUnknown;
  final int? contextTokens;
  final int? contextWindow;
  final bool contextRecounting;
  final int? tokensIn;
  final int? tokensOut;
  final double? costUsd;
  final List<QuotaWindow> limits;

  /// `2 sessions on dev-box`, where the caller knows it.
  final String? running;
  final String? title;
  final bool canPickModel;
  final bool canPickEffort;
  final bool canCompact;

  /// Why the model, or the effort, cannot be picked from here; and what a
  /// pick of effort also does.
  final String? pickHint;
  final String? effortPickHint;
  final String? effortHint;

  /// When the limits were read, for a reading that is a snapshot.
  final DateTime? limitsAsOf;

  /// Claude Code was asked for the plan's usage and had none to report.
  final bool limitsNotReported;

  /// Whether [modelId] and [modelName] describe the model picked. After a pick
  /// they are still the last turn's, until a turn reports the new one. Default
  /// is no family: any reported model is what it is, and [modelId] is the
  /// alias itself until one is.
  bool get _ofPick {
    final pick = modelAlias;
    if (pick == null) return true;
    if (pick == ChatModel.defaultAlias) {
      return modelId != ChatModel.defaultAlias;
    }
    // A reported model id never says the window it was run with.
    if (pick.endsWith(']')) return false;
    final id = modelId;
    return id != null && runs(catalog, pick, id);
  }

  /// Whether [id], as Claude reports it, can be the model [pick] names, in
  /// whatever window: a reported id never says which.
  static bool runs(ModelCatalog catalog, String pick, String id) {
    // The CLI's list says which id the pick is; the built-in table only names
    // families.
    final resolved = catalog.reported ? catalog.of(pick)?.resolvedModel : null;
    final bare = bareModelId(pick);
    if (resolved == null && ChatModel.known(bare) != null) {
      return _family(id) == bare;
    }
    return bareModelId(id) == bareModelId(resolved ?? pick);
  }

  static String? _family(String? id) {
    final m = RegExp(r'^claude-([a-z]+)-').firstMatch(id ?? '');
    return ChatModel.known(m?.group(1));
  }

  /// The model's name to show: the pick's own until a turn runs on it, else
  /// what Claude reports, else the account's default's where the list says
  /// which it is. Null only while no name is known.
  String? get shownName {
    final pick = modelAlias;
    if (!_ofPick) {
      return catalog.of(pick)?.name ?? unlistedModelName(pick!) ?? pick;
    }
    // `Default` is no pick, not a model's name.
    final none = ChatModel.shortName(ChatModel.defaultAlias);
    final said = modelName == none ? null : modelName;
    final id = modelId == ChatModel.defaultAlias ? null : modelId;
    final defaults = catalog.of(ChatModel.defaultAlias);
    // A reply never says the window it ran with: with nothing else picked, the
    // default's model keeps the default's name.
    final resolved = defaults?.resolvedModel;
    if ((pick == null || pick == ChatModel.defaultAlias) &&
        id != null &&
        resolved != null &&
        (id == resolved ||
            !id.endsWith(']') && bareModelId(id) == bareModelId(resolved))) {
      return defaults!.name;
    }
    return said ??
        (id == null
            ? null
            : catalog.of(id)?.name ?? unlistedModelName(id) ?? id) ??
        defaults?.name ??
        modelName;
  }

  /// The reported id, left out while it is another model's than the pick.
  String? get shownId => _ofPick ? modelId : null;

  /// 0 to 1, or more, null when the window or the count is not known.
  double? get fraction {
    final used = contextTokens;
    final window = contextWindow;
    return used == null || window == null || window <= 0 ? null : used / window;
  }

  /// The highest of the plan's limits, as a percentage.
  double? get highestLimit => limits.isEmpty
      ? null
      : limits.map((w) => w.percent).reduce((a, b) => a > b ? a : b);

  /// `low` `med` `high` `xhigh` `max`.
  static String shortEffort(String level) => level == 'medium' ? 'med' : level;
}

/// `50m`, `3d 6h`, `2h 5m`: how long until [at], or null when past.
String? resetsIn(DateTime at, DateTime now) {
  final d = at.difference(now);
  if (d.isNegative) return null;
  if (d.inDays > 0) {
    final h = d.inHours % 24;
    return h == 0 ? '${d.inDays}d' : '${d.inDays}d ${h}h';
  }
  if (d.inHours > 0) {
    final m = d.inMinutes % 60;
    return m == 0 ? '${d.inHours}h' : '${d.inHours}h ${m}m';
  }
  return '${math.max(1, d.inMinutes)}m';
}

/// `Mon 09:00`: the day and time of [at], here.
String resetsOn(DateTime at) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final l = at.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${days[l.weekday - 1]} ${two(l.hour)}:${two(l.minute)}';
}

String _count(int tokens) => ChatProgress.count(tokens);

/// A popup anchored over [anchor] on a wide screen (right edge to the
/// anchor's, opening upward), a bottom sheet on a narrow one. [builder] gets a
/// function that closes it with a value.
Future<T?> showComposerPopup<T>(
  BuildContext context, {
  required BuildContext anchor,
  required Widget Function(BuildContext context, void Function([T?]) close)
  builder,
  double width = 380,
  // A card over [anchor] on a phone too, not a sheet.
  bool card = false,
  // A menu's rows ([TuiMenuList]): the design's menu panel, edge to edge.
  bool menu = false,
  // For a button at the left: the popup's left edge on its own.
  bool fromLeft = false,
  // Under [anchor] where there is more room there than over it, for a button
  // that is not at the foot of the window.
  bool flip = false,
}) {
  final screen = MediaQuery.sizeOf(context);
  if (!card && screen.width < composerSheetBelow) {
    final sheet = showTuiSheet<T>(
      context,
      builder: (ctx) => Flexible(
        child: SingleChildScrollView(
          padding: menu
              ? const EdgeInsets.fromLTRB(0, 4, 0, 12)
              : const EdgeInsets.fromLTRB(16, 4, 16, 16),
          child: builder(ctx, ([value]) => Navigator.pop(ctx, value)),
        ),
      ),
    );
    return ownedRoute(context, sheet);
  }
  final box = anchor.findRenderObject()! as RenderBox;
  final top = box.localToGlobal(Offset.zero);
  final right = top.dx + box.size.width;
  final foot = top.dy + box.size.height;
  final under = flip && screen.height - foot > top.dy;
  // A card keeps under the status bar with the keyboard up, and so does a
  // menu, which then scrolls in a short window.
  final tallest = card || menu && !flip
      ? math.max(80.0, top.dy - 6 - MediaQuery.paddingOf(context).top)
      : flip
      ? (under ? screen.height - foot : top.dy) - 14
      : screen.height - 24;
  final popup = showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: Colors.transparent,
    transitionDuration: Duration.zero,
    pageBuilder: (ctx, _, _) {
      final p = TermulThemeData.of(ctx).palette;
      // The window as it is now: one made narrower, or shorter, keeps the
      // popup inside.
      final Size(width: across, height: down) = MediaQuery.sizeOf(ctx);
      final w = math.max(0.0, math.min(width, across - 16));
      final most = math.max(
        math.min(80.0, tallest),
        tallest - (screen.height - down),
      );
      return Stack(
        children: [
          Positioned(
            // Never off the left edge, as under a button near it.
            left: fromLeft
                ? math.max(8, math.min(top.dx, across - w - 8))
                : null,
            right: fromLeft
                ? null
                : math.max(8, math.min(screen.width - right, across - w - 8)),
            top: under ? foot + 6 : null,
            bottom: under ? null : screen.height - top.dy + 6,
            width: w,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: most),
              child: menu
                  ? TuiRaised(
                      radius: TermulInputs.radius,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: builder(
                          ctx,
                          ([value]) => Navigator.pop(ctx, value),
                        ),
                      ),
                    )
                  : Material(
                      color: p.panel,
                      shape: RoundedRectangleBorder(
                        side: BorderSide(color: p.border),
                        borderRadius: TermulInputs.rowRadius,
                      ),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(14),
                        child: builder(
                          ctx,
                          ([value]) => Navigator.pop(ctx, value),
                        ),
                      ),
                    ),
            ),
          ),
        ],
      );
    },
  );
  return ownedRoute(context, popup);
}

/// Opens a menu of [entries] over [anchor], or as a sheet on a phone, and
/// gives back the pick.
Future<T?> showComposerMenu<T>(
  BuildContext context, {
  required BuildContext anchor,
  required List<TuiMenuEntry<T>> entries,
  String? footer,
  double width = 300,
  bool flip = false,
  bool fromLeft = false,
}) => showComposerPopup<T>(
  context,
  anchor: anchor,
  width: width,
  flip: flip,
  fromLeft: fromLeft,
  menu: true,
  builder: (ctx, close) =>
      TuiMenuList<T>(entries: entries, footer: footer, onPick: close),
);

/// The icon of a mode.
IconData modeIcon(ChatPermission mode) => switch (mode) {
  ChatPermission.manual => Icons.shield_outlined,
  ChatPermission.acceptEdits => Icons.edit_outlined,
  ChatPermission.plan => Icons.description_outlined,
  ChatPermission.auto => Icons.smart_toy_outlined,
  ChatPermission.bypass => Icons.warning_amber_rounded,
};

/// The modes, in the order Shift+Tab goes through them.
const composerModes = [
  ChatPermission.manual,
  ChatPermission.acceptEdits,
  ChatPermission.plan,
  ChatPermission.auto,
  ChatPermission.bypass,
];

/// The mode after [mode] in a Shift+Tab: bypass is never entered by a cycle,
/// it takes its own confirm. When [allowed] is given, only modes in [allowed]
/// are visited.
ChatPermission nextMode(ChatPermission mode, {List<ChatPermission>? allowed}) {
  final cycle = [
    for (final m in const [
      ChatPermission.manual,
      ChatPermission.acceptEdits,
      ChatPermission.plan,
      ChatPermission.auto,
    ])
      if (allowed == null || allowed.contains(m)) m,
  ];
  if (cycle.isEmpty) return mode;
  final at = cycle.indexOf(mode);
  return cycle[(at + 1) % cycle.length];
}

/// Asks to turn Bypass on; true when the user confirmed.
Future<bool> confirmBypass(BuildContext context, {required bool restarts}) =>
    ownedRoute(
      context,
      showTuiConfirmDialog(
        context,
        title: 'Turn on Bypass?',
        message:
            'Claude runs every edit and command without asking, including '
            'deletes and git push. Use it only in a sandbox or a throwaway '
            'checkout.',
        detail: restarts
            ? 'Claude restarts to apply it, and picks up this conversation.'
            : null,
        confirmLabel: 'Turn on Bypass',
      ),
    );

/// The spot of colour before a mode's name, from the theme's status colours.
Color modeColour(TermulPalette p, ChatPermission mode) => switch (mode) {
  ChatPermission.manual => p.yellow,
  ChatPermission.acceptEdits => p.accent,
  ChatPermission.plan => p.blue,
  ChatPermission.auto => p.green,
  ChatPermission.bypass => p.red,
};

/// The mode chip: a spot of colour, short name, a chevron. A click opens the
/// picker. Where there is no room for the name, the mode's icon alone.
class ModeChip extends StatelessWidget {
  const ModeChip({
    super.key,
    required this.mode,
    required this.onPick,
    this.modes = composerModes,
    this.enabled = true,
    this.disabledHint,
    this.compact = false,
    this.fromLeft = true,
    this.box,
  });

  /// A narrow column: the icon alone.
  final bool compact;
  final ChatPermission mode;
  final ValueChanged<ChatPermission> onPick;

  /// Modes supported by the active backend.
  final List<ChatPermission> modes;
  final bool enabled;
  final String? disabledHint;

  /// Whether the mode menu opens from the chip's left edge rather than
  /// right-aligned to the chip.
  final bool fromLeft;

  /// The message box, which the keys go back to when the menu closes.
  final FocusNode? box;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final danger = mode == ChatPermission.bypass;
    final showLabel =
        !compact &&
        (composerPhoneModeLabel ||
            MediaQuery.sizeOf(context).width >= composerSheetBelow);
    return TuiChip(
      tapKey: const ValueKey('mode-chip'),
      // The name is said here where the chip shows only its icon.
      tip: enabled
          ? (showLabel
                ? 'Shift+Tab to change'
                : '${mode.label} · Shift+Tab to change')
          : (showLabel ? '' : '${mode.label}. ') + (disabledHint ?? ''),
      label: 'Mode ${mode.label}',
      dot: showLabel ? modeColour(p, mode) : null,
      icon: showLabel ? null : modeIcon(mode),
      words: [if (showLabel) mode.label],
      ink: danger ? p.red : null,
      chevron: enabled,
      onTap: enabled ? (anchor) => _pick(context, anchor) : null,
    );
  }

  Future<void> _pick(BuildContext context, BuildContext anchor) async {
    final hasBypass = modes.contains(ChatPermission.bypass);
    final picked = await showComposerMenu<ChatPermission>(
      context,
      anchor: anchor,
      fromLeft: fromLeft,
      footer: hasBypass
          ? 'Shift+Tab cycles modes · Bypass asks to confirm'
          : 'Shift+Tab cycles modes',
      entries: [
        const TuiMenuHeader('Mode'),
        ...modeEntries(mode, (m) => m, modes: modes),
      ],
    );
    _refocus(box);
    if (picked != null) onPick(picked);
  }
}

/// The rows of the modes, [current] ticked.
List<TuiMenuItem<T>> modeEntries<T>(
  ChatPermission current,
  T Function(ChatPermission mode) value, {
  List<ChatPermission> modes = composerModes,
}) => [
  for (final m in modes)
    TuiMenuItem(
      key: ValueKey('choice-${m.name}'),
      value: value(m),
      label: m.label,
      line: m.line,
      leading: Icon(modeIcon(m)),
      danger: m == ChatPermission.bypass,
      checked: m == current,
      badge: m == ChatPermission.manual ? 'default' : null,
    ),
];

/// Gives the keys back to the message [box] after a menu. Not under a finger,
/// where that would raise the keyboard; a box that had them keeps them there.
void _refocus(FocusNode? box) {
  if (isDesktop && box?.context != null) box!.requestFocus();
}

/// Agent mode's two halves of the info chip: the model chip, which picks the
/// model and the effort, and the context ring, which opens the SESSION card.
enum InfoChipPart { model, ring }

/// The info chip: `Opus 5.5 · med · ◔ 28%` and a dot when a limit is near.
class InfoChip extends StatelessWidget {
  const InfoChip({
    super.key,
    required this.listenable,
    required this.info,
    this.onPickModel,
    this.onPickEffort,
    this.onUltracode,
    this.onCompact,
    this.onOpen,
    this.part,
    this.compact = false,
    this.box,
  });

  /// A narrow column: the model's family alone.
  final bool compact;

  /// The message box, which the keys go back to when a menu closes.
  final FocusNode? box;

  /// Redraws the chip and the popover it opens as the session reports.
  final Listenable listenable;
  final ComposerInfo Function() info;
  final ValueChanged<String>? onPickModel;
  final ValueChanged<String?>? onPickEffort;
  final ValueChanged<bool>? onUltracode;
  final VoidCallback? onCompact;

  /// Called when the details open: a caller refreshes what it can then.
  final VoidCallback? onOpen;

  /// Which of Agent mode's two buttons this is; null is Chat mode's one chip.
  /// In Agent mode the context turns red from [splitWarnFraction], and a weekly
  /// limit says the day it resets.
  final InfoChipPart? part;

  static const warnFraction = 0.85;
  static const splitWarnFraction = 0.8;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: listenable,
    builder: (context, _) =>
        part == null ? _chip(context, info()) : _button(context, info()),
  );

  Widget _button(BuildContext context, ComposerInfo i) {
    final p = TermulThemeData.of(context).palette;
    final narrow = MediaQuery.sizeOf(context).width < composerSheetBelow;
    final model = i.shownName;
    final name = model == null
        ? 'Default'
        : narrow || compact
        ? model.split(' ').first
        : model;
    final level = effortInUse(i);
    final effort = level == null ? null : ComposerInfo.shortEffort(level);
    final fraction = i.fraction;
    final percent = fraction == null ? null : (fraction * 100).round();
    final limit = i.highestLimit;
    final dot = limit == null || limit < 70
        ? null
        : limit >= 90
        ? p.red
        : p.yellow;
    final canPick = i.canPickModel;
    final context_ = [
      if (percent != null) 'context $percent% used',
      if (i.contextRecounting) 'context compacted, counted at the next reply',
      if (limit != null) 'limit ${limit.round()}%',
    ].join(' · ');
    if (part == InfoChipPart.model) {
      return TuiChip(
        tapKey: const ValueKey('model-chip'),
        label: 'Model ${[?model, ?effort].join(', ')}',
        // The whole name, where the chip cuts it.
        tip: canPick
            ? i.shownId ?? model ?? 'Model'
            : [?model, i.pickHint ?? 'Not attached to the agent.'].join('\n'),
        words: [name, ?effort],
        chevron: canPick,
        onTap: canPick
            ? (anchor) async {
                await _pickModel(context, anchor);
                _refocus(box);
              }
            : null,
      );
    }
    // The ring sits in the context strip, bare.
    return Builder(
      builder: (anchor) => TuiTooltip(
        message: _ringTip(i),
        excludeFromSemantics: true,
        child: Semantics(
          container: true,
          button: true,
          label:
              'Session: ${context_.isEmpty ? 'no figures yet' : context_}. '
              'Details',
          excludeSemantics: true,
          child: InkWell(
            key: const ValueKey('info-chip'),
            hoverColor: p.selection,
            borderRadius: TermulButtons.radius,
            onTap: () => _open(context, anchor),
            child: Container(
              constraints: const BoxConstraints(minHeight: 32, minWidth: 32),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ContextGauge(
                      fraction: fraction ?? 0,
                      warn: fraction != null && fraction >= splitWarnFraction,
                    ),
                    if (dot != null) ...[
                      const SizedBox(width: 6),
                      TuiDot(key: const ValueKey('limit-dot'), color: dot),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _chip(BuildContext context, ComposerInfo i) {
    final p = TermulThemeData.of(context).palette;
    final narrow = MediaQuery.sizeOf(context).width < composerSheetBelow;
    final model = i.shownName;
    final name = model == null
        ? null
        : narrow
        ? model.split(' ').first
        : model;
    final fraction = i.fraction;
    final percent = fraction == null ? null : (fraction * 100).round();
    final limit = i.highestLimit;
    final dot = limit == null || limit < 70
        ? null
        : limit >= 90
        ? p.red
        : p.yellow;
    final warn = fraction != null && fraction >= warnFraction;
    final effort = effortInUse(i);
    final parts = [?name, if (effort != null) ComposerInfo.shortEffort(effort)];
    // Said in full whatever the screen: the chip drops the version on a phone.
    final label = [
      ?model,
      if (effort != null) ComposerInfo.shortEffort(effort),
      if (percent != null) 'context $percent%',
      if (i.contextRecounting) 'context compacted, counted at the next reply',
    ].join(', ');
    final empty =
        parts.isEmpty &&
        fraction == null &&
        !i.contextRecounting &&
        dot == null;
    final tooltip = [
      // The whole name, where the chip cuts it.
      ?i.shownId ?? model,
      if (effort != null) 'effort $effort',
      if (percent != null) 'context $percent% used',
      if (limit != null) 'limit ${limit.round()}%',
    ].join(' · ');
    return TuiChip(
      tapKey: const ValueKey('info-chip'),
      tip: tooltip.isEmpty ? 'Session details' : tooltip,
      label: 'Session: $label. Details',
      hint: i.pickHint,
      words: empty ? const ['Session'] : parts,
      ink: empty ? p.dim : null,
      trailing: [
        if (fraction != null || i.contextRecounting) ...[
          if (parts.isNotEmpty) _sep(),
          // After a compaction the ring is empty until the next reply says
          // what the context holds.
          ContextGauge(fraction: fraction ?? 0, warn: warn),
          if (percent != null) ...[
            const SizedBox(width: 4),
            TuiText(
              '$percent%',
              size: 12,
              tone: warn ? TuiTextTone.yellow : TuiTextTone.dim,
            ),
          ],
        ],
        if (dot != null) ...[
          const SizedBox(width: 6),
          TuiDot(key: const ValueKey('limit-dot'), color: dot),
        ],
      ],
      onTap: (anchor) => _open(context, anchor),
    );
  }

  Widget _sep() => const Padding(
    padding: EdgeInsets.symmetric(horizontal: 3),
    child: TuiText('·', size: 12, tone: TuiTextTone.dim),
  );

  Future<void> _open(BuildContext context, BuildContext anchor) async {
    onOpen?.call();
    final action = await showComposerPopup<String>(
      context,
      anchor: anchor,
      // Redrawn every second, so how old a reading is keeps up with the clock.
      builder: (ctx, close) => StreamBuilder<void>(
        stream: Stream<void>.periodic(const Duration(seconds: 1)),
        builder: (ctx, _) => ListenableBuilder(
          listenable: listenable,
          builder: (ctx, _) => _Details(
            info: info(),
            close: close,
            canCompact: onCompact != null,
            split: part != null,
          ),
        ),
      ),
    );
    if (!context.mounted) return;
    switch (action) {
      case 'compact':
        onCompact?.call();
      case 'model' || 'effort':
        await _pickModel(context, anchor);
    }
    _refocus(box);
  }

  /// The ring's words: how full, how many tokens, and where the rest is.
  String _ringTip(ComposerInfo i) {
    final fraction = i.fraction;
    final tokens = i.contextTokens;
    final window = i.contextWindow;
    final limit = i.highestLimit;
    return [
      if (fraction != null) 'Context ${(fraction * 100).round()}% used',
      if (fraction != null && tokens != null && window != null)
        '${_count(tokens)} of ${_count(window)} tokens · '
            '${_count(math.max(0, window - tokens))} left',
      if (i.contextRecounting) 'Context compacted, counted at the next reply',
      if (limit != null) 'Limit ${limit.round()}% used',
      'Click for session details',
    ].join('\n');
  }

  /// The model and effort menu.
  Future<void> _pickModel(BuildContext context, BuildContext anchor) async {
    final picked = await showModelMenu(
      context,
      anchor: anchor,
      listenable: listenable,
      info: info,
      efforts: onPickEffort != null,
      onUltracode: onUltracode,
    );
    if (picked == null) return;
    if (picked.effort) {
      onPickEffort?.call(picked.value);
    } else {
      onPickModel?.call(picked.value!);
    }
  }
}

class _Details extends StatelessWidget {
  const _Details({
    required this.info,
    required this.close,
    required this.canCompact,
    this.split = false,
  });

  final bool split;
  final ComposerInfo info;
  final void Function([String?]) close;
  final bool canCompact;

  static String _usd(double v) => '\$${v.toStringAsFixed(2)}';

  static String _two(int n) => n.toString().padLeft(2, '0');

  /// `as of 12:00`, with how old once it is old enough to matter.
  static String _asOf(DateTime at, DateTime now) {
    final local = at.toLocal();
    final age = now.difference(at);
    final old = age >= ClaudeChat.quotaEvery * 2;
    return 'as of ${_two(local.hour)}:${_two(local.minute)}'
        '${old ? ' · ${age.inMinutes} min ago' : ''}';
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final now = chatNow();
    final i = info;
    Widget label(String text) => SizedBox(
      width: 96,
      child: TuiText(text, size: 12, tone: TuiTextTone.dim),
    );
    Widget row(
      String name,
      Widget value, {
      Widget? trailing,
      VoidCallback? onTap,
      String? tip,
    }) {
      final content = Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            label(name),
            Expanded(child: value),
            ?trailing,
          ],
        ),
      );
      if (tip != null) {
        return TuiTooltip(message: tip, showOnTap: true, child: content);
      }
      return onTap == null
          ? content
          : InkWell(
              key: ValueKey('detail-$name'),
              hoverColor: p.selection,
              onTap: onTap,
              child: content,
            );
    }

    Widget bar(double fraction, {bool danger = false, bool warn = false}) =>
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: TuiProgressBar(
            value: fraction.clamp(0.0, 1.0),
            height: 4,
            tone: danger || warn
                ? TuiProgressTone.danger
                : TuiProgressTone.accent,
          ),
        );
    final fraction = i.fraction;
    final full =
        fraction != null &&
        fraction >=
            (split ? InfoChip.splitWarnFraction : InfoChip.warnFraction);
    final windowNames = {
      'Session (5 h)': '5-hour limit',
      'Weekly': 'Weekly limit',
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: TuiText(
            (i.title ?? 'Session').toUpperCase(),
            size: 10,
            tone: TuiTextTone.dim,
          ),
        ),
        // A row to pick from is drawn even before Claude has said which model
        // it runs: its value then reads Default, which is no figure of Claude's.
        if (i.shownName != null || i.shownId != null || i.canPickModel)
          row(
            'Model',
            TuiText(
              i.shownName ?? i.shownId ?? 'Default',
              size: 12,
              bold: true,
            ),
            trailing:
                i.shownName != null &&
                    i.shownId != null &&
                    i.shownName != i.shownId
                ? TuiText(i.shownId!, size: 11, tone: TuiTextTone.dim)
                : null,
            onTap: i.canPickModel ? () => close('model') : null,
          ),
        if (effortInUse(i) != null || i.canPickEffort)
          row(
            'Effort',
            TuiText(effortInUse(i) ?? 'Default', size: 12, bold: true),
            onTap: i.canPickEffort ? () => close('effort') : null,
          ),
        if (i.contextRecounting)
          row(
            'Context',
            const TuiText(
              'compacted · counted at the next reply',
              size: 12,
              tone: TuiTextTone.dim,
            ),
          )
        else if (fraction != null)
          row(
            'Context',
            tip: '${(fraction * 100).round()}%',
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: TuiText(
                    '${_count(i.contextTokens!)} of ${_count(i.contextWindow!)}',
                    size: 11,
                    tone: split && full ? TuiTextTone.red : TuiTextTone.dim,
                  ),
                ),
                bar(fraction, warn: full),
              ],
            ),
          ),
        if (i.tokensIn != null && i.tokensOut != null)
          row(
            'Tokens',
            Row(
              children: [
                TuiText('↑ ${_count(i.tokensIn!)} in', size: 12, bold: true),
                const Spacer(),
                TuiText(
                  '↓ ${_count(i.tokensOut!)} out',
                  size: 11,
                  tone: TuiTextTone.dim,
                ),
              ],
            ),
          ),
        for (final w in i.limits)
          row(
            windowNames[w.label] ?? w.label,
            tip: '${w.percent.round()}%',
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // From the right; a reset the host printed in words can be
                // long.
                Align(
                  alignment: Alignment.centerRight,
                  child:
                      w.resetsAt != null && resetsIn(w.resetsAt!, now) != null
                      ? TuiText(
                          split && w.label.startsWith('Weekly')
                              ? 'resets ${resetsOn(w.resetsAt!)}'
                              : 'resets in ${resetsIn(w.resetsAt!, now)}',
                          size: 11,
                          tone: w.percent >= 90
                              ? TuiTextTone.red
                              : TuiTextTone.dim,
                        )
                      : w.resetsText != null
                      ? TuiText(
                          'resets ${w.resetsText}',
                          size: 11,
                          tone: split && w.percent >= 90
                              ? TuiTextTone.red
                              : TuiTextTone.dim,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        )
                      : const SizedBox.shrink(),
                ),
                bar(w.percent / 100, danger: w.percent >= 90),
              ],
            ),
          ),
        if (i.costUsd != null)
          row('Session cost', TuiText(_usd(i.costUsd!), size: 12, bold: true)),
        if (i.running != null)
          row('Running', TuiText(i.running!, size: 12, bold: true)),
        if (i.pickHint != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: TuiText(i.pickHint!, size: 11, tone: TuiTextTone.dim),
          ),
        if (i.effortPickHint != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: TuiText(i.effortPickHint!, size: 11, tone: TuiTextTone.dim),
          ),
        if (i.effortHint != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: TuiText(i.effortHint!, size: 11, tone: TuiTextTone.dim),
          ),
        if (i.limits.isEmpty && i.limitsNotReported)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: TuiText(
              "Claude Code didn't report plan usage.",
              size: 11,
              tone: TuiTextTone.dim,
            ),
          ),
        if (i.limits.isNotEmpty && i.limitsAsOf != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: TuiText(
              _asOf(i.limitsAsOf!, now),
              size: 11,
              tone: TuiTextTone.dim,
            ),
          ),
        if (canCompact)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TuiButton(
                  label: 'Compact now',
                  variant: TuiButtonVariant.secondary,
                  logName: 'Compact',
                  onPressed: i.canCompact ? () => close('compact') : null,
                ),
                const TuiText('/compact', size: 11, tone: TuiTextTone.dim),
              ],
            ),
          ),
      ],
    );
  }
}

/// "Context 85% full · Compact frees space" over the composer, from 85%.
class ContextFullBar extends StatelessWidget {
  const ContextFullBar({
    super.key,
    required this.percent,
    required this.onCompact,
  });

  final int percent;
  final VoidCallback? onCompact;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Container(
      key: const ValueKey('context-full-bar'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: p.yellow.withValues(alpha: 0.12),
        border: Border(top: BorderSide(color: p.yellow.withValues(alpha: 0.5))),
      ),
      child: Row(
        children: [
          Expanded(
            child: TuiText(
              'Context $percent% full · Compact frees space',
              size: 12,
              tone: TuiTextTone.yellow,
            ),
          ),
          TuiButton(
            label: 'Compact',
            variant: TuiButtonVariant.secondary,
            logName: 'Compact bar',
            onPressed: onCompact,
          ),
        ],
      ),
    );
  }
}

/// A ring that fills as the context window is used, in the warning colour
/// from 80%.
class ContextGauge extends StatelessWidget {
  const ContextGauge({
    super.key,
    required this.fraction,
    required this.warn,
    this.warnColor,
  });

  final double fraction;
  final bool warn;

  /// The warning's colour where it is not the usual yellow.
  final Color? warnColor;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return CustomPaint(
      size: const Size.square(18),
      painter: _GaugePainter(
        fraction: fraction.clamp(0.0, 1.0),
        track: p.border,
        fill: warn ? warnColor ?? p.yellow : p.dim,
      ),
    );
  }
}

class _GaugePainter extends CustomPainter {
  const _GaugePainter({
    required this.fraction,
    required this.track,
    required this.fill,
  });

  final double fraction;
  final Color track;
  final Color fill;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(1.5);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    canvas.drawArc(rect, 0, math.pi * 2, false, stroke..color = track);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      math.pi * 2 * fraction,
      false,
      stroke..color = fill,
    );
  }

  @override
  bool shouldRepaint(_GaugePainter old) =>
      old.fraction != fraction || old.track != track || old.fill != fill;
}
