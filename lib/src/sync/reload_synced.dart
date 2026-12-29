/// Makes the running app read again what settings sync wrote.
library;

import 'package:flutter/foundation.dart';

import '../data/host_repository.dart';
import '../data/profile_store.dart';
import '../db/db_session.dart' show databasesChanged;
import '../db/history/favorite_queries.dart';
import '../db/history/mongo_query_history.dart';
import '../ui/settings_page.dart';
import '../ui/tab_order.dart';
import '../ui/text_size.dart';
import 'sync_keys.dart';
import 'sync_local.dart' show databasesKey;

/// Reads again whatever holds [keys]. [hosts] tells the app's own list of
/// hosts that it changed.
Future<void> reloadSynced(
  Set<String> keys, {
  required VoidCallback hosts,
}) async {
  if (keys.contains(ProfileStore.storageKey)) await profileStore.load();
  if (keys.contains(HostRepository.storageKey)) {
    hosts();
    HostRepository.saves.value++;
  }
  if (keys.contains(databasesKey)) databasesChanged.value++;
  if (keys.contains(PrefsFavoriteQueries.key) ||
      keys.contains(PrefsMongoQueryStore.key)) {
    favoritesChanged.value++;
  }
  final settings = keys.any(
    (k) =>
        syncKeys[k] == SyncKind.appearance || syncKeys[k] == SyncKind.shortcuts,
  );
  if (!settings) return;
  // Reads the content size, the cursor and the rest of the terminal's too.
  await terminalSettings.load();
  await uiTextSize.load();
  await appTheme.load();
  await uiFont.load();
  await tabLayout.load();
  await copyOnSelect.load();
  await closeKeepsTmux.load();
  await tmuxSessionLimit.load();
  await keyBarSettings.load();
  await linkModifier.load();
  await chatEnterSends.load();
}
