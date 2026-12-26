import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../chat/slash_commands.dart';
import 'tui.dart';

/// The list of slash commands that opens above the chat's box when it starts
/// with `/`, as Discord's does: each group under a heading, each command its
/// name, what it takes and what it does, narrowed as the name is typed.
/// Up and Down move through it, Enter or Tab or a tap put `/name ` in the
/// box, and Escape closes it until the box is emptied of its `/`.
///
/// It wraps the box: the box keeps its focus, and the keys the list wants
/// reach it first, only while it is open.
///
/// TODO(termul): termul has no command palette or autocomplete; this is
/// built from its box, section label, key hint and text.
class SlashCommandMenu extends StatefulWidget {
  const SlashCommandMenu({
    super.key,
    required this.controller,
    required this.commands,
    required this.child,
    this.onRefresh,
    this.onOpen,
    this.openState,
    this.enabled = true,
    this.card = false,
    this.below = false,
    this.places = const {},
  });

  /// Where a card's group comes from, after its heading: the machine, the
  /// folder.
  final Map<SlashGroup, String> places;

  /// The list opens under what it wraps, for a box with a panel's title and
  /// chips over it. It then closes at a tap outside, and at its ✕, too.
  final bool below;

  /// Composer v2's card: rounded, each group under its heading with no heading
  /// of the list's own, the name and what it does in two columns, and the keys
  /// at its foot.
  final bool card;

  /// Whether the box under it takes input. The list is shut, and answers no
  /// key, while it does not: what is picked from it would go nowhere.
  final bool enabled;

  /// Set to whether the list is open, for the box under it to leave Enter
  /// and Tab to the list meanwhile.
  final ValueNotifier<bool>? openState;

  /// Called as the list opens, for the host's commands to be read the first
  /// time they are wanted rather than with every connection.
  final VoidCallback? onOpen;

  final TextEditingController controller;

  /// The host's commands: null while they are being read, an error when
  /// they could not be.
  final AsyncSnapshot<List<SlashCommand>> commands;

  /// Reads the host's commands again: the ↻ in the list's heading.
  final VoidCallback? onRefresh;

  final Widget child;

  @override
  State<SlashCommandMenu> createState() => _SlashCommandMenuState();
}

class _SlashCommandMenuState extends State<SlashCommandMenu> {
  var _dismissed = false;
  var _at = 0;
  final _list = ScrollController();

  /// The list is drawn in the overlay, over the conversation and anchored
  /// to the top of what it wraps, so it never adds to the page's height: a
  /// phone with its keyboard up, at a large text size, has no height to
  /// give it.
  final _portal = OverlayPortalController();
  final _link = LayerLink();
  final _anchor = GlobalKey();

  /// The box and its list, for a tap outside both.
  final _region = Object();

  void _showOrHide() {
    if (!mounted) return;
    if (_open) {
      _portal.show();
    } else {
      _portal.hide();
    }
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onText);
    // A box that already holds a `/` opens its list at once.
    if (_queryOf(widget.controller.text) != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onText();
      });
    }
  }

  @override
  void didUpdateWidget(SlashCommandMenu old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onText);
      widget.controller.addListener(_onText);
    }
    // The commands may have come in, or gone, and the box may have been shut
    // or opened: what there is to pick changed. The overlay follows after
    // this frame, not during it.
    _tellOpen();
    if (old.enabled != widget.enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _showOrHide());
    }
  }

  @override
  void dispose() {
    widget.openState?.value = false;
    widget.controller.removeListener(_onText);
    _list.dispose();
    super.dispose();
  }

  String? _query;

  void _onText() {
    final query = _queryOf(widget.controller.text);
    if (query == _query) return;
    final opens = _query == null && query != null;
    setState(() {
      if (query == null) _dismissed = false;
      _query = query;
      _at = 0;
    });
    if (opens) widget.onOpen?.call();
    _tellOpen();
    _showOrHide();
  }

  /// What follows the `/` while a command name is still being typed: the
  /// box holding `/` and no space yet. Null otherwise.
  static String? _queryOf(String text) {
    if (!text.startsWith('/')) return null;
    final rest = text.substring(1);
    return rest.contains(RegExp(r'\s')) ? null : rest;
  }

  bool get _open => widget.enabled && _query != null && !_dismissed;

  /// Open with something to pick: only then does the list take Enter from
  /// the box. A list still reading, failed, or matching nothing leaves Enter
  /// to the box, so a send still sends or is refused there.
  void _tellOpen() => widget.openState?.value = _open && _matches.isNotEmpty;

  List<SlashCommand> get _matches => switch (widget.commands.data) {
    final all? => SlashCommand.matching(all, _query ?? ''),
    null => const [],
  };

  void _pick(SlashCommand command) {
    final text = '/${command.name} ';
    widget.controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  /// Shut until the box is emptied of its `/`.
  void _close() {
    if (!_open) return;
    setState(() => _dismissed = true);
    _tellOpen();
    _showOrHide();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_open || event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final matches = _matches;
    if (key == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    if (matches.isEmpty) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      final step = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
      setState(() => _at = (_at + step) % matches.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.tab) {
      _pick(matches[_at.clamp(0, matches.length - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: _portal,
    // Built here, so it keeps this place's theme and text size, and drawn
    // in the overlay.
    overlayChildBuilder: _overlay,
    child: CompositedTransformTarget(
      link: _link,
      child: Focus(
        key: _anchor,
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: widget.below
            ? TapRegion(
                groupId: _region,
                onTapOutside: (_) => _close(),
                child: widget.child,
              )
            : widget.child,
      ),
    ),
  );

  /// The list, as wide as what it wraps, its bottom on that one's top, and
  /// no taller than the room above it below the status bar.
  Widget _overlay(BuildContext context) {
    final box = _anchor.currentContext?.findRenderObject() as RenderBox?;
    if (!_open || box == null || !box.hasSize) return const SizedBox.shrink();
    final top = box.localToGlobal(Offset.zero).dy;
    final media = MediaQuery.of(context);
    final below = widget.below;
    final room = below
        ? media.size.height -
              media.viewInsets.bottom -
              (top + box.size.height) -
              16
        : top - media.padding.top - 8;
    if (room < 48) return const SizedBox.shrink();
    final list = ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: room.clamp(48, widget.card ? 360 : 300),
      ),
      child: _menu(context, box.size.width),
    );
    return CompositedTransformFollower(
      link: _link,
      showWhenUnlinked: false,
      targetAnchor: below ? Alignment.bottomLeft : Alignment.topLeft,
      followerAnchor: below ? Alignment.topLeft : Alignment.bottomLeft,
      offset: below
          ? const Offset(0, 8)
          : widget.card
          ? const Offset(0, -8)
          : Offset.zero,
      child: Align(
        alignment: below ? Alignment.topLeft : Alignment.bottomLeft,
        child: SizedBox(
          width: box.size.width,
          child: below ? TapRegion(groupId: _region, child: list) : list,
        ),
      ),
    );
  }

  Widget _menu(BuildContext context, double width) {
    final p = TermulThemeData.of(context).palette;
    final matches = _matches;
    final snapshot = widget.commands;
    // Each group's heading before its first command.
    final rows = <Object>[];
    SlashGroup? group;
    for (final command in matches) {
      if (command.group != group) rows.add(group = command.group);
      rows.add(command);
    }
    final Widget body;
    if (snapshot.hasError) {
      body = Padding(
        padding: const EdgeInsets.all(8),
        child: TuiText(
          'Could not read the commands: ${snapshot.error}',
          tone: TuiTextTone.red,
          size: 12,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
      );
    } else if (!snapshot.hasData) {
      body = const Padding(
        padding: EdgeInsets.all(8),
        child: Row(
          children: [
            SizedBox(width: 12, height: 12, child: TuiSpinner()),
            SizedBox(width: 8),
            TuiText('Reading the commands on the host…', size: 12),
          ],
        ),
      );
    } else if (rows.isEmpty) {
      body = Padding(
        padding: const EdgeInsets.all(8),
        child: TuiText(
          widget.card
              ? 'No matching commands'
              : 'No command chat can run starts with /$_query',
          tone: TuiTextTone.dim,
          size: 12,
        ),
      );
    } else {
      final at = _at.clamp(0, matches.length - 1);
      final highlighted = matches[at];
      body = ListView.builder(
        controller: _list,
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        itemCount: rows.length,
        itemBuilder: (context, index) => switch (rows[index]) {
          final SlashGroup group => Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            child: widget.card
                ? TuiText(
                    [
                      group == SlashGroup.builtIn ? 'Commands' : group.label,
                      ?widget.places[group],
                    ].join(' · '),
                    tone: TuiTextTone.dim,
                    size: 11,
                    bold: true,
                  )
                : TuiSectionLabel(group.label, caps: true),
          ),
          final SlashCommand command => _Row(
            command: command,
            highlighted: identical(command, highlighted),
            card: widget.card,
            columns: widget.card && width >= _columnsFrom,
            onTap: () => _pick(command),
          ),
          _ => const SizedBox.shrink(),
        },
      );
      _keepInView(rows.indexOf(highlighted), rows.length);
    }
    // Its height is the overlay's to cap; the list scrolls inside it.
    final media = MediaQuery.of(context);
    final refresh = IconButton(
      tooltip: 'Read the commands again',
      visualDensity: VisualDensity.compact,
      iconSize: 16,
      onPressed: widget.onRefresh,
      icon: const Icon(Icons.refresh),
    );
    if (widget.card) {
      final hints = media.size.width >= _hintsFrom;
      return ListCard(
        footer: hints || widget.onRefresh != null || widget.below
            ? Row(
                children: [
                  if (hints) const ListCardHints(),
                  const Spacer(),
                  if (widget.onRefresh != null) refresh,
                  if (widget.below)
                    IconButton(
                      key: const ValueKey('slash-close'),
                      tooltip: 'Close the list',
                      visualDensity: VisualDensity.compact,
                      iconSize: 16,
                      onPressed: _close,
                      icon: const Icon(Icons.close),
                    ),
                ],
              )
            : null,
        child: body,
      );
    }
    return Material(
      type: MaterialType.transparency,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: p.panel,
          border: Border.all(color: p.border),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const SizedBox(width: 8),
                Expanded(
                  child: TuiText(
                    _query!.isEmpty ? 'Commands' : 'Commands matching /$_query',
                    tone: TuiTextTone.muted,
                    size: 11,
                    bold: true,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                // Keys are for a keyboard, and only where they fit.
                if (media.size.width >= _hintsFrom) ...const [
                  TuiKeyHint(
                    keys: 'up and down',
                    icons: [Icons.arrow_upward, Icons.arrow_downward],
                    label: 'move',
                  ),
                  SizedBox(width: 8),
                  TuiKeyHint(
                    keys: 'enter',
                    icons: [Icons.keyboard_return],
                    label: 'pick',
                  ),
                  SizedBox(width: 8),
                  TuiKeyHint(keys: 'esc', label: 'close'),
                ],
                refresh,
              ],
            ),
            TuiDivider(),
            Flexible(child: body),
          ],
        ),
      ),
    );
  }

  /// From this width the heading has room for its key hints.
  static const _hintsFrom = 600.0;

  /// From this width a card's row has room for two columns.
  static const _columnsFrom = 480.0;

  /// Scrolls the list so the highlighted row stays on screen as the arrows
  /// move it. ponytail: by the row's share of the list, rows being near one
  /// height; measure them if a long list drifts.
  void _keepInView(int row, int rows) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_list.hasClients || rows == 0) return;
      final position = _list.position;
      final extent = position.maxScrollExtent + position.viewportDimension;
      final top = extent * row / rows;
      final bottom = extent * (row + 1) / rows;
      if (top < position.pixels) {
        _list.jumpTo(top);
      } else if (bottom > position.pixels + position.viewportDimension) {
        _list.jumpTo(
          (bottom - position.viewportDimension).clamp(
            0,
            position.maxScrollExtent,
          ),
        );
      }
    });
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.command,
    required this.highlighted,
    required this.onTap,
    this.card = false,
    this.columns = false,
  });

  final SlashCommand command;
  final bool highlighted;
  final VoidCallback onTap;
  final bool card;

  /// Name and description side by side rather than one over the other.
  final bool columns;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      button: true,
      selected: highlighted,
      label: '/${command.name}',
      child: InkWell(
        onTap: onTap,
        borderRadius: card ? BorderRadius.circular(8) : null,
        child: Container(
          // One height for every row, however narrow the page: each line
          // is cut rather than wrapped, so the row is as tall at any text
          // size, the content size from Settings among it.
          decoration: BoxDecoration(
            color: highlighted ? p.selection : null,
            borderRadius: card ? BorderRadius.circular(8) : null,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                slashIcon(command),
                key: ValueKey('slash-icon-${command.name}'),
                size: 16,
                color: card && highlighted ? p.accent : p.dim,
              ),
              const SizedBox(width: 10),
              if (columns) ...[
                SizedBox(width: 180, child: _name(p)),
                const SizedBox(width: 8),
                Expanded(child: _about()),
              ] else
                Expanded(child: _text(p)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _text(TermulPalette p) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [_name(p), if (command.description.isNotEmpty) _about()],
  );

  Widget _name(TermulPalette p) => Row(
    children: [
      Flexible(
        flex: 3,
        child: TuiText(
          '/${command.name}',
          tone: card ? TuiTextTone.normal : TuiTextTone.accent,
          size: 13,
          bold: true,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      if (command.argumentHint.isNotEmpty) ...[
        const SizedBox(width: 8),
        Flexible(
          flex: 2,
          child: TuiText(
            command.argumentHint,
            tone: TuiTextTone.dim,
            size: 12,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    ],
  );

  Widget _about() => TuiText(
    command.description,
    tone: TuiTextTone.muted,
    size: 12,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );
}

/// The card a list over composer v2 is drawn in: rounded, its rows, and a
/// [footer] under them.
class ListCard extends StatelessWidget {
  const ListCard({super.key, required this.child, this.footer});

  final Widget child;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Material(
      type: MaterialType.transparency,
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: p.panel,
          border: Border.all(color: p.border),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(child: child),
            if (footer != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 0, 0),
                child: footer,
              ),
          ],
        ),
      ),
    );
  }
}

/// The keys a list card takes.
class ListCardHints extends StatelessWidget {
  const ListCardHints({super.key});

  @override
  Widget build(BuildContext context) => const Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      TuiKeyHint(
        keys: 'up and down',
        icons: [Icons.arrow_upward, Icons.arrow_downward],
        label: 'move',
      ),
      SizedBox(width: 8),
      TuiKeyHint(
        keys: 'enter',
        icons: [Icons.keyboard_return],
        label: 'insert',
      ),
      SizedBox(width: 8),
      TuiKeyHint(keys: 'esc', label: 'close'),
    ],
  );
}

/// The icon of a command, from the icon set the Mode menu draws from: the
/// built-ins each their own, a skill or a command of the user's a generic one,
/// and anything from a plugin or an MCP server a plug.
IconData slashIcon(SlashCommand command) {
  if (command.name.startsWith('mcp__') || command.name.contains('(MCP)')) {
    return Icons.power_outlined;
  }
  return switch (command.group) {
    SlashGroup.builtIn => switch (command.name) {
      'compact' => Icons.compress,
      'clear' => Icons.cleaning_services_outlined,
      'code-review' => Icons.search,
      'security-review' => Icons.shield_outlined,
      'context' => Icons.speed,
      'verify' => Icons.check_circle_outline,
      'model' => Icons.memory,
      'help' => Icons.help_outline,
      'init' => Icons.flag_outlined,
      'simplify' => Icons.auto_fix_high,
      'debug' => Icons.bug_report_outlined,
      'batch' => Icons.layers_outlined,
      'recap' => Icons.history,
      'color' => Icons.palette_outlined,
      'login' => Icons.login,
      _ => Icons.terminal,
    },
    SlashGroup.yours => Icons.code,
    SlashGroup.skills => Icons.extension_outlined,
    SlashGroup.plugins => Icons.power_outlined,
  };
}
