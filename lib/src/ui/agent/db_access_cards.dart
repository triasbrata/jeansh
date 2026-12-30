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

/// The environment, outlined in its colour; nothing for none.
class DbEnvTag extends StatelessWidget {
  const DbEnvTag(this.env, {super.key});

  final DbEnvironment env;

  @override
  Widget build(BuildContext context) {
    final color = env.color;
    if (color == null) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(border: Border.all(color: color)),
      child: Text(
        _envWord(env),
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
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
    final style = TextStyle(color: p.muted, fontSize: 11, height: 1.5);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.shield_outlined, size: 14, color: p.muted),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Results are sent to Anthropic with this conversation.',
                style: style,
              ),
              Text(
                '$subject on $host (your server), not on a $appName server.',
                style: style,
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
    return Container(
      key: const ValueKey('db-production-note'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      color: p.red.withValues(alpha: 0.14),
      child: Text(
        '$who ${one ? 'is' : 'are'} production. Claude '
        '${phone ? 'reads' : 'will be able to read'} $its data.',
        style: TextStyle(
          color: p.red,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          height: 1.4,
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
    final p = TermulThemeData.of(context).palette;
    final off = onTick == null;
    final note = off ? 'Never on this device' : trailing ?? 'via ${choice.via}';
    return Semantics(
      container: true,
      checked: ticked,
      enabled: !off,
      label: '${choice.label}, $note',
      excludeSemantics: true,
      onTap: off ? null : () => onTick!(!ticked),
      child: InkWell(
        key: ValueKey('db-choice-${choice.fp}'),
        onTap: off ? null : () => onTick!(!ticked),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: phone ? 48 : 42),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Icon(
                  ticked ? Icons.check_box : Icons.check_box_outline_blank,
                  size: 18,
                  color: off
                      ? p.border
                      : ticked
                      ? p.accent
                      : p.muted,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        choice.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: off ? p.muted : p.text,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                      Text(
                        note,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: off ? p.yellow : p.muted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (!off) DbEnvTag(choice.env),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A choice of one, drawn as a radio; termul has none (#175).
class _Radio extends StatelessWidget {
  const _Radio({
    required this.label,
    required this.on,
    required this.onTap,
    required this.phone,
  });

  final String label;
  final bool on;
  final VoidCallback onTap;
  final bool phone;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      checked: on,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: phone ? 44 : 28),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                on ? Icons.radio_button_checked : Icons.radio_button_off,
                size: 16,
                color: on ? p.accent : p.muted,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(color: p.text, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      AskGated(asks: widget.asks, builder: (gate) => _card(context, gate));

  Widget _card(BuildContext context, AskGate gate) {
    final p = TermulThemeData.of(context).palette;
    final phone = widget.phone;
    final muted = TextStyle(color: p.muted, fontSize: 12, height: 1.4);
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
      _Radio(
        label: 'This agent',
        on: !_wholeWorkspace,
        phone: phone,
        onTap: () => setState(() => _wholeWorkspace = false),
      ),
      _Radio(
        label: phone
            ? 'This workspace'
            : 'This workspace (${widget.workspace})',
        on: _wholeWorkspace,
        phone: phone,
        onTap: () => setState(() => _wholeWorkspace = true),
      ),
    ];
    final notNow = TuiButton(
      label: 'Not now',
      logName: 'Database not now',
      variant: TuiButtonVariant.secondary,
      onPressed: widget.onNotNow,
    );
    final allow = gate.marked(
      TuiButton(
        label: 'Allow',
        logName: 'Database allow',
        unready: gate.early,
        onPressed: _ticked.isEmpty
            ? null
            : () => gate.allowing(
                () =>
                    widget.onAllow({..._ticked}, confirming ?? _wholeWorkspace),
              ),
      ),
    );
    return Container(
      key: const ValueKey('db-picker'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border.all(color: p.accent),
      ),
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
                  child: Text(
                    confirming != null
                        ? 'Allow it here too?'
                        : one
                        ? 'Also allow ${choices.single.label}?'
                        : 'Let ${widget.agent} use a database?',
                    style: TextStyle(
                      color: p.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(subtitle, style: muted),
          const SizedBox(height: 10),
          if (searching) ...[
            TextField(
              key: const ValueKey('db-search'),
              controller: _search,
              onChanged: (_) => setState(() {}),
              autocorrect: false,
              style: TextStyle(color: p.text, fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search connections',
                prefixIcon: Icon(Icons.search, size: 16, color: p.muted),
              ),
            ),
            const SizedBox(height: 6),
          ],
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.textScalerOf(context)
                  .scale(rows * (phone ? 56.0 : 50.0)),
            ),
            child: ListView(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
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
          if (more > 0) Text('$more more — scroll', style: muted),
          _ProductionNote([
            for (final c in choices)
              if (_ticked.contains(c.fp) && c.env.isProduction) c.name,
          ], phone: phone),
          const SizedBox(height: 8),
          if (confirming == null) ...[
            Wrap(
              spacing: 16,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (!phone) Text('Allow for', style: muted),
                ...radios,
              ],
            ),
            const SizedBox(height: 8),
            DbStorageNote(host: widget.host, subject: 'Your choice is saved'),
          ] else ...[
            Text(
              'Granted to: '
              '${confirming ? '${widget.workspace} (workspace)' : widget.agent}',
              style: muted,
            ),
            const SizedBox(height: 8),
            Text(
              'Results are sent to Anthropic with this conversation.\n'
              'Your answer is remembered on this device.',
              style: muted,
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
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border.all(color: p.border),
      ),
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
                    Text(
                      title,
                      style: TextStyle(
                        color: p.text,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    if (!phone) ...[
                      const SizedBox(height: 6),
                      Text(
                        text,
                        style: TextStyle(color: p.muted, fontSize: 12),
                      ),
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
            Text(text, style: TextStyle(color: p.muted, fontSize: 12)),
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
    final muted = TextStyle(color: p.muted, fontSize: 11);
    final mono = TextStyle(
      fontFamily: TermulFonts.mono,
      fontSize: 11,
      color: p.text,
    );
    TableRow row(String a, String b, String c, TextStyle style) => TableRow(
      children: [
        for (final text in [a, b, c])
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Text(text, style: style),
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
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.sidebar,
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.shield_outlined, size: 16, color: p.yellow),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  "This device's ${phone ? here.name : here.label} is different",
                  style: TextStyle(
                    color: p.text,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (differ.isEmpty)
            Text('It is reached through a different SSH host.', style: muted)
          else
            ColoredBox(
              color: p.bg,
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
            Text(
              '${same.sublist(0, same.length - 1).join(', ')} and '
                      '${same.last} match.'
                  .replaceFirstMapped(RegExp('^.'), (m) => m[0]!.toUpperCase()),
              style: muted,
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
    final p = TermulThemeData.of(context).palette;
    final muted = TextStyle(color: p.muted, fontSize: 11);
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
                Text(
                  grant.label,
                  style: TextStyle(
                    color: p.text,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
                if (via.isNotEmpty) Text('via $via', style: muted),
                if (tab != null) Text(widget.agentName(tab), style: muted),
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
    final p = TermulThemeData.of(context).palette;
    final phone = widget.phone;
    final head = TextStyle(
      color: p.muted,
      fontSize: 11,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.4,
    );
    final muted = TextStyle(color: p.muted, fontSize: 13);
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
        Text('WHOLE WORKSPACE', style: head),
        const SizedBox(height: 6),
        if (whole.isEmpty)
          Text('Nothing allowed for every agent.', style: muted)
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
          if (addable.isEmpty)
            Text('Every connection is allowed already.', style: muted),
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
            SizedBox(height: 48, child: allow)
          else
            Align(alignment: AlignmentDirectional.centerEnd, child: allow),
        ],
        const SizedBox(height: 16),
        if (agents.isNotEmpty) ...[
          Text('ONLY ONE AGENT', style: head),
          const SizedBox(height: 6),
          ...agents,
          const SizedBox(height: 12),
        ],
        DbStorageNote(host: widget.host, subject: 'This list is saved'),
      ],
    );
  }
}
