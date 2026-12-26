// What the test build must not do: raise a macOS dialog. run.sh starts it with
// a home of its own, where the keychain has none to find and asks to "Reset To
// Defaults", which would wipe the owner's real one; and a first notification
// asks for permission.
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Before anything of the app runs: secrets are kept in memory, never in the
/// keychain, and notifications go nowhere.
void quietSystem() {
  // Every FlutterSecureStorage there is, whoever made it, goes through this.
  // ignore: invalid_use_of_visible_for_testing_member
  FlutterSecureStorage.setMockInitialValues({});
  // Not the Mac's own implementation, so the plugin asks it nothing, the
  // permission to post included.
  FlutterLocalNotificationsPlatform.instance = _NoNotifications();
}

class _NoNotifications extends FlutterLocalNotificationsPlatform {
  @override
  Future<void> cancel({required int id}) async {}

  @override
  Future<void> cancelAll() async {}
}
