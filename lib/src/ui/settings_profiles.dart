import 'dart:async';

import 'package:flutter/material.dart';

import '../data/profile_store.dart';
import 'settings_index.dart';
import 'settings_rows.dart';
import 'termul/tui_field.dart';
import 'termul/tui_look_panel.dart';
import 'v2/profile_bar.dart' show profileNameError;

/// Settings › Profiles: the name and the look of the profile that is open.
class ProfilesSection extends StatelessWidget {
  const ProfilesSection({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: profileStore,
    builder: (context, _) {
      final profile = profileStore.active;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingAnchor(
            id: 'profiles.name',
            child: SettingRow(
              title: 'Profile name',
              subtitle: 'Shown in the profile switcher',
              below: Align(
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: TuiLookPanel.width,
                  ),
                  child: _Name(key: ValueKey(profile.id), profile: profile),
                ),
              ),
            ),
          ),
          SettingAnchor(
            id: 'profiles.colour',
            child: SettingRow(
              title: 'Profile colour',
              subtitle: 'Its dot, its accents and the sidebar\'s tint',
              below: Align(
                alignment: Alignment.centerLeft,
                child: TuiLookPanel(
                  key: ValueKey(profile.id),
                  look: profile.look,
                  // Shown as it is dragged, written when the drag ends.
                  onChanged: (look) =>
                      profileStore.setLook(profile.id, look, save: false),
                  onChangeEnd: (look) => profileStore.setLook(profile.id, look),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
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
    controller: _text,
    focusNode: _focus,
    errorText: profileNameError(_text.text, except: widget.profile.id),
    onChanged: (_) => setState(() {}),
    onSubmitted: (name) => _keep(widget.profile.id, name),
  );
}
