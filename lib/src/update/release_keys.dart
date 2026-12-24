/// The ed25519 public keys (32 bytes, base64) a release's signatures are
/// checked against: `latest.json.sig` for the update feed, and
/// `jeansh-agent.SHA256SUMS.sig` for the program put on hosts. A signature by
/// either key is taken. Public by nature: they can only verify, never sign.
///
/// The first is the key CI signs with. The second is a spare whose private
/// half stays offline with the project owner, so a lost or leaked CI key can
/// be replaced without stranding the apps already installed.
///
/// `tools/feed_key.sh main` and `tools/feed_key.sh spare`, run once by the
/// owner, rewrite the two lines below, to be committed. Until then they are
/// placeholders: `tools/check_feed_key.sh` fails CI and the release, and a
/// release build takes no update and installs no agent.
library;

import 'package:flutter/foundation.dart';

const mainPublicKey = 'OWNER-MAKES-THE-MAIN-KEY';
const sparePublicKey = 'OWNER-MAKES-THE-SPARE-KEY';

const releasePublicKeys = [mainPublicKey, sparePublicKey];

/// Keys a test signs with, made as it runs. A release build never reads them.
@visibleForTesting
List<String>? debugReleaseKeys;

List<String> get trustedReleaseKeys =>
    kReleaseMode ? releasePublicKeys : debugReleaseKeys ?? releasePublicKeys;
