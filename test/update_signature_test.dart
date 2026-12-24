import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/update_dialog.dart';
import 'package:pinenacl/ed25519.dart';
import 'package:sshbox/src/update/feed_signature.dart';
import 'package:sshbox/src/update/release_keys.dart';
import 'package:sshbox/src/update/updater.dart';

import 'support/feed_signing.dart';

const _feed = 'https://example.test/latest.json';
const _sig = '$_feed.sig';

/// A feed offering 1.0.63 (this updater runs 1.0.62+66), as served bytes.
List<int> _body({String version = '1.0.63', int build = 67}) => utf8.encode(
  jsonEncode({
    'version': version,
    'build': build,
    'platforms': {
      'linux': {
        'path': 'desktop/linux/Jeansh-$version+$build-linux-x64.tar.gz',
        'size': 100,
        'sha256': '0' * 64,
      },
    },
  }),
);

/// What each URL answers, in whole, and what was asked.
class _Net {
  _Net(this.answers);
  final Map<String, Object> answers;
  final asked = <String>[];

  Future<Stream<List<int>>> fetch(Uri url) async {
    asked.add(url.toString());
    final answer = answers[url.toString()];
    if (answer == null) throw const UpdateException('answered 404.');
    return Stream.value(answer as List<int>);
  }
}

Updater _updater(_Net net, {List<String>? keys, bool release = false}) =>
    Updater(
      fetch: net.fetch,
      host: 'https://builds.example.test',
      version: '1.0.62+66',
      feed: _feed,
      keys: keys ?? [testReleaseKey],
      release: release,
    );

Future<FeedSignatureException> _refused(Updater updater) async {
  try {
    await updater.check();
  } on FeedSignatureException catch (error) {
    return error;
  }
  fail('the feed was accepted');
}

/// The updater is a desktop's, and under `flutter test` the platform is
/// Android: the unit tests take Linux, as updater_test.dart's do.
void asLinux() {
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.linux);
  tearDown(() => debugDefaultTargetPlatformOverride = null);
}

void main() {
  setUp(() => updateAvailable.value = null);

  group('the signature', () {
    asLinux();

    test('a good one is accepted and the release offered', () async {
      final body = _body();
      final net = _Net({_feed: body, _sig: utf8.encode(signRelease(body))});
      final update = await _updater(net).check();
      expect(update?.label, '1.0.63+67');
      expect(net.asked, [_feed, _sig]);
    });

    test('a feed changed after it was signed is refused', () async {
      final signed = _body();
      // A different build behind the same signature: what a swapped release
      // asset would be.
      final net = _Net({
        _feed: _body(version: '9.9.9', build: 999),
        _sig: utf8.encode(signRelease(signed)),
      });
      final updater = _updater(net);
      final error = await _refused(updater);
      expect(error.message, contains('does not match'));
      expect(updateAvailable.value, isNull, reason: 'nothing is offered');
    });

    test('one changed by a single byte is refused', () async {
      final signed = _body();
      final bytes = Uint8List.fromList(signed)..[10] ^= 1;
      final net = _Net({_feed: bytes, _sig: utf8.encode(signRelease(signed))});
      expect((await _refused(_updater(net))).message, contains('not match'));
    });

    test('no signature at all is refused', () async {
      final net = _Net({_feed: _body()});
      final error = await _refused(_updater(net));
      expect(error.message, contains('not signed'));
    });

    test('an empty signature is refused', () async {
      final net = _Net({_feed: _body(), _sig: utf8.encode('  \n')});
      expect((await _refused(_updater(net))).message, contains('not signed'));
    });

    test('garbage that is no signature is refused', () async {
      for (final junk in [
        'not base64 !!',
        base64.encode([1, 2, 3]),
      ]) {
        final net = _Net({_feed: _body(), _sig: utf8.encode(junk)});
        expect(
          (await _refused(_updater(net))).message,
          contains('not readable'),
          reason: junk,
        );
      }
    });

    test('a signature by another key is refused', () async {
      final body = _body();
      final net = _Net({
        _feed: body,
        _sig: utf8.encode(signRelease(body, by: SigningKey.generate())),
      });
      expect((await _refused(_updater(net))).message, contains('not match'));
    });

    test('a signature by the spare key is taken too', () async {
      final body = _body();
      final spare = SigningKey.generate();
      final net = _Net({
        _feed: body,
        _sig: utf8.encode(signRelease(body, by: spare)),
      });
      final keys = [testReleaseKey, base64.encode(spare.verifyKey.asTypedList)];
      expect((await _updater(net, keys: keys).check())?.label, '1.0.63+67');
    });

    test('a key that is no key refuses everything', () async {
      final body = _body();
      final net = _Net({_feed: body, _sig: utf8.encode(signRelease(body))});
      final error = await _refused(_updater(net, keys: ['AAAA']));
      expect(error.message, contains('not match'));
    });

    test('says a newer release is out, and where to get it', () async {
      final net = _Net({_feed: _body()});
      final error = await _refused(_updater(net));
      expect(error.newerVersion, '1.0.63');
      expect(error.message, contains('1.0.63, is out'));
      expect(error.message, contains('jeansh.brata.cloud'));
    });

    test('names no release when the unsigned feed is not newer', () async {
      final net = _Net({_feed: _body(version: '1.0.62', build: 66)});
      final error = await _refused(_updater(net));
      expect(error.newerVersion, isNull);
      expect(error.message, isNot(contains('is out')));
    });

    test('names no release when the unsigned feed is not even JSON', () async {
      final net = _Net({_feed: utf8.encode('<html>nope</html>')});
      final error = await _refused(_updater(net));
      expect(error.newerVersion, isNull);
      expect(error.message, contains('not signed'));
    });
  });

  group("the build's own keys", () {
    asLinux();

    test('are two, and placeholders until the owner makes them', () {
      expect(releasePublicKeys, hasLength(2));
      for (final key in releasePublicKeys) {
        expect(
          publicKeyBytes(key) == null,
          key.startsWith('OWNER-MAKES-'),
          reason: 'a real key is 32 bytes of base64',
        );
      }
      expect(releasePublicKeys.toSet(), hasLength(2));
    });

    test('a release build with no key takes nothing, asking no one', () async {
      final net = _Net({_feed: _body()});
      final updater = _updater(
        net,
        keys: ['OWNER-PASTES-A', 'OWNER-PASTES-B'],
        release: true,
      );
      expect(updater.keyRefusal, isNotNull);
      expect((await _refused(updater)).message, contains('no key'));
      expect(net.asked, isEmpty);
    });

    test('a release build with a key checks as any other', () async {
      final body = _body();
      final net = _Net({_feed: body, _sig: utf8.encode(signRelease(body))});
      final updater = _updater(net, release: true);
      expect(updater.keyRefusal, isNull);
      expect((await updater.check())?.label, '1.0.63+67');
    });

    test('are what a build trusts when no test says otherwise', () {
      expect(trustedReleaseKeys, releasePublicKeys);
      debugReleaseKeys = [testReleaseKey];
      addTearDown(() => debugReleaseKeys = null);
      expect(trustedReleaseKeys, [testReleaseKey]);
    });

    test('verifies what openssl signed, as CI signs', () {
      // Made once with `openssl pkeyutl -sign -rawin` and a key then thrown
      // away, so the app and the pipeline are shown to agree.
      final fixture = jsonDecode(
        File('test/fixtures/sign_interop.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final body = base64.decode(fixture['data'] as String);
      final keys = [fixture['public_key'] as String];
      final signature = fixture['signature'] as String;
      expect(checkSignature(body, signature, keys), isNull);
      final tampered = Uint8List.fromList(body)..[3] ^= 1;
      expect(checkSignature(tampered, signature, keys), SignatureFault.wrong);
    });
  });

  testWidgets(
    'Settings says why an unsigned feed was not trusted, and that a newer '
    'release can be had by hand',
    (tester) async {
      final net = _Net({_feed: _body()});
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => ToastLayer(child: child!),
          home: Scaffold(body: UpdateTile(using: _updater(net))),
        ),
      );
      await tester.tap(find.bySemanticsLabel('Check for updates'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.textContaining('1.0.63, is out'), findsOneWidget);
      expect(find.textContaining('jeansh.brata.cloud'), findsOneWidget);
      expect(find.text('Download'), findsNothing);
      expect(updateAvailable.value, isNull);
      await tester.pumpAndSettle();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
