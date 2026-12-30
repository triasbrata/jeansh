import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_search.dart';
import '../tui.dart';

/// Where choosing a row goes: an agent, and the message in it to scroll to.
typedef PaletteChoice = ({String ws, String tab, String? uuid});

/// What the palette returns for its "Import Claude sessions…" row, which is
/// not an agent.
const PaletteChoice importChoice = (ws: '', tab: '', uuid: null);

/// A recently opened agent, a row of the palette before anything is typed.
class PaletteRecent {
  const PaletteRecent({
    required this.ws,
    required this.tab,
    required this.where,
    this.status = '',
  });
  final String ws;
  final String tab;

  /// `workspace › project › agent`.
  final String where;
  final String status;
}

/// Cmd+K: a palette at the top of the window to find a message in any agent of
/// this host, or, with nothing typed, to switch to one opened lately. On a
/// phone it is a [page] of its own, ‹ going back.
Future<PaletteChoice?> showAgentPalette(
  BuildContext context, {
  required AgentSearch search,
  required List<PaletteRecent> recent,
  ({String ws, String tab})? first,
  bool page = false,
}) {
  Widget palette(BuildContext context) =>
      AgentPalette(search: search, recent: recent, first: first, page: page);
  if (page) {
    return Navigator.of(context)
        .push<PaletteChoice>(MaterialPageRoute(builder: palette));
  }
  return showDialog<PaletteChoice>(
    context: context,
    barrierColor: TermulThemeData.of(context).palette.text
        .withValues(alpha: 0.25),
    builder: palette,
  );
}

class AgentPalette extends StatefulWidget {
  const AgentPalette({
    super.key,
    required this.search,
    required this.recent,
    this.first,
    this.page = false,
  });

  /// A phone's: the whole screen, each hit headed by its agent's name.
  final bool page;

  /// The agent on show, on a phone: its hits come first, under a heading of
  /// their own, and every other agent's below under another.
  final ({String ws, String tab})? first;

  final AgentSearch search;
  final List<PaletteRecent> recent;

  @override
  State<AgentPalette> createState() => _AgentPaletteState();
}

class _AgentPaletteState extends State<AgentPalette> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  int _index = 0;

  @override
  void initState() {
    super.initState();
    widget.search.addListener(_changed);
  }

  @override
  void dispose() {
    widget.search.removeListener(_changed);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() => _index = _index.clamp(0, (_count - 1).clamp(0, 1 << 20)));
  }

  bool get _typing => _text.text.trim().isNotEmpty;

  // The action, as the first row, only when the words typed are part of
  // "import claude sessions": with nothing typed Enter opens the first recent
  // agent, as it always did.
  bool get _importRow =>
      _typing &&
      'import claude sessions'.contains(_text.text.trim().toLowerCase());

  bool _isFirst(AgentHit h) =>
      h.ws == widget.first?.ws && h.tab == widget.first?.tab;

  /// The hits in the order listed.
  List<AgentHit> get _hits {
    // The error is all that shows: nothing unseen for Enter to open.
    if (widget.search.state.error != null) return const [];
    final hits = widget.search.state.hits;
    if (widget.first == null) return hits;
    return [...hits.where(_isFirst), ...hits.where((h) => !_isFirst(h))];
  }

  int get _count =>
      (_importRow ? 1 : 0) + (_typing ? _hits.length : widget.recent.length);

  void _move(int by) {
    if (_count == 0) return;
    setState(() => _index = (_index + by).clamp(0, _count - 1));
  }

  /// The pointer moved over the row [i]: the keys go on from it.
  void _point(int i) {
    if (i != _index) setState(() => _index = i);
  }

  void _choose(int i) {
    if (i < 0 || i >= _count) return;
    if (_importRow) {
      if (i == 0) return Navigator.pop(context, importChoice);
      i -= 1;
    }
    if (_typing) {
      final h = _hits[i];
      Navigator.pop(context, (
        ws: h.ws,
        tab: h.tab,
        uuid: h.uuid.isEmpty ? null : h.uuid,
      ));
    } else {
      final r = widget.recent[i];
      Navigator.pop(context, (ws: r.ws, tab: r.tab, uuid: null));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final state = widget.search.state;
    final field = TextField(
      key: const ValueKey('palette-field'),
      controller: _text,
      focusNode: _focus,
      autofocus: true,
      style: Theme.of(context).textTheme.bodyMedium,
      decoration: const InputDecoration(
        hintText: 'Search the agents of this host…',
        border: InputBorder.none,
        isDense: true,
        prefixIcon: Icon(Icons.search, size: 18),
      ),
      onChanged: (v) {
        widget.search.query(v);
        setState(() => _index = 0);
      },
    );
    final body = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
        const SingleActivator(LogicalKeyboardKey.enter): () => _choose(_index),
        // A dialog closes on Escape by itself; a page does not.
        if (widget.page)
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.pop(context),
      },
      child: Column(
        mainAxisSize: widget.page ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(10),
            child: widget.page
                ? Row(
                    children: [
                      IconButton(
                        tooltip: 'Back',
                        icon: const Icon(Icons.arrow_back, size: 18),
                        onPressed: () => Navigator.pop(context),
                      ),
                      Expanded(child: field),
                    ],
                  )
                : field,
          ),
          Divider(height: 1, color: p.border),
          if (_importRow)
            _Row(
              key: const ValueKey('palette-import'),
              selected: _index == 0,
              onPoint: () => _point(0),
              onTap: () => _choose(0),
              icon: Icons.download_outlined,
              title: const Text('Import Claude sessions…'),
              subtitle:
                  'Bring sessions Claude Code already has into a workspace',
            ),
          if (widget.page)
            Expanded(
              child: Align(
                alignment: Alignment.topLeft,
                child: _list(context, state),
              ),
            )
          else
            Flexible(child: _list(context, state)),
        ],
      ),
    );
    if (widget.page) {
      return Scaffold(
        backgroundColor: p.bg,
        body: SafeArea(child: body),
      );
    }
    return Dialog(
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.fromLTRB(16, 56, 16, 16),
      backgroundColor: p.panel,
      shape: RoundedRectangleBorder(side: BorderSide(color: p.border)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 520),
        child: body,
      ),
    );
  }

  Widget _list(BuildContext context, AgentSearchState state) {
    final off = _importRow ? 1 : 0;
    if (!_typing) {
      if (widget.recent.isEmpty) {
        return const Padding(
          padding: EdgeInsets.all(16),
          child: TuiText('Nothing opened lately.', tone: TuiTextTone.muted),
        );
      }
      return ListView(
        shrinkWrap: true,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(14, 10, 14, 4),
            child: TuiText('RECENT', tone: TuiTextTone.muted, size: 11),
          ),
          for (final (i, r) in widget.recent.indexed)
            _Row(
              key: ValueKey('palette-row-$i'),
              selected: i + off == _index,
              onPoint: () => _point(i + off),
              onTap: () => _choose(i + off),
              icon: Icons.history,
              title: Text(r.where),
              subtitle: r.status,
            ),
        ],
      );
    }
    if (state.error != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: TuiText(state.error!, tone: TuiTextTone.red),
      );
    }
    if (state.hits.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: TuiText(
          state.searching ? 'Searching…' : 'No match.',
          tone: TuiTextTone.muted,
        ),
      );
    }
    final hits = _hits;
    final mine = widget.first == null ? 0 : hits.where(_isFirst).length;
    return ListView(
      shrinkWrap: true,
      children: [
        for (final (i, h) in hits.indexed) ...[
          if (widget.first != null && (i == 0 || i == mine))
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
              child: TuiText(
                i < mine ? 'THIS AGENT' : 'OTHER AGENTS',
                tone: TuiTextTone.muted,
                size: 11,
              ),
            ),
          _Row(
            key: ValueKey('palette-row-$i'),
            selected: i + off == _index,
            onPoint: () => _point(i + off),
            onTap: () => _choose(i + off),
            icon: switch (h.role) {
              'user' => Icons.person_outline,
              'assistant' => Icons.auto_awesome_outlined,
              _ => Icons.label_outline,
            },
            // On a phone the agent's name comes first, where a long
            // workspace name cannot cut it off.
            title: widget.page
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TuiText(
                        h.tabName,
                        bold: true,
                        overflow: TextOverflow.ellipsis,
                      ),
                      _Highlighted(h.snippet, h.match),
                    ],
                  )
                : _Highlighted(h.snippet, h.match),
            subtitle: [
              widget.page ? '${h.wsName} › ${h.projectName}' : h.where,
              if (h.time != null) agentAgo(h.time),
            ].join(' · '),
          ),
        ],
        if (state.truncated)
          const Padding(
            padding: EdgeInsets.all(10),
            child: TuiText(
              'Showing the newest matches only. Type more to narrow it.',
              tone: TuiTextTone.muted,
              size: 11,
            ),
          ),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.selected,
    required this.onPoint,
    required this.onTap,
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final bool selected;
  final VoidCallback onPoint;
  final VoidCallback onTap;
  final IconData icon;
  final Widget title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return TuiPickRow(
      onPoint: onPoint,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        color: selected ? p.selection : null,
        child: Row(
          children: [
            Icon(icon, size: 16, color: p.muted),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DefaultTextStyle.merge(
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    child: title,
                  ),
                  if (subtitle.isNotEmpty)
                    TuiText(
                      subtitle,
                      tone: TuiTextTone.muted,
                      size: 11,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// [text] with the [ranges] set in the accent colour and bold.
class _Highlighted extends StatelessWidget {
  const _Highlighted(this.text, this.ranges);
  final String text;
  final List<(int, int)> ranges;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final spans = <TextSpan>[];
    var at = 0;
    for (final (a, b) in [...ranges]..sort((x, y) => x.$1.compareTo(y.$1))) {
      if (a < at) continue;
      if (a > at) spans.add(TextSpan(text: text.substring(at, a)));
      spans.add(
        TextSpan(
          text: text.substring(a, b),
          style: TextStyle(
            color: p.accent,
            fontWeight: FontWeight.w700,
            backgroundColor: p.selection,
          ),
        ),
      );
      at = b;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    return Text.rich(
      TextSpan(children: spans),
      style: Theme.of(context).textTheme.bodyMedium,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}
