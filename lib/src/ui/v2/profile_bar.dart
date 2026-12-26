import 'package:flutter/material.dart';

import '../../data/profile_store.dart';
import '../right_click.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import '../termul/tui_dialog.dart';
import '../termul/tui_field.dart';
import '../termul/tui_menu.dart';
import '../termul/tui_popover.dart';
import '../termul/tui_swatch.dart';
import '../termul/tui_tooltip.dart';

/// The colours as Settings and the profile menu lay them out: the design's
/// order, its lavender first.
const profileColourOrder = [
  ProfileColour.purple,
  ProfileColour.blue,
  ProfileColour.teal,
  ProfileColour.green,
  ProfileColour.amber,
  ProfileColour.orange,
  ProfileColour.pink,
  ProfileColour.magenta,
  ProfileColour.slate,
  ProfileColour.cyan,
];

extension ProfileColourLook on ProfileColour {
  /// The same in every theme: it says which profile, not what the app
  /// looks like.
  Color get color => switch (this) {
    ProfileColour.blue => const Color(0xFF4C9AFF),
    ProfileColour.green => const Color(0xFF3FB97C),
    ProfileColour.orange => const Color(0xFFF0954A),
    ProfileColour.pink => const Color(0xFFE86A9A),
    ProfileColour.purple => const Color(0xFF9D8CFF),
    ProfileColour.teal => const Color(0xFF2BB5A0),
    ProfileColour.amber => const Color(0xFFE0A526),
    ProfileColour.magenta => const Color(0xFFC160E0),
    ProfileColour.slate => const Color(0xFF5C6E8F),
    ProfileColour.cyan => const Color(0xFF00A3C4),
  };

  String get label => '${name[0].toUpperCase()}${name.substring(1)}';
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

/// The profiles as dots, and +. [vertical] for the collapsed rail.
class ProfileDots extends StatelessWidget {
  const ProfileDots({
    super.key,
    required this.onDelete,
    this.vertical = false,
    this.waiting,
  });

  /// Whether an agent of a profile waits for the user: its dot says so.
  final bool Function(String id)? waiting;

  /// Removes a profile and everything it holds, once the user has said so.
  final Future<void> Function(String id) onDelete;

  final bool vertical;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return ListenableBuilder(
      listenable: profileStore,
      builder: (context, _) => Flex(
        direction: vertical ? Axis.vertical : Axis.horizontal,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final profile in profileStore.profiles)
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
  final p = TermulThemeData.of(context).palette;
  final last = profileStore.profiles.length < 2;
  Widget icon(IconData data, [Color? color]) =>
      Icon(data, size: 14, color: color ?? p.text);
  final picked = await showMenuAt<Object>(context, at, [
    TuiMenuItem(
      value: 'rename',
      label: 'Rename',
      logName: 'Rename',
      leading: icon(Icons.edit_outlined),
    ),
    TuiMenuSwatches(
      label: 'Colour',
      logName: 'Profile colour',
      leading: icon(Icons.palette_outlined),
      swatches: [
        for (final colour in profileColourOrder)
          (
            value: colour,
            color: colour.color,
            label: colour.label,
            selected: colour == profile.colour,
          ),
      ],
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
    case final ProfileColour colour:
      await profileStore.setColour(profile.id, colour);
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
String? _taken(String name, {String? except}) =>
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
          width: 28,
          height: 28,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    width: 1.5,
                    color: selected ? profile.colour.color : Colors.transparent,
                  ),
                ),
                child: Center(child: ProfileDot(profile.colour)),
              ),
              if (waiting)
                Positioned(
                  top: 3,
                  right: 3,
                  child: Container(
                    key: ValueKey('waiting-${profile.id}'),
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: TermulThemeData.of(context).palette.yellow,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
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
    errorText: _taken(_name.text, except: widget.profile.id),
    onChanged: (_) => setState(() {}),
    onSubmitted: (name) {
      if (name.trim().isEmpty ||
          _taken(name, except: widget.profile.id) != null) {
        return;
      }
      Navigator.of(context).pop(name.trim());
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
  ProfileColour _colour = ProfileColour.green;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool get _ready => _name.text.trim().isNotEmpty && _taken(_name.text) == null;

  Future<void> _create() async {
    if (!_ready) return;
    await profileStore.create(_name.text, _colour);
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TuiField(
            label: 'Name',
            hint: 'Name',
            controller: _name,
            autofocus: true,
            errorText: _taken(_name.text),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _create(),
          ),
          const SizedBox(height: 12),
          Text('Colour', style: small.copyWith(color: p.muted)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: [
              for (final colour in profileColourOrder)
                TuiSwatch(
                  color: colour.color,
                  label: colour.label,
                  selected: _colour == colour,
                  size: 30,
                  onTap: () => setState(() => _colour = colour),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Hosts, SSH keys, known hosts and workspaces stay inside this '
            'profile.',
            style: small.copyWith(color: p.dim),
          ),
        ],
      ),
    );
  }
}
