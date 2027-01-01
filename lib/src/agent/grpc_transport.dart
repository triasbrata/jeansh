import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:fixnum/fixnum.dart';
import 'package:grpc/grpc.dart';
// ignore: depend_on_referenced_packages
import 'package:http2/transport.dart';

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

/// Default remote `jeansh-agent` executable token used for the SSH `exec`
/// stdio bridge fallback.
const defaultRemoteAgentBinary = r'"$HOME/.local/share/jeansh/jeansh-agent"';

/// Default remote daemon socket path relative to the remote user's home
/// directory (`~/.local/state/jeansh/daemon.sock`).
const defaultRemoteDaemonSocketPath = '.local/state/jeansh/daemon.sock';

/// Builds the remote POSIX shell command for the `jeansh-agent bridge`
/// stdio fallback.
String buildBridgeCommand({
  String agentBinary = defaultRemoteAgentBinary,
  String? remoteSocketPath,
}) {
  if (remoteSocketPath == null ||
      remoteSocketPath.isEmpty ||
      remoteSocketPath == defaultRemoteDaemonSocketPath) {
    return '$agentBinary bridge';
  }
  final escaped = remoteSocketPath.replaceAll("'", r"'\''");
  return "$agentBinary bridge --sock '$escaped'";
}

/// A bidirectional raw byte stream carrying HTTP/2 frames for gRPC.
class GrpcByteStream {
  const GrpcByteStream({
    required this.incoming,
    required this.outgoing,
    required this.done,
    required this.close,
  });

  /// Incoming bytes from the remote gRPC endpoint.
  final Stream<List<int>> incoming;

  /// Outgoing byte sink to the remote gRPC endpoint.
  final StreamSink<List<int>> outgoing;

  /// Completes when the underlying transport closes or terminates.
  final Future<void> done;

  /// Closes or destroys the underlying transport.
  final Future<void> Function() close;
}

/// Adapts a `StreamSink<Uint8List>` (such as `SSHSession.stdin`) to
/// `StreamSink<List<int>>` for `ClientTransportConnection.viaStreams`.
class _Uint8ListSinkAdapter implements StreamSink<List<int>> {
  _Uint8ListSinkAdapter(this._inner);

  final StreamSink<Uint8List> _inner;

  @override
  void add(List<int> event) {
    _inner.add(event is Uint8List ? event : Uint8List.fromList(event));
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {
    _inner.addError(error, stackTrace);
  }

  @override
  Future<void> addStream(Stream<List<int>> stream) {
    return _inner.addStream(
      stream.map(
        (chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
      ),
    );
  }

  @override
  Future<void> close() => _inner.close();

  @override
  Future<void> get done => _inner.done;
}

/// A `package:grpc` [ClientTransportConnector] that bridges any bidirectional
/// [GrpcByteStream] (SSH `direct-streamlocal`, SSH `exec` stdio bridge, Unix
/// socket, or in-memory pipe) into an HTTP/2 [ClientTransportConnection].
class StreamClientTransportConnector implements ClientTransportConnector {
  StreamClientTransportConnector(
    this._openStream, {
    this.authority = 'localhost',
  });

  final Future<GrpcByteStream> Function() _openStream;

  @override
  final String authority;

  GrpcByteStream? _activeStream;
  Completer<void> _doneCompleter = Completer<void>();

  void _completeDone() {
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }

  @override
  Future<ClientTransportConnection> connect() async {
    _doneCompleter = Completer<void>();
    final stream = await _openStream();
    _activeStream = stream;
    unawaited(
      stream.done.then<void>(
        (_) => _completeDone(),
        onError: (Object _, StackTrace _) => _completeDone(),
      ),
    );
    return ClientTransportConnection.viaStreams(
      stream.incoming,
      stream.outgoing,
    );
  }

  @override
  Future<void> get done => _doneCompleter.future;

  @override
  void shutdown() {
    final stream = _activeStream;
    _activeStream = null;
    if (stream != null) {
      unawaited(
        stream.close().then<void>(
          (_) => _completeDone(),
          onError: (Object _, StackTrace _) => _completeDone(),
        ),
      );
    } else {
      _completeDone();
    }
  }
}

/// Transport mode selected by [SshGrpcTransport] for remote gRPC traffic.
enum SshGrpcTransportMode {
  /// Primary path: SSH `direct-streamlocal@openssh.com` channel forwarding
  /// directly to the remote `daemon.sock`.
  directStreamLocal,

  /// Fallback path: `jeansh-agent bridge` stdio byte pipe over an SSH `exec`
  /// channel when `sshd` rejects `direct-streamlocal`.
  stdioBridge,
}

/// Abstraction over an SSH connection capable of opening either a
/// `direct-streamlocal@openssh.com` channel or an `exec` stdio bridge channel.
abstract class SshGrpcChannelOpener {
  /// Opens a `direct-streamlocal@openssh.com` channel to [remoteSocketPath].
  ///
  /// Throws (for example [SSHChannelOpenError]) when `sshd` rejects
  /// streamlocal forwarding.
  Future<GrpcByteStream> openDirectStreamLocal(String remoteSocketPath);

  /// Opens an SSH `exec` channel running [command] and returns its
  /// stdout/stdin as a bidirectional [GrpcByteStream].
  Future<GrpcByteStream> openExecBridge(String command);
}

/// [SshGrpcChannelOpener] backed by a live `dartssh2` [SSHClient].
class DartSsh2GrpcChannelOpener implements SshGrpcChannelOpener {
  DartSsh2GrpcChannelOpener(this.client);

  /// Underlying authenticated `dartssh2` client holding the single SSH
  /// connection.
  final SSHClient client;

  @override
  Future<GrpcByteStream> openDirectStreamLocal(String remoteSocketPath) async {
    final channel = await client.forwardLocalUnix(remoteSocketPath);
    return GrpcByteStream(
      incoming: channel.stream,
      outgoing: channel.sink,
      done: channel.done,
      close: () async {
        channel.destroy();
      },
    );
  }

  @override
  Future<GrpcByteStream> openExecBridge(String command) async {
    final session = await client.execute(command);
    final stderrSub = session.stderr.listen((_) {});
    final outgoing = _Uint8ListSinkAdapter(session.stdin);
    return GrpcByteStream(
      incoming: session.stdout,
      outgoing: outgoing,
      done: session.done.whenComplete(stderrSub.cancel),
      close: () async {
        await stderrSub.cancel();
        session.channel.destroy();
      },
    );
  }
}

/// Remote SSH single-connection gRPC transport.
///
/// Attempts SSH `direct-streamlocal@openssh.com` channel forwarding directly
/// to the remote `daemon.sock` first, and automatically falls back to opening
/// an SSH `exec` channel running `jeansh-agent bridge` when `sshd` rejects
/// streamlocal forwarding (e.g. `AllowStreamLocalForwarding no`).
class SshGrpcTransport {
  SshGrpcTransport({
    required this.opener,
    this.remoteSocketPath = defaultRemoteDaemonSocketPath,
    this.agentBinary = defaultRemoteAgentBinary,
    String authority = 'localhost',
    ChannelOptions? channelOptions,
    bool preferDirectStreamLocal = true,
  }) : _directStreamLocalSupported = preferDirectStreamLocal {
    _connector = StreamClientTransportConnector(
      _openStream,
      authority: authority,
    );
    _channel = ClientTransportConnectorChannel(
      _connector,
      options:
          channelOptions ??
          const ChannelOptions(credentials: ChannelCredentials.insecure()),
    );
    _client = AgentDaemonClient(_channel);
  }

  /// Creates an [SshGrpcTransport] multiplexed over an existing `dartssh2`
  /// [SSHClient].
  factory SshGrpcTransport.fromSshClient(
    SSHClient client, {
    String remoteSocketPath = defaultRemoteDaemonSocketPath,
    String agentBinary = defaultRemoteAgentBinary,
    String authority = 'localhost',
    ChannelOptions? channelOptions,
    bool preferDirectStreamLocal = true,
  }) {
    return SshGrpcTransport(
      opener: DartSsh2GrpcChannelOpener(client),
      remoteSocketPath: remoteSocketPath,
      agentBinary: agentBinary,
      authority: authority,
      channelOptions: channelOptions,
      preferDirectStreamLocal: preferDirectStreamLocal,
    );
  }

  /// Remote Unix domain socket path on the SSH host.
  final String remoteSocketPath;

  /// Remote `jeansh-agent` binary path/token used for the stdio bridge
  /// fallback.
  final String agentBinary;

  /// Underlying SSH channel opener used for `direct-streamlocal` and `exec`.
  final SshGrpcChannelOpener opener;
  late final StreamClientTransportConnector _connector;
  late final ClientTransportConnectorChannel _channel;
  late final AgentDaemonClient _client;

  bool _directStreamLocalSupported;
  SshGrpcTransportMode? _activeMode;
  Object? _lastDirectStreamLocalError;
  bool _closed = false;

  /// The shell command executed on the remote host when falling back to
  /// `jeansh-agent bridge`.
  String get bridgeCommand => buildBridgeCommand(
    agentBinary: agentBinary,
    remoteSocketPath: remoteSocketPath,
  );

  /// The transport mode chosen for the most recent connection attempt, or
  /// `null` before the first RPC opens a channel.
  SshGrpcTransportMode? get activeMode => _activeMode;

  /// The error that triggered fallback from `direct-streamlocal` to
  /// `jeansh-agent bridge`, if any.
  Object? get lastDirectStreamLocalError => _lastDirectStreamLocalError;

  /// Generated gRPC client stub bound to this SSH-multiplexed channel.
  AgentDaemonClient get client => _client;

  Future<GrpcByteStream> _openStream() async {
    if (_directStreamLocalSupported) {
      try {
        final stream = await opener.openDirectStreamLocal(remoteSocketPath);
        _activeMode = SshGrpcTransportMode.directStreamLocal;
        return stream;
      } catch (error) {
        // sshd rejected direct-streamlocal (e.g. AllowStreamLocalForwarding no
        // or channel open failure): latch fallback to `jeansh-agent bridge`.
        _directStreamLocalSupported = false;
        _lastDirectStreamLocalError = error;
      }
    }
    final stream = await opener.openExecBridge(bridgeCommand);
    _activeMode = SshGrpcTransportMode.stdioBridge;
    return stream;
  }

  /// Calls the unary `Version` RPC on the remote daemon.
  Future<VersionResponse> version({CallOptions? options}) {
    return _client.version(VersionRequest(), options: options);
  }

  /// Opens a full-duplex bidirectional `Attach` stream to the remote daemon.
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
