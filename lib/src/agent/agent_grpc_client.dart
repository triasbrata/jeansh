import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:fixnum/fixnum.dart';
import 'package:flutter/foundation.dart';
import 'package:grpc/grpc.dart';
// ignore: implementation_imports
import 'package:grpc/src/client/channel.dart' show ClientChannelBase;

import 'grpc_transport.dart';
import 'proto/wren_agent.pbgrpc.dart';

/// Lifecycle state of a [GrpcAgentClient]'s shared per-host channel.
enum GrpcConnectionState {
  /// Initial state before any connection attempt has started.
  disconnected,

  /// Establishing the initial shared gRPC channel to the host daemon.
  connecting,

  /// Shared gRPC channel is live and ready for unary RPCs and Attach streams.
  connected,

  /// Connection dropped; waiting for backoff and rebuilding the shared channel.
  reconnecting,

  /// Client has been closed/disposed and will no longer reconnect.
  closed,
}

/// Bounded exponential backoff policy for [GrpcAgentClient] auto-reconnect.
class GrpcReconnectPolicy {
  const GrpcReconnectPolicy({
    this.initialDelay = const Duration(milliseconds: 250),
    this.maxDelay = const Duration(seconds: 15),
    this.multiplier = 2.0,
    this.jitterRatio = 0.2,
    this.maxAttempts,
  }) : assert(multiplier >= 1.0, 'multiplier must be >= 1.0'),
       assert(
         jitterRatio >= 0.0 && jitterRatio <= 1.0,
         'jitterRatio must be in [0.0, 1.0]',
       );

  /// Delay before the first reconnect attempt.
  final Duration initialDelay;

  /// Upper bound for any reconnect delay before jitter is applied.
  final Duration maxDelay;

  /// Exponential growth factor applied per consecutive failed attempt.
  final double multiplier;

  /// Symmetric jitter fraction in `[0.0, 1.0]`. A value of `0.0` disables
  /// jitter for deterministic test timing.
  final double jitterRatio;

  /// Optional maximum number of consecutive reconnect attempts before giving
  /// up and transitioning to [GrpcConnectionState.disconnected]. `null` means
  /// retry indefinitely until [GrpcAgentClient.close] is called.
  final int? maxAttempts;

  /// Computes the reconnect delay for a 0-based [attempt] index.
  Duration delayForAttempt(int attempt, {math.Random? random}) {
    final safeAttempt = attempt < 0 ? 0 : attempt;
    final initialUs = initialDelay.inMicroseconds;
    final maxUs = maxDelay.inMicroseconds;
    if (initialUs <= 0 || maxUs <= 0) {
      return Duration.zero;
    }

    final scaled = initialUs * math.pow(multiplier, safeAttempt);
    final cappedUs = scaled.isFinite
        ? math.min(scaled, maxUs.toDouble())
        : maxUs.toDouble();

    var finalUs = cappedUs;
    if (jitterRatio > 0.0) {
      final rng = random ?? math.Random();
      // Uniform in [-jitterRatio, +jitterRatio].
      final factor = 1.0 + ((rng.nextDouble() * 2.0) - 1.0) * jitterRatio;
      finalUs = (cappedUs * factor).clamp(0.0, maxUs.toDouble());
    }
    return Duration(microseconds: finalUs.round());
  }
}

/// Abstraction over a single shared host gRPC transport/channel.
///
/// Adapts [UnixGrpcTransport], [SshGrpcTransport], or any gRPC
/// [ClientChannelBase] so [GrpcAgentClient] treats local and remote hosts
/// identically.
abstract class GrpcHostTransport {
  /// Generated gRPC client stub bound to this shared channel.
  AgentDaemonClient get client;

  /// Gracefully shuts down the underlying gRPC channel.
  Future<void> close();

  /// Immediately terminates the underlying gRPC channel and open streams.
  Future<void> terminate();

  /// Wraps a local [UnixGrpcTransport].
  factory GrpcHostTransport.fromUnix(UnixGrpcTransport transport) =
      _UnixGrpcHostTransport;

  /// Wraps a remote [SshGrpcTransport].
  factory GrpcHostTransport.fromSsh(SshGrpcTransport transport) =
      _SshGrpcHostTransport;

  /// Wraps any gRPC [ClientChannelBase] directly (e.g. TCP loopback in tests).
  factory GrpcHostTransport.fromChannel(ClientChannelBase channel) =
      _ChannelGrpcHostTransport;
}

class _UnixGrpcHostTransport implements GrpcHostTransport {
  _UnixGrpcHostTransport(this._transport);

  final UnixGrpcTransport _transport;

  @override
  AgentDaemonClient get client => _transport.client;

  @override
  Future<void> close() => _transport.close();

  @override
  Future<void> terminate() => _transport.terminate();
}

class _SshGrpcHostTransport implements GrpcHostTransport {
  _SshGrpcHostTransport(this._transport);

  final SshGrpcTransport _transport;

  @override
  AgentDaemonClient get client => _transport.client;

  @override
  Future<void> close() => _transport.close();

  @override
  Future<void> terminate() => _transport.terminate();
}

class _ChannelGrpcHostTransport implements GrpcHostTransport {
  _ChannelGrpcHostTransport(this._channel)
    : _client = AgentDaemonClient(_channel);

  final ClientChannelBase _channel;
  final AgentDaemonClient _client;
  bool _closed = false;

  @override
  AgentDaemonClient get client => _client;

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _channel.shutdown();
  }

  @override
  Future<void> terminate() async {
    if (_closed) return;
    _closed = true;
    await _channel.terminate();
  }
}

/// Factory invoked by [GrpcAgentClient] to open (or rebuild) the single shared
/// host transport.
typedef GrpcHostTransportFactory = FutureOr<GrpcHostTransport> Function();

/// Active binding between a [GrpcTabStream] and one underlying gRPC `Attach`
/// stream instance.
class _TabAttachment {
  _TabAttachment({
    required this.transport,
    required this.outgoing,
    required this.incoming,
  });

  final GrpcHostTransport transport;
  final StreamController<AttachClientMessage> outgoing;
  final ResponseStream<AttachServerMessage> incoming;
  StreamSubscription<AttachServerMessage>? subscription;
  bool detached = false;

  Future<void> dispose() async {
    detached = true;
    final sub = subscription;
    subscription = null;
    if (sub != null) {
      await sub.cancel().catchError((_) {});
    }
    if (!outgoing.isClosed) {
      await outgoing.close().catchError((_) {});
    }
    await incoming.cancel().catchError((_) {});
  }
}

/// Resilient per-tab bidirectional `Attach` stream handle multiplexed over a
/// [GrpcAgentClient]'s shared channel.
///
/// Automatically tracks [lastSeenSeq] from incoming sequenced events, drops any
/// duplicate replayed events with `seq <= lastSeenSeq`, and seamlessly
/// re-attaches from [lastSeenSeq] whenever the parent [GrpcAgentClient]
/// reconnects.
class GrpcTabStream {
  GrpcTabStream._(
    this._client, {
    required this.ws,
    required this.tab,
    required Int64 initialSinceSeq,
    required this.tailBytes,
    required this.deviceLabel,
    required this.protocol,
    required this.callOptions,
  }) : _lastSeenSeq = initialSinceSeq;

  final GrpcAgentClient _client;

  /// Workspace identifier for this attached tab.
  final String ws;

  /// Tab identifier within [ws].
  final String tab;

  /// Optional initial tail byte hint sent on first attach when
  /// [lastSeenSeq] is zero.
  final Int64? tailBytes;

  /// Device label reported in [AttachHello].
  final String deviceLabel;

  /// Attach protocol version reported in [AttachHello].
  final int protocol;

  /// Optional per-stream gRPC [CallOptions].
  final CallOptions? callOptions;

  final StreamController<AttachServerMessage> _eventsController =
      StreamController<AttachServerMessage>();
  final List<AttachClientMessage> _pendingOutgoing = <AttachClientMessage>[];

  Int64 _lastSeenSeq;
  _TabAttachment? _attachment;
  int _attachCount = 0;
  bool _closed = false;

  /// Incoming server messages with sequenced duplicates (`seq <= lastSeenSeq`)
  /// automatically filtered out.
  Stream<AttachServerMessage> get events => _eventsController.stream;

  /// Highest sequenced event ID observed on this stream so far.
  Int64 get lastSeenSeq => _lastSeenSeq;

  /// Number of times this tab has been attached (including re-attaches after
  /// reconnect).
  int get attachCount => _attachCount;

  /// Whether [close] has been called on this stream handle.
  bool get isClosed => _closed;

  /// Sends a plain-text user message wrapped in the standard Claude
  /// stream-json envelope.
  void sendUser(String text) {
    final payload = jsonEncode(<String, Object?>{
      'type': 'user',
      'message': <String, Object?>{'role': 'user', 'content': text},
    });
    sendRawJson(utf8.encode(payload));
  }

  /// Sends a raw JSON payload frame over the attach stream.
  void sendRawJson(List<int> bytes) {
    _sendMessage(AttachClientMessage(rawJson: bytes));
  }

  /// Sends a typed [AttachControl] frame.
  void sendControl(AttachControl control) {
    _sendMessage(AttachClientMessage(control: control));
  }

  /// Sends a typed [AttachPermissionResponse] frame.
  void sendPermissionResponse(AttachPermissionResponse response) {
    _sendMessage(AttachClientMessage(permissionResponse: response));
  }

  /// Sends an [AttachPing] keepalive frame.
  void sendPing([Int64? timestampMs]) {
    final ts = timestampMs ?? Int64(DateTime.now().millisecondsSinceEpoch);
    _sendMessage(AttachClientMessage(ping: AttachPing(timestampMs: ts)));
  }

  void _sendMessage(AttachClientMessage message) {
    if (_closed) {
      throw StateError('Cannot send on a closed GrpcTabStream ($ws/$tab)');
    }
    final active = _attachment;
    if (active != null && !active.detached && !active.outgoing.isClosed) {
      active.outgoing.add(message);
    } else {
      _pendingOutgoing.add(message);
    }
  }

  void _attachTo(GrpcHostTransport transport, CallOptions? mergedOptions) {
    if (_closed) return;

    final previous = _attachment;
    if (previous != null) {
      _attachment = null;
      unawaited(previous.dispose());
    }

    final outgoing = StreamController<AttachClientMessage>();
    final incoming = transport.client.attach(
      outgoing.stream,
      options: mergedOptions,
    );
    final binding = _TabAttachment(
      transport: transport,
      outgoing: outgoing,
      incoming: incoming,
    );
    _attachment = binding;
    _attachCount += 1;

    // Send AttachHello immediately with the latest seen sequence number.
    final hello = AttachHello(
      ws: ws,
      tab: tab,
      fromSeq: _lastSeenSeq,
      deviceLabel: deviceLabel,
      protocol: protocol,
    );
    if (_lastSeenSeq == Int64.ZERO && tailBytes != null) {
      hello.tailBytes = tailBytes!;
    }
    outgoing.add(AttachClientMessage(hello: hello));

    // Flush any messages queued while connecting or reconnecting.
    if (_pendingOutgoing.isNotEmpty) {
      final queued = List<AttachClientMessage>.of(_pendingOutgoing);
      _pendingOutgoing.clear();
      for (final msg in queued) {
        if (outgoing.isClosed) break;
        outgoing.add(msg);
      }
    }

    binding.subscription = incoming.listen(
      (message) {
        if (binding.detached || _closed) return;
        if (message.seq > Int64.ZERO) {
          if (message.seq <= _lastSeenSeq) {
            // Deduplicate overlapping replay from reconnect.
            return;
          }
          _lastSeenSeq = message.seq;
        }
        if (!_eventsController.isClosed) {
          _eventsController.add(message);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (binding.detached || _closed) return;
        binding.detached = true;
        if (identical(_attachment, binding)) {
          _attachment = null;
        }
        unawaited(binding.dispose());
        _client._handleTransportFailure(transport);
      },
      onDone: () {
        if (binding.detached || _closed) return;
        binding.detached = true;
        if (identical(_attachment, binding)) {
          _attachment = null;
        }
        unawaited(binding.dispose());
        _client._handleTransportFailure(transport);
      },
      cancelOnError: false,
    );
  }

  Future<void> _detach() async {
    final active = _attachment;
    _attachment = null;
    if (active != null) {
      await active.dispose();
    }
  }

  /// Closes this tab stream, cancels its underlying gRPC stream, and stops
  /// automatic re-attachment on future reconnects. Safe to call multiple times.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _pendingOutgoing.clear();
    _client._removeTabStream(this);
    await _detach();
    if (!_eventsController.isClosed) {
      await _eventsController.close();
    }
  }
}

/// Active bidirectional `DbBridge` stream multiplexed over a
/// [GrpcAgentClient]'s shared host channel.
class GrpcDbBridgeStream {
  GrpcDbBridgeStream._(this._client, this._outgoing, this._incoming);

  final GrpcAgentClient _client;
  final StreamController<DbBridgeFrame> _outgoing;
  final ResponseStream<DbBridgeFrame> _incoming;
  bool _closed = false;

  /// Incoming [DbBridgeFrame] messages from the host daemon.
  Stream<DbBridgeFrame> get frames => _incoming;

  /// Whether [close] has been called on this stream.
  bool get isClosed => _closed;

  /// Sends a raw [DbBridgeFrame] to the host daemon.
  void sendFrame(DbBridgeFrame frame) {
    if (_closed || _outgoing.isClosed) return;
    _outgoing.add(frame);
  }

  /// Encodes a JSON line (the legacy `db-bridge` wire format) as a
  /// [DbBridgeFrame] and sends it to the host daemon.
  void sendLine(String jsonLine) {
    if (_closed || _outgoing.isClosed) return;
    var id = '';
    var type = '';
    var device = '';
    try {
      final decoded = jsonDecode(jsonLine);
      if (decoded is Map) {
        if (decoded['id'] is String) id = decoded['id'] as String;
        if (decoded['t'] is String) type = decoded['t'] as String;
        if (decoded['device'] is String) device = decoded['device'] as String;
      }
    } on FormatException {
      // Forward raw bytes as-is.
    }
    sendFrame(
      DbBridgeFrame(
        id: id,
        type: type,
        device: device,
        jsonPayload: utf8.encode(jsonLine),
        timestampMs: Int64(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  }

  /// Closes the outgoing sink and cancels the incoming gRPC stream. Safe to
  /// call multiple times.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _client._removeDbBridgeStream(this);
    if (!_outgoing.isClosed) {
      await _outgoing.close().catchError((_) {});
    }
    await _incoming.cancel().catchError((_) {});
  }
}

/// Per-host multiplexed gRPC client with resilient auto-reconnect.
///
/// Maintains a **single shared gRPC channel per host** (backed by either local
/// [UnixGrpcTransport] or remote [SshGrpcTransport]), multiplexing all unary
/// RPCs and concurrent per-tab bidirectional `Attach` streams over it.
///
/// When the underlying socket drops or the host daemon restarts,
/// [GrpcAgentClient] transitions through [GrpcConnectionState.reconnecting],
/// rebuilds the shared channel using bounded exponential backoff, and
/// automatically re-attaches every open [GrpcTabStream] from its `lastSeenSeq`
/// with duplicate replay filtering.
class GrpcAgentClient {
  GrpcAgentClient({
    required this.transportFactory,
    this.reconnectPolicy = const GrpcReconnectPolicy(),
    this.defaultCallOptions,
    this.probeTimeout = const Duration(seconds: 5),
    math.Random? random,
  }) : _random = random ?? math.Random();

  /// Creates a [GrpcAgentClient] connected to a local Unix domain socket daemon
  /// via [UnixGrpcTransport].
  factory GrpcAgentClient.unix({
    String? socketPath,
    ChannelOptions? channelOptions,
    GrpcReconnectPolicy reconnectPolicy = const GrpcReconnectPolicy(),
    CallOptions? defaultCallOptions,
    Duration probeTimeout = const Duration(seconds: 5),
    math.Random? random,
  }) {
    return GrpcAgentClient(
      transportFactory: () => GrpcHostTransport.fromUnix(
        UnixGrpcTransport(
          socketPath: socketPath,
          channelOptions: channelOptions,
        ),
      ),
      reconnectPolicy: reconnectPolicy,
      defaultCallOptions: defaultCallOptions,
      probeTimeout: probeTimeout,
      random: random,
    );
  }

  /// Creates a [GrpcAgentClient] connected to a remote SSH host daemon via
  /// [SshGrpcTransport].
  factory GrpcAgentClient.ssh({
    required SshGrpcChannelOpener opener,
    String remoteSocketPath = defaultRemoteDaemonSocketPath,
    String agentBinary = defaultRemoteAgentBinary,
    String authority = 'localhost',
    ChannelOptions? channelOptions,
    bool preferDirectStreamLocal = true,
    GrpcReconnectPolicy reconnectPolicy = const GrpcReconnectPolicy(),
    CallOptions? defaultCallOptions,
    Duration probeTimeout = const Duration(seconds: 5),
    math.Random? random,
  }) {
    return GrpcAgentClient(
      transportFactory: () => GrpcHostTransport.fromSsh(
        SshGrpcTransport(
          opener: opener,
          remoteSocketPath: remoteSocketPath,
          agentBinary: agentBinary,
          authority: authority,
          channelOptions: channelOptions,
          preferDirectStreamLocal: preferDirectStreamLocal,
        ),
      ),
      reconnectPolicy: reconnectPolicy,
      defaultCallOptions: defaultCallOptions,
      probeTimeout: probeTimeout,
      random: random,
    );
  }

  /// Factory invoked to open (or rebuild) the single shared host transport.
  final GrpcHostTransportFactory transportFactory;

  /// Backoff configuration used when rebuilding the shared channel after a
  /// connection drop.
  final GrpcReconnectPolicy reconnectPolicy;

  /// Optional default [CallOptions] merged into every RPC and stream call.
  final CallOptions? defaultCallOptions;

  /// Timeout applied to the `Version` connectivity probe when opening or
  /// rebuilding the shared channel.
  final Duration probeTimeout;

  final math.Random _random;

  final ValueNotifier<GrpcConnectionState> _stateNotifier =
      ValueNotifier<GrpcConnectionState>(GrpcConnectionState.disconnected);
  final StreamController<GrpcConnectionState> _stateController =
      StreamController<GrpcConnectionState>.broadcast();

  final Set<GrpcTabStream> _openTabs = <GrpcTabStream>{};
  final Set<GrpcDbBridgeStream> _openDbBridges = <GrpcDbBridgeStream>{};

  GrpcHostTransport? _transport;
  Future<GrpcHostTransport>? _connectingFuture;
  bool _reconnecting = false;
  Timer? _reconnectTimer;
  Completer<void>? _reconnectDelayCompleter;
  bool _closed = false;

  /// Reactive [ValueListenable] exposing the current [GrpcConnectionState].
  ValueListenable<GrpcConnectionState> get connectionStateListenable =>
      _stateNotifier;

  /// Current [GrpcConnectionState] snapshot.
  GrpcConnectionState get connectionState => _stateNotifier.value;

  /// Broadcast stream of [GrpcConnectionState] transitions.
  Stream<GrpcConnectionState> get connectionStateStream =>
      _stateController.stream;

  /// Number of currently open [GrpcTabStream]s managed by this client.
  int get openTabCount => _openTabs.length;

  /// Whether [close] / [dispose] has been called.
  bool get isClosed => _closed;

  void _setState(GrpcConnectionState next) {
    if (_closed && next != GrpcConnectionState.closed) return;
    if (_stateNotifier.value == next) return;
    _stateNotifier.value = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
  }

  CallOptions? _mergeCallOptions(CallOptions? override) {
    if (defaultCallOptions == null) return override;
    if (override == null) return defaultCallOptions;
    return defaultCallOptions!.mergedWith(override);
  }

  CallOptions _probeCallOptions() {
    final probe = CallOptions(timeout: probeTimeout);
    return defaultCallOptions == null
        ? probe
        : defaultCallOptions!.mergedWith(probe);
  }

  /// Establishes the single shared gRPC channel if not already connected.
  ///
  /// Concurrent calls share the same in-flight connection attempt so the
  /// transport factory is only invoked once.
  Future<void> connect() async {
    await _ensureTransport();
  }

  Future<GrpcHostTransport> _ensureTransport() {
    if (_closed) {
      return Future<GrpcHostTransport>.error(
        StateError('GrpcAgentClient is closed'),
      );
    }
    final existing = _transport;
    if (existing != null) {
      return Future<GrpcHostTransport>.value(existing);
    }
    final inFlight = _connectingFuture;
    if (inFlight != null) {
      return inFlight;
    }

    if (_stateNotifier.value == GrpcConnectionState.disconnected) {
      _setState(GrpcConnectionState.connecting);
    }

    late final Future<GrpcHostTransport> future;
    future = _openAndProbeTransport().then<GrpcHostTransport>(
      (transport) {
        if (identical(_connectingFuture, future)) {
          _connectingFuture = null;
        }
        return transport;
      },
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_connectingFuture, future)) {
          _connectingFuture = null;
        }
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
    _connectingFuture = future;
    return future;
  }

  Future<GrpcHostTransport> _openAndProbeTransport() async {
    GrpcHostTransport? candidate;
    try {
      candidate = await transportFactory();
      if (_closed) {
        await candidate.terminate().catchError((_) {});
        throw StateError('GrpcAgentClient is closed');
      }
      await candidate.client.version(
        VersionRequest(),
        options: _probeCallOptions(),
      );
      if (_closed) {
        await candidate.terminate().catchError((_) {});
        throw StateError('GrpcAgentClient is closed');
      }
      _transport = candidate;
      _setState(GrpcConnectionState.connected);
      _attachOpenTabsTo(candidate);
      return candidate;
    } catch (error) {
      if (candidate != null) {
        await candidate.terminate().catchError((_) {});
      }
      if (!_closed && !_reconnecting) {
        _setState(GrpcConnectionState.disconnected);
      }
      rethrow;
    }
  }

  void _attachOpenTabsTo(GrpcHostTransport transport) {
    if (_closed || !identical(_transport, transport)) return;
    for (final tab in List<GrpcTabStream>.of(_openTabs)) {
      if (tab.isClosed) continue;
      if (tab._attachment == null ||
          !identical(tab._attachment!.transport, transport)) {
        tab._attachTo(transport, _mergeCallOptions(tab.callOptions));
      }
    }
  }

  /// Forces tearing down the current shared channel and starting the
  /// auto-reconnect loop (useful after host sleep/wake or network changes).
  void triggerReconnect() {
    if (_closed) return;
    final current = _transport;
    _transport = null;
    if (current != null) {
      unawaited(current.terminate().catchError((_) {}));
    }
    for (final tab in List<GrpcTabStream>.of(_openTabs)) {
      unawaited(tab._detach());
    }
    _startReconnectLoop();
  }

  void _handleTransportFailure(GrpcHostTransport failedTransport) {
    if (_closed) return;
    // Ignore stale errors from a transport that was already replaced.
    if (!identical(_transport, failedTransport)) return;

    _transport = null;
    unawaited(failedTransport.terminate().catchError((_) {}));
    for (final tab in List<GrpcTabStream>.of(_openTabs)) {
      unawaited(tab._detach());
    }
    _startReconnectLoop();
  }

  void _startReconnectLoop() {
    if (_closed || _reconnecting) return;
    _reconnecting = true;
    _setState(GrpcConnectionState.reconnecting);
    unawaited(_runReconnectLoop());
  }

  Future<void> _runReconnectLoop() async {
    var attempt = 0;
    try {
      while (!_closed) {
        final maxAttempts = reconnectPolicy.maxAttempts;
        if (maxAttempts != null && attempt >= maxAttempts) {
          _setState(GrpcConnectionState.disconnected);
          return;
        }

        final delay = reconnectPolicy.delayForAttempt(attempt, random: _random);
        await _waitReconnectDelay(delay);
        if (_closed) return;

        // If another path already restored a live transport, we are done.
        if (_transport != null) {
          _setState(GrpcConnectionState.connected);
          _attachOpenTabsTo(_transport!);
          return;
        }

        GrpcHostTransport? candidate;
        try {
          candidate = await transportFactory();
          if (_closed) {
            await candidate.terminate().catchError((_) {});
            return;
          }
          await candidate.client.version(
            VersionRequest(),
            options: _probeCallOptions(),
          );
          if (_closed) {
            await candidate.terminate().catchError((_) {});
            return;
          }
          _transport = candidate;
          _setState(GrpcConnectionState.connected);
          _attachOpenTabsTo(candidate);
          return;
        } catch (_) {
          if (candidate != null) {
            await candidate.terminate().catchError((_) {});
          }
          attempt += 1;
        }
      }
    } finally {
      _reconnecting = false;
    }
  }

  Future<void> _waitReconnectDelay(Duration delay) {
    if (delay <= Duration.zero || _closed) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _reconnectDelayCompleter = completer;
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      if (identical(_reconnectDelayCompleter, completer)) {
        _reconnectDelayCompleter = null;
      }
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    return completer.future;
  }

  void _cancelReconnectTimer() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final completer = _reconnectDelayCompleter;
    _reconnectDelayCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  bool _isTransportFailure(Object error) {
    if (error is SocketException || error is IOException) {
      return true;
    }
    if (error is GrpcError) {
      return switch (error.code) {
        StatusCode.unavailable ||
        StatusCode.unknown ||
        StatusCode.internal ||
        StatusCode.aborted ||
        StatusCode.deadlineExceeded ||
        StatusCode.cancelled => true,
        _ => false,
      };
    }
    return false;
  }

  Future<T> _unaryCall<T>(
    Future<T> Function(AgentDaemonClient client, CallOptions? options) invoke, {
    CallOptions? options,
  }) async {
    final transport = await _ensureTransport();
    final merged = _mergeCallOptions(options);
    try {
      return await invoke(transport.client, merged);
    } catch (error) {
      if (_isTransportFailure(error)) {
        _handleTransportFailure(transport);
      }
      rethrow;
    }
  }

  // ---- Typed Unary RPCs (matching AgentDaemonClient) ----

  /// Returns daemon protocol, version, supported features, and installed
  /// backends.
  Future<VersionResponse> version({CallOptions? options}) => _unaryCall(
    (client, opts) => client.version(VersionRequest(), options: opts),
    options: options,
  );

  /// Probes supported agent backends installed on this host.
  Future<ListBackendsResponse> listBackends({CallOptions? options}) =>
      _unaryCall(
        (client, opts) =>
            client.listBackends(ListBackendsRequest(), options: opts),
        options: options,
      );

  /// Reads one workspace document (if `workspaceId` is set) or all workspaces.
  Future<WorkspacesPayload> getWorkspaces(
    GetWorkspacesRequest request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.getWorkspaces(request, options: opts),
    options: options,
  );

  /// Persists one or more workspace documents with optional optimistic locking.
  Future<PutWorkspacesResponse> putWorkspaces(
    WorkspacesPayload request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.putWorkspaces(request, options: opts),
    options: options,
  );

  /// Lists known agent tabs on this host (optionally filtered by workspace).
  Future<ListTabsResponse> listTabs(
    ListTabsRequest request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.listTabs(request, options: opts),
    options: options,
  );

  /// Starts (or wakes) an agent tab on this host.
  Future<StartTabResponse> startTab(
    StartTabRequest request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.startTab(request, options: opts),
    options: options,
  );

  /// Stops a running agent tab on this host.
  Future<StopTabResponse> stopTab(
    StopTabRequest request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.stopTab(request, options: opts),
    options: options,
  );

  /// Switches an agent tab between backends (e.g., `claude` <-> `agy`).
  Future<SwitchBackendResponse> switchBackend(
    SwitchBackendRequest request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.switchBackend(request, options: opts),
    options: options,
  );

  /// Reads indexed conversation history.
  Future<GetHistoryResponse> getHistory(
    GetHistoryRequest request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.getHistory(request, options: opts),
    options: options,
  );

  /// Searches across workspace transcripts and tab metadata.
  Future<SearchResponse> search(
    SearchRequest request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.search(request, options: opts),
    options: options,
  );

  /// Lists typed user prompts from prior sessions of a tab.
  Future<ListPromptsResponse> listPrompts(
    ListPromptsRequest request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.listPrompts(request, options: opts),
    options: options,
  );

  /// Lists persistent outbox items for a tab.
  Future<OutboxListResponse> outboxList(
    OutboxListRequest request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.outboxList(request, options: opts),
    options: options,
  );

  /// Adds an item to a tab's persistent outbox.
  Future<OutboxAddResponse> outboxAdd(
    OutboxAddRequest request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.outboxAdd(request, options: opts),
    options: options,
  );

  /// Edits an item in a tab's persistent outbox.
  Future<OutboxEditResponse> outboxEdit(
    OutboxEditRequest request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.outboxEdit(request, options: opts),
    options: options,
  );

  /// Removes an item from a tab's persistent outbox.
  Future<OutboxRemoveResponse> outboxRemove(
    OutboxRemoveRequest request, {
    CallOptions? options,
  }) => _unaryCall(
    (client, opts) => client.outboxRemove(request, options: opts),
    options: options,
  );

  // ---- Multiplexed Per-Tab Attach Streams ----

  /// Opens a resilient bidirectional `Attach` stream for [ws]/[tab]
  /// multiplexed over the single shared host channel.
  ///
  /// If the client is not yet connected, this initiates a connection (falling
  /// back to the auto-reconnect loop if the host is temporarily unavailable)
  /// and automatically attaches the tab as soon as the channel is live.
  GrpcTabStream attachTab({
    required String ws,
    required String tab,
    Int64? sinceSeq,
    Int64? tailBytes,
    String deviceLabel = '',
    int protocol = 1,
    CallOptions? options,
  }) {
    if (_closed) {
      throw StateError('GrpcAgentClient is closed');
    }
    final stream = GrpcTabStream._(
      this,
      ws: ws,
      tab: tab,
      initialSinceSeq: sinceSeq ?? Int64.ZERO,
      tailBytes: tailBytes,
      deviceLabel: deviceLabel,
      protocol: protocol,
      callOptions: options,
    );
    _openTabs.add(stream);

    final active = _transport;
    if (active != null) {
      stream._attachTo(active, _mergeCallOptions(options));
    } else if (!_reconnecting) {
      unawaited(
        _ensureTransport().then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {
            if (!_closed && _openTabs.isNotEmpty) {
              _startReconnectLoop();
            }
          },
        ),
      );
    }
    return stream;
  }

  void _removeTabStream(GrpcTabStream stream) {
    _openTabs.remove(stream);
  }

  /// Opens a bidirectional `DbBridge` stream over the single shared host
  /// channel.
  Future<GrpcDbBridgeStream> openDbBridge({CallOptions? options}) async {
    if (_closed) {
      throw StateError('GrpcAgentClient is closed');
    }
    final transport = await _ensureTransport();
    final outgoing = StreamController<DbBridgeFrame>();
    final incoming = transport.client.dbBridge(
      outgoing.stream,
      options: _mergeCallOptions(options),
    );
    final stream = GrpcDbBridgeStream._(this, outgoing, incoming);
    _openDbBridges.add(stream);
    return stream;
  }

  void _removeDbBridgeStream(GrpcDbBridgeStream stream) {
    _openDbBridges.remove(stream);
  }

  /// Cancels any reconnect timers, closes all open tab streams, and shuts down
  /// the shared gRPC channel. Safe to call multiple times.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _cancelReconnectTimer();
    _setState(GrpcConnectionState.closed);

    final tabs = List<GrpcTabStream>.of(_openTabs);
    _openTabs.clear();
    for (final tab in tabs) {
      await tab.close();
    }

    final bridges = List<GrpcDbBridgeStream>.of(_openDbBridges);
    _openDbBridges.clear();
    for (final bridge in bridges) {
      await bridge.close();
    }

    final active = _transport;
    _transport = null;
    if (active != null) {
      await active.close().catchError((_) {});
    }

    await _stateController.close();
    _stateNotifier.dispose();
  }

  /// Alias for [close] following Flutter's disposable controller convention.
  Future<void> dispose() => close();
}
