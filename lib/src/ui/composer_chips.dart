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

  /// Whether [modelId], [modelName] and [contextWindow] describe the model
  /// picked. After a pick they are still the last turn's, until a turn reports
  /// the new one. Default is no family: any reported model is what it is, and
  /// [modelId] is the alias itself until one is.
  bool get _ofPick {
    final pick = ChatModel.known(modelAlias);
    if (pick == null) return true;
    if (pick == ChatModel.defaultAlias) {
      return modelId != ChatModel.defaultAlias;
    }
    return InfoChip._family(modelId) == pick;
  }

  /// The model's name to show: the reported one, else the pick's own label.
  String? get shownName =>
      _ofPick ? modelName : ChatModel.shortName(modelAlias);

  /// The reported id, left out while it is another model's than the pick.
  String? get shownId => _ofPick ? modelId : null;

  /// Said only where Claude reported that window for the model picked.
  bool get millionContext => _ofPick && (contextWindow ?? 0) >= 1000000;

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
    return showTuiSheet<T>(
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
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: Colors.transparent,
    transitionDuration: Duration.zero,
    pageBuilder: (ctx, _, _) {
      final p = TermulThemeData.of(ctx).palette;
      final w = math.min(width, screen.width - 16);
      return Stack(
        children: [
          Positioned(
            // Never off the left edge, as under a button near it.
            left: fromLeft
                ? math.max(8, math.min(top.dx, screen.width - w - 8))
                : null,
            right: fromLeft
                ? null
                : math.max(
                    8,
                    math.min(screen.width - right, screen.width - w - 8),
                  ),
            top: under ? foot + 6 : null,
            bottom: under ? null : screen.height - top.dy + 6,
            width: w,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: tallest),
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

/// The model chip's one menu: the models, then the efforts. Gives back what
/// was picked, `effort` saying which of the two lists it is from, or null when
/// closed with nothing picked. [efforts] false leaves the efforts out.
Future<(bool effort, String value)?> showModelEffortMenu(
  BuildContext context, {
  required BuildContext anchor,
  required ComposerInfo info,
  bool efforts = true,
  String? footer,
  bool flip = false,
}) => showComposerMenu<(bool effort, String value)>(
  context,
  anchor: anchor,
  width: 264,
  flip: flip,
  footer: footer,
  entries: [
    const TuiMenuHeader('Model'),
    ...InfoChip._agentModels(info, (alias) => (false, alias)),
    if (efforts) ...[
      const TuiMenuDivider(),
      const TuiMenuHeader('Effort'),
      ...InfoChip._efforts(
        info,
        (level) => (true, level),
        withDefault: true,
        key: 'effort',
      ),
    ],
  ],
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
/// it takes its own confirm.
ChatPermission nextMode(ChatPermission mode) {
  const cycle = [
    ChatPermission.manual,
    ChatPermission.acceptEdits,
    ChatPermission.plan,
    ChatPermission.auto,
  ];
  final at = cycle.indexOf(mode);
  return cycle[(at + 1) % cycle.length];
}

/// Asks to turn Bypass on; true when the user confirmed.
Future<bool> confirmBypass(BuildContext context, {required bool restarts}) =>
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
    this.enabled = true,
    this.disabledHint,
    this.compact = false,
    this.box,
  });

  /// A narrow column: the icon alone.
  final bool compact;
  final ChatPermission mode;
  final ValueChanged<ChatPermission> onPick;
  final bool enabled;
  final String? disabledHint;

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
    final picked = await showComposerMenu<ChatPermission>(
      context,
      anchor: anchor,
      footer: 'Shift+Tab cycles modes · Bypass asks to confirm',
      entries: [const TuiMenuHeader('Mode'), ...modeEntries(mode, (m) => m)],
    );
    _refocus(box);
    if (picked != null) onPick(picked);
  }
}

/// The rows of the modes, [current] ticked.
List<TuiMenuItem<T>> modeEntries<T>(
  ChatPermission current,
  T Function(ChatPermission mode) value,
) => [
  for (final m in composerModes)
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
    final effort = i.effort == null
        ? null
        : ComposerInfo.shortEffort(i.effort!);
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
                await _pickModelAndEffort(context, anchor);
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
    final parts = [
      ?name,
      if (i.effort != null) ComposerInfo.shortEffort(i.effort!),
    ];
    // Said in full whatever the screen: the chip drops the version on a phone.
    final label = [
      ?model,
      if (i.effort != null) ComposerInfo.shortEffort(i.effort!),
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
      if (i.effort != null) 'effort ${i.effort}',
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
      case 'model' || 'effort' when part != null:
        await _pickModelAndEffort(context, anchor);
      case 'model':
        await _pickModel(context, anchor);
      case 'effort':
        await _pickEffort(context, anchor);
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

  /// Agent mode's one menu: the models, then the efforts.
  Future<void> _pickModelAndEffort(
    BuildContext context,
    BuildContext anchor,
  ) async {
    final i = info();
    final picked = await showModelEffortMenu(
      context,
      anchor: anchor,
      info: i,
      efforts: i.canPickEffort && onPickEffort != null,
      footer: 'Applies to the next message · /model',
    );
    if (picked == null) return;
    final (effort, value) = picked;
    (effort ? onPickEffort : onPickModel)?.call(value);
  }

  /// Agent mode's models, with Default: no model of this app's choosing.
  static List<TuiMenuItem<T>> _agentModels<T>(
    ComposerInfo i,
    T Function(String alias) value,
  ) {
    const lines = {
      ChatModel.defaultAlias: 'What your account uses',
      'opus': 'Deep work',
      'sonnet': 'Everyday coding',
      'fable': 'Hardest problems',
      'haiku': 'Quick answers',
    };
    final current = _currentModel(i);
    return [
      for (final m in ChatModel.choices)
        _model(
          i,
          m.alias,
          value(m.alias),
          // The version is known only for the model in use.
          m.alias == current &&
                  m.alias != ChatModel.defaultAlias &&
                  i.shownName != null
              ? i.shownName!
              : m.label,
          lines[m.alias]!,
          current,
        ),
    ];
  }

  static TuiMenuItem<T> _model<T>(
    ComposerInfo i,
    String alias,
    T value,
    String label,
    String line,
    String? current,
  ) => TuiMenuItem(
    key: ValueKey('choice-$alias'),
    value: value,
    label: label,
    line: line,
    leading: const Icon(Icons.auto_awesome),
    checked: alias == current,
    badge: alias == current && i.millionContext ? '1M context' : null,
  );

  static String? _currentModel(ComposerInfo i) =>
      ChatModel.known(i.modelAlias) ??
      ChatModel.known(i.modelId) ??
      _family(i.modelId) ??
      ChatModel.known(i.modelName?.split(' ').first.toLowerCase());

  Future<void> _pickModel(BuildContext context, BuildContext anchor) async {
    final i = info();
    // Where the picker puts the model's version, only the one in use is
    // known; the others show the alias's own name.
    const order = [
      ('opus', 'Most capable; best for hard, long work'),
      ('sonnet', 'Fast and strong for everyday coding'),
      ('haiku', 'Fastest and cheapest; quick edits'),
      ('fable', 'Newest family member'),
    ];
    final current = _currentModel(i);
    final picked = await showComposerMenu<String>(
      context,
      anchor: anchor,
      footer: 'Applies to the next message · /model',
      entries: [
        const TuiMenuHeader('Model'),
        for (final (alias, line) in order)
          _model(
            i,
            alias,
            alias,
            alias == current && i.shownName != null
                ? i.shownName!
                : ChatModel.choices.firstWhere((m) => m.alias == alias).label,
            line,
            current,
          ),
      ],
    );
    if (picked != null) onPickModel?.call(picked);
  }

  static String? _family(String? id) {
    final m = RegExp(r'^claude-([a-z]+)-').firstMatch(id ?? '');
    return ChatModel.known(m?.group(1));
  }

  Future<void> _pickEffort(BuildContext context, BuildContext anchor) async {
    final picked = await showComposerMenu<String>(
      context,
      anchor: anchor,
      width: 264,
      footer: 'Applies to the next message · /effort',
      entries: [
        const TuiMenuHeader('Effort'),
        ..._efforts(info(), (level) => level, withDefault: part != null),
      ],
    );
    if (picked != null) onPickEffort?.call(picked);
  }

  /// [withDefault] is Agent mode's: a Default row, which takes a pick back,
  /// and the levels capitalised. What a level costs is said on hover.
  static List<TuiMenuItem<T>> _efforts<T>(
    ComposerInfo i,
    T Function(String level) value, {
    bool withDefault = false,
    String key = 'choice',
  }) {
    const lines = {
      'low': 'Quick answers',
      'medium': 'Default balance',
      'high': 'Thinks longer · slower · more tokens',
      'xhigh': 'Thinks much longer · slower · more tokens',
      'max': 'Deepest thinking · slowest · most tokens',
    };
    TuiMenuItem<T> row(
      String id,
      String level,
      String label,
      String line,
      bool checked,
    ) => TuiMenuItem(
      key: ValueKey('$key-$id'),
      value: value(level),
      label: label,
      tooltip: line,
      leading: const Icon(Icons.bolt),
      checked: checked,
    );
    return [
      if (withDefault)
        row(
          'default',
          ChatEffort.defaultLabel,
          ChatEffort.defaultLabel,
          "The model's own",
          i.effort == null,
        ),
      for (final level in ChatEffort.levels)
        row(
          level,
          level,
          withDefault
              ? '${level[0].toUpperCase()}${level.substring(1)}'
              : level,
          lines[level]!,
          i.effort == level,
        ),
    ];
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
            trailing: i.shownName != null && i.shownId != null
                ? TuiText(i.shownId!, size: 11, tone: TuiTextTone.dim)
                : null,
            onTap: i.canPickModel ? () => close('model') : null,
          ),
        if (i.effort != null || i.canPickEffort)
          row(
            'Effort',
            TuiText(i.effort ?? 'Default', size: 12, bold: true),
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
