// The first start's one question: what the profile is called, and its colour.
//
// It stands on its own, apart from the slides before it: taking those away
// takes nothing from here.

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/profile_store.dart';
import '../platform.dart';
import 'settings_page.dart' show reduceTransparency;
import 'termul/tui_look.dart';
import 'termul/tui_on_colour.dart';
import 'tui.dart';

/// Whether the profile has been named, or never needs to be. False from the
/// first start with nothing saved until Continue, saved as [key].
class ProfileNamed extends ValueNotifier<bool> {
  ProfileNamed() : super(true);

  static const key = 'sshbox.profile.named';

  /// Before anything else in `main` saves a setting. An install that has saved
  /// anything of its own under `sshbox.`, a host, a profile or a setting, is
  /// never asked. The answer is written at once, so a start left before
  /// Continue asks again, whatever has been saved since.
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getBool(key);
    if (saved != null) {
      value = saved;
      return;
    }
    value = prefs.getKeys().any((k) => k.startsWith('sshbox.'));
    await prefs.setBool(key, value);
  }

  /// Once, for good.
  Future<void> complete() async {
    value = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, true);
  }
}

/// The app's one; `main` reads it first.
final profileNamed = ProfileNamed();

/// A name and a colour, both filled in already, so Continue alone goes on.
/// The window behind wears the look as it is picked.
class FirstRunPage extends StatefulWidget {
  const FirstRunPage({super.key, required this.onDone});

  /// Continue, once the profile is saved.
  final VoidCallback onDone;

  @override
  State<FirstRunPage> createState() => _FirstRunPageState();
}

class _FirstRunPageState extends State<FirstRunPage> {
  /// The room the board gives the name, narrower than the panel under it.
  static const _nameWidth = 280.0;

  final String _id = profileStore.activeId;
  late final String _was = profileStore.active.name;
  late final _name = TextEditingController(text: _was)
    // All of it selected, so typing a name replaces the one there.
    ..selection = TextSelection(baseOffset: 0, extentOffset: _was.length);
  ProfileLook _look = const ProfileLook(preset: ProfileColour.cobalt);
  bool _going = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _continue() async {
    if (_going) return;
    _going = true;
    // A blank name keeps the one there was.
    await profileStore.rename(_id, _name.text);
    await profileStore.setLook(_id, _look);
    widget.onDone();
  }

  void _show(ProfileLook look) => setState(() => _look = look);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ListenableBuilder(
        listenable: reduceTransparency,
        builder: (context, _) => TuiLookSurface(
          look: lookPaint(_look, Theme.of(context).brightness),
          solid: reduceTransparency.value,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: TuiSetupCard(
                  title: 'Name your profile',
                  message:
                      'Pick a name and a colour. You can change both later.',
                  action: TuiButton(
                    label: 'Continue',
                    logName: 'Continue',
                    size: TuiButtonSize.large,
                    focusable: true,
                    onPressed: _continue,
                  ),
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: _nameWidth),
                      child: TuiField(
                        label: 'Name',
                        helper: 'Shown in the profile switcher.',
                        hint: _was,
                        controller: _name,
                        // Enter goes on. Not on a phone, whose keyboard would
                        // cover the colours.
                        autofocus: isDesktop,
                        onSubmitted: (_) => _continue(),
                      ),
                    ),
                    const SizedBox(height: 16),
                    TuiLookPanel(
                      look: _look,
                      onChanged: _show,
                      onChangeEnd: _show,
                    ),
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
