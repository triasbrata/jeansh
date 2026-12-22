import '../db/db_session.dart';
import '../db/history/last_used.dart';
import '../models/host_profile.dart';
import '../session/port_forwards.dart';
import '../session/session_log.dart';
import 'host_repository.dart';
import 'known_host_store.dart';
import 'profile_store.dart';
import 'secret_store.dart';

/// Removes what profile [id] holds, and then the profile: its hosts with
/// their keys and passwords, databases, port forwards, known hosts and
/// session history. Never the last profile's.
///
/// [onHost] is called before each host goes, for what only the app can do:
/// close its tabs and revoke its notification key. [onDatabase] likewise for
/// a database's tab.
Future<void> deleteProfile(
  String id, {
  required HostRepository repository,
  required SecretStore secrets,
  required PortForwards forwards,
  required Future<void> Function(HostProfile host) onHost,
  required void Function(DbConnection db) onDatabase,
}) async {
  if (profileStore.profiles.length < 2) return;

  bool mine(String? profileId) => (profileId ?? defaultProfileId) == id;

  for (final run in forwards.runs) {
    if (mine(run.setting.profileId)) await forwards.delete(run.setting.id);
  }
  final databases = await loadDatabases();
  for (final db in databases.where((db) => mine(db.profileId))) {
    onDatabase(db);
    await secrets.write(DbConnection.passwordKey(db.id), null);
    await const DbLastUsed().forget(db.id);
  }
  await saveDatabases([
    for (final db in databases)
      if (!mine(db.profileId)) db,
  ]);
  for (final host in await repository.inProfile(id)) {
    await onHost(host);
    await repository.delete(host.id);
  }
  await KnownHostStore(id).clear();
  sessionLog.forgetProfile(id);
  await profileStore.remove(id);
}
