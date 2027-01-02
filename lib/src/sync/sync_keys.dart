/// Every key the app stores, and whether settings sync carries it.
library;

/// What a person can turn on and off in settings sync.
enum SyncKind {
  /// Profiles: names, colours, order.
  profiles,

  /// Hosts, without their secrets.
  machines,

  /// Theme, fonts, terminal colours and behaviour, tab layout.
  appearance,

  /// Keyboard shortcuts and the key bar.
  shortcuts,

  /// Database connections, without passwords, and saved queries.
  databases,
}

const _a = SyncKind.appearance;
const _s = SyncKind.shortcuts;
const _d = SyncKind.databases;

/// One row for each key: its kind, or null for never synced. A key ending in
/// `*` stands for every key starting so. A new stored key goes here, or
/// `test/sync_keys_test.dart` fails.
///
/// A row with a kind is only the switch: what of the value is sent is the
/// allow list in `sync_local.dart`.
const Map<String, SyncKind?> syncKeys = {
  'sshbox.profiles.v1': SyncKind.profiles,
  'sshbox.hosts.v1': SyncKind.machines,

  'sshbox.databases.v1': _d,
  'sshbox.db.favorites': _d,
  'sshbox.db.mongo.queries': _d,

  'sshbox.theme.mode': _a,
  'sshbox.theme.scheme': _a,
  'sshbox.theme.uiFont': _a,
  'sshbox.ui.reduceTransparency': _a,
  'sshbox.ui.textScale': _a,
  'sshbox.ui.contentTextSize': _a,
  'sshbox.terminal.fontFamily': _a,
  'sshbox.terminal.fontSize': _a,
  'sshbox.terminal.cursor': _a,
  'sshbox.terminal.scrollback': _a,
  'sshbox.terminal.ligatures': _a,
  'sshbox.terminal.copyOnSelect': _a,
  'sshbox.terminal.closeKeepsTmux': _a,
  'sshbox.terminal.tmuxSessionLimit': _a,
  'sshbox.tabs.position': _a,
  'editor.fontSize': _a,

  'sshbox.keyBar.v1': _s,
  'sshbox.keyBar.layout': _s,
  'sshbox.terminal.linkModifier': _s,
  'sshbox.chat.enterSends': _s,

  // Secrets.
  'sshbox.password.*': null,
  'sshbox.pem.*': null,
  'sshbox.passphrase.*': null,
  'sshbox.opensecret.*': null,
  'sshbox.drafts.*': null,
  'sshbox.db.password.*': null,
  'sshbox.secrets.*': null,
  'sshbox.notify.*': null,
  'sshbox.applock.*': null,
  'sshbox.tickets.*': null,

  // Trust: what this Mac was told to allow.
  'sshbox.knownhosts.*': null,
  'sshbox.tabs.duplicateTrust': null,
  'sshbox.terminal.clipboardWrite': null,
  'sshbox.terminal.clipboardWriteHosts': null,
  'sshbox.db.aiDefault': null,
  'sshbox.db.aiHosts': null,
  'sshbox.db.granted': null,
  'sshbox.db.safeBiometrics': null,

  // Paths and programs that mean something on this Mac alone.
  'sshbox.local.*': null,
  'sshbox.terminal.localOpenCommand': null,
  'sshbox.chat.folder.*': null,
  'sshbox.folderpicker.hidden': null,
  'editor.draft.*': null,

  // Windows, tabs and what was last looked at.
  'sshbox.windows.v1': null,
  'sshbox.tabs.v1*': null,
  'sshbox.sessionLog.v1': null,
  'sshbox.v2.*': null,
  'sshbox.settings.section': null,
  'sshbox.magickey.*': null,
  'sshbox.db.history': null,
  'sshbox.db.lastUsed': null,
  'sshbox.db.audit': null,
  'sshbox.db.device': null,
  'sshbox.db.mongo.view.*': null,
  'sshbox.db.sql.detailWidth': null,
  'gitDiff.split.*': null,

  // Telemetry ids, update and first-run state, and this sync's own.
  'sshbox.telemetry.*': null,
  'sshbox.update.checked': null,
  'sshbox.profile.named': null,
  'sshbox.sync.*': null,
  // Where sync moved a machine or a database from, until it is allowed.
  'sshbox.sync.moved': null,

  // Settings in no kind of the first version.
  'sshbox.agent.*': null,
  'sshbox.close.ask': null,
  'sshbox.dictation.engine': null,
  'sshbox.files.dotfiles': null,
  'sshbox.forwards.v1': null,
  'sshbox.git.drawer': null,
  'sshbox.perf.overlay': null,
  'sshbox.tabs.duplicate': null,
  'editor.wordWrap': null,

  // Not stored: Android's notification channels.
  'sshbox.sessions': null,
  'sshbox.agents': null,
  'sshbox.transfers': null,
  'sshbox.keepalive': null,
};

/// Whether [key] has a row above, its own or a `*` one.
bool syncKeyListed(String key) =>
    syncKeys.containsKey(key) ||
    syncKeys.keys.any(
      (row) =>
          row.endsWith('*') && key.startsWith(row.substring(0, row.length - 1)),
    );
