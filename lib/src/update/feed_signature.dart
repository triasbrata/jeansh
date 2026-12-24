import 'dart:convert';

import 'package:pinenacl/ed25519.dart';

import 'install.dart' show UpdateException;

/// The update feed could not be shown to be Jeansh's own: its signature is
/// missing, unreadable or wrong. [newerVersion] is the version the unverified
/// feed names when it is newer than this build, so the message can still say
/// a release is out and where to get it by hand.
class FeedSignatureException extends UpdateException {
  const FeedSignatureException(super.message, {this.newerVersion});

  final String? newerVersion;
}

/// Why a signature was not accepted.
enum SignatureFault { missing, unreadable, wrong }

/// The raw bytes of [key] where it is an ed25519 public key in base64, else
/// null: a placeholder is none.
Uint8List? publicKeyBytes(String key) {
  try {
    final bytes = base64.decode(key);
    return bytes.length == VerifyKey.keyLength ? bytes : null;
  } on FormatException {
    return null;
  }
}

/// Checks [signature] (base64 of a raw 64-byte ed25519 signature, as
/// `tools/sign_feed.sh` writes it) over exactly [data], against any of
/// [publicKeys]. Null only for a good one.
///
/// The signed bytes are the file as served, not a re-encoding of what was
/// parsed from it, so there is no second reading of it for a signature and a
/// parser to disagree over.
SignatureFault? checkSignature(
  Uint8List data,
  String? signature,
  List<String> publicKeys,
) {
  if (signature == null || signature.trim().isEmpty) {
    return SignatureFault.missing;
  }
  final Uint8List sig;
  try {
    sig = base64.decode(signature.trim());
  } on FormatException {
    return SignatureFault.unreadable;
  }
  if (sig.length != Signature.signatureLength) return SignatureFault.unreadable;
  for (final key in publicKeys.map(publicKeyBytes).nonNulls) {
    try {
      VerifyKey(key).verify(signature: Signature(sig), message: data);
      return null;
    } catch (_) {
      // Not this key's: the next may be.
    }
  }
  return SignatureFault.wrong;
}

/// [checkSignature] for the update feed: returns normally only for a good
/// one, and otherwise throws with a reason fit to show.
void verifyFeedSignature(
  Uint8List feed,
  String? signature,
  List<String> publicKeys,
) {
  final fault = checkSignature(feed, signature, publicKeys);
  if (fault == null) return;
  throw FeedSignatureException(switch (fault) {
    SignatureFault.missing => 'The update feed is not signed.',
    SignatureFault.unreadable => "The update feed's signature is not readable.",
    SignatureFault.wrong => "The update feed's signature does not match.",
  });
}
