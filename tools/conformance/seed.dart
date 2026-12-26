import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/models/host_profile.dart';

const _testId = 'dev.triasbrata.sshbox.conformance';

/// Whether this process is the harness's: its data folder, named by the bundle
/// id, and its keychain service are both the test profile's.
bool isTestProfile(String dataFolder, String keychainService) =>
    keychainService.startsWith(_testId) &&
    dataFolder.split('/').last == keychainService;

/// Writes [seed] (seed.json, filled in by up.sh) as the app's own saves would.
Future<void> seedTestProfile(
  Map<String, dynamic> seed,
  SecretStore secrets,
) async {
  final hosts = HostRepository(secrets);
  for (final json in (seed['hosts'] as List).cast<Map<String, dynamic>>()) {
    final host = HostProfile.fromJson(json);
    await hosts.upsert(host);
    await secrets.write(
      SecretKeys.password(host.id),
      json['password'] as String,
    );
  }
  final databases = (seed['databases'] as List).cast<Map<String, dynamic>>();
  await saveDatabases([
    for (final json in databases) DbConnection.fromJson(json),
  ]);
  for (final json in databases) {
    await secrets.write(
      DbConnection.passwordKey(json['id'] as String),
      json['password'] as String,
    );
  }
  final prefs = await SharedPreferences.getInstance();
  // No first-run slides, nothing sent, and no shell in this Mac's tmux.
  await prefs.setBool('sshbox.onboarding.done', true);
  await prefs.setBool('sshbox.telemetry.on', false);
  await prefs.setBool('sshbox.telemetry.notice', true);
  await prefs.setBool('sshbox.local.tmux', false);
}
