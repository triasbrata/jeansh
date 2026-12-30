import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_peers.dart';
import 'package:sshbox/src/agent/agent_working.dart';
import 'package:sshbox/src/ui/v2/agent_tab.dart';

Map<String, dynamic> _peer(
  String name, {
  String direction = 'in',
  int count = 1,
  String preview = 'hello',
  Object? at = 1797876000000,
  String? uuid = 'u1',
}) => {
  'name': name,
  'direction': direction,
  'last_at': at,
  'count': count,
  'last_preview': preview,
  'uuid': ?uuid,
};

void main() {
  testWidgets('two sessions nobody named are two rows', (tester) async {
    final peers = AgentPeer.parseList([
      _peer('Unnamed session', preview: 'first'),
      _peer('Unnamed session', preview: 'second', uuid: 'u2'),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: AgentTabBody(
            shut: {},
            pane: AgentPane(
              subAgents: const [],
              peers: [for (final p in peers) PanelPeer(peer: p)],
              changed: const [],
              root: '/p',
              onOpenSub: (_) {},
              onStop: (_) {},
              onOpenAgent: (_) {},
              onOpenPeer: (_) {},
              onDiff: (_) {},
              onOpen: (_) {},
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Working with (2)'), findsOneWidget);
    expect(find.text('Unnamed session'), findsNWidgets(2));
  });

  test('reads what the relay sends: who, which way, when, how often', () {
    final l = AgentPeer.parseList([
      _peer('alice', direction: 'both', count: 4, preview: 'on it'),
      _peer('bob', direction: 'out', uuid: null),
      _peer('carol'),
    ]);
    expect(l.map((p) => p.name), ['alice', 'bob', 'carol']);
    final a = l.first;
    expect(a.direction, PeerDirection.both);
    expect(a.direction.hearsFrom && a.direction.speaksTo, isTrue);
    expect(a.count, 4);
    expect(a.lastPreview, 'on it');
    expect(a.uuid, 'u1');
    expect(a.lastAt!.millisecondsSinceEpoch, 1797876000000);
    expect(l[1].direction, PeerDirection.outgoing);
    expect(l[1].direction.speaksTo, isTrue);
    expect(l[1].direction.hearsFrom, isFalse);
    expect(l[1].uuid, isNull);
    expect(l[2].direction.hearsFrom, isTrue);
    expect(l[2].direction.speaksTo, isFalse);
  });

  test('host text is drawn, never trusted: odd shapes are dropped, control '
      'characters stripped, long text cut', () {
    final l = AgentPeer.parseList([
      'x',
      {'name': '', 'direction': 'in'},
      {'name': 'eve', 'direction': 'sideways'},
      _peer('mal\x1b[31mlory\x07', preview: 'y' * 1000, at: 'soon', count: -3),
    ]);
    expect(l, hasLength(1));
    expect(l.single.name, isNot(contains('\x1b')));
    expect(l.single.name, isNot(contains('\x07')));
    expect(l.single.lastPreview.length, 200);
    expect(l.single.lastAt, isNull);
    expect(l.single.count, 1);
    expect(AgentPeer.parseList('no'), isEmpty);
    expect(AgentPeer.parseList(null), isEmpty);
  });

  test(
    'the conversation keeps the last list, from an event or a banner',
    () async {
      final out = StreamController<Uint8List>();
      final chat = AgentChat(
        open: (_) async => (output: out.stream, write: (_) {}, close: () {}),
        ws: 'w',
        tab: 't',
        device: 'mac',
      );
      await chat.connect();
      void say(int seq, Map<String, dynamic> ev) =>
          out.add(utf8.encode('${jsonEncode({'seq': seq, 'ev': ev})}\n'));
      expect(chat.peers, isEmpty);
      say(3, {
        'relay': 'peers',
        'peers': [_peer('alice'), _peer('bob', direction: 'out')],
      });
      await Future<void>.delayed(Duration.zero);
      expect(chat.peers.map((p) => p.name), ['alice', 'bob']);
      say(0, {
        'relay': 'peers',
        'peers': [_peer('carol')],
      });
      await Future<void>.delayed(Duration.zero);
      expect(chat.peers.map((p) => p.name), ['carol']);
      say(0, {'relay': 'peers', 'peers': []});
      await Future<void>.delayed(Duration.zero);
      expect(chat.peers, isEmpty);
      chat.dispose();
    },
  );

  test('the host command names the agent by ids and quotes them', () {
    expect(
      AgentCommands.peers('w s', "t'"),
      "${AgentCommands.program} peers --ws 'w s' --tab 't'\\'''",
    );
  });
}
