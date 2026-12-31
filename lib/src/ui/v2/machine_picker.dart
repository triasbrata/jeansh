import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/workspace.dart';
import '../../models/host_profile.dart';
import '../../session/local_transport.dart' show isLocalHostId;
import '../../telemetry/tap_log.dart';
import '../right_click.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import '../termul/tui_chip.dart';
import '../termul/tui_columns_card.dart';
import '../termul/tui_field_part.dart';
import '../termul/tui_menu.dart';
import '../termul/tui_search_box.dart';
import '../termul/tui_tooltip.dart';
import 'home_store.dart';
import 'sidebar_row.dart';

/// Marks the picker's panel, for tests.
const machinePickerKey = ValueKey('machine picker');

/// The chord that opens the picker, as the field's badge says it.
String get machinePickerChord =>
    defaultTargetPlatform == TargetPlatform.macOS ? '⌘O' : 'Ctrl+O';

/// The field at the top of the sidebar, ⌂ › machine › workspace: ⌂ goes to
/// Home, the rest opens the picker. On Home it says that alone. Short of room,
/// the workspace is cut first.
class PlaceField extends StatelessWidget {
  const PlaceField({
    super.key,
    this.atHome = false,
    required this.machine,
    required this.workspace,
    required this.onHome,
    required this.onTap,
    required this.onMenu,
    this.focused = false,
  });

  final bool atHome;
  final String machine;

  /// Null where the machine has none to show.
  final String? workspace;
  final VoidCallback onHome;
  final VoidCallback onTap;

  /// A right-click or a long press, at this global position.
  final void Function(Offset at) onMenu;

  /// The picker is open: the field wears a focus ring.
  final bool focused;

  /// What the workspace keeps, with the mark before it, however long the
  /// machine's name is.
  static const _kept = 52.0;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final plain = Theme.of(context).textTheme.bodyMedium!
        .copyWith(color: p.text);
    final strong = plain.copyWith(fontWeight: FontWeight.w600);
    final dim = plain.copyWith(color: p.dim);
    Widget name(String text, TextStyle style) => Text(
      text,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    final ws = workspace;

    void home() {
      logTap(context, 'Home', 'button');
      onHome();
    }

    void pick() {
      logTap(context, 'Machine field', 'button');
      onTap();
    }

    /// What answers a tap, said as one button.
    Widget said(String label, VoidCallback tap, Widget child) => Semantics(
      container: true,
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: tap,
      child: child,
    );

    /// A name that opens the picker, or with a right-click the menu.
    Widget words(Widget child, {Widget? lead}) => TuiFieldPart(
      lead: lead,
      onTap: pick,
      onSecondaryTapUp: (d) => onMenu(d.globalPosition),
      child: child,
    );
    final mark = Text('›', style: dim);

    return TuiFieldBox(
      focused: focused,
      child: atHome
          ? said(
              'Home',
              onHome,
              TuiFieldPart(
                // The house stays where the button has it elsewhere.
                inset: 8,
                onTap: home,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.home_outlined,
                      size: TermulButtons.icon,
                      color: p.dim,
                    ),
                    const SizedBox(width: 8),
                    Flexible(child: name('Home', strong)),
                  ],
                ),
              ),
            )
          : Row(
              children: [
                TuiIconButton(
                  icon: '·',
                  data: Icons.home_outlined,
                  color: p.dim,
                  size: TermulButtons.square,
                  reach: const EdgeInsets.all(TuiFieldPart.room),
                  tooltip: 'Go to Home',
                  spoken: 'Home',
                  onPressed: home,
                ),
                Expanded(
                  child: GestureDetector(
                    onLongPressStart: (d) => onMenu(d.globalPosition),
                    child: said(
                      'Machine and workspace, ${[machine, ?ws].join(' › ')}',
                      onTap,
                      LayoutBuilder(
                        builder: (context, room) {
                          final first = words(
                            name(machine, ws == null ? strong : dim),
                            lead: mark,
                          );
                          return Row(
                            children: [
                              if (ws == null)
                                Expanded(child: first)
                              else ...[
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: max(0, room.maxWidth - _kept),
                                  ),
                                  child: first,
                                ),
                                Expanded(
                                  child: words(name(ws, strong), lead: mark),
                                ),
                              ],
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

/// Opens the picker under [anchor], the field's place on the screen, or a spot
/// beside the rail's machine button. Completes with what was picked, which the
/// caller runs, the picker being closed by then.
Future<VoidCallback?> showMachinePicker(
  BuildContext context, {
  required HomeStore store,
  required Rect? anchor,
  required List<TuiMenuEntry<VoidCallback>> Function(HostProfile host)
  machineMenu,
  required List<TuiMenuEntry<VoidCallback>> Function(
    HostProfile host,
    Workspace workspace,
  )
  workspaceMenu,
  required VoidCallback Function(HostProfile host, Workspace workspace) onPick,
  required VoidCallback Function(HostProfile host) onNewWorkspace,
}) => showDialog<VoidCallback>(
  context: context,
  barrierColor: Colors.transparent,
  useSafeArea: false,
  builder: (context) => _Picker(
    store: store,
    anchor: anchor,
    machineMenu: machineMenu,
    workspaceMenu: workspaceMenu,
    onPick: onPick,
    onNewWorkspace: onNewWorkspace,
  ),
);

typedef _Place = ({HostProfile host, Workspace workspace});

class _Picker extends StatefulWidget {
  const _Picker({
    required this.store,
    required this.anchor,
    required this.machineMenu,
    required this.workspaceMenu,
    required this.onPick,
    required this.onNewWorkspace,
  });

  final HomeStore store;
  final Rect? anchor;
  final List<TuiMenuEntry<VoidCallback>> Function(HostProfile) machineMenu;
  final List<TuiMenuEntry<VoidCallback>> Function(HostProfile, Workspace)
  workspaceMenu;
  final VoidCallback Function(HostProfile, Workspace) onPick;
  final VoidCallback Function(HostProfile) onNewWorkspace;

  @override
  State<_Picker> createState() => _PickerState();
}

/// What the picker shows: the two columns, as what is typed and highlighted
/// makes them.
class _Shown {
  _Shown(this.machines, this.machine, this.rows, {required this.searching});

  final List<HostProfile> machines;

  /// The one highlighted on the left.
  final HostProfile? machine;

  /// The workspaces on the right.
  final List<_Place> rows;

  /// [rows] is what was found on every machine.
  final bool searching;

  /// What Enter can go to on the right: the rows and "New workspace", or the
  /// one button of a machine with none.
  int get choices => rows.isEmpty ? 1 : rows.length + 1;
}

class _PickerState extends State<_Picker> {
  final _query = TextEditingController();
  final _field = FocusNode();
  final _atRow = GlobalKey();

  late String? _machine = _store.host?.id;

  /// The arrows move in the workspaces, not among the machines.
  bool _right = true;
  late int _row = _current(_machine);

  /// The highlight was last moved by a key: its row shows its menu.
  bool _byKeys = false;

  /// The row under the pointer, which shows its menu.
  String? _over;

  HomeStore get _store => widget.store;

  @override
  void dispose() {
    _query.dispose();
    _field.dispose();
    super.dispose();
  }

  List<String> get _words => [
    for (final word in _query.text.toLowerCase().split(' '))
      if (word.isNotEmpty) word,
  ];

  /// Where the workspace now showing stands among [hostId]'s.
  int _current(String? hostId) {
    if (hostId == null || hostId != _store.host?.id) return 0;
    final id = _store.workspace?.id;
    return max(0, _store.workspacesOf(hostId).indexWhere((w) => w.id == id));
  }

  _Shown _shown() {
    final words = _words;
    final all = _store.machines;
    bool matches(String text) => words.every(text.toLowerCase().contains);
    final found = <_Place>[
      if (words.isNotEmpty)
        for (final host in all)
          for (final ws in _store.workspacesOf(host.id))
            if (matches('${host.displayName} ${ws.name}'))
              (host: host, workspace: ws),
    ];
    final machines = words.isEmpty
        ? all
        : [
            for (final host in all)
              if (matches(host.displayName) ||
                  found.any((f) => f.host.id == host.id))
                host,
          ];
    var machine =
        machines.where((h) => h.id == _machine).firstOrNull ??
        found.firstOrNull?.host ??
        machines.firstOrNull;
    // A machine with no workspace says what it offers, searched for or not.
    final none = machine == null || _store.workspacesOf(machine.id).isEmpty;
    final searching = words.isNotEmpty && !none;
    final rows = searching
        ? found
        : [
            if (machine != null)
              for (final ws in _store.workspacesOf(machine.id))
                (host: machine, workspace: ws),
          ];
    if (searching && _right && rows.isNotEmpty) {
      final at = _row % (rows.length + 1);
      if (at < rows.length) machine = rows[at].host;
    }
    return _Shown(machines, machine, rows, searching: searching);
  }

  bool _offline(HostProfile host) =>
      !isLocalHostId(host.id) &&
      !_store.isLive(host.id) &&
      !_store.knownEmpty(host.id) &&
      !_store.hadWorkspaces(host.id);

  void _move(int by) {
    final shown = _shown();
    if (shown.machines.isEmpty) return;
    setState(() {
      _byKeys = true;
      if (_right) {
        _row = (_row + by) % shown.choices;
      } else {
        final at = shown.machines.indexWhere((h) => h.id == shown.machine?.id);
        _machine = shown.machines[(at + by) % shown.machines.length].id;
        _row = _current(_machine);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _atRow.currentContext;
      if (row != null) {
        unawaited(Scrollable.ensureVisible(row, alignment: 0.5));
      }
    });
  }

  void _column({required bool right}) {
    final shown = _shown();
    setState(() {
      _byKeys = true;
      _right = right;
      _machine = shown.machine?.id;
      _row = _current(_machine);
    });
  }

  /// The pointer over a machine, or a click on it: its workspaces, nothing
  /// switched.
  void _preview(HostProfile host) => setState(() {
    _byKeys = false;
    _right = false;
    _machine = host.id;
    _row = _current(host.id);
  });

  /// The pointer moved over the row [at] of the workspaces: the keys go on
  /// from it, and Enter opens it.
  void _point(int at) {
    if (_right && !_byKeys && _row == at) return;
    setState(() {
      _byKeys = false;
      _right = true;
      _row = at;
    });
  }

  void _close(VoidCallback run) => Navigator.of(context).pop(run);

  void _enter() {
    final shown = _shown();
    final machine = shown.machine;
    if (machine == null) return;
    if (!_right) return _column(right: true);
    final at = _row % shown.choices;
    if (at < shown.rows.length) {
      final place = shown.rows[at];
      _close(widget.onPick(place.host, place.workspace));
    } else if (shown.rows.isNotEmpty) {
      _close(widget.onNewWorkspace(machine));
    } else if (_offline(machine)) {
      _connect(machine);
    } else if (!_reading(machine)) {
      _close(widget.onNewWorkspace(machine));
    }
  }

  /// Connected, and its workspaces not read yet.
  bool _reading(HostProfile host) =>
      _store.isLive(host.id) && !_store.knownEmpty(host.id);

  void _connect(HostProfile host) {
    if (!_store.connectingTo(host.id)) {
      unawaited(_store.connectHost(context, host));
    }
  }

  @override
  Widget build(BuildContext context) {
    final typed = _query.text.isNotEmpty;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
        // With something typed they are the caret's.
        if (!typed) ...{
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
              _column(right: false),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
              _column(right: true),
        },
      },
      child: ListenableBuilder(
        listenable: _store,
        builder: (context, _) {
          final shown = _shown();
          return TuiColumnsCard(
            cardKey: machinePickerKey,
            anchor: widget.anchor,
            header: _search(context),
            left: [
              const TuiMenuCaption('Machines'),
              for (final host in shown.machines) _machineRow(shown, host),
            ],
            right: _workspaces(context, shown),
            lines: max(shown.machines.length, shown.rows.length + 2),
            hints: const [
              TuiKeyHint(keys: '↑↓ ←→', label: 'to move'),
              TuiKeyHint(keys: 'Enter', label: 'to open'),
              TuiKeyHint(keys: 'Esc', label: 'to close'),
            ],
          );
        },
      ),
    );
  }

  Widget _search(BuildContext context) {
    void changed(String _) => setState(() {
      _byKeys = false;
      _right = true;
      _machine = _query.text.isEmpty ? _store.host?.id : null;
      _row = _current(_machine);
    });
    return TuiSearchBox(
      controller: _query,
      focusNode: _field,
      autofocus: true,
      autocorrect: false,
      touch: TermulCards.phone(context),
      hint: 'Search machines and workspaces',
      onChanged: changed,
      // Enter keeps the field focused, for the arrows.
      onEditingComplete: () {},
      onSubmitted: (_) => _enter(),
      onClear: () {
        _query.clear();
        changed('');
      },
    );
  }

  /// A row with its ⋯, under the pointer or the keys' highlight.
  Widget _withMenu({
    required String id,
    required bool selected,
    required List<TuiMenuEntry<VoidCallback>> menu,
    required String menuLabel,
    required String menuLog,
    required Widget Function(Widget? more) row,
  }) {
    final shown = menu.isNotEmpty && (_over == id || (_byKeys && selected));
    final more = shown
        ? Builder(
            builder: (button) => SidebarAction(
              icon: Icons.more_horiz,
              tooltip: menuLabel,
              logName: menuLog,
              onPressed: () async {
                final box = button.findRenderObject()! as RenderBox;
                final picked = await showMenuAt(
                  context,
                  box.localToGlobal(Offset(0, box.size.height)),
                  menu,
                );
                if (picked != null && mounted) _close(picked);
              },
            ),
          )
        : null;
    final built = MouseRegion(
      onEnter: (_) => setState(() => _over = id),
      onExit: (_) => setState(() {
        if (_over == id) _over = null;
      }),
      child: row(more),
    );
    return selected ? KeyedSubtree(key: _atRow, child: built) : built;
  }

  Widget _machineRow(_Shown shown, HostProfile host) {
    final p = TermulThemeData.of(context).palette;
    final selected = host.id == shown.machine?.id;
    final current = host.id == _store.host?.id;
    final offline = _offline(host);
    final up = isLocalHostId(host.id) || _store.isLive(host.id);
    final found = shown.searching
        ? shown.rows.where((r) => r.host.id == host.id).length
        : 0;
    final note = offline
        ? 'offline'
        : found > 0
        ? '$found'
        : null;
    return _withMenu(
      id: 'machine:${host.id}',
      selected: selected && !_right,
      menu: widget.machineMenu(host),
      menuLabel: 'Actions for ${host.displayName}',
      menuLog: 'Machine actions',
      row: (more) => TuiMenuRow(
        label: host.displayName,
        leading: TuiDot(color: up ? p.green : p.dim),
        icons: true,
        cut: true,
        touch: true,
        faint: offline,
        lit: selected,
        shortcut: note,
        checked: current ? true : null,
        submenu: !current && selected && !shown.searching,
        trailing: more,
        semanticLabel: [
          host.displayName,
          ?note,
          if (current) 'current',
        ].join(', '),
        onHover: () {
          if (!selected || _right) _preview(host);
        },
        logName: 'Picker machine',
        onTap: () => _preview(host),
      ),
    );
  }

  List<Widget> _workspaces(BuildContext context, _Shown shown) {
    final machine = shown.machine;
    if (machine == null) return const [TuiMenuCaption('Workspaces')];
    final caption = shown.searching
        ? const TuiMenuCaption('Workspaces')
        : TuiMenuCaption(
            'Workspaces on ${machine.displayName}',
            tooltip: machine.displayName,
          );
    if (shown.rows.isEmpty) return [caption, _none(machine)];
    final at = _right ? _row % shown.choices : -1;
    final words = _words;
    return [
      caption,
      for (final (i, place) in shown.rows.indexed)
        _workspaceRow(shown, place, selected: i == at, words: words, at: i),
      const TuiMenuRule(),
      TuiMenuRow(
        key: at == shown.rows.length ? _atRow : null,
        label: 'New workspace',
        leading: const Icon(Icons.add),
        icons: true,
        cut: true,
        touch: true,
        lit: at == shown.rows.length,
        onHover: () => _point(shown.rows.length),
        logName: 'Picker new workspace',
        onTap: () => _close(widget.onNewWorkspace(machine)),
      ),
    ];
  }

  Widget _workspaceRow(
    _Shown shown,
    _Place place, {
    required bool selected,
    required List<String> words,
    required int at,
  }) {
    final (:host, :workspace) = place;
    final current =
        host.id == _store.host?.id && workspace.id == _store.workspace?.id;
    final prefix = shown.searching ? '${host.displayName} › ' : null;
    return _withMenu(
      id: 'workspace:${host.id}/${workspace.id}',
      selected: selected,
      menu: widget.workspaceMenu(host, workspace),
      menuLabel: 'Actions for ${workspace.name}',
      menuLog: 'Workspace actions',
      row: (more) => TuiMenuRow(
        prefix: prefix,
        label: workspace.name,
        emphasize: words,
        leading: const Icon(Icons.layers_outlined),
        icons: true,
        cut: true,
        touch: true,
        lit: selected,
        checked: current ? true : null,
        trailing: more,
        semanticLabel: [
          '${prefix ?? ''}${workspace.name}',
          if (current) 'current',
        ].join(', '),
        onHover: () => _point(at),
        logName: 'Picker workspace',
        onTap: () => _close(widget.onPick(host, workspace)),
      ),
    );
  }

  /// What stands for the workspaces of a machine with none to list.
  Widget _none(HostProfile host) {
    final offline = _offline(host);
    final connecting = _store.connectingTo(host.id);
    final error = _store.errorOf(host.id);
    final reading = !offline && _reading(host);
    return TuiColumnsEmpty(
      icon: offline ? Icons.dns_outlined : Icons.layers_outlined,
      title: offline
          ? 'Connect to see its workspaces'
          : reading
          ? error ?? 'Reading workspaces…'
          : 'No workspace yet',
      action: reading
          ? null
          : offline
          ? TuiButton(
              label: connecting ? 'Connecting…' : 'Connect',
              logName: 'Picker connect',
              variant: TuiButtonVariant.secondary,
              onPressed: connecting ? null : () => _connect(host),
            )
          : TuiButton(
              label: 'Create a workspace',
              logName: 'Picker create workspace',
              variant: TuiButtonVariant.secondary,
              onPressed: () => _close(widget.onNewWorkspace(host)),
            ),
    );
  }
}
