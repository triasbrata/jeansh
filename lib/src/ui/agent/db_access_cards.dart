/// What the user sees when an agent wants a database (#548): the picker card
/// in the chat, the notes for when nothing was reached, and a workspace's
/// Database access list. They take their data and say what was chosen; asking
/// the host and the databases is the caller's.
library;

import 'package:flutter/material.dart';

import '../../app_name.dart';
import '../../db/ai/db_identity.dart';
import '../../db/safety/safety_gate.dart';
import '../termul/components.dart';
import '../termul/termul_theme.dart';
import 'permission_card.dart' show AskGate, AskGated;

/// One of this device's connections, as these cards draw it.
class DbCardChoice {
  const DbCardChoice({
    required this.fp,
    required this.name,
    required this.engine,
    required this.via,
    required this.env,
    this.never = false,
  });

  final String fp;
  final String name;
  final String engine;

  /// The saved host it goes through.
  final String via;
  final DbEnvironment env;

  /// AI access is Never on this device.
  final bool never;

  /// `orders · postgres`.
  String get label => '$name · $engine';

  bool matches(String query) {
    final q = query.trim().toLowerCase();
    return q.isEmpty || '$label $via'.toLowerCase().contains(q);
  }
}

String _envWord(DbEnvironment env) => switch (env) {
  DbEnvironment.development => 'DEV',
  _ => env.label.toUpperCase(),
};

/// The environment, in its colour; nothing for none.
class DbEnvTag extends StatelessWidget {
  const DbEnvTag(this.env, {super.key});

  final DbEnvironment env;

  @override
  Widget build(BuildContext context) {
    final tone = switch (env) {
      DbEnvironment.none => null,
      DbEnvironment.production => TuiTextTone.red,
      DbEnvironment.staging => TuiTextTone.yellow,
      DbEnvironment.development => TuiTextTone.green,
    };
    if (tone == null) return const SizedBox.shrink();
    return TuiBadge(label: _envWord(env), tone: tone);
  }
}

/// The two lines under everything that grants access: where results go, and
/// where the choice is kept.
class DbStorageNote extends StatelessWidget {
  const DbStorageNote({super.key, required this.host, this.subject = 'Saved'});

  /// What is kept there: `This list is saved`.
  final String subject;

  /// The host whose grants file keeps the choice.
  final String host;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.shield_outlined, size: 14, color: p.muted),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const TuiText(
                'Results are sent to Anthropic with this conversation.',
                tone: TuiTextTone.muted,
                size: 11,
              ),
              TuiText(
                '$subject on $host (your server), not on a $appName server.',
                tone: TuiTextTone.muted,
                size: 11,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Says that ticked production databases will be read; nothing when none is.
class _ProductionNote extends StatelessWidget {
  const _ProductionNote(this.names, {this.phone = false});

  final List<String> names;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    if (names.isEmpty) return const SizedBox.shrink();
    final p = TermulThemeData.of(context).palette;
    final one = names.length == 1;
    final who = one
        ? names.single
        : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
    final its = one ? 'its' : 'their';
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: TuiBlock(
        key: const ValueKey('db-production-note'),
        color: TermulInputs.lit(p, danger: true),
        child: TuiText(
          '$who ${one ? 'is' : 'are'} production. Claude '
          '${phone ? 'reads' : 'will be able to read'} $its data.',
          tone: TuiTextTone.red,
          size: 12,
          bold: true,
        ),
      ),
    );
  }
}

/// One connection with its tick.
class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    required this.choice,
    required this.ticked,
    required this.onTick,
    required this.phone,
    this.trailing,
  });

  final DbCardChoice choice;
  final bool ticked;
  final ValueChanged<bool>? onTick;
  final bool phone;

  /// Under the name; `via …` when null.
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final off = onTick == null;
    final note = off ? 'Never on this device' : trailing ?? 'via ${choice.via}';
    return TuiCheckboxRow(
      key: ValueKey('db-choice-${choice.fp}'),
      value: ticked,
      onChanged: off ? null : (on) => onTick!(on!),
      label: '${choice.label}, $note',
      touch: phone,
      child: Row(
        children: [
          Expanded(
            child: TuiRowWords(
              title: choice.label,
              note: note,
              muted: off,
              warning: off,
            ),
          ),
          const SizedBox(width: 8),
          if (!off) DbEnvTag(choice.env),
        ],
      ),
    );
  }
}

/// "Let backend use a database?": the user ticks what the agent may query.
/// Nothing is reachable until they do.
class DbPickerCard extends StatefulWidget {
  const DbPickerCard({
    super.key,
    required this.agent,
    required this.workspace,
    required this.host,
    required this.choices,
    required this.onAllow,
    required this.onNotNow,
    this.wanted = const {},
    this.already = const [],
    this.phone = false,
    this.confirming,
    this.asks,
  });

  /// Set where [wanted] is a grant this device has only seen in the host's
  /// file, made on another device or written on the host: its user is asked
  /// once, for that connection alone. True for the workspace's grant, false
  /// for this agent's.
  final bool? confirming;

  final String agent;
  final String workspace;
  final String host;

  /// The device's connections; the Never ones are left out here.
  final List<DbCardChoice> choices;

  /// The fingerprints the agent asked for, ticked to start with.
  final Set<String> wanted;

  /// The labels of what it may use already.
  final List<String> already;
  final void Function(Set<String> fps, bool wholeWorkspace) onAllow;
  final VoidCallback onNotNow;
  final bool phone;

  /// See [AskGate.asks].
  final String Function()? asks;

  @override
  State<DbPickerCard> createState() => _DbPickerCardState();
}

class _DbPickerCardState extends State<DbPickerCard> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  late final _ticked = {
    for (final c in _choices)
      if (widget.wanted.contains(c.fp)) c.fp,
  };
  var _wholeWorkspace = false;

  List<DbCardChoice> get _choices => [
    for (final c in widget.choices)
      if (!c.never && (widget.confirming == null || _wantedHas(c))) c,
  ];

  bool _wantedHas(DbCardChoice c) => widget.wanted.contains(c.fp);

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      AskGated(asks: widget.asks, builder: (gate) => _card(context, gate));

  Widget _card(BuildContext context, AskGate gate) {
    final p = TermulThemeData.of(context).palette;
    final phone = widget.phone;
    Widget muted(String words) =>
        TuiText(words, tone: TuiTextTone.muted, size: 12);
    final choices = _choices;
    final searching = choices.length > 5;
    final one = choices.length == 1 && widget.already.isNotEmpty;
    // What is ticked stays on top, whatever the search says.
    final shown = searching
        ? [
            ...choices.where((c) => _ticked.contains(c.fp)),
            ...choices.where(
              (c) => !_ticked.contains(c.fp) && c.matches(_search.text),
            ),
          ]
        : choices;
    final rows = phone ? 4 : 5;
    // Whole rows only: none is cut above "more".
    final row = TuiCheckboxRow.extentOf(context, touch: phone);
    final more = shown.length - rows;
    final confirming = widget.confirming;
    final subtitle = confirming != null
        ? 'Allowed on another device or on the server — allow on this '
              'device too?'
        : one
        ? '${widget.agent} can already use ${widget.already.join(', ')}.'
        : searching
        ? '${_ticked.length} selected of ${choices.length} connections.'
        : phone
        ? 'Passwords stay on this device; only results go back.'
        : 'Pick the connections this agent may query. Passwords stay on '
              'this device; only results go back.';
    final radios = [
      TuiRadioRow(
        label: 'This agent',
        selected: !_wholeWorkspace,
        touch: phone,
        shrink: true,
        onSelected: () => setState(() => _wholeWorkspace = false),
      ),
      TuiRadioRow(
        label: phone
            ? 'This workspace'
            : 'This workspace (${widget.workspace})',
        selected: _wholeWorkspace,
        touch: phone,
        shrink: true,
        onSelected: () => setState(() => _wholeWorkspace = true),
      ),
    ];
    final notNow = TuiButton(
      label: 'Not now',
      logName: 'Database not now',
      variant: TuiButtonVariant.secondary,
      centered: phone,
      onPressed: widget.onNotNow,
    );
    final allow = gate.marked(
      TuiButton(
        label: 'Allow',
        logName: 'Database allow',
        centered: phone,
        unready: gate.early,
        onPressed: _ticked.isEmpty
            ? null
            : () => gate.allowing(
                () =>
                    widget.onAllow({..._ticked}, confirming ?? _wholeWorkspace),
              ),
      ),
    );
    return TuiAskFrame(
      key: const ValueKey('db-picker'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.storage_outlined, size: 18, color: p.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  header: true,
                  child: TuiText(
                    confirming != null
                        ? 'Allow it here too?'
                        : one
                        ? 'Also allow ${choices.single.label}?'
                        : 'Let ${widget.agent} use a database?',
                    size: 14,
                    bold: true,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          muted(subtitle),
          const SizedBox(height: 10),
          if (searching) ...[
            TuiSearchBox(
              fieldKey: const ValueKey('db-search'),
              controller: _search,
              focusNode: _searchFocus,
              hint: 'Search connections',
              touch: phone,
              autocorrect: false,
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 6),
          ],
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: rows * row),
            child: ListView(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemExtent: row,
              children: [
                for (final c in shown)
                  _ChoiceRow(
                    choice: c,
                    phone: phone,
                    ticked: _ticked.contains(c.fp),
                    onTick: (on) => setState(
                      () => on ? _ticked.add(c.fp) : _ticked.remove(c.fp),
                    ),
                  ),
              ],
            ),
          ),
          if (more > 0) muted('$more more — scroll'),
          _ProductionNote([
            for (final c in choices)
              if (_ticked.contains(c.fp) && c.env.isProduction) c.name,
          ], phone: phone),
          const SizedBox(height: 8),
          if (confirming == null) ...[
            Wrap(
              spacing: 16,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [if (!phone) muted('Allow for'), ...radios],
            ),
            const SizedBox(height: 8),
            DbStorageNote(host: widget.host, subject: 'Your choice is saved'),
          ] else ...[
            muted(
              'Granted to: '
              '${confirming ? '${widget.workspace} (workspace)' : widget.agent}',
            ),
            const SizedBox(height: 8),
            muted(
              'Results are sent to Anthropic with this conversation.\n'
              'Your answer is remembered on this device.',
            ),
          ],
          const SizedBox(height: 10),
          if (phone)
            Row(
              children: [
                Expanded(child: notNow),
                const SizedBox(width: 8),
                Expanded(child: allow),
              ],
            )
          else
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [notNow, const SizedBox(width: 8), allow],
            ),
        ],
      ),
    );
  }
}

/// What the chat says when a database was not reached.
class DbNoticeCard extends StatelessWidget {
  const DbNoticeCard({
    super.key,
    required this.title,
    required this.text,
    this.icon = Icons.shield_outlined,
    this.action,
    this.onAction,
    this.other,
    this.onOther,
    this.actionLog = 'Choose databases',
    this.phone = false,
  });

  /// No connected device has the connection [label] stands for; [onSetUp]
  /// adds it here, the password typed on this device.
  DbNoticeCard.notHere({
    Key? key,
    required DbGrant granted,
    required VoidCallback onSetUp,
    required VoidCallback onNotNow,
    bool phone = false,
  }) : this(
         key: key,
         phone: phone,
         title: phone
             ? 'Not available'
             : "Not available: this database's settings aren't on this device.",
         text: phone
             ? "This database's settings aren't on this device. "
                   '${granted.label}'
                   '${granted.host.isEmpty ? ': ${_file(granted)}' : ' on ${_address(granted)}'}.'
             : '${granted.label}: '
                   '${granted.host.isEmpty ? _file(granted) : '${granted.database} on ${_address(granted)}'}. '
                   'No connected device has it either.',
         icon: Icons.storage_outlined,
         action: 'Set up now',
         onAction: onSetUp,
         other: 'Not now',
         onOther: onNotNow,
         actionLog: 'Database set up',
       );

  /// A SQLite file has no address, only where it lies.
  static String _file(DbGrant granted) =>
      'the file ${granted.database} on the host';

  /// `bastion-staging:5432 as app`.
  static String _address(DbGrant granted) =>
      '${granted.host}'
      '${granted.port == null ? '' : ':${granted.port}'}'
      '${granted.user.isEmpty ? '' : ' as ${granted.user}'}';

  /// The user has not allowed it; [onChoose] opens the picker again.
  const DbNoticeCard.notAllowed({
    Key? key,
    required String agent,
    required String connection,
    required VoidCallback onChoose,
  }) : this(
         key: key,
         title: 'Database not allowed',
         text: "$agent can't use $connection. Nothing was sent.",
         action: 'Choose databases…',
         onAction: onChoose,
       );

  /// No device with the connections has the workspace open.
  const DbNoticeCard.notConnected({Key? key})
    : this(
        key: key,
        title: '$appName is not connected',
        text: 'No device with your connections has this workspace open.',
        icon: Icons.storage_outlined,
      );

  final String title;
  final String text;
  final IconData icon;
  final String? action;
  final VoidCallback? onAction;
  final String? other;
  final VoidCallback? onOther;
  final String actionLog;

  /// The answers one under the other, each the card's width.
  final bool phone;

  /// A query waits for the answer: the card of a question, not of a note.
  bool get _waits => other != null;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final buttons = [
      if (action case final action?)
        TuiButton(
          label: action,
          logName: actionLog,
          variant: other == null
              ? TuiButtonVariant.secondary
              : TuiButtonVariant.primary,
          centered: phone,
          onPressed: onAction,
        ),
      if (other case final second?)
        TuiButton(
          label: second,
          logName: 'Database not now',
          variant: TuiButtonVariant.secondary,
          centered: phone,
          onPressed: onOther,
        ),
    ];
    final body = TuiText(text, tone: TuiTextTone.muted, size: 12);
    return TuiAskFrame(
      waiting: _waits,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 16, color: p.yellow),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TuiText(title, bold: true),
                    if (!phone) ...[
                      const SizedBox(height: 6),
                      body,
                      if (buttons.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Wrap(spacing: 8, runSpacing: 8, children: buttons),
                      ],
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (phone) ...[
            const SizedBox(height: 8),
            body,
            for (final button in buttons) ...[
              const SizedBox(height: 8),
              button,
            ],
          ],
        ],
      ),
    );
  }
}

/// The workspace allows a database of this name that is set up differently
/// from this device's: what differs, and whether to allow this one too.
class DbDiffersCard extends StatelessWidget {
  const DbDiffersCard({
    super.key,
    required this.workspace,
    required this.host,
    required this.granted,
    required this.here,
    required this.onAllow,
    required this.onNotNow,
    this.phone = false,
    this.asks,
  });

  final bool phone;
  final String workspace;

  /// See [AskGate.asks].
  final String Function()? asks;

  /// The host the workspace's list is saved on.
  final String host;
  final DbGrant granted;
  final DbGrant here;
  final VoidCallback onAllow;
  final VoidCallback onNotNow;

  @override
  Widget build(BuildContext context) =>
      AskGated(asks: asks, builder: (gate) => _card(context, gate));

  Widget _card(BuildContext context, AskGate gate) {
    final p = TermulThemeData.of(context).palette;
    final fields = [
      ('Host', granted.host, here.host),
      ('Port', '${granted.port ?? ''}', '${here.port ?? ''}'),
      ('Database', granted.database, here.database),
      ('User', granted.user, here.user),
      ('Engine', granted.engine, here.engine),
    ];
    final differ = [
      for (final f in fields)
        if (f.$2 != f.$3) f,
    ];
    final same = [
      for (final f in fields)
        if (f.$2 == f.$3) f.$1.toLowerCase(),
    ];
    Widget muted(String words) =>
        TuiText(words, tone: TuiTextTone.muted, size: 11);
    Widget mono(String words) => TuiText(words, size: 11, code: true);
    TableRow row(String a, String b, String c, Widget Function(String) words) =>
        TableRow(
          children: [
            for (final text in [a, b, c])
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: words(text),
              ),
          ],
        );
    final storage = DbStorageNote(
      host: host,
      subject: 'The permission is saved',
    );
    final notNow = TuiButton(
      label: 'Not now',
      logName: 'Database not now',
      variant: TuiButtonVariant.secondary,
      centered: phone,
      onPressed: onNotNow,
    );
    final allow = gate.marked(
      TuiButton(
        label: 'Allow this one',
        logName: 'Database allow this one',
        centered: phone,
        unready: gate.early,
        onPressed: () => gate.allowing(onAllow),
      ),
    );
    return TuiAskFrame(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.shield_outlined, size: 16, color: p.yellow),
              const SizedBox(width: 10),
              Expanded(
                child: TuiText(
                  "This device's ${phone ? here.name : here.label} is different",
                  bold: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (differ.isEmpty)
            muted('It is reached through a different SSH host.')
          else
            TuiBlock(
              color: p.bg,
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Table(
                columnWidths: const {0: FlexColumnWidth(0.6)},
                children: [
                  row(
                    '',
                    'Allowed for $workspace',
                    phone ? 'This device' : 'On this device',
                    muted,
                  ),
                  for (final (field, allowed, ours) in differ)
                    row(field, allowed, ours, mono),
                ],
              ),
            ),
          const SizedBox(height: 8),
          if (differ.isNotEmpty && same.length > 1)
            muted(
              '${same.sublist(0, same.length - 1).join(', ')} and '
                      '${same.last} match.'
                  .replaceFirstMapped(RegExp('^.'), (m) => m[0]!.toUpperCase()),
            ),
          if (phone) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(child: notNow),
                const SizedBox(width: 8),
                Expanded(child: allow),
              ],
            ),
            const SizedBox(height: 10),
            storage,
          ] else ...[
            const SizedBox(height: 6),
            storage,
            const SizedBox(height: 10),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [notNow, allow],
            ),
          ],
        ],
      ),
    );
  }
}

/// A workspace's Database access: what every agent may use, what one may, and
/// a way to add to the first and take from either.
class DbAccessList extends StatefulWidget {
  const DbAccessList({
    super.key,
    required this.host,
    required this.grants,
    required this.choices,
    required this.agentName,
    required this.onAllow,
    required this.onRevoke,
    this.phone = false,
  });

  final String host;
  final DbGrants grants;

  /// The device's connections, the Never ones too.
  final List<DbCardChoice> choices;

  /// An agent tab's name.
  final String Function(String tab) agentName;

  /// Allow [fps] for the whole workspace.
  final ValueChanged<Set<String>> onAllow;

  /// [tab] null takes it from the workspace.
  final void Function(String fp, String? tab) onRevoke;
  final bool phone;

  @override
  State<DbAccessList> createState() => _DbAccessListState();
}

class _DbAccessListState extends State<DbAccessList> {
  final _ticked = <String>{};
  var _adding = false;

  Widget _grant(DbGrant grant, {String? tab}) {
    Widget muted(String words) =>
        TuiText(words, tone: TuiTextTone.muted, size: 11);
    // The host's name is this device's; a grant made elsewhere has only the
    // address.
    final via =
        widget.choices.where((c) => c.fp == grant.fp).firstOrNull?.via ??
        grant.host;
    return Padding(
      key: ValueKey('db-grant-${tab ?? ''}-${grant.fp}'),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TuiText(grant.label, bold: true),
                if (via.isNotEmpty) muted('via $via'),
                if (tab != null) muted(widget.agentName(tab)),
              ],
            ),
          ),
          DbEnvTag(grant.env),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: widget.phone ? 44 : 28),
            child: TuiButton(
              label: 'Revoke',
              logName: 'Database revoke',
              variant: TuiButtonVariant.danger,
              onPressed: () => widget.onRevoke(grant.fp, tab),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final phone = widget.phone;
    Widget muted(String words) => TuiText(words, tone: TuiTextTone.muted);
    final whole = widget.grants.workspace;
    final granted = {for (final g in whole) g.fp};
    final addable = [
      for (final c in widget.choices)
        if (!granted.contains(c.fp)) c,
    ];
    final ticked = [
      for (final c in addable)
        if (!c.never && _ticked.contains(c.fp)) c,
    ];
    final agents = [
      for (final e in widget.grants.agents.entries)
        for (final g in e.value) _grant(g, tab: e.key),
    ];
    final allow = TuiButton(
      label: 'Allow for workspace',
      logName: 'Database allow for workspace',
      centered: phone,
      onPressed: ticked.isEmpty
          ? null
          : () {
              widget.onAllow({for (final c in ticked) c.fp});
              setState(() {
                _ticked.clear();
                _adding = false;
              });
            },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const TuiSectionLabel('Whole workspace', caps: true),
        const SizedBox(height: 6),
        if (whole.isEmpty)
          muted('Nothing allowed for every agent.')
        else
          for (final g in whole) _grant(g),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TuiButton(
            label: '+ Add connection',
            logName: 'Database add connection',
            variant: TuiButtonVariant.secondary,
            onPressed: () => setState(() => _adding = !_adding),
          ),
        ),
        if (_adding) ...[
          if (addable.isEmpty) muted('Every connection is allowed already.'),
          for (final c in addable)
            _ChoiceRow(
              choice: c,
              phone: phone,
              trailing: c.via,
              ticked: !c.never && _ticked.contains(c.fp),
              onTick: c.never
                  ? null
                  : (on) => setState(
                      () => on ? _ticked.add(c.fp) : _ticked.remove(c.fp),
                    ),
            ),
          _ProductionNote([
            for (final c in ticked)
              if (c.env.isProduction) c.name,
          ], phone: phone),
          const SizedBox(height: 8),
          if (phone)
            allow
          else
            Align(alignment: AlignmentDirectional.centerEnd, child: allow),
        ],
        const SizedBox(height: 16),
        if (agents.isNotEmpty) ...[
          const TuiSectionLabel('Only one agent', caps: true),
          const SizedBox(height: 6),
          ...agents,
          const SizedBox(height: 12),
        ],
        DbStorageNote(host: widget.host, subject: 'This list is saved'),
      ],
    );
  }
}
