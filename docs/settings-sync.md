# Settings sync

Wren on two Macs signed in to the same iCloud account can keep the same settings, for the kinds the person picks.
This page is about the engine (`lib/src/sync/`). It is off until turned on, and the Settings page that turns it on
is a separate piece of work.

## Where

The folder `Wren` in iCloud Drive (`~/Library/Mobile Documents/com~apple~CloudDocs/Wren`), made when sync is first
turned on. macOS syncs it; Wren needs no entitlement and no sign-in, and does not use CloudKit. Only the lookup of
that folder (`icloud_folder.dart`) is the Mac's: the engine takes any folder. With no iCloud Drive, sync says it is
not available and why.

The folder is `0700` and the files `0600` on the Mac that writes them.

## What is synced

| Kind | What | Left out |
|---|---|---|
| Profiles | names, colours, looks, order | which one is showing |
| Machines | name, address, port, login, sign-in method, jump host, files folder, tmux, Agent mode, Wake-on-LAN, environment, colour, profile | passwords and keys; port forwarding, pane records and the `jeansh` command, which open a port or write on the host; the OS read from the host |
| Appearance and terminal | theme, fonts and sizes, terminal scheme, cursor, scrollback, ligatures, copy on select, what closing a tmux tab does, tab layout | |
| Keyboard shortcuts | key bar and its layout, the key that opens links, Enter sends | a key of your own that types text: only key combinations are sent |
| Databases | connections (kind, address, port, user, database, environment, read-only, safe level), saved SQL and MongoDB queries | passwords; what agents may see; what was trusted to run without asking; SQLite files on this Mac; query history |

Never synced: anything in the secret store, trusted host keys, local paths, window places, open tabs, drafts,
telemetry ids, update and licence state. What is written is built from an allow list of fields
(`sync_local.dart`). Every key the app stores has a row in `sync_keys.dart`, and `test/sync_keys_test.dart` fails
for one that has none.

A machine or connection that arrives has no password or key: Wren asks for it, as for a new one.

## Files

Each device writes one file, `<device id>.json`, whole or not at all (written beside and renamed over), and reads
all of them. So two devices never write the same file.

```json
{"format": 1, "device": "…", "name": "…", "at": 0, "wrote": "…",
 "items": {"machines/<id>": {"f": {"label": [[<ms>, <count>, "<device>"], "db box"]}},
           "machines/<id2>": {"gone": [<ms>, <count>, "<device>"]}}}
```

A file that is not downloaded yet, half written or unreadable is skipped and tried again. A missing file or item
never deletes anything: only a deletion mark does.

## Merge

- Each field of each item carries the time it last changed, on a clock that never goes backwards. The newest wins.
- A deletion is a mark. An edit newer than the mark brings the item back. The folder keeps a mark for 90 days; a
  device remembers its own for good.
- A device joining (sync, or one kind, turned on) keeps what it has: items are put together, nothing missing there
  counts as deleted, and nothing there is removed. The first time, where both chose a value, the joining device's is
  taken by all; turned on again, what it changed meanwhile wins and what it did not touch takes the newer value. The
  untouched Personal profile of a new install does not count as a choice.
- Before a first merge the synced settings are copied to `settings_backups/` in the app's support folder; the newest
  three are kept.
- A profile deleted elsewhere stays here while a host, database or port forward here still belongs to it.
- A deletion that arrives removes the host or connection from the list. Its password or key stays in this Mac's
  keychain.

## A saved secret and a move

Whoever can write the folder can change where a machine or a database connects. So a password or key saved on this
Mac does not go to the new place without a word (`moved_gate.dart`).

- When sync changes where a machine (address, alternative address, port, login, jump host, sign-in method) or a
  database (kind, machine, address, port, user) connects, this Mac notes where it connected before. The note is its
  own and is never synced. A machine or connection sync removed is noted too, since its secrets stay here and it may
  come back somewhere else.
- The next connect that would read a saved secret asks first, before anything is read or dialled: "NAME was changed
  on another Mac. It used to connect to OLD, now to NEW. Use the saved password there?" **Use it** clears the note.
  **Cancel** connects nothing and keeps it.
- A jump host's move counts for the machines behind it, and a machine's for the databases reached through it.
- A connect nobody opened does not ask: a port forward's retry and an agent's database query are refused until the
  person opens one of them.
- Changing where it connects by hand on this Mac, or sync moving it back, drops the note. Several moves in a row keep
  the first place. An answer is for the place it named: a later move is asked about again.
- Nothing is asked for an item new to this Mac, or where no secret is saved for it or for what is reached through it.
  No saved secret is deleted.

Every SSH connect goes through it (`Dartssh2Transport`, so jump hosts, reconnects, files and test connections), and
so does every database connect (`DbSession.open`).

## Off

Turning a kind off stops it on this device and takes it out of this device's file; other devices keep theirs.
Turning sync off leaves this Mac as it is.

## A newer format

If any file in the folder has a newer `format`, Wren reads what it knows and writes nothing until it is updated.

## When

Changes are written a few seconds after the last one. The folder is read at start, when it changes and when a
window gets the focus.

## For the Settings page

`settingsSync` (a `ChangeNotifier`): `available` / `unavailable`, `on`, `setOn`, `kinds`, `setKind`, `lastSync`,
`lastError`, `devices`, `syncNow`, `forgetDevice`.
