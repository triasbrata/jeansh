import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/agent_search.dart';
import '../../platform.dart';
import '../tui.dart';
import '../v2/sidebar_row.dart';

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
  return showDialog<PaletteChoice>(context: context, builder: palette);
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
    // Opened to be typed into.
    _focus.requestFocus();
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
    final field = TuiSearchBox(
      fieldKey: const ValueKey('palette-field'),
      controller: _text,
      focusNode: _focus,
      touch: TermulCards.phone(context),
      hint: 'Search the agents of this host…',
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
                      TuiIconButton(
                        icon: '‹',
                        data: Icons.arrow_back,
                        tooltip: 'Back',
                        size: isDesktop ? null : kMinInteractiveDimension,
                        onPressed: () => Navigator.pop(context),
                      ),
                      const SizedBox(width: 4),
                      Expanded(child: field),
                    ],
                  )
                : field,
          ),
          const TuiDivider(),
          if (_importRow)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
              child: _row(
                0,
                key: const ValueKey('palette-import'),
                logName: 'Search import sessions',
                icon: Icons.download_outlined,
                label: 'Import Claude sessions…',
                line: 'Bring sessions Claude Code already has into a workspace',
              ),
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
    return TuiDialogFrame(
      alignment: Alignment.topCenter,
      insetPadding: const EdgeInsets.fromLTRB(16, 56, 16, 16),
      padding: EdgeInsets.zero,
      maxWidth: 680,
      maxHeight: 520,
      child: body,
    );
  }

  /// The row [i] of the list: a look of its own is [SidebarRow]'s to have.
  Widget _row(
    int i, {
    required Key key,
    required String logName,
    required IconData icon,
    required String label,
    String line = '',
    String? heading,
    List<(int, int)> marks = const [],
  }) => SidebarRow(
    key: key,
    selected: i == _index,
    onPoint: () => _point(i),
    onTap: () => _choose(i),
    logName: logName,
    touch: TermulCards.phone(context),
    icon: icon,
    heading: heading,
    label: label,
    marks: marks,
    lines: 2,
    subtitle: line.isEmpty
        ? null
        : TuiText(
            line,
            tone: TuiTextTone.muted,
            size: 11,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
  );

  Widget _heading(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
    child: TuiSectionLabel(title, caps: true),
  );

  static const _listPadding = EdgeInsets.fromLTRB(8, 4, 8, 8);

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
        padding: _listPadding,
        children: [
          _heading('Recent'),
          for (final (i, r) in widget.recent.indexed)
            _row(
              i + off,
              key: ValueKey('palette-row-$i'),
              logName: 'Search recent agent',
              icon: Icons.history,
              label: r.where,
              line: r.status,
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
      padding: _listPadding,
      children: [
        for (final (i, h) in hits.indexed) ...[
          if (widget.first != null && (i == 0 || i == mine))
            _heading(i < mine ? 'This agent' : 'Other agents'),
          _row(
            i + off,
            key: ValueKey('palette-row-$i'),
            logName: 'Search result',
            icon: switch (h.role) {
              'user' => Icons.person_outline,
              'assistant' => Icons.auto_awesome_outlined,
              _ => Icons.label_outline,
            },
            // On a phone the agent's name comes first, where a long
            // workspace name cannot cut it off.
            heading: widget.page ? h.tabName : null,
            label: h.snippet,
            marks: h.match,
            line: [
              widget.page ? '${h.wsName} › ${h.projectName}' : h.where,
              if (h.time != null) agentAgo(h.time),
            ].join(' · '),
          ),
        ],
        if (state.truncated)
          const Padding(
            padding: EdgeInsets.all(4),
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
