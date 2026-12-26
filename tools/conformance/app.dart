// The app as run.sh builds it (`flutter build macos -t`): the real app, its
// test profile seeded first.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:sshbox/main.dart';
import 'package:sshbox/src/data/secret_store.dart';

import 'drive.dart';
import 'quiet.dart';
import 'seed.dart';

Future<void> main() {
  // First: the seed itself writes passwords.
  quietSystem();
  return startApp(seed: _seed);
}

Future<void> _seed() async {
  final data = await getApplicationSupportDirectory();
  final file = Platform.environment['JEANSH_CONFORMANCE_SEED'];
  // Never into a real profile, however this build came to be opened.
  if (!isTestProfile(data.path, macosKeychainService) || file == null) {
    stderr.writeln('conformance: not the test profile, nothing seeded');
    exit(64);
  }
  await seedTestProfile(
    jsonDecode(await File(file).readAsString()) as Map<String, dynamic>,
    KeystoreSecretStore(),
  );
  // Once the app is up, drive.sh can operate it.
  if (Platform.environment['JEANSH_CONFORMANCE_DRIVE'] case final folder?) {
    unawaited(serveDrive(Directory(folder)));
  }
}
