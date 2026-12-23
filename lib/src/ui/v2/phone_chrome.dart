import 'package:flutter/material.dart';

import '../../data/profile_store.dart';
import '../../update/updater.dart';
import '../termul/termul_theme.dart';
import '../termul/tui_sheet.dart';
import 'profile_bar.dart';
import 'sidebar_mode.dart';

/// The phone's header: the profile's avatar, the ⌘P field and the tab count.
class PhoneHeader extends StatelessWidget {
  const PhoneHeader({
    super.key,
    required this.field,
    required this.tabs,
    required this.onProfiles,
    required this.onTabs,
  });

  final Widget field;

  /// How many tabs are open, Hosts among them.
  final int tabs;

  /// The avatar is tapped, with its own context for what opens by it.
  final void Function(BuildContext avatar) onProfiles;
  final VoidCallback onTabs;

  static const avatarKey = ValueKey('profile-avatar');

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final profile = profileStore.active;
    final text = Theme.of(context).textTheme.bodyMedium!;
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 10, 6),
        child: Row(
          children: [
            Builder(
              builder: (avatar) => Semantics(
                container: true,
                button: true,
                label: 'Profile ${profile.name}',
                excludeSemantics: true,
                child: InkResponse(
                  key: avatarKey,
                  onTap: () => onProfiles(avatar),
                  child: SizedBox.square(
                    dimension: 40,
                    child: Center(
                      child: CircleAvatar(
                        radius: 13,
                        backgroundColor: profile.colour.color,
                        child: Text(
                          profile.name.characters.first.toUpperCase(),
                          style: text.copyWith(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(child: field),
            const SizedBox(width: 8),
            Semantics(
              container: true,
              button: true,
              label: 'Tabs, $tabs open',
              excludeSemantics: true,
              child: Material(
                color: p.surface,
                borderRadius: BorderRadius.circular(8),
                child: InkWell(
                  onTap: onTabs,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.layers_outlined, size: 16, color: p.muted),
                        const SizedBox(width: 6),
                        Text(
                          '$tabs',
                          style: text.copyWith(
                            color: p.text,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The four modes, along the bottom of a phone.
class PhoneModeBar extends StatelessWidget {
  const PhoneModeBar({super.key, required this.mode, required this.onMode});

  /// Null where the screen is none of them.
  final SidebarMode? mode;
  final void Function(SidebarMode mode) onMode;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final small = Theme.of(context).textTheme.bodySmall!;
    return ColoredBox(
      color: p.sidebar,
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            for (final each in SidebarMode.values)
              Expanded(
                child: Semantics(
                  container: true,
                  button: true,
                  selected: each == mode,
                  label: '${each.label} mode',
                  excludeSemantics: true,
                  child: InkWell(
                    onTap: () => onMode(each),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 18,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: each == mode ? p.selection : null,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              each.icon,
                              size: 18,
                              color: each == mode ? p.accent : p.dim,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            each.label,
                            style: small.copyWith(
                              fontSize: 11,
                              color: each == mode ? p.accent : p.dim,
                              fontWeight: each == mode ? FontWeight.w700 : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// What the avatar opens: the profiles, a new one, Updates and Settings.
Future<void> showProfileSheet(
  BuildContext context, {
  required bool Function(String id) waiting,
  required Future<void> Function(String id) onDelete,
  required VoidCallback onUpdates,
  required VoidCallback onReport,
  required VoidCallback onSettings,
}) => showTuiSheet<void>(
  context,
  builder: (sheet) {
    final p = TermulThemeData.of(sheet).palette;

    /// Closes the sheet first: what follows opens over the page.
    void then(VoidCallback run) {
      Navigator.of(sheet).pop();
      run();
    }

    return ListenableBuilder(
      listenable: Listenable.merge([profileStore, updateAvailable]),
      builder: (context, _) => Flexible(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
          children: [
            for (final profile in profileStore.profiles)
              _SheetRow(
                leading: ProfileDot(profile.colour, size: 12),
                label: profile.name,
                selected: profile.id == profileStore.activeId,
                trailing: waiting(profile.id)
                    ? Icon(Icons.circle, size: 8, color: p.yellow)
                    : profile.id == profileStore.activeId
                    ? Icon(Icons.check, size: 16, color: p.accent)
                    : null,
                onTap: () => then(() => profileStore.select(profile.id)),
                onLongPress: (at) =>
                    showProfileMenu(context, profile, at, onDelete),
              ),
            _SheetRow(
              leading: Icon(Icons.add, size: 16, color: p.muted),
              label: 'New profile',
              onTap: () => then(() => newProfile(context)),
            ),
            Divider(height: 12, color: p.border),
            _SheetRow(
              leading: Icon(
                Icons.file_download_outlined,
                size: 16,
                color: p.muted,
              ),
              label: 'Updates',
              trailing: switch (updateAvailable.value) {
                null => null,
                final update => Text(
                  update.version,
                  style: Theme.of(context).textTheme.bodySmall!
                      .copyWith(color: p.accent),
                ),
              },
              onTap: () => then(onUpdates),
            ),
            _SheetRow(
              leading: Icon(Icons.settings_outlined, size: 16, color: p.muted),
              label: 'Settings',
              onTap: () => then(onSettings),
            ),
            _SheetRow(
              leading: Icon(
                Icons.bug_report_outlined,
                size: 16,
                color: p.muted,
              ),
              label: 'Report a bug',
              onTap: () => then(onReport),
            ),
          ],
        ),
      ),
    );
  },
);

class _SheetRow extends StatelessWidget {
  const _SheetRow({
    required this.leading,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.trailing,
    this.onLongPress,
  });

  final Widget leading;
  final String label;
  final bool selected;
  final Widget? trailing;
  final VoidCallback onTap;
  final void Function(Offset at)? onLongPress;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final held = onLongPress;
    return Semantics(
      selected: selected,
      child: GestureDetector(
        onLongPressStart: held == null
            ? null
            : (press) => held(press.globalPosition),
        child: Material(
          color: selected ? p.selection : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              height: 48,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    SizedBox(width: 16, child: Center(child: leading)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium!
                            .copyWith(color: p.text),
                      ),
                    ),
                    ?trailing,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
