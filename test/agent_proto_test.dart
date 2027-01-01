import 'dart:convert';

import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart';
import 'package:sshbox/src/agent/proto/wren_agent.pbgrpc.dart';

void main() {
  group('wren_agent protobuf round-trip', () {
    test('StartTabRequest serializes and deserializes losslessly', () {
      final orig = StartTabRequest(
        ws: 'ws-main',
        tab: 'tab-1',
        cwd: '/home/user/repo',
        name: 'Agent 1',
        model: 'claude-sonnet-4-6',
        permissionMode: 'acceptEdits',
        backend: 'claude',
        resume: '550e8400-e29b-41d4-a716-446655440000',
        idle: '15m',
        via: 'grpc',
        extraArgs: ['--verbose', '--debug'],
      );

      final bytes = orig.writeToBuffer();
      final decoded = StartTabRequest.fromBuffer(bytes);
      expect(decoded, equals(orig));
      expect(decoded.ws, 'ws-main');
      expect(decoded.extraArgs, ['--verbose', '--debug']);
    });

    test('SwitchBackendRequest serializes and deserializes losslessly', () {
      final orig = SwitchBackendRequest(
        ws: 'ws-main',
        tab: 'tab-1',
        targetBackend: 'agy',
        force: true,
        requestId: 'req-42',
        deviceLabel: 'macbook-pro',
      );

      final bytes = orig.writeToBuffer();
      final decoded = SwitchBackendRequest.fromBuffer(bytes);
      expect(decoded, equals(orig));
      expect(decoded.targetBackend, 'agy');
      expect(decoded.force, isTrue);
    });

    test('AttachServerMessage preserves raw JSON and relay events', () {
      final rawJsonPayload = utf8.encode(
        '{"type":"assistant","message":{"content":[{"type":"text","text":"hello"}]}}',
      );
      final rawMsg = AttachServerMessage(
        seq: Int64(1042),
        timestampMs: Int64(1735689600123),
        rawJson: rawJsonPayload,
      );

      final decodedRaw = AttachServerMessage.fromBuffer(rawMsg.writeToBuffer());
      expect(decodedRaw, equals(rawMsg));
      expect(decodedRaw.whichPayload(), AttachServerMessage_Payload.rawJson);
      expect(utf8.decode(decodedRaw.rawJson), utf8.decode(rawJsonPayload));

      final relayMsg = AttachServerMessage(
        seq: Int64.ZERO,
        timestampMs: Int64(1735689600456),
        relayEvent: RelayEvent(
          relayType: 'backend_info',
          backend: 'agy',
          requestId: 'req-1',
          capabilities: BackendCapabilities(
            backend: 'agy',
            modes: ['default', 'auto', 'plan'],
            supportsBypass: false,
            supportsUltracode: false,
            supportsEffort: true,
          ),
          detailJson: utf8.encode('{"relay":"backend_info","backend":"agy"}'),
        ),
      );

      final decodedRelay = AttachServerMessage.fromBuffer(
        relayMsg.writeToBuffer(),
      );
      expect(decodedRelay, equals(relayMsg));
      expect(
        decodedRelay.whichPayload(),
        AttachServerMessage_Payload.relayEvent,
      );
      expect(decodedRelay.relayEvent.capabilities.modes, [
        'default',
        'auto',
        'plan',
      ]);
    });

    test('VersionResponse serializes and deserializes losslessly', () {
      final orig = VersionResponse(
        protocol: 1,
        version: '2.0.0',
        pre: 'rc.1',
        features: [
          'history',
          'tail',
          'bring',
          'limit',
          'backends',
          'switch_backend',
        ],
        backends: [
          BackendAvailability(
            id: 'claude',
            name: 'Claude',
            available: true,
            path: '/usr/local/bin/claude',
            capabilities: BackendCapabilities(
              backend: 'claude',
              modes: ['default', 'acceptEdits', 'plan', 'bypassPermissions'],
              supportsBypass: true,
              supportsUltracode: true,
              supportsEffort: true,
            ),
          ),
          BackendAvailability(
            id: 'agy',
            name: 'Antigravity',
            available: true,
            path: '/opt/homebrew/bin/agy',
            capabilities: BackendCapabilities(
              backend: 'agy',
              modes: ['default', 'auto', 'plan'],
              supportsBypass: false,
              supportsUltracode: false,
              supportsEffort: true,
            ),
          ),
        ],
      );

      final bytes = orig.writeToBuffer();
      final decoded = VersionResponse.fromBuffer(bytes);
      expect(decoded, equals(orig));
      expect(decoded.backends.length, 2);
      expect(decoded.backends[0].capabilities.supportsUltracode, isTrue);
      expect(decoded.backends[1].capabilities.supportsBypass, isFalse);
    });

    test('AgentDaemonClient compiles and constructs with a channel', () async {
      final channel = ClientChannel(
        'localhost',
        port: 50051,
        options: const ChannelOptions(
          credentials: ChannelCredentials.insecure(),
        ),
      );
      final client = AgentDaemonClient(channel);
      expect(client, isA<AgentDaemonClient>());
      await channel.shutdown();
    });
  });
}
