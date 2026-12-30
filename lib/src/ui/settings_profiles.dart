import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app_name.dart';
import '../data/profile_store.dart';
import 'jeansh_import_dialog.dart';
import 'settings_index.dart';
import 'settings_page.dart' show appTheme;
import 'settings_rows.dart';
import 'setup/setup_wizard.dart';
import 'termul/tui_terminal_theme.dart';
import 'terminal_schemes.dart';
import 'tui.dart';
import 'v2/profile_bar.dart' show profileNameError;

/// Settings › Profiles: the name and the look of the profile that is open, and
/// beside them the terminals' colours.
class ProfilesSection extends StatelessWidget {
  const ProfilesSection({super.key});

  /// The room the two columns need side by side.
  static const _beside = 660.0;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([profileStore.live, appTheme]),
    builder: (context, _) {
      final profile = profileStore.active;
      final look = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingAnchor(
            id: 'profiles.name',
            child: _Name(key: ValueKey(profile.id), profile: profile),
          ),
          const SizedBox(height: 20),
          SettingAnchor(
            id: 'profiles.colour',
            child: TuiLookPanel(
              key: ValueKey(profile.id),
              look: profile.look,
              // Shown as it is dragged, written when the drag ends.
              onChanged: (look) =>
                  profileStore.setLook(profile.id, look, save: false),
              onChangeEnd: (look) => profileStore.setLook(profile.id, look),
            ),
          ),
        ],
      );
      final terminal = SettingAnchor(
        id: 'profiles.terminal_colours',
        child: _TerminalColours(Color(profile.colour.argb)),
      );
      final again = SettingAnchor(
        id: 'profiles.setup',
        child: Builder(
          builder: (context) => SettingRow(
            title: 'Set up $appName again',
            subtitle:
                'Today\'s answers are filled in. Nothing changes until you do.',
            control: TuiButton(
              label: 'Set up again…',
              logName: 'Set up again',
              variant: TuiButtonVariant.secondary,
              onPressed: () => openSetupAgain(context),
            ),
          ),
        ),
      );
      final import = SettingAnchor(
        id: 'profiles.import',
        child: Builder(
          builder: (context) => SettingRow(
            title: 'Import from Jeansh',
            subtitle:
                'Adds its machines, databases and settings. No passwords or '
                'keys come over.',
            control: ValueListenableBuilder(
              valueListenable: jeanshBusy,
              builder: (context, busy, _) => TuiButton(
                label: busy ? 'Working…' : 'Import…',
                logName: 'Import from Jeansh',
                variant: TuiButtonVariant.secondary,
                onPressed: busy ? null : () => showJeanshImport(context),
              ),
            ),
          ),
        ),
      );
      final columns = Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: LayoutBuilder(
          builder: (context, box) => box.maxWidth < _beside
              ? Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: TuiLookPanel.width,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 24,
                      children: [look, terminal],
                    ),
                  ),
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 24,
                  children: [
                    SizedBox(width: TuiLookPanel.width, child: look),
                    Expanded(child: terminal),
                  ],
                ),
        ),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          columns,
          again,
          if (defaultTargetPlatform == TargetPlatform.macOS) import,
        ],
      );
    },
  );
}

/// The terminals' colour theme: a card each, and the one picked at work.
class _TerminalColours extends StatelessWidget {
  const _TerminalColours(this.profile);

  /// The open profile's main colour, which Follow profile is tinted by.
  final Color profile;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final picked = appTheme.value.scheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const TuiText('Terminal colours', bold: true),
        const TuiText(
          'Follow profile tints background, cursor and selection.',
          tone: TuiTextTone.dim,
          size: 11,
        ),
        const SizedBox(height: 10),
        TuiTerminalThemes<TerminalScheme>(
          options: [
            for (final scheme in terminalSchemes)
              (scheme, scheme.name, scheme.terminal(brightness, profile)),
          ],
          value: picked,
          onChanged: (scheme) => appTheme.choose(scheme: scheme),
        ),
        const SizedBox(height: 12),
        TuiTerminalPreview(picked.terminal(brightness, profile)),
      ],
    );
  }
}

/// The profile's name, kept on Enter and on leaving the field. A blank name,
/// or one another profile has, is not.
class _Name extends StatefulWidget {
  const _Name({super.key, required this.profile});

  final Profile profile;

  @override
  State<_Name> createState() => _NameState();
}

class _NameState extends State<_Name> {
  late final _text = TextEditingController(text: widget.profile.name);
  final _focus = FocusNode(debugLabel: 'Profile name');

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _keep(widget.profile.id, _text.text);
    });
  }

  @override
  void didUpdateWidget(_Name old) {
    super.didUpdateWidget(old);
    // Renamed from the profile menu.
    if (old.profile.name != widget.profile.name) {
      _text.text = widget.profile.name;
    }
  }

  @override
  void dispose() {
    // Left with the field still focused, as Settings closed by a key. Kept
    // after this frame: the store tells the page, which is being taken down.
    final id = widget.profile.id, text = _text.text;
    scheduleMicrotask(() => _keep(id, text));
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  static void _keep(String id, String name) {
    final kept = profileStore.profiles.where((p) => p.id == id).firstOrNull;
    if (kept == null ||
        kept.name == name.trim() ||
        profileNameError(name, except: id) != null) {
      return;
    }
    profileStore.rename(id, name);
  }

  @override
  Widget build(BuildContext context) => TuiField(
    label: 'Name',
    helper: 'Shown in the profile switcher.',
    controller: _text,
    focusNode: _focus,
    errorText: profileNameError(_text.text, except: widget.profile.id),
    onChanged: (_) => setState(() {}),
    onSubmitted: (name) => _keep(widget.profile.id, name),
  );
}
