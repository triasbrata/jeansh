import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../db/history/mongo_query_history.dart';
import '../../db/wire.dart' show DbException;
import '../../platform.dart';
import '../../telemetry/tap_log.dart';
import '../redis/redis_support.dart' show askText;
import '../termul/components.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../toast.dart';

/// "4 minutes ago", then, past a day, the date.
String queryAgo(DateTime at, DateTime now) {
  final d = now.difference(at);
  if (d.inSeconds < 45) return 'just now';
  if (d.inMinutes < 60) {
    final m = d.inMinutes < 1 ? 1 : d.inMinutes;
    return '$m minute${m == 1 ? '' : 's'} ago';
  }
  if (d.inHours < 24) {
    return '${d.inHours} hour${d.inHours == 1 ? '' : 's'} ago';
  }
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  final y = at.year == now.year ? '' : ' ${at.year}';
  return '${at.day} ${months[at.month - 1]}$y';
}

/// A saved query's parts as one object, the way the panel and Copy show it:
/// only what was set.
Map<String, Object?> savedQueryParts(MongoSavedQuery q) => {
  'filter': _decode(q.filter),
  if (q.project.isNotEmpty) 'project': _decode(q.project),
  if (q.sort.isNotEmpty) 'sort': _decode(q.sort),
  'limit': ?q.size,
  if (q.skip != 0) 'skip': q.skip,
};

Object? _decode(String s) {
  try {
    return jsonDecode(s);
  } on FormatException {
    return s;
  }
}

String prettyJson(Object? v) => const JsonEncoder.withIndent('  ').convert(v);

/// One line the way the shell writes it: `{ status: "pending" }`.
String shellLine(Object? v) {
  if (v is Map) {
    if (v.isEmpty) return '{}';
    final id = RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$');
    return '{ ${[for (final MapEntry(:key, :value) in v.entries) '${id.hasMatch('$key') ? key : jsonEncode('$key')}: ${shellLine(value)}'].join(', ')} }';
  }
  if (v is List) return '[${v.map(shellLine).join(', ')}]';
  return jsonEncode(v);
}

/// JSON text with keys, strings, numbers and words in their own colours.
class JsonColored extends StatelessWidget {
  const JsonColored(this.text, {super.key, this.fontSize = 12.5});

  final String text;
  final double fontSize;

  static final _token = RegExp(
    r'("(?:\\.|[^"\\])*")(\s*:)?|(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)|\b(true|false|null)\b',
  );

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final spans = <TextSpan>[];
    var at = 0;
    for (final m in _token.allMatches(text)) {
      if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
      if (m.group(1) != null) {
        spans.add(
          TextSpan(
            text: m.group(1),
            style: TextStyle(color: m.group(2) != null ? p.blue : p.yellow),
          ),
        );
        if (m.group(2) != null) spans.add(TextSpan(text: m.group(2)));
      } else if (m.group(3) != null) {
        spans.add(
          TextSpan(
            text: m.group(3),
            style: TextStyle(color: p.cyan),
          ),
        );
      } else {
        spans.add(
          TextSpan(
            text: m.group(4),
            style: TextStyle(color: p.magenta),
          ),
        );
      }
      at = m.end;
    }
    if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
    return Text.rich(
      TextSpan(children: spans),
      style: TextStyle(
        fontFamily: TermulFonts.mono,
        fontSize: fontSize,
        color: p.text,
      ),
    );
  }
}

/// A saved query's parts, one under the other, as pretty JSON.
class MongoQueryParts extends StatelessWidget {
  const MongoQueryParts(this.query, {super.key});

  final MongoSavedQuery query;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final parts = savedQueryParts(query);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        for (final MapEntry(:key, :value) in parts.entries)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 56,
                child: Text(
                  key,
                  style: TextStyle(color: p.muted, fontSize: 11),
                ),
              ),
              Expanded(child: JsonColored(prettyJson(value))),
            ],
          ),
      ],
    );
  }
}

/// The "Queries in db.collection" panel: Recents and Favorites. A card
/// fills the query bar through [onFill]; a second tap on it, or Enter, runs
/// it through [onRun].
class MongoHistoryPanel extends StatefulWidget {
  const MongoHistoryPanel({
    super.key,
    required this.store,
    required this.scope,
    required this.title,
    required this.onFill,
    required this.onRun,
    this.now,
  });

  final MongoQueryStore store;
  final String scope;
  final String title;
  final ValueChanged<MongoSavedQuery> onFill;
  final ValueChanged<MongoSavedQuery> onRun;

  /// The clock, for the "ago" lines.
  final DateTime Function()? now;

  @override
  State<MongoHistoryPanel> createState() => _MongoHistoryPanelState();
}

class _MongoHistoryPanelState extends State<MongoHistoryPanel> {
  var _tab = 0;
  List<MongoRecentQuery>? _recents;
  List<MongoFavoriteQuery>? _favorites;
  Object? _error;
  String? _selected;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await widget.store.recents(widget.scope);
      final f = await widget.store.favorites(widget.scope);
      if (!mounted) return;
      setState(() {
        _recents = r;
        _favorites = f;
        _error = null;
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _tap(MongoRecentQuery r) {
    if (_selected == r.id) {
      widget.onRun(r.query);
    } else {
      setState(() => _selected = r.id);
      widget.onFill(r.query);
    }
  }

  Future<void> _star(MongoRecentQuery r) async {
    final name = await askText(
      context,
      title: 'Save as a favorite',
      label: 'Name',
      confirm: 'Save',
    );
    if (name == null || !mounted) return;
    try {
      await widget.store.addFavorite(widget.scope, name, r.query);
    } on DbException catch (e) {
      if (mounted) showToast(context, e.message, type: TuiToastType.warning);
      return;
    }
    await _load();
    if (mounted) setState(() => _tab = 1);
  }

  Future<void> _rename(MongoFavoriteQuery f) async {
    final name = await askText(
      context,
      title: 'Rename favorite',
      label: 'Name',
      initial: f.name,
      confirm: 'Rename',
    );
    if (name == null || !mounted) return;
    try {
      await widget.store.renameFavorite(widget.scope, f.id, name);
    } on DbException catch (e) {
      if (mounted) showToast(context, e.message, type: TuiToastType.warning);
      return;
    }
    await _load();
  }

  Future<void> _copy(MongoSavedQuery q) async {
    await Clipboard.setData(
      ClipboardData(text: prettyJson(savedQueryParts(q))),
    );
    if (mounted) showToast(context, 'Query copied', type: TuiToastType.success);
  }

  Widget _card(
    TermulPalette p,
    MongoRecentQuery r, {
    required List<Widget> actions,
    String? name,
  }) {
    final chosen = _selected == r.id;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TuiBlock(
        key: ValueKey('history-card-${r.id}'),
        color: chosen ? p.selection : null,
        edge: chosen ? p.green : null,
        onTap: () => _tap(r),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 6,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    name ?? queryAgo(r.at, (widget.now ?? DateTime.now)()),
                    key: ValueKey('history-time-${r.id}'),
                    style: TextStyle(
                      color: name == null ? p.muted : p.green,
                      fontSize: 12,
                    ),
                  ),
                ),
                ...actions,
              ],
            ),
            MongoQueryParts(r.query),
          ],
        ),
      ),
    );
  }

  Widget _icon(
    Key key,
    IconData icon,
    String tooltip,
    String log,
    VoidCallback onTap,
  ) => TuiIconButton(
    key: key,
    icon: '',
    data: icon,
    size: isDesktop ? null : kMinInteractiveDimension,
    tooltip: tooltip,
    onPressed: () {
      logTap(context, log, 'button');
      onTap();
    },
  );

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final recents = _recents;
    final favorites = _favorites;
    Widget body;
    if (_error != null) {
      body = Padding(
        key: const ValueKey('history-error'),
        padding: const EdgeInsets.all(12),
        child: Text(
          'The saved queries could not be read on this device.',
          style: TextStyle(color: p.red),
        ),
      );
    } else if (recents == null || favorites == null) {
      body = const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: TuiSpinner()),
      );
    } else if (_tab == 0) {
      body = recents.isEmpty
          ? _empty(
              p,
              const ValueKey('history-empty'),
              'No queries yet',
              'A query is kept here once it has run without an error.',
            )
          : ListView(
              key: const ValueKey('history-recents'),
              shrinkWrap: true,
              padding: const EdgeInsets.all(12),
              children: [
                for (final r in recents)
                  _card(
                    p,
                    r,
                    actions: [
                      _icon(
                        ValueKey('history-star-${r.id}'),
                        Icons.star_outline,
                        'Save as a favorite',
                        'Mongo history favorite',
                        () => _star(r),
                      ),
                      _icon(
                        ValueKey('history-copy-${r.id}'),
                        Icons.copy,
                        'Copy query',
                        'Mongo history copy',
                        () => _copy(r.query),
                      ),
                      _icon(
                        ValueKey('history-delete-${r.id}'),
                        Icons.close,
                        'Delete query',
                        'Mongo history delete',
                        () async {
                          await widget.store.removeRecent(widget.scope, r.id);
                          await _load();
                        },
                      ),
                    ],
                  ),
              ],
            );
    } else {
      body = favorites.isEmpty
          ? _empty(
              p,
              const ValueKey('favorites-empty'),
              'No favorites yet',
              'Tap ☆ on a recent query to keep it under a name.',
            )
          : ListView(
              key: const ValueKey('history-favorites'),
              shrinkWrap: true,
              padding: const EdgeInsets.all(12),
              children: [
                for (final f in favorites)
                  _card(
                    p,
                    f,
                    name: f.name,
                    actions: [
                      _icon(
                        ValueKey('favorite-rename-${f.id}'),
                        Icons.drive_file_rename_outline,
                        'Rename favorite',
                        'Mongo favorite rename',
                        () => _rename(f),
                      ),
                      _icon(
                        ValueKey('favorite-copy-${f.id}'),
                        Icons.copy,
                        'Copy query',
                        'Mongo favorite copy',
                        () => _copy(f.query),
                      ),
                      _icon(
                        ValueKey('favorite-delete-${f.id}'),
                        Icons.close,
                        'Delete favorite',
                        'Mongo favorite delete',
                        () async {
                          await widget.store.removeFavorite(widget.scope, f.id);
                          await _load();
                        },
                      ),
                    ],
                  ),
              ],
            );
    }
    return Focus(
      autofocus: true,
      onKeyEvent: (_, e) {
        if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.enter) {
          final all = <MongoRecentQuery>[...?(_tab == 0 ? recents : favorites)];
          final i = all.indexWhere((r) => r.id == _selected);
          if (i >= 0) {
            widget.onRun(all[i].query);
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Text(
              widget.title,
              key: const ValueKey('history-title'),
              style: TextStyle(color: p.text, fontSize: 14),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TuiTabs(
                tabs: const ['Recents', 'Favorites'],
                index: _tab,
                onChanged: (i) => setState(() {
                  _tab = i;
                  _selected = null;
                }),
              ),
            ),
          ),
          Flexible(child: body),
        ],
      ),
    );
  }

  Widget _empty(TermulPalette p, Key key, String title, String text) => Padding(
    key: key,
    padding: const EdgeInsets.all(24),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Text(title, style: TextStyle(color: p.text, fontSize: 14)),
        Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(color: p.muted, fontSize: 12.5),
        ),
      ],
    ),
  );
}

/// The filters this collection has run, as a dropdown under the filter
/// field: each with how long ago, the highlighted one formatted at the right.
class MongoSuggestionList extends StatelessWidget {
  const MongoSuggestionList({
    super.key,
    required this.items,
    required this.highlighted,
    required this.onPoint,
    required this.onPick,
    required this.now,
    this.preview = true,
    this.maxWidth = 760,
  });

  final List<MongoRecentQuery> items;

  /// The row the keys picked, -1 for none.
  final int highlighted;

  /// The pointer moved over a row while one was picked: the pick goes there.
  final ValueChanged<int> onPoint;
  final ValueChanged<MongoRecentQuery> onPick;
  final DateTime now;
  final bool preview;

  /// No wider than the field it hangs from, so the buttons beside it stay
  /// reachable.
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final list = ListView(
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Text(
            'RECENT · THIS COLLECTION',
            style: TextStyle(color: p.green, fontSize: 11, letterSpacing: 1),
          ),
        ),
        for (final (i, r) in items.indexed)
          TuiPickRow(
            key: ValueKey('suggestion-$i'),
            canRequestFocus: false,
            onPoint: highlighted < 0 ? null : () => onPoint(i),
            onTap: () => onPick(r),
            child: Container(
              color: i == highlighted ? p.selection : null,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      shellLine(_decode(r.query.filter)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: TermulFonts.mono,
                        fontSize: 12.5,
                        color: p.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    queryAgo(r.at, now),
                    style: TextStyle(color: p.dim, fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
    final shown = highlighted >= 0 && highlighted < items.length
        ? items[highlighted]
        : null;
    return Material(
      key: const ValueKey('suggestions'),
      color: p.panel,
      elevation: 4,
      shape: Border.all(color: p.border),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: 320, maxWidth: maxWidth),
        child: preview
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 5, child: list),
                  Container(
                    key: const ValueKey('suggestion-preview'),
                    width: 240,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      border: Border(left: BorderSide(color: p.border)),
                    ),
                    child: shown == null
                        ? Text(
                            'Move down to see a query formatted.',
                            style: TextStyle(color: p.dim, fontSize: 12),
                          )
                        : SingleChildScrollView(
                            child: JsonColored(
                              prettyJson(_decode(shown.query.filter)),
                            ),
                          ),
                  ),
                ],
              )
            : list,
      ),
    );
  }
}
