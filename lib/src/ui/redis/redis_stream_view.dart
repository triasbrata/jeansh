import 'dart:async';

import 'package:flutter/material.dart';

import '../../db/redis_ops.dart';
import '../../db/redis_stream.dart';
import '../../db/safety/safety_gate.dart' hide SqlDialect;
import '../db_states.dart';
import '../tui.dart';
import 'redis_support.dart';

/// Entries a page of XRANGE reads.
const redisStreamPage = 100;

/// A consumer with entries pending and nothing taken for this long is
/// reported as where the queue is stuck.
const redisStuckAfter = Duration(minutes: 5);

/// A stream key: its entries a page at a time (ID and fields as columns),
/// and its consumer groups with what each consumer holds pending. XDEL, XACK
/// and XCLAIM each show their exact command first, XDEL asking for the entry's
/// ID typed, and then go through the safety [gate].
class RedisStreamView extends StatefulWidget {
  const RedisStreamView({
    super.key,
    required this.ops,
    required this.gate,
    required this.keyName,
    required this.onChanged,
  });

  final RedisOps ops;
  final DbSafetyGate? gate;
  final String keyName;

  /// A write changed the stream.
  final VoidCallback onChanged;

  @override
  State<RedisStreamView> createState() => _RedisStreamViewState();
}

class _RedisStreamViewState extends State<RedisStreamView> {
  var _tab = 0;

  // Entries.
  final _starts = <String>['-'];
  var _page = 0;
  StreamPage? _entries;
  var _length = 0;
  Object? _entriesError;
  var _loadingEntries = true;
  var _groupCount = 0;

  // Groups.
  List<StreamGroup>? _groups;
  Object? _groupsError;
  String? _group;
  List<StreamConsumer> _consumers = const [];
  List<PendingEntry> _pending = const [];
  var _loadingGroups = false;
  var _gen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadEntries());
  }

  @override
  void dispose() {
    _gen++;
    super.dispose();
  }

  Future<void> _loadEntries() async {
    final mine = ++_gen;
    setState(() {
      _loadingEntries = true;
      _entriesError = null;
    });
    try {
      final len = await widget.ops.streamLength(widget.keyName);
      final page = await widget.ops.streamPage(
        widget.keyName,
        start: _starts[_page],
        count: redisStreamPage,
      );
      var groups = 0;
      if (page.entries.isEmpty) {
        // Only the empty state says how many groups keep their place.
        try {
          groups = (await widget.ops.streamGroups(widget.keyName)).length;
        } catch (_) {}
      }
      if (!mounted || mine != _gen) return;
      setState(() {
        _length = len;
        _entries = page;
        _groupCount = groups;
      });
    } catch (e) {
      if (mounted && mine == _gen) setState(() => _entriesError = e);
    }
    if (mounted && mine == _gen) setState(() => _loadingEntries = false);
  }

  void _go(int page) {
    _page = page;
    unawaited(_loadEntries());
  }

  Future<void> _loadGroups({String? pick}) async {
    setState(() {
      _loadingGroups = true;
      _groupsError = null;
    });
    try {
      final groups = await widget.ops.streamGroups(widget.keyName);
      if (!mounted) return;
      final group = groups.any((g) => g.name == (pick ?? _group))
          ? (pick ?? _group)
          : groups.firstOrNull?.name;
      var consumers = <StreamConsumer>[];
      var pending = <PendingEntry>[];
      if (group != null) {
        consumers = await widget.ops.streamConsumers(widget.keyName, group);
        pending = await widget.ops.streamPending(widget.keyName, group);
      }
      if (!mounted) return;
      setState(() {
        _groups = groups;
        _group = group;
        _consumers = consumers;
        _pending = pending;
      });
    } catch (e) {
      if (mounted) setState(() => _groupsError = e);
    }
    if (mounted) setState(() => _loadingGroups = false);
  }

  /// Shows [command] exactly as it will go, then, if the user sends it, asks
  /// the gate and runs it. [typed] is what must be typed to enable Send.
  Future<void> _send(
    List<String> command, {
    required String title,
    String? typed,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) =>
          _CommandDialog(title: title, line: redisLine(command), typed: typed),
    );
    if (ok != true || !mounted) return;
    final ran = await commitRedis(
      context,
      ops: widget.ops,
      gate: widget.gate,
      commands: [command],
    );
    if (!ran || !mounted) return;
    widget.onChanged();
    await Future.wait([_loadEntries(), if (_groups != null) _loadGroups()]);
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TuiTabs(
              tabs: [
                'Entries',
                dbNarrow(context) ? 'Groups' : 'Consumer groups',
              ],
              index: _tab,
              onChanged: (i) {
                setState(() => _tab = i);
                if (i == 1 && _groups == null) unawaited(_loadGroups());
              },
            ),
          ),
        ),
        Expanded(child: _tab == 0 ? _entriesTab(p) : _groupsTab(p)),
      ],
    );
  }

  // --- entries -----------------------------------------------------------

  Widget _entriesTab(TermulPalette p) {
    if (_entriesError != null) {
      final msg = '$_entriesError';
      final wrong = msg.toUpperCase().contains('WRONGTYPE');
      return Column(
        key: const ValueKey('stream-error'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DbErrorBanner(
            message: msg,
            action: TuiButton(
              key: const ValueKey('stream-error-refresh'),
              label: 'Refresh list',
              logName: 'Redis stream refresh after error',
              variant: TuiButtonVariant.secondary,
              onPressed: widget.onChanged,
            ),
          ),
          Expanded(
            child: DbStateMessage(
              icon: Icons.close,
              error: true,
              title: wrong
                  ? '${widget.keyName} changed type'
                  : 'The entries could not be read',
              text: wrong
                  ? 'Someone replaced the key after the list was read. Open '
                        'it again to see what it is now.'
                  : 'Check the message above, then try again.',
              action: wrong
                  ? null
                  : TuiButton(
                      key: const ValueKey('stream-error-retry'),
                      label: 'Try again',
                      logName: 'Redis stream retry',
                      onPressed: _loadEntries,
                    ),
            ),
          ),
        ],
      );
    }
    final page = _entries;
    if (page == null) {
      return KeyedSubtree(
        key: const ValueKey('stream-loading'),
        child: DbSkeleton(
          caption: 'XRANGE ${widget.keyName} - + COUNT $redisStreamPage…',
          rows: 10,
        ),
      );
    }
    final narrow = dbNarrow(context);
    final pages = (_length / redisStreamPage).ceil().clamp(1, 1 << 30);
    final columns = <String>[];
    for (final e in page.entries) {
      for (final (k, _) in e.fields) {
        if (!columns.contains(k) && columns.length < 6) columns.add(k);
      }
    }
    final mono = TextStyle(
      fontFamily: TermulFonts.mono,
      fontSize: 12.5,
      color: p.text,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: page.entries.isEmpty
              ? DbStateMessage(
                  key: const ValueKey('stream-empty'),
                  icon: Icons.show_chart,
                  title: '${widget.keyName} has no entries',
                  text:
                      'Length 0. Consumer groups keep their last delivered ID '
                      '($_groupCount group${_groupCount == 1 ? '' : 's'}).',
                )
              : narrow
              ? ListView(
                  key: const ValueKey('stream-entries'),
                  children: [for (final e in page.entries) _card(p, mono, e)],
                )
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: 220 + columns.length * 170 + 80,
                    child: ListView(
                      key: const ValueKey('stream-entries'),
                      children: [
                        _row(
                          p,
                          mono.copyWith(color: p.green),
                          'id',
                          columns,
                          {for (final c in columns) c: c},
                          null,
                          header: true,
                        ),
                        for (final e in page.entries)
                          _row(p, mono, e.id, columns, {
                            for (final (k, v) in e.fields) k: v,
                          }, e.id),
                      ],
                    ),
                  ),
                ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: p.border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'XRANGE per $redisStreamPage entries · $_length entries',
                  key: const ValueKey('stream-footer'),
                  style: TextStyle(color: p.dim, fontSize: 12),
                ),
              ),
              TuiButton(
                key: const ValueKey('stream-prev'),
                label: '‹',
                logName: 'Redis stream previous page',
                variant: TuiButtonVariant.secondary,
                onPressed: _page == 0 || _loadingEntries
                    ? null
                    : () => _go(_page - 1),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  '${_page + 1} / $pages',
                  key: const ValueKey('stream-pages'),
                  style: TextStyle(color: p.muted, fontSize: 12),
                ),
              ),
              TuiButton(
                key: const ValueKey('stream-next'),
                label: '›',
                logName: 'Redis stream next page',
                variant: TuiButtonVariant.secondary,
                onPressed: page.next == null || _loadingEntries
                    ? null
                    : () {
                        if (_starts.length == _page + 1) {
                          _starts.add(page.next!);
                        }
                        _go(_page + 1);
                      },
              ),
              TuiButton(
                key: const ValueKey('stream-refresh'),
                label: 'Refresh',
                logName: 'Redis stream refresh',
                variant: TuiButtonVariant.secondary,
                onPressed: _loadingEntries ? null : _loadEntries,
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// One entry as a card, for a phone: the ID, then its fields on a line.
  Widget _card(TermulPalette p, TextStyle mono, StreamEntry e) => Container(
    key: ValueKey('stream-row-${e.id}'),
    margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(border: Border.all(color: p.border)),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Row(
          children: [
            Expanded(child: Text(e.id, style: mono)),
            TuiButton(
              key: ValueKey('stream-xdel-${e.id}'),
              label: 'XDEL',
              logName: 'Redis stream XDEL',
              variant: TuiButtonVariant.secondary,
              onPressed: () => _send(
                xdelCommand(widget.keyName, [e.id]),
                title: 'Delete this entry',
                typed: e.id,
              ),
            ),
          ],
        ),
        Text(
          [for (final (k, v) in e.fields) '$k $v'].join(' · '),
          style: mono.copyWith(color: p.muted),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    ),
  );

  Widget _row(
    TermulPalette p,
    TextStyle style,
    String id,
    List<String> columns,
    Map<String, String> fields,
    String? entryId, {
    bool header = false,
  }) => Container(
    key: entryId == null ? null : ValueKey('stream-row-$entryId'),
    decoration: BoxDecoration(
      color: header ? p.surface : null,
      border: Border(bottom: BorderSide(color: p.border)),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
    child: Row(
      children: [
        SizedBox(width: 208, child: Text(id, style: style)),
        for (final c in columns)
          SizedBox(
            width: 170,
            child: Text(
              fields[c] ?? '',
              style: style,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        SizedBox(
          width: 68,
          child: entryId == null
              ? null
              : TuiButton(
                  key: ValueKey('stream-xdel-$entryId'),
                  label: 'XDEL',
                  logName: 'Redis stream XDEL',
                  variant: TuiButtonVariant.secondary,
                  onPressed: () => _send(
                    xdelCommand(widget.keyName, [entryId]),
                    title: 'Delete this entry',
                    typed: entryId,
                  ),
                ),
        ),
      ],
    ),
  );

  // --- groups ------------------------------------------------------------

  /// The consumer holding the most entries that has been idle for
  /// [redisStuckAfter], or null.
  StreamConsumer? get _stuck {
    StreamConsumer? worst;
    for (final c in _consumers) {
      if (c.pending > 0 &&
          c.idleMs >= redisStuckAfter.inMilliseconds &&
          (worst == null || c.pending > worst.pending)) {
        worst = c;
      }
    }
    return worst;
  }

  static String idle(int ms) => ms < 1000
      ? '${(ms / 1000).toStringAsFixed(1)} s'
      : ms < 60000
      ? '${(ms / 1000).toStringAsFixed(1)} s'
      : ms < 3600000
      ? '${ms ~/ 60000} min'
      : '${ms ~/ 3600000} h';

  Widget _groupsTab(TermulPalette p) {
    final mono = TextStyle(
      fontFamily: TermulFonts.mono,
      fontSize: 12.5,
      color: p.text,
    );
    if (_groupsError != null) {
      return Column(
        key: const ValueKey('stream-groups-error'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DbErrorBanner(
            message: '$_groupsError',
            action: TuiButton(
              label: 'Try again',
              logName: 'Redis stream groups retry',
              variant: TuiButtonVariant.secondary,
              onPressed: _loadGroups,
            ),
          ),
          const Expanded(child: SizedBox()),
        ],
      );
    }
    final groups = _groups;
    if (groups == null || _loadingGroups && groups.isEmpty) {
      return KeyedSubtree(
        key: const ValueKey('stream-groups-loading'),
        child: DbSkeleton(caption: 'XINFO GROUPS ${widget.keyName}…', rows: 4),
      );
    }
    if (groups.isEmpty) {
      return DbStateMessage(
        key: const ValueKey('stream-no-groups'),
        icon: Icons.groups_outlined,
        title: '${widget.keyName} has no consumer groups',
        text:
            'XGROUP CREATE adds one; until then nothing tracks who read '
            'what.',
      );
    }
    final stuck = _stuck;
    Widget head(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
      child: Text(
        text,
        style: TextStyle(color: p.green, fontSize: 11, letterSpacing: 1),
      ),
    );
    return ListView(
      key: const ValueKey('stream-groups'),
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final g in groups)
                TuiButton(
                  key: ValueKey('stream-group-${g.name}'),
                  label:
                      '${g.name} · ${g.consumers} consumers · '
                      '${g.pending} pending',
                  logName: 'Redis stream group',
                  variant: g.name == _group
                      ? TuiButtonVariant.primary
                      : TuiButtonVariant.secondary,
                  onPressed: () => _loadGroups(pick: g.name),
                ),
            ],
          ),
        ),
        head('CONSUMER GROUP · ${(_group ?? '').toUpperCase()}'),
        for (final c in _consumers)
          Padding(
            key: ValueKey('stream-consumer-${c.name}'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            // Wraps in the key's narrowest pane beside the list.
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(width: 160, child: Text(c.name, style: mono)),
                SizedBox(
                  width: 110,
                  child: Text(
                    'pending ${c.pending}',
                    style: mono.copyWith(color: c == stuck ? p.red : p.text),
                  ),
                ),
                Text(
                  'idle ${idle(c.idleMs)}',
                  style: mono.copyWith(color: c == stuck ? p.red : p.muted),
                ),
              ],
            ),
          ),
        if (stuck != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: Text(
              key: const ValueKey('stream-stuck'),
              '${stuck.name} has held ${stuck.pending} '
              'entr${stuck.pending == 1 ? 'y' : 'ies'} for '
              '${idle(stuck.idleMs)}: the queue is stuck here.',
              style: TextStyle(color: p.yellow),
            ),
          ),
        head(
          'PENDING · ${_pending.length}'
          '${_pending.length >= 100 ? '+' : ''}',
        ),
        if (_pending.isEmpty)
          Padding(
            key: const ValueKey('stream-no-pending'),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              'Nothing is pending.',
              style: TextStyle(color: p.muted),
            ),
          ),
        for (final e in _pending)
          Padding(
            key: ValueKey('stream-pending-${e.id}'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
            child: Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(width: 200, child: Text(e.id, style: mono)),
                SizedBox(width: 120, child: Text(e.consumer, style: mono)),
                SizedBox(
                  width: 130,
                  child: Text(
                    'idle ${idle(e.idleMs)} · ×${e.deliveries}',
                    style: mono.copyWith(color: p.muted),
                  ),
                ),
                TuiButton(
                  key: ValueKey('stream-xack-${e.id}'),
                  label: 'XACK',
                  logName: 'Redis stream XACK',
                  variant: TuiButtonVariant.secondary,
                  onPressed: () => _send(
                    xackCommand(widget.keyName, _group!, [e.id]),
                    title: 'Acknowledge this entry',
                  ),
                ),
                TuiButton(
                  key: ValueKey('stream-xclaim-${e.id}'),
                  label: 'XCLAIM',
                  logName: 'Redis stream XCLAIM',
                  variant: TuiButtonVariant.secondary,
                  onPressed: () => _claim(e),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _claim(PendingEntry e) async {
    final others = [
      for (final c in _consumers)
        if (c.name != e.consumer) c.name,
    ];
    final to = await askText(
      context,
      title: 'Claim this entry',
      label: 'Consumer that takes it',
      initial: others.firstOrNull ?? '',
      confirm: 'Next',
    );
    if (to == null || to.trim().isEmpty || !mounted) return;
    await _send(
      xclaimCommand(widget.keyName, _group!, to.trim(), [e.id]),
      title: 'Claim this entry for ${to.trim()}',
    );
  }
}

/// The exact command, and Send. With [typed], Send waits for that text to be
/// typed.
class _CommandDialog extends StatefulWidget {
  const _CommandDialog({
    required this.title,
    required this.line,
    required this.typed,
  });

  final String title;
  final String line;
  final String? typed;

  @override
  State<_CommandDialog> createState() => _CommandDialogState();
}

class _CommandDialogState extends State<_CommandDialog> {
  final _c = TextEditingController();

  @override
  void initState() {
    super.initState();
    _c.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  bool get _ok => widget.typed == null || _c.text.trim() == widget.typed;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return TuiDialog(
      title: widget.title,
      actions: [
        TuiButton(
          key: const ValueKey('stream-cancel'),
          label: 'Cancel',
          variant: TuiButtonVariant.secondary,
          onPressed: () => Navigator.pop(context, false),
        ),
        TuiButton(
          key: const ValueKey('stream-send'),
          label: 'Send',
          onPressed: _ok ? () => Navigator.pop(context, true) : null,
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Text('Exactly this will be sent:', style: TextStyle(color: p.muted)),
          Container(
            padding: const EdgeInsets.all(10),
            color: p.deep,
            child: SelectableText(
              widget.line,
              key: const ValueKey('stream-command'),
              style: TextStyle(fontFamily: TermulFonts.mono, color: p.text),
            ),
          ),
          if (widget.typed != null)
            TuiField(
              key: const ValueKey('stream-typed'),
              label: 'Type the entry ID to confirm',
              hint: widget.typed,
              controller: _c,
              autofocus: true,
              autocorrect: false,
            ),
        ],
      ),
    );
  }
}
