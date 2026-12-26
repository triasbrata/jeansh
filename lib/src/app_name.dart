/// What the app is called wherever a user reads it: say this, never the name
/// itself. The native side cannot read it, so it says the same in
/// macos/Runner/Configs/AppInfo.xcconfig, ios/Runner/Info.plist, the Android
/// manifest, windows/ and linux/.
///
/// It was Jeansh until 2.0. What the app keeps still says so, or a user would
/// lose it and an older copy could not update to this one: the data folders,
/// prefs keys, host paths, the `jeansh` command and `jeansh-agent`. The list
/// is in test/app_name_test.dart.
const appName = 'Wren';
