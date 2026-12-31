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
import '../termul/tui_on_colour.dart';
import '../termul/tui_button.dart';
import '../termul/tui_field_part.dart';
import '../termul/tui_menu.dart';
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
        .copyWith(fontSize: 13, color: p.text);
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

    return Material(
      // Glass, as the sidebar's wells are; on a look it is outlined too.
      color: tuiGlass(context, 0.7),
      shape: RoundedRectangleBorder(
        borderRadius: TermulInputs.radius,
        side: focused
            ? BorderSide(color: p.accent, width: 1.5)
            : TuiOnColour.maybeOf(context) != null
            ? BorderSide(color: p.border)
            : BorderSide.none,
      ),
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

  static const width = 540.0;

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
    final p = TermulThemeData.of(context).palette;
    final text = Theme.of(context).textTheme;
    final size = MediaQuery.sizeOf(context);
    final width = min(_Picker.width, size.width - 20);
    final anchor = widget.anchor;
    final left = min(anchor?.left ?? 10, size.width - width - 10);
    final top = (anchor?.bottom ?? 38) + 6;
    final dim = text.bodySmall!.copyWith(color: p.dim, fontSize: 11);
    final typed = _query.text.isNotEmpty;
    return Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: EdgeInsets.only(left: left, top: top),
        child: CallbackShortcuts(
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
          child: Material(
            key: machinePickerKey,
            color: p.panel,
            elevation: 12,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(color: p.border),
            ),
            child: SizedBox(
              width: width,
              child: ListenableBuilder(
                listenable: _store,
                builder: (context, _) {
                  final shown = _shown();
                  final lines = max(
                    shown.machines.length,
                    shown.rows.length + 2,
                  );
                  final room = max(120.0, size.height - top - 130);
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _search(context),
                      Divider(height: 1, color: p.border),
                      SizedBox(
                        height: min(
                          room,
                          max(216.0, min(420, 48.0 + 34 * lines)),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              width: width * 0.425,
                              child: _list('MACHINES', [
                                for (final host in shown.machines)
                                  _machineRow(shown, host),
                              ]),
                            ),
                            VerticalDivider(width: 1, color: p.border),
                            Expanded(child: _workspaces(context, shown)),
                          ],
                        ),
                      ),
                      Divider(height: 1, color: p.border),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                        child: Text(
                          '↑↓ ←→ to move · Enter to open · Esc to close',
                          style: dim,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _search(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final style = Theme.of(context).textTheme.bodyMedium!
        .copyWith(color: p.text, fontSize: 13);
    void changed(String _) => setState(() {
      _byKeys = false;
      _right = true;
      _machine = _query.text.isEmpty ? _store.host?.id : null;
      _row = _current(_machine);
    });
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          border: Border.all(color: p.accent),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Icon(Icons.search, size: 16, color: p.dim),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _query,
                autofocus: true,
                autocorrect: false,
                cursorColor: p.accent,
                style: style,
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  hintText: 'Search machines and workspaces',
                  hintStyle: style.copyWith(color: p.dim),
                ),
                textInputAction: TextInputAction.done,
                onChanged: changed,
                // Enter keeps the field focused, for the arrows.
                onEditingComplete: () {},
                onSubmitted: (_) => _enter(),
              ),
            ),
            if (_query.text.isNotEmpty)
              SidebarAction(
                icon: Icons.close,
                tooltip: 'Clear search',
                logName: 'Clear machine search',
                onPressed: () {
                  _query.clear();
                  changed('');
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _list(String title, List<Widget> children) {
    final p = TermulThemeData.of(context).palette;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall!.copyWith(
                color: p.muted,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          ...children,
        ],
      ),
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
      child: Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: row(more),
      ),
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
    final dim = Theme.of(context).textTheme.bodySmall!
        .copyWith(color: p.dim, fontSize: 11);
    return _withMenu(
      id: 'machine:${host.id}',
      selected: selected && !_right,
      menu: widget.machineMenu(host),
      menuLabel: 'Actions for ${host.displayName}',
      menuLog: 'Machine actions',
      row: (more) => Opacity(
        opacity: offline ? 0.55 : 1,
        child: SidebarRow(
          label: host.displayName,
          bold: true,
          selected: selected,
          onPoint: () {
            if (!selected || _right) _preview(host);
          },
          logName: 'Picker machine',
          onTap: () => _preview(host),
          leading: Icon(Icons.circle, size: 7, color: up ? p.green : p.dim),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (offline) Text('offline', style: dim),
              if (found > 0) Text('$found', style: dim),
              ?more,
              if (current)
                Icon(
                  Icons.check,
                  size: 14,
                  color: p.accent,
                  semanticLabel: 'current',
                )
              else if (selected && !shown.searching)
                Icon(Icons.chevron_right, size: 14, color: p.dim),
            ],
          ),
        ),
      ),
    );
  }

  Widget _workspaces(BuildContext context, _Shown shown) {
    final p = TermulThemeData.of(context).palette;
    final machine = shown.machine;
    if (machine == null) return _list('WORKSPACES', const []);
    final title = shown.searching
        ? 'WORKSPACES'
        : 'WORKSPACES ON ${machine.displayName.toUpperCase()}';
    final at = _right ? _row % shown.choices : -1;
    if (shown.rows.isEmpty) return _list(title, _none(context, machine));
    final words = _words;
    return _list(title, [
      for (final (i, place) in shown.rows.indexed)
        _workspaceRow(shown, place, selected: i == at, words: words, at: i),
      Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Divider(height: 9, color: p.border),
      ),
      SidebarRow(
        key: at == shown.rows.length ? _atRow : null,
        label: 'New workspace on ${machine.displayName}',
        icon: Icons.add,
        selected: at == shown.rows.length,
        onPoint: () => _point(shown.rows.length),
        logName: 'Picker new workspace',
        onTap: () => _close(widget.onNewWorkspace(machine)),
      ),
    ]);
  }

  Widget _workspaceRow(
    _Shown shown,
    _Place place, {
    required bool selected,
    required List<String> words,
    required int at,
  }) {
    final p = TermulThemeData.of(context).palette;
    final (:host, :workspace) = place;
    final current =
        host.id == _store.host?.id && workspace.id == _store.workspace?.id;
    return _withMenu(
      id: 'workspace:${host.id}/${workspace.id}',
      selected: selected,
      menu: widget.workspaceMenu(host, workspace),
      menuLabel: 'Actions for ${workspace.name}',
      menuLog: 'Workspace actions',
      row: (more) => SidebarRow(
        label: shown.searching
            ? '${host.displayName} › ${workspace.name}'
            : workspace.name,
        emphasize: words,
        icon: Icons.layers_outlined,
        bold: true,
        selected: selected,
        onPoint: () => _point(at),
        logName: 'Picker workspace',
        onTap: () => _close(widget.onPick(host, workspace)),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ?more,
            if (current)
              Icon(
                Icons.check,
                size: 14,
                color: p.accent,
                semanticLabel: 'current',
              ),
          ],
        ),
      ),
    );
  }

  /// What stands for the workspaces of a machine with none to list.
  List<Widget> _none(BuildContext context, HostProfile host) {
    final p = TermulThemeData.of(context).palette;
    final offline = _offline(host);
    final connecting = _store.connectingTo(host.id);
    final error = _store.errorOf(host.id);
    final reading = !offline && _reading(host);
    return [
      const SizedBox(height: 24),
      Icon(
        offline ? Icons.dns_outlined : Icons.layers_outlined,
        size: 18,
        color: p.dim,
      ),
      const SizedBox(height: 12),
      Text(
        offline
            ? 'Connect to see its workspaces'
            : reading
            ? error ?? 'Reading workspaces…'
            : 'No workspace yet',
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodyMedium!
            .copyWith(fontSize: 13, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 12),
      if (!reading)
        Center(
          child: offline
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
        ),
    ];
  }
}
