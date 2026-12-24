import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'platform.dart';

/// The microphone, or speech recognition, is off for the app.
class DictationDenied implements Exception {
  const DictationDenied();
}

/// Listening could not start, or ended on its own.
class DictationFailed implements Exception {
  const DictationFailed(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Somewhere speech becomes text. One that works on a recording, such as a
/// service with the user's own key, records from [start] and transcribes in
/// [DictationSession.finish].
abstract class DictationEngine {
  const DictationEngine();

  /// What Settings remembers.
  String get id;
  String get label;

  /// Where the audio goes, said where the engine is chosen.
  String get about;

  /// The few words shown while it listens.
  String get marker;

  /// The audio may leave the device: said in the warning colour.
  bool get leavesDevice;

  /// Listens. [onFailed] says why it ended without being asked to.
  Future<DictationSession> start({
    required void Function(String message) onFailed,
  });
}

/// One stretch of listening.
abstract class DictationSession {
  /// How loud it is, 0 to 1, as it is heard.
  Stream<double> get levels;

  /// Stops listening and says what was heard.
  Future<String> finish();

  void cancel();
}

/// What a recogniser has heard, put together from the pieces it says: each
/// piece grows until it is done, and the next one starts.
class Transcript {
  final _done = <String>[];
  String _now = '';

  void add(String piece, {required bool done}) {
    final said = piece.trim();
    if (said.isEmpty) return;
    // A recogniser that did not start afresh says the finished part again.
    if (_now.isEmpty && _done.isNotEmpty && said.startsWith(_done.last)) {
      _done.removeLast();
    }
    if (done) {
      _done.add(said);
      _now = '';
    } else {
      _now = said;
    }
  }

  String get text => [..._done, if (_now.isNotEmpty) _now].join(' ');
}

/// The channel both runners answer: `support`, `start`, `stop`, `cancel` and
/// `openSettings`; they call `level`, `text` and `failed`.
const dictationChannel = MethodChannel('sshbox/speech');

/// The operating system's recogniser: on the device only, or its service.
class NativeDictationEngine extends DictationEngine {
  const NativeDictationEngine({required this.onDevice});

  final bool onDevice;

  @override
  String get id => onDevice ? 'device' : 'system';

  @override
  String get label => onDevice ? 'On this device' : 'System service';

  @override
  String get about => onDevice
      ? "The system's on-device engine. Audio stays on this device."
      : 'Audio may be sent to Apple/Google to be recognised.';

  @override
  String get marker => onDevice ? 'on device' : 'may leave device';

  @override
  bool get leavesDevice => !onDevice;

  @override
  Future<DictationSession> start({
    required void Function(String message) onFailed,
  }) async {
    final session = _NativeSession();
    dictationChannel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'level':
          session._levels.add((call.arguments as num).toDouble());
        case 'text':
          final said = call.arguments as Map;
          session._heard.add(
            said['text'] as String,
            done: said['done'] as bool,
          );
        case 'failed':
          onFailed('${call.arguments}');
      }
    });
    try {
      await dictationChannel.invokeMethod<void>('start', {
        'onDevice': onDevice,
      });
    } on PlatformException catch (e) {
      session._close();
      if (e.code == 'denied') throw const DictationDenied();
      throw DictationFailed(e.message ?? e.code);
    }
    return session;
  }
}

class _NativeSession extends DictationSession {
  final _levels = StreamController<double>.broadcast();
  final _heard = Transcript();

  @override
  Stream<double> get levels => _levels.stream;

  @override
  Future<String> finish() async {
    // Answers once the last words are in.
    await dictationChannel.invokeMethod<void>('stop');
    _close();
    return _heard.text;
  }

  @override
  void cancel() {
    unawaited(dictationChannel.invokeMethod<void>('cancel'));
    _close();
  }

  void _close() {
    dictationChannel.setMethodCallHandler(null);
    unawaited(_levels.close());
  }
}

/// The engines a test stands in with.
@visibleForTesting
List<DictationEngine>? dictationEnginesOverride;

/// Whether this platform can have dictation at all.
bool get dictationPlatform =>
    dictationEnginesOverride != null ||
    switch (defaultTargetPlatform) {
      TargetPlatform.macOS ||
      TargetPlatform.iOS ||
      TargetPlatform.android => true,
      _ => false,
    };

/// The engines this device has, the on-device one first. None where the
/// runner does not answer.
Future<List<DictationEngine>> dictationEngines() async {
  final stand = dictationEnginesOverride;
  if (stand != null) return stand;
  if (!dictationPlatform) return const [];
  try {
    final has = await dictationChannel.invokeMapMethod<String, bool>('support');
    return [
      if (has?['device'] ?? false) const NativeDictationEngine(onDevice: true),
      if (has?['system'] ?? false) const NativeDictationEngine(onDevice: false),
    ];
  } on PlatformException {
    return const [];
  } on MissingPluginException {
    return const [];
  }
}

/// Which engine the user chose; null until they have.
class DictationEngineSetting extends ValueNotifier<String?> {
  DictationEngineSetting() : super(null);

  static const _key = 'sshbox.dictation.engine';

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    value = prefs.getString(_key);
  }

  Future<void> choose(String id) async {
    value = id;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, id);
  }
}

/// The app's one; `main` reads the saved choice into it.
final dictationEngine = DictationEngineSetting();

enum DictationState { idle, listening, transcribing }

/// Dictating into one box. What is heard goes in at the cursor when listening
/// stops; what was typed stays. One box listens at a time.
class Dictation extends ChangeNotifier with WidgetsBindingObserver {
  Dictation(this.text, {required this.onProblem, this.onInserted});

  final TextEditingController text;

  /// Listening ended on its own, or could not start: said to the user.
  final void Function(String message) onProblem;

  /// The words went into [text], which tells no `onChanged`.
  final VoidCallback? onInserted;

  DictationState state = DictationState.idle;
  bool get busy => state != DictationState.idle;

  /// Refused the last time it was asked.
  bool denied = false;

  /// The engine listening.
  DictationEngine? engine;

  /// The last levels heard, newest last.
  final levels = <double>[];
  static const _kept = 160;

  /// Ticks with each level, apart from [notifyListeners]: only the level line
  /// draws again.
  final meter = ValueNotifier(0);

  DictationSession? _session;
  StreamSubscription<double>? _heard;
  bool _disposed = false;

  /// Set while a start is waiting for permission.
  bool _starting = false;

  static Dictation? _active;

  /// Starts listening with [engine]. Throws [DictationDenied] where the
  /// microphone is off; another failure goes to [onProblem].
  Future<void> start(DictationEngine engine) async {
    if (busy || _starting || _disposed) return;
    final other = _active;
    if (other != null && other != this) await other.finish();
    _active = this;
    _starting = true;
    final DictationSession session;
    try {
      session = await engine.start(onFailed: _failed);
    } on DictationDenied {
      denied = true;
      _tell();
      rethrow;
    } on DictationFailed catch (e) {
      if (!_disposed) onProblem(e.message);
      return;
    } finally {
      _starting = false;
    }
    // The box went away while the permission was being asked for.
    if (_disposed) return session.cancel();
    this.engine = engine;
    denied = false;
    _session = session;
    levels.clear();
    state = DictationState.listening;
    _heard = session.levels.listen((level) {
      levels.add(level.clamp(0, 1));
      if (levels.length > _kept) levels.removeAt(0);
      meter.value++;
    });
    WidgetsBinding.instance.addObserver(this);
    _tell();
  }

  /// Stops listening and puts what was heard at the cursor.
  Future<void> finish() async {
    final session = _session;
    if (session == null || state != DictationState.listening) return;
    state = DictationState.transcribing;
    _tell();
    var said = '';
    try {
      said = await session.finish();
    } on Object catch (e) {
      if (!_disposed) onProblem('$e');
    }
    // A cancel came meanwhile.
    if (_session != session) return;
    _end();
    if (_disposed) return;
    _insert(said);
    _tell();
  }

  /// Stops listening and drops what was heard.
  void cancel() {
    final session = _session;
    if (session == null) return;
    session.cancel();
    _end();
    _tell();
  }

  void _failed(String message) {
    if (_disposed) return;
    onProblem(message);
    unawaited(finish());
  }

  void _end() {
    unawaited(_heard?.cancel());
    _heard = null;
    _session = null;
    state = DictationState.idle;
    if (_active == this) _active = null;
    WidgetsBinding.instance.removeObserver(this);
  }

  void _tell() {
    if (!_disposed) notifyListeners();
  }

  void _insert(String heard) {
    var said = heard.trim();
    if (said.isEmpty) return;
    final value = text.value;
    final at = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final before = value.text.substring(0, at.start);
    final after = value.text.substring(at.end);
    final space = RegExp(r'\s');
    if (before.isNotEmpty && !space.hasMatch(before[before.length - 1])) {
      said = ' $said';
    }
    if (after.isNotEmpty && !space.hasMatch(after[0])) said = '$said ';
    text.value = TextEditingValue(
      text: '$before$said$after',
      selection: TextSelection.collapsed(offset: before.length + said.length),
    );
    onInserted?.call();
  }

  /// The app going to the background or the screen locking ends it, with the
  /// words kept. On a phone `inactive` is also the notification shade.
  @override
  void didChangeAppLifecycleState(AppLifecycleState app) {
    if (app == AppLifecycleState.hidden ||
        app == AppLifecycleState.paused ||
        isDesktop && app == AppLifecycleState.inactive) {
      unawaited(finish());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    meter.dispose();
    super.dispose();
  }
}
