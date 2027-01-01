import 'dart:async';
import 'dart:io';

import 'package:fixnum/fixnum.dart';
import 'package:grpc/grpc.dart';

import 'proto/wren_agent.pbgrpc.dart';

/// Resolves the default local Unix domain socket path for the persistent
/// `jeansh-agent` daemon (`~/.local/state/jeansh/daemon.sock` on Unix).
String defaultDaemonSocketPath({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  if (Platform.isWindows) {
    final localAppData = env['LOCALAPPDATA'];
    if (localAppData != null && localAppData.isNotEmpty) {
      return '$localAppData\\jeansh\\state\\daemon.sock';
    }
    final userProfile = env['USERPROFILE'] ?? '';
    return '$userProfile\\.local\\state\\jeansh\\daemon.sock';
  }
  final home = env['HOME'] ?? '';
  return '$home/.local/state/jeansh/daemon.sock';
}

/// Active bidirectional `Attach` stream over gRPC.
class AgentAttachSession {
  AgentAttachSession._(this._outgoing, this._incoming);

  final StreamController<AttachClientMessage> _outgoing;
  final ResponseStream<AttachServerMessage> _incoming;
  bool _sendClosed = false;

  /// Stream of server envelopes received from the daemon.
  Stream<AttachServerMessage> get messages => _incoming;

  /// Sends a raw [AttachClientMessage] frame to the daemon.
  void send(AttachClientMessage message) {
    if (_sendClosed) {
      throw StateError('Cannot send on a closed AgentAttachSession');
    }
    _outgoing.add(message);
  }

  /// Sends an [AttachHello] handshake frame.
  void sendHello({
    required String ws,
    required String tab,
    Int64? fromSeq,
    Int64? tailBytes,
    String deviceLabel = '',
    int protocol = 1,
  }) {
    final hello = AttachHello(
      ws: ws,
      tab: tab,
      deviceLabel: deviceLabel,
      protocol: protocol,
    );
    if (fromSeq != null) {
      hello.fromSeq = fromSeq;
    }
    if (tailBytes != null) {
      hello.tailBytes = tailBytes;
    }
    send(AttachClientMessage(hello: hello));
  }

  /// Sends an [AttachPing] keepalive frame.
  void sendPing([Int64? timestampMs]) {
    final ts = timestampMs ?? Int64(DateTime.now().millisecondsSinceEpoch);
    send(AttachClientMessage(ping: AttachPing(timestampMs: ts)));
  }

  /// Sends a raw JSON payload frame over the attach stream.
  void sendRawJson(List<int> bytes) {
    send(AttachClientMessage(rawJson: bytes));
  }

  /// Sends a typed [AttachControl] frame.
  void sendControl(AttachControl control) {
    send(AttachClientMessage(control: control));
  }

  /// Half-closes the client-to-server direction of the stream.
  Future<void> closeSend() async {
    if (_sendClosed) return;
    _sendClosed = true;
    await _outgoing.close();
  }

  /// Cancels the gRPC stream and closes the outgoing controller.
  Future<void> cancel() async {
    await closeSend();
    await _incoming.cancel();
  }
}

/// Pure-Dart gRPC client transport connected to a local `unix://` domain
/// socket (`daemon.sock`).
class UnixGrpcTransport {
  UnixGrpcTransport({String? socketPath, ChannelOptions? channelOptions})
    : socketPath = socketPath ?? defaultDaemonSocketPath() {
    final address = InternetAddress(
      this.socketPath,
      type: InternetAddressType.unix,
    );
    _channel = ClientChannel(
      address,
      port: 0,
      options:
          channelOptions ??
          const ChannelOptions(credentials: ChannelCredentials.insecure()),
    );
    _client = AgentDaemonClient(_channel);
  }

  /// Filesystem path of the Unix domain socket.
  final String socketPath;

  late final ClientChannel _channel;
  late final AgentDaemonClient _client;
  bool _closed = false;

  /// Generated gRPC client stub bound to this Unix socket channel.
  AgentDaemonClient get client => _client;

  /// Calls the unary `Version` RPC on the daemon.
  Future<VersionResponse> version({CallOptions? options}) {
    return _client.version(VersionRequest(), options: options);
  }

  /// Opens a full-duplex bidirectional `Attach` stream to the daemon.
  AgentAttachSession attach({CallOptions? options}) {
    final outgoing = StreamController<AttachClientMessage>();
    final incoming = _client.attach(outgoing.stream, options: options);
    return AgentAttachSession._(outgoing, incoming);
  }

  /// Gracefully shuts down the underlying gRPC channel. Safe to call multiple
  /// times.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _channel.shutdown();
  }

  /// Immediately terminates the underlying gRPC channel and open streams.
  Future<void> terminate() async {
    if (_closed) return;
    _closed = true;
    await _channel.terminate();
  }
}
