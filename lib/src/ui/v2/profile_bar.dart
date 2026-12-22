import 'package:flutter/material.dart';

import '../../data/profile_store.dart';
import '../right_click.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_button.dart';
import '../termul/tui_dialog.dart';
import '../termul/tui_field.dart';
import '../termul/tui_menu.dart';
import '../termul/tui_tooltip.dart';

extension ProfileColourLook on ProfileColour {
  /// The same in every theme: it says which profile, not what the app
  /// looks like.
  Color get color => switch (this) {
    ProfileColour.blue => const Color(0xFF4C9AFF),
    ProfileColour.green => const Color(0xFF3FB97C),
    ProfileColour.orange => const Color(0xFFF0954A),
    ProfileColour.pink => const Color(0xFFE86A9A),
    ProfileColour.purple => const Color(0xFF9D8CFF),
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
    required this.hostCount,
    this.vertical = false,
    this.waiting,
  });

  /// Whether an agent of a profile waits for the user: its dot says so.
  final bool Function(String id)? waiting;

  /// Removes a profile and everything it holds, once the user has said so.
  final Future<void> Function(String id) onDelete;

  /// How many hosts a profile holds, for the question before it goes.
  final Future<int> Function(String id) hostCount;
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
              onMenu: (at) => _menu(context, profile, at),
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

  Future<void> _menu(BuildContext context, Profile profile, Offset at) async {
    final last = profileStore.profiles.length < 2;
    final picked = await showMenuAt<String>(context, at, [
      const TuiMenuItem(value: 'rename', label: 'Rename…', logName: 'Rename'),
      const TuiMenuItem(value: 'colour', label: 'Colour…', logName: 'Colour'),
      const TuiMenuDivider(),
      TuiMenuItem(
        value: 'delete',
        label: 'Delete…',
        logName: 'Delete',
        destructive: true,
        enabled: !last,
        shortcut: last ? 'last profile' : null,
      ),
    ]);
    if (picked == null || !context.mounted) return;
    switch (picked) {
      case 'rename':
        final name = await showDialog<String>(
          context: context,
          builder: (_) => _ProfileDialog(existing: profile),
        );
        if (name != null) await profileStore.rename(profile.id, name);
      case 'colour':
        final colour = await showMenuAt<ProfileColour>(context, at, [
          for (final colour in ProfileColour.values)
            TuiMenuItem(
              value: colour,
              label: colour == profile.colour
                  ? '${colour.label} ✓'
                  : colour.label,
              logName: 'Profile colour',
              leading: ProfileDot(colour),
            ),
        ]);
        if (colour != null) await profileStore.setColour(profile.id, colour);
      case 'delete':
        final hosts = await hostCount(profile.id);
        if (!context.mounted) return;
        final sure = await showTuiConfirmDialog(
          context,
          title: 'Delete profile ${profile.name}?',
          message: 'Delete ${profile.name}?',
          detail:
              'Removes its $hosts ${hosts == 1 ? 'host' : 'hosts'}, keys, '
              'known hosts and workspace list from this device. This cannot '
              'be undone.',
          confirmLabel: 'Delete',
          cancelLabel: 'Cancel',
        );
        if (sure) await onDelete(profile.id);
    }
  }
}

/// Asks for a new profile's name and colour, makes it and shows it.
Future<void> newProfile(BuildContext context) async {
  await showDialog<String>(
    context: context,
    builder: (_) => const _ProfileDialog(),
  );
}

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

/// A new profile's sheet, or, over [existing], its rename: pops the name.
class _ProfileDialog extends StatefulWidget {
  const _ProfileDialog({this.existing});

  final Profile? existing;

  @override
  State<_ProfileDialog> createState() => _ProfileDialogState();
}

class _ProfileDialogState extends State<_ProfileDialog> {
  late final _name = TextEditingController(text: widget.existing?.name);
  ProfileColour _colour = ProfileColour.green;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _done() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    if (widget.existing == null) await profileStore.create(name, _colour);
    if (mounted) Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final fresh = widget.existing == null;
    return TuiDialog(
      title: fresh ? 'New profile' : 'Rename profile',
      detail: fresh
          ? 'Hosts, SSH keys, known hosts and workspaces stay inside this '
                'profile.'
          : null,
      actions: [
        TuiButton(
          label: 'Cancel',
          variant: TuiButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        TuiButton(label: fresh ? 'Create' : 'Save', onPressed: _done),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TuiField(
            label: 'Name',
            controller: _name,
            autofocus: true,
            onSubmitted: (_) => _done(),
          ),
          if (fresh) ...[
            const SizedBox(height: 12),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final colour in ProfileColour.values)
                  TuiIconButton(
                    icon: _colour == colour ? '◉' : '●',
                    data: _colour == colour
                        ? Icons.radio_button_checked
                        : Icons.circle,
                    color: colour.color,
                    iconSize: 18,
                    size: 32,
                    tooltip: colour.label,
                    onPressed: () => setState(() => _colour = colour),
                  ),
              ],
            ),
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Enter to save · Esc to cancel',
                style: Theme.of(context).textTheme.bodySmall!
                    .copyWith(color: p.dim),
              ),
            ),
        ],
      ),
    );
  }
}
