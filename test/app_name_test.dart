import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/app_name.dart';
import 'package:sshbox/src/update/install.dart';

/// The name from before 2.0 as a user would read it. `jeansh`, lower case, is
/// the command, the agent and the host paths, and `JEANSH_…` the build's own
/// variables: those are not the app's name.
final _oldName = RegExp(r'Jeansh|JEANSH(?!_)');

/// Where it stays, and why. Each is cut out of a line before it is looked at,
/// so anything else on the same line still counts.
const _allowed = <String, List<String>>{
  // Names inside the code, which no one reads.
  '*': [
    'JeanshBinding',
    'JeanshTitle',
    '__jeanshTitleWatch',
    'JeanshPaste',
    'JeanshSource',
    'JeanshSettings',
    'JeanshRefusal',
    'showJeanshImport',
    '_lookForJeansh',
  ],
  // The import reads the older app, and its words name that app.
  'lib/src/sync/jeansh_import.dart': ['Jeansh'],
  'lib/src/ui/jeansh_import_dialog.dart': ['Jeansh'],
  'lib/src/ui/settings_index.dart': ['Import from Jeansh'],
  'lib/src/ui/settings_profiles.dart': ['Import from Jeansh'],
  'lib/src/ui/setup/setup_wizard.dart': ['Import from Jeansh'],
  // The marker a host's copy is known by: a new one would leave every copy
  // already installed looking like somebody else's file.
  'lib/src/session/open_command.dart': ['installed by Jeansh'],
  'lib/src/chat/aggregator_script.dart': ['installed by Jeansh'],
  // The Mac's program inside Wren.app, which an older updater looks for.
  'lib/src/update/install.dart': ['Contents/MacOS/Jeansh'],
  // An older copy's .app, which the user is told to move away.
  'lib/src/ui/update_dialog.dart': ['Jeansh.app'],
  'macos/Runner/Configs/AppInfo.xcconfig': ['EXECUTABLE_NAME = Jeansh'],
  // The prefs keys the window's place is saved under.
  'macos/Runner/MainFlutterWindow.swift': [
    'name = "Jeansh"',
    '"JeanshWindowFullScreen"',
    '"NSWindow Frame Jeansh"',
  ],
  // The program's old name beside the new one.
  'windows/CMakeLists.txt': ['RENAME "Jeansh.exe"'],
  // ProductName and the folder it names under %APPDATA% hold the user's data.
  'windows/runner/Runner.rc': ['"ProductName", "Jeansh"'],
  'windows/runner/flutter_window.cpp': [r'L"\\Jeansh"', 'JeanshViewClosing'],
  'windows/runner/runner_log.h': [r'L"\\Jeansh"'],
  // A copy from before 2.0 still running.
  'windows/runner/main.cpp': [r'L"Jeansh")'],
  'linux/jeansh': ['called Jeansh'],
};

/// Whether [line] is a comment, in Dart, Go, Swift, Kotlin, C++, a plist, a
/// manifest, CMake or an xcconfig.
bool _comment(String line) =>
    RegExp(r'^\s*(//|/\*|\*|#(?!!)|<!--)').hasMatch(line);

/// Every file whose words reach a user.
Iterable<File> _files() sync* {
  bool text(String path) =>
      !path.contains('/build/') &&
      !path.contains('/ephemeral/') &&
      !path.contains('/test/') &&
      !path.endsWith('_test.go') &&
      RegExp(r'\.(dart|go|kt|swift|plist|xcconfig|xib|xml|cc|cpp|h|rc|txt)$')
          .hasMatch(path);
  for (final root in [
    'lib',
    'agent',
    'android/app/src/main',
    'ios/Runner',
    'macos/Runner',
    'linux',
    'windows',
  ]) {
    yield* Directory(root)
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => text(file.path.replaceAll(r'\', '/')));
  }
  yield File('linux/jeansh');
}

String _read(String path) => File(path).readAsStringSync();

void main() {
  test('nothing a user reads still says Jeansh', () {
    final found = <String>[];
    for (final file in _files()) {
      final path = file.path.replaceAll(r'\', '/');
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (_comment(lines[i])) continue;
        var line = lines[i];
        for (final ok in [..._allowed['*']!, ...?_allowed[path]]) {
          line = line.replaceAll(ok, '');
        }
        if (_oldName.hasMatch(line)) {
          found.add('$path:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    expect(found, isEmpty, reason: 'say appName (lib/src/app_name.dart)');
  });

  test('the native side says the same name', () {
    final binary = appName.toLowerCase();
    for (final (path, words) in [
      ('macos/Runner/Configs/AppInfo.xcconfig', 'PRODUCT_NAME = $appName\n'),
      (
        'ios/Runner/Info.plist',
        '<key>CFBundleDisplayName</key>\n\t<string>$appName</string>',
      ),
      (
        'ios/Runner/Info.plist',
        '<key>CFBundleName</key>\n\t<string>$appName</string>',
      ),
      ('android/app/src/main/AndroidManifest.xml', 'android:label="$appName"'),
      ('linux/CMakeLists.txt', 'set(BINARY_NAME "$binary")'),
      (
        'linux/runner/my_application.cc',
        'gtk_window_set_title(window, "$appName")',
      ),
      ('windows/CMakeLists.txt', 'set(BINARY_NAME "$appName")'),
      ('windows/runner/Runner.rc', '"FileDescription", "$appName"'),
      ('windows/runner/main.cpp', 'window.Create(L"$appName"'),
      ('windows/runner/flutter_window.cpp', 'window->Create(L"$appName"'),
      ('macos/Runner/MainFlutterWindow.swift', 'window.title = "$appName"'),
      ('agent/db_route.go', 'const appName = "$appName"'),
    ]) {
      expect(
        _read(path).replaceAll('\r\n', '\n'),
        contains(words),
        reason: path,
      );
    }
    // The helpers that finish an update start the program by its name.
    expect(posixHelper, contains('"\$install/$binary"'));
    expect(windowsHelper, contains("'$appName.exe'"));
    for (final (platform, program) in [
      ('linux', binary),
      ('windows', '$appName.exe'),
    ]) {
      expect(Install(platform, Directory('.')).program, program);
    }
  });

  test('a build holds what a copy from before 2.0 looks for', () {
    expect(
      _read('macos/Runner/Configs/AppInfo.xcconfig'),
      contains('\nEXECUTABLE_NAME = Jeansh'),
    );
    expect(
      _read('windows/CMakeLists.txt'),
      contains(r'install(FILES "$<TARGET_FILE:${BINARY_NAME}>"'),
    );
    expect(_read('windows/CMakeLists.txt'), contains('RENAME "Jeansh.exe"'));
    // Linux's is run for real in install_test.dart.
  });
}
