// The first start's setup: an intro, four questions in one list and a picture
// of the app as the answers will have it. Settings opens it again.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../../agent/machine_checks.dart';
import '../../app_name.dart';
import '../../data/profile_store.dart';
import '../../platform.dart';
import '../../sync/jeansh_import.dart';
import '../../sync/settings_sync.dart';
import '../jeansh_import_dialog.dart';
import '../settings_page.dart' show appTheme, localTmux, reduceTransparency;
import '../settings_rows.dart' show SegmentedChoice;
import '../tab_order.dart';
import '../title_bar.dart';
import '../toast.dart';
import '../termul/tui_look.dart';
import '../termul/tui_on_colour.dart';
import '../tui.dart';
import '../v2/profile_bar.dart' show profileNameError;
import 'machine_checks.dart';
import 'setup_intro.dart';
import 'setup_preview.dart';

/// Makes this machine's checks; a test stands in a fake.
@visibleForTesting
MachineCheckModel Function({String? tmux}) setupChecks =
    MachineCheckModel.local;

/// The settings sync engine the wizard checks; a test stands in a fake.
@visibleForTesting
SettingsSync setupSync = settingsSync;

/// What the app does for a setup opened again from Settings.
class SetupActions extends InheritedWidget {
  const SetupActions({
    super.key,
    required this.addServer,
    required super.child,
  });

  /// Today's host editor.
  final VoidCallback addServer;

  @override
  bool updateShouldNotify(SetupActions old) => false;
}

/// Settings › Profiles' "Set up Wren again": today's answers filled in.
Future<void> openSetupAgain(BuildContext context) {
  final navigator = Navigator.of(context);
  final actions = context.getInheritedWidgetOfExactType<SetupActions>();
  return navigator.push(
    MaterialPageRoute<void>(
      builder: (_) => SetupWizard(
        reopened: true,
        onCancel: navigator.pop,
        onDone: (addServer) {
          if (!addServer) return navigator.pop();
          navigator.popUntil((route) => route.isFirst);
          actions?.addServer();
        },
      ),
    ),
  );
}

/// Every answer is filled in, so Continue alone goes through. Nothing is saved
/// before the last Continue, or Skip setup on a first start.
class SetupWizard extends StatefulWidget {
  const SetupWizard({
    super.key,
    this.reopened = false,
    required this.onDone,
    this.onCancel,
    this.sync,
  });

  /// Opened from Settings: no intro, today's answers, and Cancel.
  final bool reopened;

  /// The answers are saved; [addServer] where a server is to be added.
  final ValueChanged<bool> onDone;

  /// Left without a change, when [reopened].
  final VoidCallback? onCancel;

  /// Defaults to [setupSync].
  final SettingsSync? sync;

  /// The column's width beside the picture, and the window that has room for
  /// both.
  static const column = 372.0;
  static const wide = 820.0;

  static const slide = Duration(milliseconds: 320);

  @override
  State<SetupWizard> createState() => _SetupWizardState();
}

class _SetupWizardState extends State<SetupWizard> {
  static const _titles = [
    'Make it yours',
    'Where do your tabs go?',
    'Where do you work?',
    "You're all set",
  ];

  /// Above the question showing, and between two of them.
  static const _top = 32.0;
  static const _between = 40.0;

  String _id = profileStore.activeId;
  late String _was = profileStore.active.name;
  late final _name = TextEditingController(text: _was)
    // All of it selected, so typing a name replaces the one there.
    ..selection = TextSelection(baseOffset: 0, extentOffset: _was.length);

  /// A first start begins from what is stored too: an import's, say, where
  /// the setup was left before its end.
  late ProfileLook _lookWas = widget.reopened || profileStore.saved
      ? profileStore.active.look
      : const ProfileLook(preset: ProfileColour.cobalt);
  late ProfileLook _look = _lookWas;
  late TabLayout _tabsWas = tabLayout.value;
  late TabLayout _tabs = _tabsWas;

  /// A new install starts on the system's.
  late ThemeMode _modeWas = widget.reopened || appTheme.modeSaved
      ? appTheme.value.mode
      : ThemeMode.system;
  late ThemeMode _mode = _modeWas;

  /// With no shell of its own, a phone starts on a server.
  late final bool _serverWas = !isDesktop && !widget.reopened;
  late bool _addServer = _serverWas;

  late bool _intro = !widget.reopened;

  /// Whether Jeansh's settings are on this Mac, on a first start.
  bool _jeansh = false;

  /// Whether another Mac's settings are already in iCloud Drive.
  bool _icloud = false;
  bool _icloudSyncing = false;
  int _step = 0;
  bool _going = false;

  final _scroll = ScrollController();
  final _keys = List.generate(_titles.length, (_) => GlobalKey());
  final _root = FocusNode(debugLabel: 'Setup', skipTraversal: true);
  final _nameFocus = FocusNode(debugLabel: 'Profile name');
  final _tabNodes = List.generate(2, (_) => FocusNode(debugLabel: 'Tabs'));
  final _machineNodes = List.generate(
    2,
    (_) => FocusNode(debugLabel: 'Machine'),
  );

  /// Cancel, Back, Skip setup, the checks' own controls, the import and the
  /// iCloud sync offer: the keys on these are theirs.
  final _aside = List.generate(6, (_) => FocusNode(debugLabel: 'Aside'));

  /// This machine's checks, from when where the person works is first shown.
  MachineCheckModel? _checks;
  double _height = 0;

  SettingsSync get _sync => widget.sync ?? setupSync;

  @override
  void initState() {
    super.initState();
    _focusAfterFrame();
    if (!widget.reopened && defaultTargetPlatform == TargetPlatform.macOS) {
      unawaited(_lookForJeansh());
      unawaited(_lookForIcloud());
    }
  }

  /// Checks whether iCloud Drive already holds settings from another Mac,
  /// without turning sync on.
  Future<void> _lookForIcloud() async {
    final sync = _sync;
    if (!sync.available || sync.on) return;
    final found = await sync.hasRemoteSettings();
    if (found && mounted && !sync.on) setState(() => _icloud = true);
  }

  Future<void> _syncWithIcloud(BuildContext context) async {
    if (_icloudSyncing) return;
    setState(() => _icloudSyncing = true);
    final sync = _sync;
    await sync.setOn(true);
    if (!mounted) return;
    if (!sync.on) {
      setState(() => _icloudSyncing = false);
      if (context.mounted) {
        showToast(
          context,
          sync.lastError ?? 'Could not turn on Sync with iCloud.',
          type: TuiToastType.warning,
        );
      }
      return;
    }
    setState(() {
      _icloudSyncing = false;
      _icloud = false;
      _id = profileStore.activeId;
      _was = profileStore.active.name;
      _name.text = _was;
      _name.selection = TextSelection(baseOffset: 0, extentOffset: _was.length);
      _look = _lookWas = profileStore.active.look;
      _tabs = _tabsWas = tabLayout.value;
      _mode = _modeWas = appTheme.value.mode;
    });
    _go(1);
  }

  /// There but damaged counts: the import says so.
  Future<void> _lookForJeansh() async {
    bool found;
    try {
      found = await JeanshSettings.onThisMac() != null;
    } on JeanshRefusal {
      found = true;
    }
    if (found && mounted) setState(() => _jeansh = true);
  }

  /// After an import, an answer left as it was takes what is stored, so that
  /// finishing keeps it. A name or colour the person chose stays, but what
  /// Skip setup goes back to is what is stored now; tabs and theme the import
  /// replaced are its.
  Future<void> _import(BuildContext context) async {
    final keys = await showJeanshImport(context);
    if (keys == null || !mounted) return;
    setState(() {
      // Told apart before what was there is replaced.
      final ownName = _name.text != _was;
      _was = profileStore.active.name;
      if (!ownName) _name.text = _was;
      if (profileStore.saved) {
        final ownLook = !identical(_look, _lookWas);
        _lookWas = profileStore.active.look;
        if (!ownLook) _look = _lookWas;
      }
      if (_tabs == _tabsWas || keys.contains('sshbox.tabs.position')) {
        _tabs = _tabsWas = tabLayout.value;
      }
      if (keys.contains('sshbox.theme.mode') ||
          _mode == _modeWas && appTheme.modeSaved) {
        _mode = _modeWas = appTheme.value.mode;
      }
    });
  }

  @override
  void dispose() {
    for (final node in [
      _root,
      _nameFocus,
      ..._tabNodes,
      ..._machineNodes,
      ..._aside,
    ]) {
      node.dispose();
    }
    _scroll.dispose();
    _name.dispose();
    _dropChecks();
    super.dispose();
  }

  /// Ends the checks; an install running is left to finish first.
  void _dropChecks() {
    final checks = _checks;
    if (checks == null) return;
    if (!checks.installing) return checks.dispose();
    void done() {
      if (checks.installing) return;
      checks.removeListener(done);
      // Not from within its own notification.
      scheduleMicrotask(checks.dispose);
    }

    checks.addListener(done);
  }

  /// The two answers to where the person works, whether each adds a server.
  List<bool> get _places =>
      isDesktop ? const [false, true] : const [true, false];

  void _focusAfterFrame() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && !_intro) _focusStep();
  });

  void _focusStep() => switch (_step) {
    // Not on a phone, whose keyboard would cover the colours.
    0 => isDesktop ? _nameFocus : _root,
    1 => _tabNodes[_tabs.index],
    2 => _machineNodes[_places.indexOf(_addServer)],
    _ => _root,
  }.requestFocus();

  /// Where the list may stand for the question showing: its top, and as far as
  /// its foot.
  (double, double) _bounds() {
    final box = _keys[_step].currentContext?.findRenderObject();
    if (box == null || !box.attached) {
      return (double.negativeInfinity, double.infinity);
    }
    final viewport = RenderAbstractViewport.of(box);
    final top = viewport.getOffsetToReveal(box, 0).offset - _top;
    return (top, math.max(top, viewport.getOffsetToReveal(box, 1).offset + 16));
  }

  void _go(int step) {
    if (step == 2 && isDesktop) {
      final tmux = localTmux.value.path;
      _checks ??= setupChecks(tmux: tmux.isEmpty ? null : tmux);
    }
    setState(() => _step = step);
    _root.requestFocus();
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        _titles[step],
        TextDirection.ltr,
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !_scroll.hasClients) return;
      final to = _bounds().$1;
      if (MediaQuery.disableAnimationsOf(context)) {
        _scroll.jumpTo(to);
      } else {
        await _scroll.animateTo(
          to,
          duration: SetupWizard.slide,
          curve: Curves.easeOut,
        );
      }
      if (mounted && _step == step) _focusStep();
    });
  }

  void _next() => _step < _titles.length - 1 ? _go(_step + 1) : _finish();

  String? get _nameError => _name.text.trim().isEmpty
      ? null
      : profileNameError(_name.text, except: _id);

  /// Saves the answers: all of them on a first start, else only what was
  /// changed.
  Future<void> _save() async {
    final all = !widget.reopened;
    // A blank name, or another profile's, keeps the one there was.
    if ((all || _name.text != _was) && _nameError == null) {
      await profileStore.rename(_id, _name.text);
    }
    if (all || !identical(_look, _lookWas)) {
      await profileStore.setLook(_id, _look);
    }
    if (all || _tabs != _tabsWas) await tabLayout.choose(_tabs);
    if (all || _mode != _modeWas) await appTheme.choose(mode: _mode);
  }

  Future<void> _finish() async {
    if (_going) return;
    _going = true;
    await _save();
    if (mounted) widget.onDone(_addServer);
  }

  /// Home with the defaults; opened again, Home's are the ones there are.
  Future<void> _skip() async {
    if (widget.reopened) return widget.onCancel?.call();
    _name.text = _was;
    _look = _lookWas;
    _tabs = _tabsWas;
    _mode = _modeWas;
    _addServer = false;
    await _finish();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape && widget.reopened) {
      if (event is KeyDownEvent) widget.onCancel?.call();
      return KeyEventResult.handled;
    }
    if (_aside.any((n) => n.hasFocus)) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      // An input method's Enter takes its word.
      final composing = _name.value.composing;
      if (composing.isValid && !composing.isCollapsed) {
        return KeyEventResult.ignored;
      }
      if (event is KeyDownEvent) _next();
      return KeyEventResult.handled;
    }
    final by = switch (key) {
      LogicalKeyboardKey.arrowUp => -1,
      LogicalKeyboardKey.arrowDown => 1,
      _ => 0,
    };
    if (by == 0 || _step != 1 && _step != 2) return KeyEventResult.ignored;
    if (_step == 1) {
      final at = (_tabs.index + by).clamp(0, 1);
      setState(() => _tabs = TabLayout.values[at]);
      _tabNodes[at].requestFocus();
    } else {
      final at = (_places.indexOf(_addServer) + by).clamp(0, 1);
      setState(() => _addServer = _places[at]);
      _machineNodes[at].requestFocus();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final brightness = switch (_mode) {
      ThemeMode.light => Brightness.light,
      ThemeMode.dark => Brightness.dark,
      ThemeMode.system => MediaQuery.platformBrightnessOf(context),
    };
    final still = MediaQuery.disableAnimationsOf(context);
    return Theme(
      data: jeanshTheme(termulPaletteOf(null, brightness)),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: brightness == Brightness.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        child: Scaffold(
          body: ListenableBuilder(
            listenable: reduceTransparency,
            builder: (context, _) {
              final paint = lookPaint(_look, brightness);
              final solid = reduceTransparency.value;
              return TuiLookSurface(
                look: paint,
                solid: solid,
                child: SizedBox.expand(
                  child: _intro && !still
                      ? SafeArea(
                          child: TuiOnColour(
                            ink: paint.ink,
                            child: SetupIntro(
                              onDone: () {
                                setState(() => _intro = false);
                                _focusAfterFrame();
                              },
                            ),
                          ),
                        )
                      // The top is the page's own: see _page.
                      : SafeArea(
                          top: false,
                          child: Focus(
                            focusNode: _root,
                            autofocus: true,
                            onKeyEvent: _onKey,
                            child: _page(paint, solid),
                          ),
                        ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _page(LookPaint paint, bool solid) => LayoutBuilder(
    builder: (context, box) {
      final wide = box.maxWidth >= SetupWizard.wide;
      // A status bar's, or the title bar's on a desktop (see TitleBarSpace).
      final top = MediaQuery.paddingOf(context).top;
      // A Mac's window buttons stand over the column alone, so the picture
      // may run up beside them.
      final lightsOnly = drawsInTitleBar && !drawsWindowButtons;
      final column = SizedBox(
        width: math.min(SetupWizard.column, box.maxWidth),
        child: Padding(
          padding: EdgeInsets.only(top: top),
          child: TuiOnColour(
            ink: paint.ink,
            child: Builder(builder: (context) => _column(context, wide)),
          ),
        ),
      );
      if (!wide) return Center(child: column);
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          column,
          Expanded(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                0,
                lightsOnly ? 12 : top + 12,
                12,
                12,
              ),
              child: SetupPreview(
                look: paint,
                solid: solid,
                tabs: _tabs,
                machine: _machine,
                profile: Profile(id: _id, name: _name.text, look: _look),
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget _column(BuildContext context, bool wide) {
    final side = EdgeInsets.symmetric(horizontal: wide ? 26 : 20);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.reopened)
          Padding(
            padding: side.copyWith(top: 8),
            child: Align(
              alignment: Alignment.centerRight,
              child: _own(
                0,
                TuiButton(
                  label: 'Cancel',
                  logName: 'Cancel',
                  variant: TuiButtonVariant.ghost,
                  focusable: true,
                  onPressed: widget.onCancel,
                ),
              ),
            ),
          ),
        // Inside the list, which would cut a field's focus ring at its edge.
        Expanded(child: _questions(side)),
        Padding(padding: side, child: _foot()),
      ],
    );
  }

  Widget _own(int i, Widget child) => Focus(
    focusNode: _aside[i],
    canRequestFocus: false,
    skipTraversal: true,
    child: child,
  );

  Widget _questions(EdgeInsets side) => LayoutBuilder(
    builder: (context, box) {
      // A window resized keeps the question showing in view.
      if (_height != box.maxHeight) {
        _height = box.maxHeight;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scroll.hasClients) return;
          final (top, foot) = _bounds();
          final at = _scroll.offset;
          if (at < top || at > foot) _scroll.jumpTo(at < top ? top : foot);
        });
      }
      return ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: SingleChildScrollView(
          controller: _scroll,
          physics: _WithinQuestion(_bounds),
          // Room under the last for it to reach the top.
          padding: side.copyWith(top: _top, bottom: box.maxHeight),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [for (var i = 0; i < _titles.length; i++) _question(i)],
          ),
        ),
      );
    },
  );

  /// One question of the list. Only the one showing is used, reached and read.
  Widget _question(int i) {
    final showing = i == _step;
    final (detail, children) = switch (i) {
      0 => (
        'A profile keeps its own machines and colour, like Work or Personal.',
        _profile(),
      ),
      1 => ('Change it later in Settings › Tabs.', _layout()),
      2 => ('Your agents run on a machine of yours.', _where()),
      _ => ('Three things to try first.', _shortcuts()),
    };
    return Padding(
      key: _keys[i],
      padding: const EdgeInsets.only(bottom: _between),
      child: IgnorePointer(
        ignoring: !showing,
        child: ExcludeFocus(
          excluding: !showing,
          child: ExcludeSemantics(
            excluding: !showing,
            child: AnimatedOpacity(
              opacity: showing ? 1 : .35,
              duration: SetupWizard.slide,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TuiPageHeading(title: _titles[i], detail: detail),
                  const SizedBox(height: 20),
                  ...children,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _show(ProfileLook look) => setState(() => _look = look);

  List<Widget> _profile() => [
    if (_icloud) ...[
      _own(
        5,
        TuiOpenRow(
          icon: Icons.cloud_sync_outlined,
          title: 'Sync with iCloud',
          detail: _icloudSyncing
              ? 'Syncing…'
              : 'Settings found from another Mac. Use them?',
          logName: 'Setup sync with iCloud',
          onTap: () => unawaited(_syncWithIcloud(context)),
        ),
      ),
      const SizedBox(height: 16),
    ],
    if (_jeansh) ...[
      _own(
        4,
        // Its own context, so the dialogs take the colours picked here.
        ValueListenableBuilder(
          valueListenable: jeanshBusy,
          builder: (context, busy, _) => TuiOpenRow(
            icon: Icons.file_download_outlined,
            title: 'Import from Jeansh',
            detail: busy ? 'Working…' : 'Bring its machines and settings',
            logName: 'Setup import',
            onTap: () => _import(context),
          ),
        ),
      ),
      const SizedBox(height: 16),
    ],
    TuiField(
      label: 'Profile name',
      helper: 'Shown in the profile switcher.',
      hint: _was,
      controller: _name,
      focusNode: _nameFocus,
      errorText: _nameError,
      onChanged: (_) => setState(() {}),
      onSubmitted: (_) => _next(),
    ),
    const SizedBox(height: 16),
    TuiLookPanel(look: _look, onChanged: _show, onChangeEnd: _show),
  ];

  List<Widget> _layout() => [
    for (final layout in TabLayout.values) ...[
      TuiOpenRow(
        selected: _tabs == layout,
        focusNode: _tabNodes[layout.index],
        logName: 'Setup tabs ${layout.name}',
        icon: layout == TabLayout.horizontal
            ? Icons.web_asset
            : Icons.view_sidebar_outlined,
        title: layout == TabLayout.horizontal
            ? 'Along the top'
            : 'In the sidebar',
        detail: layout == TabLayout.horizontal
            ? 'A row of tabs above your work'
            : 'A list at the left, no tab row',
        onTap: () => setState(() => _tabs = layout),
      ),
      const SizedBox(height: 8),
    ],
    const SizedBox(height: 12),
    const TuiText('Appearance', bold: true),
    TuiText('System follows $_yours.', tone: TuiTextTone.muted, size: 12),
    const SizedBox(height: 8),
    Align(
      alignment: Alignment.centerLeft,
      child: SegmentedChoice<ThemeMode>(
        focusable: true,
        value: _mode,
        onChanged: (mode) => setState(() => _mode = mode),
        options: const [
          (
            value: ThemeMode.light,
            label: 'Light',
            icon: Icons.light_mode_outlined,
            color: null,
          ),
          (
            value: ThemeMode.dark,
            label: 'Dark',
            icon: Icons.dark_mode_outlined,
            color: null,
          ),
          (
            value: ThemeMode.system,
            label: 'System',
            icon: Icons.settings_suggest_outlined,
            color: null,
          ),
        ],
      ),
    ),
  ];

  /// This machine, as its platform names it.
  String get _machine => switch (defaultTargetPlatform) {
    TargetPlatform.macOS => 'This Mac',
    TargetPlatform.windows => 'This PC',
    TargetPlatform.linux => 'This computer',
    _ => 'This device',
  };

  String get _yours => switch (defaultTargetPlatform) {
    TargetPlatform.macOS => 'your Mac',
    TargetPlatform.windows => 'your PC',
    TargetPlatform.linux => 'your computer',
    _ => 'your device',
  };

  Widget _place(bool addServer) => TuiOpenRow(
    selected: _addServer == addServer,
    focusNode: _machineNodes[_places.indexOf(addServer)],
    logName: addServer ? 'Setup add server' : 'Setup no server',
    icon: addServer
        ? Icons.dns_outlined
        : isDesktop
        ? Icons.terminal
        : Icons.schedule,
    title: addServer
        ? 'Add a server (SSH)'
        : isDesktop
        ? _machine
        : 'Not now',
    detail: addServer
        ? 'The host form opens after setup'
        : isDesktop
        ? 'Shells and agents run right here'
        : 'Add one from Home later',
    onTap: () => setState(() => _addServer = addServer),
  );

  List<Widget> _where() => [
    for (final place in _places) ...[_place(place), const SizedBox(height: 8)],
    if (isDesktop) ...[
      // This machine's, so only while it is the one picked.
      if (_checks case final checks? when !_addServer) ...[
        const SizedBox(height: 8),
        _own(3, MachineChecks(model: checks)),
      ],
    ] else ...[
      const SizedBox(height: 8),
      const TuiText('Claude Code and tmux', bold: true),
      TuiText(
        '$appName looks for them when you start an agent.',
        tone: TuiTextTone.muted,
        size: 12,
      ),
    ],
  ];

  List<Widget> _shortcuts() {
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    return [
      for (final (letter, what) in const [
        ('T', 'Start an agent'),
        ('K', 'Jump to anything'),
        ('O', 'Switch machine or workspace'),
      ]) ...[
        TuiKeyHint.row(keys: mac ? '⌘$letter' : 'Ctrl+$letter', label: what),
        const SizedBox(height: 10),
      ],
    ];
  }

  Widget _foot() {
    final last = _step == _titles.length - 1;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Row(
        spacing: 10,
        children: [
          _own(
            1,
            TuiIconButton(
              icon: '‹',
              data: Icons.chevron_left,
              tooltip: 'Back',
              framed: true,
              onPressed: _step == 0 ? null : () => _go(_step - 1),
            ),
          ),
          Expanded(
            child: TuiButton(
              label: last ? 'Open $appName' : 'Continue',
              logName: last ? 'Open $appName' : 'Continue',
              variant: TuiButtonVariant.profile,
              fill: Color(_look.main.argb),
              size: TuiButtonSize.large,
              focusable: true,
              onPressed: _next,
            ),
          ),
          if (!last)
            _own(
              2,
              TuiButton(
                label: 'Skip setup',
                logName: 'Skip setup',
                variant: TuiButtonVariant.ghost,
                size: TuiButtonSize.large,
                focusable: true,
                onPressed: _skip,
              ),
            ),
        ],
      ),
    );
  }
}

/// Holds a drag or a wheel to the question showing; a slide from one question
/// to another passes.
class _WithinQuestion extends ClampingScrollPhysics {
  const _WithinQuestion(this.bounds, {super.parent});

  final (double, double) Function() bounds;

  @override
  _WithinQuestion applyTo(ScrollPhysics? ancestor) =>
      _WithinQuestion(bounds, parent: buildParent(ancestor));

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    final (top, foot) = bounds();
    final at = position.pixels;
    if (value < at && at >= top && value < top) return value - top;
    if (value > at && at <= foot && value > foot) return value - foot;
    return super.applyBoundaryConditions(position, value);
  }
}
