import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether the first start's setup is done, or was never needed. False from
/// the first start with nothing saved until the setup is left, saved as [key].
class ProfileNamed extends ValueNotifier<bool> {
  ProfileNamed() : super(true);

  static const key = 'sshbox.profile.named';

  /// Before anything else in `main` saves a setting. An install that has saved
  /// anything of its own under `sshbox.`, a host, a profile, a setting or what
  /// an older build saved at its own first start, is never asked. The answer is
  /// written at once, so a setup left half way asks again, whatever has been
  /// saved since.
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
