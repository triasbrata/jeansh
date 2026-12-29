import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../../data/profile_store.dart';
import '../right_click.dart';
import '../termul/termul_palette.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import '../termul/tui_dialog.dart';
import '../termul/tui_field.dart';
import '../termul/tui_look_panel.dart';
import '../termul/tui_menu.dart';
import '../termul/tui_popover.dart';
import '../termul/tui_tooltip.dart';

extension ProfileColourLook on ProfileColour {
  /// The same in every theme: it says which profile, not what the app
  /// looks like.
  Color get color => Color(argb);
}

class ProfileDot extends StatelessWidget {
  const ProfileDot(this.colour, {super.key, this.size = 10});

  final ProfileColour colour;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: colour.color, shape: BoxShape.circle),
  );
}

/// The profiles as dots, and +.
class ProfileDots extends StatelessWidget {
  const ProfileDots({
    super.key,
    required this.onDelete,
    this.waiting,
    this.picture,
  });

  /// The profiles to draw in the store's place: for a picture of the app as
  /// one not yet saved will have it.
  final List<Profile>? picture;

  /// Whether an agent of a profile waits for the user: its dot says so.
  final bool Function(String id)? waiting;

  /// Removes a profile and everything it holds, once the user has said so.
  final Future<void> Function(String id) onDelete;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return ListenableBuilder(
      listenable: profileStore.live,
      builder: (context, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final profile in picture ?? profileStore.profiles)
            _Dot(
              profile: profile,
              selected: profile.id == profileStore.activeId,
              waiting: waiting?.call(profile.id) ?? false,
              onMenu: (at) => showProfileMenu(context, profile, at, onDelete),
            ),
          TuiIconButton(
            icon: '+',
            data: Icons.add,
            color: p.dim,
            size: 28,
            tooltip: 'New profile',
            onPressed: () => newProfile(context),
          ),
        ],
      ),
    );
  }
}

/// A profile's Rename, Colour and Delete, at [at].
Future<void> showProfileMenu(
  BuildContext context,
  Profile profile,
  Offset at,
  Future<void> Function(String id) onDelete,
) async {
  final p = TermulThemeData.page(context).palette;
  final last = profileStore.profiles.length < 2;
  Widget icon(IconData data, [Color? color]) =>
      Icon(data, color: color ?? p.text);
  final picked = await showMenuAt<String>(context, at, [
    TuiMenuItem(
      value: 'rename',
      label: 'Rename',
      logName: 'Rename',
      leading: icon(Icons.edit_outlined),
    ),
    TuiMenuItem(
      value: 'colour',
      label: 'Colour…',
      logName: 'Profile colour',
      leading: icon(Icons.palette_outlined),
    ),
    TuiMenuItem(
      value: 'delete',
      label: 'Delete',
      logName: 'Delete',
      destructive: true,
      enabled: !last,
      shortcut: last ? 'Last profile' : null,
      leading: icon(Icons.delete_outline, last ? p.dim : p.red),
    ),
  ]);
  if (picked == null || !context.mounted) return;
  switch (picked) {
    case 'colour':
      await showTuiPopover<void>(
        context,
        at: at,
        width: TuiLookPanel.width,
        framed: false,
        builder: (_) => _ProfileLookPanel(profile.id),
      );
    case 'rename':
      final name = await showTuiPopover<String>(
        context,
        at: at - const Offset(24, 16),
        builder: (_) => _Rename(profile),
      );
      if (name != null) await profileStore.rename(profile.id, name);
    case 'delete':
      final sure = await showTuiConfirmDialog(
        context,
        title: 'Delete profile',
        message: 'Delete ${profile.name}?',
        detail:
            'Removes its hosts, SSH keys, known hosts and workspace list '
            'from this device. This cannot be undone.',
        confirmLabel: 'Delete',
        cancelLabel: 'Cancel',
      );
      if (sure) await onDelete(profile.id);
  }
}

/// Asks for a new profile's name and colour, makes it and shows it.
Future<void> newProfile(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _NewProfile());

/// Why [name] will not do for a profile other than [except], or null.
String? profileNameError(String name, {String? except}) =>
    profileStore.nameTaken(name, except: except)
    ? "A profile named '${name.trim()}' already exists"
    : null;

class _Dot extends StatelessWidget {
  const _Dot({
    required this.profile,
    required this.selected,
    required this.waiting,
    required this.onMenu,
  });

  final Profile profile;
  final bool selected;
  final bool waiting;
  final void Function(Offset at) onMenu;

  @override
  Widget build(BuildContext context) => TuiTooltip(
    message: profile.name,
    child: Semantics(
      container: true,
      button: true,
      selected: selected,
      label: waiting
          ? 'Profile ${profile.name}, an agent is waiting'
          : 'Profile ${profile.name}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => profileStore.select(profile.id),
        onSecondaryTapUp: rightClick(onMenu),
        onLongPressStart: (press) => onMenu(press.globalPosition),
        child: SizedBox(
          // A finger needs more room than a mouse.
          width: switch (defaultTargetPlatform) {
            TargetPlatform.android || TargetPlatform.iOS => 28,
            _ => 12,
          },
          height: 28,
          child: Center(
            child: Container(
              key: waiting ? ValueKey('waiting-${profile.id}') : null,
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _colour(TermulThemeData.of(context).palette),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  /// The bar's own ink, full for the profile on show, whose colour the ground
  /// already is. Another one that waits is lit; in the one on show the waiting
  /// agent is in the list.
  Color _colour(TermulPalette p) => selected
      ? p.text
      : waiting
      ? p.yellow
      : p.text.withValues(alpha: .35);
}

/// The rename beside the dot: Enter pops the new name, Esc nothing.
class _Rename extends StatefulWidget {
  const _Rename(this.profile);

  final Profile profile;

  @override
  State<_Rename> createState() => _RenameState();
}

class _RenameState extends State<_Rename> {
  late final _name = TextEditingController(text: widget.profile.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TuiField(
    label: 'Rename profile',
    controller: _name,
    autofocus: true,
    helper: 'Enter to save · Esc to cancel',
    errorText: profileNameError(_name.text, except: widget.profile.id),
    onChanged: (_) => setState(() {}),
    onSubmitted: (name) {
      if (name.trim().isEmpty ||
          profileNameError(name, except: widget.profile.id) != null) {
        return;
      }
      Navigator.of(context).pop(name.trim());
    },
  );
}

/// The look of profile [id], shown in the app as it is dragged and written
/// when the drag ends, as in Settings › Profiles.
class _ProfileLookPanel extends StatelessWidget {
  const _ProfileLookPanel(this.id);

  final String id;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: profileStore.live,
    builder: (context, _) {
      final profile = profileStore.profiles
          .where((p) => p.id == id)
          .firstOrNull;
      if (profile == null) return const SizedBox.shrink();
      return TuiLookPanel(
        look: profile.look,
        onChanged: (look) => profileStore.setLook(id, look, save: false),
        onChangeEnd: (look) => profileStore.setLook(id, look),
      );
    },
  );
}

class _NewProfile extends StatefulWidget {
  const _NewProfile();

  @override
  State<_NewProfile> createState() => _NewProfileState();
}

class _NewProfileState extends State<_NewProfile> {
  final _name = TextEditingController();
  var _look = const ProfileLook(preset: ProfileColour.green);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool get _ready =>
      _name.text.trim().isNotEmpty && profileNameError(_name.text) == null;

  Future<void> _create() async {
    if (!_ready) return;
    await profileStore.create(_name.text, _look.preset, look: _look);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final small = Theme.of(context).textTheme.bodySmall!;
    return TuiDialog(
      title: 'New profile',
      actions: [
        TuiButton(
          label: 'Cancel',
          variant: TuiButtonVariant.secondary,
          onPressed: () => Navigator.of(context).pop(),
        ),
        TuiButton(label: 'Create', onPressed: _ready ? _create : null),
      ],
      // The panel is tall: a short window scrolls it, the buttons staying.
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TuiField(
              label: 'Name',
              hint: 'Name',
              controller: _name,
              autofocus: true,
              errorText: profileNameError(_name.text),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _create(),
            ),
            const SizedBox(height: 12),
            Text('Colour', style: small.copyWith(color: p.muted)),
            const SizedBox(height: 6),
            Center(
              child: TuiLookPanel(
                look: _look,
                onChanged: (look) => setState(() => _look = look),
                onChangeEnd: (look) => setState(() => _look = look),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Hosts, SSH keys, known hosts and workspaces stay inside this '
              'profile.',
              style: small.copyWith(color: p.dim),
            ),
          ],
        ),
      ),
    );
  }
}
