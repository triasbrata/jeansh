import 'dart:async';

import 'package:sshbox/src/dictation.dart';

/// An engine that hears what a test says.
class FakeEngine extends DictationEngine {
  FakeEngine({this.onDevice = true, this.says = 'hello there'});

  final bool onDevice;

  /// What the next stop answers.
  String says;

  /// What the next start throws.
  Object? refuse;

  /// Holds the next start, as a permission prompt does.
  Completer<void>? asking;

  /// Holds the next finish.
  Completer<void>? reading;

  final sessions = <FakeSession>[];
  FakeSession get session => sessions.last;

  /// Says why the last session ended.
  void Function(String)? fail;

  @override
  String get id => onDevice ? 'device' : 'system';

  @override
  String get label => onDevice ? 'On this device' : 'System service';

  @override
  String get about => onDevice ? 'Stays here.' : 'May be sent away.';

  @override
  String get marker => onDevice ? 'on device' : 'may leave device';

  @override
  bool get leavesDevice => !onDevice;

  @override
  Future<DictationSession> start({
    required void Function(String message) onFailed,
  }) async {
    await asking?.future;
    if (refuse case final e?) throw e;
    fail = onFailed;
    final session = FakeSession(this);
    sessions.add(session);
    return session;
  }
}

class FakeSession extends DictationSession {
  FakeSession(this.engine);

  final FakeEngine engine;
  final heard = StreamController<double>.broadcast();
  var finished = false;
  var cancelled = false;

  @override
  Stream<double> get levels => heard.stream;

  @override
  Future<String> finish() async {
    finished = true;
    await engine.reading?.future;
    return engine.says;
  }

  @override
  void cancel() => cancelled = true;
}
