/// The one part of settings sync that is iCloud's and the Mac's: where the
/// synced folder is.
library;

import 'dart:io';

/// The folder to sync through, or why there is none.
typedef SyncFolder = ({Directory? folder, String? why});

/// `Wren` in iCloud Drive. macOS syncs it with the account the Mac is on: no
/// entitlement, and no sign-in of the app's own. The folder itself is made
/// when sync first writes to it.
SyncFolder iCloudFolder({bool? mac, String? home}) {
  if (!(mac ?? Platform.isMacOS)) {
    return (
      folder: null,
      why: 'Settings sync goes through iCloud Drive, on a Mac only for now.',
    );
  }
  final user = home ?? Platform.environment['HOME'];
  final drive = Directory('$user/Library/Mobile Documents/com~apple~CloudDocs');
  if (user == null || !drive.existsSync()) {
    return (
      folder: null,
      why:
          'iCloud Drive is off on this Mac. Turn it on in System Settings, '
          'under your Apple Account, then iCloud.',
    );
  }
  return (folder: Directory('${drive.path}/Wren'), why: null);
}
