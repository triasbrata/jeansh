import 'dart:convert';

import 'package:pinenacl/ed25519.dart';

/// A key made as the tests run, so none sits in the repository.
final testSigner = SigningKey.generate();

/// Its public half, as `tools/feed_key.sh` writes it.
final testReleaseKey = base64.encode(testSigner.verifyKey.asTypedList);

/// [data]'s detached signature as tools/sign_feed.sh writes it: base64 of the
/// raw ed25519 signature over its exact bytes.
String signRelease(List<int> data, {SigningKey? by}) => base64.encode(
  (by ?? testSigner).sign(Uint8List.fromList(data)).signature.asTypedList,
);

/// A release's two checksum files as release.yml writes them: the version
/// line and [lines], and the signature over both.
Map<String, Uint8List> signedSums(
  String version,
  String lines, {
  SigningKey? by,
}) {
  final sums = Uint8List.fromList(
    utf8.encode('# jeansh-agent $version\n$lines'),
  );
  return {
    'jeansh-agent.SHA256SUMS': sums,
    'jeansh-agent.SHA256SUMS.sig': Uint8List.fromList(
      utf8.encode(signRelease(sums, by: by)),
    ),
  };
}
