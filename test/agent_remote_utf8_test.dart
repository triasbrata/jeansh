import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_ensure.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// What a host answers comes in pieces cut anywhere, a letter of more than one
/// byte too (#1326).

class _Session extends Fake implements LiveSession {
  _Session(this.pieces);
  final List<List<int>> pieces;

  @override
  Future<CommandChannel> openChannel(String command) async => (
    output: Stream.fromIterable([
      for (final piece in pieces) Uint8List.fromList(piece),
    ]),
    write: (Uint8List data) {},
    close: () {},
  );
}

Future<String> _exec(List<List<int>> pieces) =>
    LiveAgentRemote(_Session(pieces)).exec('cat notes');

void main() {
  const answer = 'café … 👩‍💻 日本\n';
  final bytes = utf8.encode(answer);

  test('a letter cut at any byte between two pieces comes out whole', () async {
    for (var cut = 0; cut <= bytes.length; cut++) {
      expect(
        await _exec([bytes.sublist(0, cut), bytes.sublist(cut)]),
        answer,
        reason: 'cut at byte $cut',
      );
    }
  });

  test('pieces of one byte come out whole', () async {
    expect(
      await _exec([
        for (final byte in bytes) [byte],
      ]),
      answer,
    );
  });

  test('broken bytes stay allowed, one cut off at the end too', () async {
    // 0xff is never UTF-8; 0xf0 0x9f starts a letter that never ends.
    expect(
      await _exec([
        [0x61, 0xff, 0x62, 0xf0],
        [0x9f],
      ]),
      'a\uFFFDb\uFFFD',
    );
  });
}
