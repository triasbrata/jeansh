import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../session/terminal_session.dart' show CommandChannel;

/// Where a sign-in run from the app stands.
enum SignInPhase { idle, running, done, failed }

/// `claude auth login` on a host, run by jeansh-agent's `login`: the address it
/// prints, what it asks, and the code typed back to it.
///
/// Nothing typed is logged or kept: it goes to the program's stdin, and is cut
/// out of anything the program prints back (a terminal echoes what it reads).
class AgentSignIn extends ChangeNotifier {
  SignInPhase get phase => _phase;
  SignInPhase _phase = SignInPhase.idle;

  /// The address to open to sign in, once claude has printed it.
  Uri? get url => _url;
  Uri? _url;

  /// The last lines claude printed, the address and anything typed left out.
  String get said => _said;
  String _said = '';

  /// Why it failed.
  String? get reason => _reason;
  String? _reason;

  /// claude went through its login and still says it is signed out: over SSH a
  /// Mac may not reach its Keychain.
  bool get stillSignedOut => _stillSignedOut;
  bool _stillSignedOut = false;

  CommandChannel? _channel;
  StreamSubscription<Uint8List>? _sub;
  final _bytes = <int>[];
  final _typed = <String>[];
  void Function(bool tokenRemoved)? _onSignedIn;

  /// Which start this is: what an earlier one still says is not listened to.
  int _run = 0;

  /// Runs the login over [open]. [onSignedIn] is called once, when the host
  /// says the sign-in went through; `tokenRemoved` when a saved token was taken
  /// out of its way.
  Future<void> start(
    Future<CommandChannel> Function() open, {
    void Function(bool tokenRemoved)? onSignedIn,
  }) async {
    if (_phase == SignInPhase.running) return;
    final run = ++_run;
    _close();
    _phase = SignInPhase.running;
    _url = null;
    _said = '';
    _reason = null;
    _stillSignedOut = false;
    _onSignedIn = onSignedIn;
    notifyListeners();
    final CommandChannel channel;
    try {
      channel = await open();
    } catch (_) {
      if (run == _run) _fail('Could not reach the host to sign in.');
      return;
    }
    // Cancelled while the channel was opening.
    if (run != _run) {
      channel.close();
      return;
    }
    _channel = channel;
    _sub = channel.output.listen(
      (b) {
        if (run != _run) return;
        _bytes.addAll(b);
        // The end of it is what is read.
        if (_bytes.length > 65536) _bytes.removeRange(0, _bytes.length - 32768);
        _read();
      },
      onError: (Object _) {
        if (run == _run) _fail('The connection to the host was lost.');
      },
      onDone: () {
        if (run == _run) _fail('The sign-in ended without an answer.');
      },
    );
  }

  /// Types [text] to claude, as a line. False when nothing runs to take it.
  bool send(String text) {
    final clean = text.trim();
    final channel = _channel;
    if (clean.isEmpty || channel == null || _phase != SignInPhase.running) {
      return false;
    }
    _typed.add(clean);
    channel.write(Uint8List.fromList(utf8.encode('$clean\n')));
    return true;
  }

  /// Stops it: closing the channel ends the program on the host.
  void cancel() {
    if (_phase != SignInPhase.running) return;
    _run++;
    _close();
    _phase = SignInPhase.idle;
    _url = null;
    _said = '';
    notifyListeners();
  }

  void _close() {
    unawaited(_sub?.cancel());
    _sub = null;
    _channel?.close();
    _channel = null;
    _bytes.clear();
    _typed.clear();
    _onSignedIn = null;
  }

  void _fail(String reason) {
    _run++;
    _close();
    _phase = SignInPhase.failed;
    _reason = reason;
    notifyListeners();
  }

  // Colours, cursor moves and hyperlinks a terminal would act on.
  static final _escapes = RegExp(
    r'\x1B(\][^\x07\x1B]*(\x07|\x1B\\)|\[[0-?]*[ -/]*[@-~]|.)|\r|\x07',
  );
  static final _address = RegExp(r'https://[^\s"<>\x1B\x07]+(?=\s)');
  static const _last = '{"jeansh_login":';

  void _read() {
    final text = utf8
        .decode(_bytes, allowMalformed: true)
        .replaceAll(_escapes, '');
    final found = _address.firstMatch(text)?.group(0);
    if (found != null) _url ??= Uri.tryParse(found);
    var shown = text;
    for (final typed in _typed) {
      shown = shown.replaceAll(typed, '•••');
      // An echo still on its way: the start of it at the end.
      for (var n = typed.length - 1; n >= 4; n--) {
        if (shown.endsWith(typed.substring(0, n))) {
          shown = shown.substring(0, shown.length - n);
          break;
        }
      }
    }
    final lines = [
      for (final l in shown.split('\n'))
        if (l.trim().isNotEmpty &&
            !l.contains('https://') &&
            !l.startsWith(_last))
          l.trimRight(),
    ];
    _said = lines.skip(lines.length > 6 ? lines.length - 6 : 0).join('\n');
    // How it ended, on a whole line of its own.
    for (final line in text.split('\n')..removeLast()) {
      if (!line.startsWith(_last)) continue;
      Object? answer;
      try {
        answer = (jsonDecode(line) as Map)['jeansh_login'];
      } catch (_) {
        continue;
      }
      if (answer is! Map) continue;
      if (answer['ok'] == true) {
        final told = _onSignedIn;
        _run++;
        _close();
        _phase = SignInPhase.done;
        notifyListeners();
        told?.call(answer['token_removed'] == true);
      } else {
        _stillSignedOut = answer['still_signed_out'] == true;
        final why = answer['reason'];
        _fail(why is String ? why : 'The sign-in failed.');
      }
      return;
    }
    notifyListeners();
  }
}

final _signIns = Expando<AgentSignIn>('agent sign in');

/// The sign-in of one connection: it goes on while the person looks at another
/// tab, and every agent's card on that host shows the same one.
AgentSignIn signInOf(Object session) => _signIns[session] ??= AgentSignIn();
